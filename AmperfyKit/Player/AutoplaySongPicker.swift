//
//  AutoplaySongPicker.swift
//  AmperfyKit
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program.  If not, see <http://www.gnu.org/licenses/>.
//

import Foundation

// MARK: - AutoplayRules

/// All numbers that shape the autoplay queue
enum AutoplayRules {
  /// Songs queued per refill
  static let batchSize = 10
  /// A batch this long is good enough, only a shorter one is filled up with less fitting songs
  static let minBatchSize = 5
  /// Refill once this few songs are left to play
  static let refillThreshold = 2
  static let seedCount = 3
  /// Older seeds, each asked only if the batch is still too short
  static let earlierSeedCount = 2
  static let similarSongsPerSeed = 99
  static let maxSongsPerArtist = 2
  /// Limits the familiar as well as the unfamiliar songs of a batch, as long as there are both
  static let maxSongsOfSameFamiliarity = 7
  static let recentlyPlayedInterval: TimeInterval = 24 * 60 * 60
  /// Libraries, queues and lists of favorites can be large, but all of this runs on the main actor
  static let maxRecentSongs = 500
  static let fallbackSampleSize = 100
  /// A song counts as listened after this many seconds or half of its duration
  static let listenedSeconds = 30.0
  /// The same recording can have a slightly different duration on another album
  static let sameRecordingDurationTolerance = 5
  /// Refill at the latest when this little of the last song is left
  static let lastChanceSeconds = 20.0
  /// Time for all requests of one refill
  static let requestTimeout: TimeInterval = 20
  /// Time for the remaining requests while the user is waiting for the next song
  static let requestTimeoutWhileWaiting: TimeInterval = 8
  /// How long the similar songs of a seed are reused
  static let similarSongsLifetime: TimeInterval = 60 * 60
}

// MARK: - AutoplaySong

/// What autoplay needs to know about a song to choose it
struct AutoplaySong: Equatable {
  let id: String
  let title: String
  let artist: String
  /// in seconds, 0 if unknown
  let duration: Int
  let isFamiliar: Bool
  let lastPlayed: Date?
  let recordingKey: String?
  let artistKey: String

  init(
    id: String,
    title: String,
    artist: String,
    duration: Int,
    isFamiliar: Bool = false,
    lastPlayed: Date? = nil
  ) {
    self.id = id
    self.title = title
    self.artist = artist
    self.duration = duration
    self.isFamiliar = isFamiliar
    self.lastPlayed = lastPlayed
    self.artistKey = Self.createArtistKey(artist)
    let titleKey = Self.createTitleKey(title)
    self.recordingKey = titleKey.isEmpty || artistKey.isEmpty ? nil : "\(artistKey)\n\(titleKey)"
  }

  /// The first artist: "A, B", "A; B", "A feat. B" and "A" are the same artist
  private static func createArtistKey(_ artist: String) -> String {
    guard hasAny(of: [",", ";", " / ", " f", " F", "(f", "(F"], in: artist) else {
      return simplify(artist)
    }
    let first = artist.replacingOccurrences(
      of: #"\s*(,|;|\s/\s|\s\(?(feat|ft|featuring)\b).*$"#,
      with: "",
      options: [.regularExpression, .caseInsensitive]
    )
    return simplify(first)
  }

  /// Without additions that don't name another recording. "Live", "Remix" etc. are kept.
  private static func createTitleKey(_ title: String) -> String {
    guard hasAny(of: ["(", "[", " - ", " f", " F"], in: title) else { return simplify(title) }
    let addition =
      #"(feat|ft|featuring)\b[^)\]]*|((\d{4}|digital(ly)?)\s+)*remaster(ed)?(\s+(\d{4}|version))*|explicit|(album|single|original) version"#
    let shortened = title
      .replacingOccurrences(
        of: "\\s*[(\\[](\(addition))[)\\]]",
        with: "",
        options: [.regularExpression, .caseInsensitive]
      )
      .replacingOccurrences(
        of: "\\s+-\\s+(\(addition))$",
        with: "",
        options: [.regularExpression, .caseInsensitive]
      )
      .replacingOccurrences(
        of: #"\s(feat|ft|featuring)\b.*$"#,
        with: "",
        options: [.regularExpression, .caseInsensitive]
      )
    return simplify(shortened)
  }

  /// Most names have no additions and can skip the slow regular expressions
  private static func hasAny(of parts: [String], in text: String) -> Bool {
    parts.contains { text.contains($0) }
  }

  private static func simplify(_ text: String) -> String {
    let folded = text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "en_US_POSIX")
    )
    let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
    // a name of symbols only, e.g. "!!!"
    return words.isEmpty ? folded.trimmingCharacters(in: .whitespaces) : words
      .joined(separator: " ")
  }
}

// MARK: - AutoplayRecordings

/// A set of songs in which the same recording on two albums is one song
struct AutoplayRecordings {
  private var ids = Set<String>()
  private var durations = [String: [Int]]()

  init(_ songs: [AutoplaySong] = []) {
    songs.forEach { insert($0) }
  }

  mutating func insert(_ song: AutoplaySong) {
    guard ids.insert(song.id).inserted, let key = song.recordingKey else { return }
    durations[key, default: []].append(song.duration)
  }

  func contains(_ song: AutoplaySong) -> Bool {
    if ids.contains(song.id) { return true }
    guard let key = song.recordingKey, let known = durations[key] else { return false }
    return known.contains {
      $0 == 0 || song.duration == 0 ||
        abs($0 - song.duration) <= AutoplayRules.sameRecordingDurationTolerance
    }
  }
}

// MARK: - AutoplaySongPicker

/// Chooses the songs of one autoplay batch. Call `pick` for one source after the other, the best
/// one first, and `relax` if that was not enough.
struct AutoplaySongPicker {
  /// Seeds and songs that are already queued, never chosen
  private var blocked: AutoplayRecordings
  /// Only chosen if there is nothing else
  private let recent: AutoplayRecordings
  private var seenPools = [[AutoplaySong]]()
  private var songsPerArtist = [String: Int]()
  private(set) var picked = [AutoplaySong]()

  init(blocked: [AutoplaySong], recent: [AutoplaySong]) {
    self.blocked = AutoplayRecordings(blocked)
    self.recent = AutoplayRecordings(recent)
  }

  var isEnough: Bool { picked.count >= AutoplayRules.minBatchSize }

  /// Takes songs from the pools in turn, keeping the order in each pool
  mutating func pick(from pools: [[AutoplaySong]], upTo count: Int = AutoplayRules.batchSize) {
    seenPools.append(contentsOf: pools)
    let fresh = pools.map { pool in pool.filter { !recent.contains($0) } }
    take(from: fresh, upTo: count, isMixed: true, isArtistLimited: true)
    take(from: fresh, upTo: count, isMixed: false, isArtistLimited: true)
  }

  /// Gives up the limit per artist, then the distance to the last play, the longest ago first
  mutating func relax() {
    guard !isEnough else { return }
    let count = AutoplayRules.minBatchSize
    let fresh = seenPools.map { pool in pool.filter { !recent.contains($0) } }
    take(from: fresh, upTo: count, isMixed: false, isArtistLimited: false)
    // songs that were suggested but never played come first
    let longestAgoFirst = seenPools.flatMap { $0 }.sorted {
      ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast)
    }
    take(from: [longestAgoFirst], upTo: count, isMixed: false, isArtistLimited: true)
    take(from: [longestAgoFirst], upTo: count, isMixed: false, isArtistLimited: false)
  }

  private mutating func take(
    from pools: [[AutoplaySong]],
    upTo count: Int,
    isMixed: Bool,
    isArtistLimited: Bool
  ) {
    var iterators = pools.map { $0.makeIterator() }
    var isAnyLeft = true
    while isAnyLeft, picked.count < count {
      isAnyLeft = false
      for index in iterators.indices where picked.count < count {
        while let song = iterators[index].next() {
          guard !blocked.contains(song),
                !isArtistLimited || songsPerArtist[song.artistKey, default: 0] < AutoplayRules
                .maxSongsPerArtist,
                !isMixed || picked.count(where: { $0.isFamiliar == song.isFamiliar }) <
                AutoplayRules.maxSongsOfSameFamiliarity
          else { continue }
          picked.append(song)
          blocked.insert(song)
          songsPerArtist[song.artistKey, default: 0] += 1
          isAnyLeft = true
          break
        }
      }
    }
  }

  /// The chosen songs in their order, except that an artist isn't played twice in a row
  /// if that can be avoided
  func arranged(after previousSong: AutoplaySong?) -> [AutoplaySong] {
    var remaining = picked
    var result = [AutoplaySong]()
    var lastArtist = previousSong?.artistKey
    while !remaining.isEmpty {
      let index = remaining.firstIndex { $0.artistKey != lastArtist } ?? 0
      let song = remaining.remove(at: index)
      lastArtist = song.artistKey
      result.append(song)
    }
    return result
  }
}

// MARK: - AutoplayListeningTracker

/// Tells whether the current song has really been listened to. Seeking doesn't count.
struct AutoplayListeningTracker {
  private(set) var isListened = false
  private var listenedSeconds = 0.0
  private var lastElapsedTime: Double?

  /// Called about once per second while playing. Returns true once, when the song becomes listened.
  mutating func update(elapsedTime: Double, duration: Double) -> Bool {
    guard elapsedTime.isFinite else { return false }
    if let lastElapsedTime {
      let step = elapsedTime - lastElapsedTime
      // two seconds per update at double playback rate, anything longer is a seek
      if step > 0, step < 4 { listenedSeconds += step }
    }
    lastElapsedTime = elapsedTime
    var neededSeconds = AutoplayRules.listenedSeconds
    if duration.isFinite, duration > 0 { neededSeconds = min(neededSeconds, duration / 2) }
    guard !isListened, listenedSeconds >= neededSeconds else { return false }
    isListened = true
    return true
  }

  /// Returns true if the song hasn't been listened to before
  mutating func finish() -> Bool {
    defer { isListened = true }
    return !isListened
  }
}
