//
//  SuggestionWeaver.swift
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

// MARK: - SuggestionRules

/// All numbers that shape a Magic Shuffle
enum SuggestionRules {
  /// Songs between two suggestions, about one suggestion in four songs
  static let songsBetween = 2 ... 4
  /// Only this many of the next songs get suggestions, more are added as playback goes on
  static let songsAhead = 40
  /// A suggestion comes up at most once a day. Around midnight a new day alone is not enough.
  static let minTimeBetweenTurns: TimeInterval = 8 * 60 * 60
  /// How often the source is asked for changes while the app is used
  static let refreshInterval: TimeInterval = 5 * 60
  /// The source is called this by default
  static let defaultPlaylistName = "Suggested"
  /// Shorter playlists don't offer a Magic Shuffle
  static let minPlaylistSongs = 15
}

// MARK: - SuggestionCandidate

/// What the rules need to know about a suggested song
struct SuggestionCandidate: Equatable {
  let id: String
  /// Never heard before
  let isNew: Bool
  /// When it was last played or taken out of the queue
  let lastTurn: Date?
}

// MARK: - SuggestionPicker

/// Chooses which suggestion comes next: never heard ones alternate with ones already heard.
/// New ones keep the order of the source, of the others the longest unheard comes first.
struct SuggestionPicker {
  private var newOnes: ArraySlice<SuggestionCandidate>
  private var heardOnes: ArraySlice<SuggestionCandidate>
  private var isNewNext: Bool
  /// Not nil if the source has already put them in order
  private var ordered: ArraySlice<SuggestionCandidate>?

  /// Candidates in the order to play them. Each comes up once a day.
  init(
    inOrder candidates: [SuggestionCandidate],
    now: Date = Date(),
    calendar: Calendar = .current
  ) {
    self.ordered = candidates.filter {
      $0.lastTurn.map { !calendar.isDate($0, inSameDayAs: now) } ?? true
    }[...]
    self.newOnes = []
    self.heardOnes = []
    self.isNewNext = false
  }

  /// `wasLastNew`: what the last suggestion in the queue was, nil without one
  init(
    candidates: [SuggestionCandidate],
    wasLastNew: Bool?,
    now: Date = Date(),
    calendar: Calendar = .current
  ) {
    let due = candidates.filter {
      Self.isDue(lastTurn: $0.lastTurn, now: now, calendar: calendar)
    }
    self.newOnes = due.filter { $0.isNew }[...]
    self.heardOnes = due.filter { !$0.isNew }
      .sorted { ($0.lastTurn ?? .distantPast) < ($1.lastTurn ?? .distantPast) }[...]
    self.isNewNext = !(wasLastNew ?? false)
  }

  static func isDue(lastTurn: Date?, now: Date, calendar: Calendar) -> Bool {
    guard let lastTurn else { return true }
    return !calendar.isDate(lastTurn, inSameDayAs: now) &&
      now.timeIntervalSince(lastTurn) >= SuggestionRules.minTimeBetweenTurns
  }

  mutating func next() -> SuggestionCandidate? {
    if ordered != nil { return ordered?.popFirst() }
    let candidate = isNewNext ? newOnes.popFirst() ?? heardOnes.popFirst() :
      heardOnes.popFirst() ?? newOnes.popFirst()
    if let candidate { isNewNext = !candidate.isNew }
    return candidate
  }
}

// MARK: - SuggestionWeaver

/// Decides where suggestions go. It never moves the songs of the queue.
enum SuggestionWeaver {
  struct Insertion: Equatable {
    /// The suggestion goes in front of the upcoming song with this index, counted without the
    /// other insertions
    let index: Int
    let candidate: SuggestionCandidate
  }

  static func randomGap() -> Int { Int.random(in: SuggestionRules.songsBetween) }

  /// - Parameters:
  ///   - upcoming: one element per upcoming song, true for a suggestion
  ///   - songsSinceLast: songs since the last suggestion, up to and including the current one
  ///   - gap: songs in front of the next suggestion. Changed with every insertion, so keep it for
  ///     the next call: drawing it again each time would favor small gaps.
  ///   - pick: the next suggestion, nil if there are no more
  static func weave(
    upcoming: [Bool],
    songsSinceLast: Int,
    gap: inout Int,
    randomGap: () -> Int = Self.randomGap,
    pick: () -> SuggestionCandidate?
  )
    -> [Insertion] {
    // the part of the queue that gets suggestions
    var end = 0
    var songsAhead = 0
    while end < upcoming.count, songsAhead < SuggestionRules.songsAhead {
      if !upcoming[end] { songsAhead += 1 }
      end += 1
    }
    // one that has been added at the very end still counts
    while end < upcoming.count, upcoming[end] { end += 1 }
    // Going back moves the end back too. What is behind it has its suggestions already.
    guard !upcoming[end...].contains(true) else { return [] }

    // Only behind the suggestions that are already there: a gap the user made stays
    let last = upcoming[..<end].lastIndex(of: true)
    var index = last.map { $0 + 1 } ?? 0
    var songs = last == nil ? songsSinceLast : 0
    var insertions = [Insertion]()
    while true {
      if songs >= gap {
        guard let candidate = pick() else { break }
        insertions.append(Insertion(index: index, candidate: candidate))
        songs = 0
        gap = randomGap()
      }
      guard index < end else { break }
      index += 1
      songs += 1
    }
    return insertions
  }
}
