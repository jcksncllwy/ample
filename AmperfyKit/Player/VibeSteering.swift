//
//  VibeSteering.swift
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

// MARK: - VibeRules

/// All numbers that shape how a shuffle follows the vibe
enum VibeRules {
  // The vibe

  /// What a finished song still counts after each one finished later
  static let fade = 0.7
  static let finishedWeight = 1.0
  static let likedWeight = 2.0
  static let chosenWeight = 1.0
  /// What the vibe is still worth after the first skip in a row, the second, the third and any later
  /// one. A finished, liked or chosen song ends the row, others neither count nor end it.
  static let skipCosts = [0.65, 0.15, 0.3]
  /// So many skips in a row leave the vibe
  static let leaves = 2
  /// And so many skipped songs, the latest, are then kept away from
  static let shunned = 5
  /// How strongly a skipped song pushes away, next to a full vibe
  static let push = 0.3
  /// What is left of that after each song that follows
  static let pushFade = 0.6
  /// Songs back that are looked at
  static let memory = 30
  /// Songs back that are saved. More than are looked at anywhere here.
  static let savedPlays = 60

  // How much to choose from

  /// Part of the queue when something was skipped and nothing finished
  static let widest = 0.5
  /// How fast it gets narrower as the vibe settles
  static let tighten = 3.0
  /// Part of the queue in a settled vibe
  static let narrowest = 0.03
  /// Songs. In a longer queue the part is smaller, because there is more that fits: four times as
  /// long, half the part.
  static let usualLength = 500
  /// Songs, however short the queue
  static let atLeast = 8
  static let atLeastSuggestions = 3
  /// One in so many songs is chosen more freely, from this part of the queue
  static let wanderEvery = 6
  static let wander = 0.15

  // Variety

  /// Songs of one artist among so many in a row
  static let artistMax = 2
  static let artistWithin = 10
  /// Songs that must lie between two that are nearly the same recording
  static let copyWithin = 25

  // When

  /// Songs chosen by sound each time. The rest follows by turn.
  static let plan = 20
  /// So many songs stay queued as long as the list has more
  static let atLeastQueued = 100
  /// Songs that stay at the front after a song was finished, so that the visible list is quiet
  static let keptAfterFinished = 3

  /// With sounds for less than this part of the coming songs, the shuffle stays as it is
  static let leastKnownPart = 0.3

  // The session

  /// This much of a song heard is a finished one
  static let finishedPart = 0.9
  /// "Next" before this part of a song means "not this sound"
  static let skippedPart = 0.5
}

// MARK: - VibeLimits

/// Two similarities that depend on the model behind the vectors. They come with the vectors.
struct VibeLimits: Codable, Equatable, Sendable {
  /// Less than this is clearly different
  let unlike: Double
  /// This or more is nearly the same recording
  let copy: Double
}

// MARK: - VibeSong

/// What steering needs to know about a song
struct VibeSong: Equatable, Sendable {
  let id: String
  /// Lowercase and without accents: names are compared exactly
  let artists: Set<String>
  /// For recognizing another version of the same song
  let title: String
  /// Has the length 1. Nil if nobody has listened to the song yet.
  let vector: [Double]?
}

// MARK: - VibeHow

/// How a song of this session went
enum VibeHow: String, Codable, Sendable {
  /// Heard to the end, or nearly
  case finished
  /// Got a heart, however far it came
  case liked
  /// The user picked this very song
  case chosen
  /// "Next" in the first half, also in the first seconds
  case skipped
  /// Anything else: left later on, still playing, an error
  case other
}

// MARK: - VibeSteering

/// Which songs come next, by how the last ones went.
///
/// A pure function without clock or dice: the luck is in the turns that the shuffle has given.
/// The vibe is the average sound of what was finished, liked or chosen, the latest counting most,
/// minus what was just skipped. The more was heard to the end in a row, the narrower the part of
/// the queue to choose from. In that part, the lowest turn comes next. Two skips in a row leave the
/// vibe: what is close to it or to a skipped song is left out, and all others come by turn. That
/// means "not this", not "the opposite". It works on the whole list, not only on the songs the
/// player has queued: the more there are, the better they fit.
enum VibeSteering {
  struct Upcoming: Sendable {
    let song: VibeSong
    /// Its number in the shuffle the queue was made with. Never changes.
    let turn: Int
    let isSuggested: Bool
  }

  struct Played: Sendable {
    let song: VibeSong
    let how: VibeHow
  }

  /// - Parameters:
  ///   - queue: the songs still to come, as the queue shows them now
  ///   - played: what was played since the queue was made, oldest first. A song that is still
  ///     playing is the last one.
  ///   - olderCount: how many songs were played before those. Only the last ones matter, but the
  ///     number of all tells whose turn it is.
  ///   - keep: so many songs at the front stay as they are
  /// - Returns: indices of `queue` in the new order, each exactly once
  static func steer(
    queue: [Upcoming],
    played: [Played],
    olderCount: Int = 0,
    keep: Int = 0,
    limits: VibeLimits
  )
    -> [Int] {
    let keep = min(max(keep, 0), queue.count)
    let vibe = getVibe(of: played)
    let isSkipped = played.last?.how == .skipped
    let queued = queue.map { Candidate($0.song) }
    var before = played.suffix(max(VibeRules.artistWithin, VibeRules.copyWithin))
      .map { Candidate($0.song) } + queued[..<keep]

    // best fit first, songs without a vector last
    func createPool(isSuggested: Bool) -> [Entry] {
      (keep ..< queue.count).filter { queue[$0].isSuggested == isSuggested }.map { index in
        Entry(
          index: index,
          turn: queue[index].turn,
          fit: queued[index].vector.map { vector in
            vibe.direction.map { dot(vector, $0) } ?? 0
          },
          distance: queued[index].vector.flatMap { vector in
            vibe.shunned.firstIndex { dot(vector, $0) >= limits.unlike }
          } ?? vibe.shunned.count
        )
      }
      .sorted {
        switch ($0.fit, $1.fit) {
        case let (first?, second?) where first != second: first > second
        case (.some, .none): true
        case (.none, .some): false
        default: ($0.turn, $0.index) < ($1.turn, $1.index)
        }
      }
    }
    var songs = createPool(isSuggested: false)
    var suggestions = createPool(isSuggested: true)

    var order = Array(0 ..< keep)
    let end = min(keep + VibeRules.plan, queue.count)
    for index in keep ..< end {
      let isSuggested = queue[index].isSuggested
      let place = olderCount + played.count + index
      let isWandering = !(isSkipped && index == 0) &&
        place % VibeRules.wanderEvery == VibeRules.wanderEvery - 1
      let choice = Choice(
        candidates: queued,
        before: before,
        place: place,
        strength: vibe.strength,
        isWandering: isWandering,
        least: isSuggested ? VibeRules.atLeastSuggestions : VibeRules.atLeast,
        limits: limits
      )
      let pool = isSuggested ? suggestions : songs
      // following a vibe, only the very next song has to stay away from the skipped one
      let position = choice.choose(
        from: pool, awayFrom: index == 0 || vibe.direction == nil ? vibe.shunned.count : 0
      )
      let chosen = pool[position].index
      if isSuggested { suggestions.remove(at: position) } else { songs.remove(at: position) }
      order.append(chosen)
      before.append(queued[chosen])
    }

    // where the queue has a suggestion, there still is one
    var restOfSongs = songs.sorted(by: Entry.isTurnBefore).makeIterator()
    var restOfSuggestions = suggestions.sorted(by: Entry.isTurnBefore).makeIterator()
    for index in end ..< queue.count {
      let next = queue[index].isSuggested ? restOfSuggestions.next() : restOfSongs.next()
      if let next { order.append(next.index) }
    }
    return order
  }

  // MARK: The vibe

  struct Vibe {
    /// A song fits the better, the larger its dot product with this. Nil if nothing is known.
    var direction: [Double]?
    /// From 0 to 1
    var strength = 0.0
    /// Sounds to stay away from, the most important first
    var shunned = [[Double]]()
  }

  static func getVibe(of played: [Played]) -> Vibe {
    let recent = played.suffix(VibeRules.memory)
    // for every song: how many skips in a row up to it
    var rows = [Int]()
    for play in recent {
      let row = rows.last ?? 0
      rows.append(play.how == .skipped ? row + 1 : getWeight(play.how) != nil ? 0 : row)
    }

    var pull = [Double]()
    var push = [Double]()
    var shunned = [[Double]]()
    var worth = 1.0
    var left = 1.0
    var strength = 0.0
    // what the skips have left of the vibe
    var hold: Double?
    for (play, row) in zip(recent, rows).reversed() {
      if let weight = getWeight(play.how) {
        strength += weight * worth
        if let vector = getVector(play.song) {
          hold = hold ?? worth
          add(vector, times: weight * worth, to: &pull)
        }
        worth *= VibeRules.fade
      } else if play.how == .skipped {
        if let vector = getVector(play.song) {
          add(vector, times: -VibeRules.push * left, to: &push)
          if strength == 0 { shunned.append(vector) }
        }
        worth *= VibeRules.skipCosts[min(row, VibeRules.skipCosts.count) - 1]
      }
      left *= VibeRules.pushFade
    }

    let middle = getUnit(pull)
    if let row = rows.last, row >= VibeRules.leaves {
      // the latest skipped song is the most important one, then the vibe
      var sounds = Array(shunned.prefix(VibeRules.shunned))
      if let middle { sounds.insert(middle, at: min(1, sounds.count)) }
      return Vibe(shunned: sounds)
    }
    var vibe = Vibe()
    if let last = played.last, last.how == .skipped, let vector = getVector(last.song) {
      vibe.shunned = [vector]
    }
    if let middle, let hold {
      add(middle, times: hold, to: &push)
      vibe.strength = strength / (1 + strength)
    }
    vibe.direction = push.isEmpty ? nil : push
    return vibe
  }

  /// Nil if it says nothing about the vibe
  private static func getWeight(_ how: VibeHow) -> Double? {
    switch how {
    case .finished: VibeRules.finishedWeight
    case .liked: VibeRules.likedWeight
    case .chosen: VibeRules.chosenWeight
    case .other, .skipped: nil
    }
  }

  private static func getVector(_ song: VibeSong) -> [Double]? {
    song.vector.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The part of so many songs to choose from
  static func getPart(strength: Double, songCount: Int, isWandering: Bool) -> Double {
    var part = max(VibeRules.narrowest, VibeRules.widest * pow(1 - strength, VibeRules.tighten))
    if isWandering { part = max(part, VibeRules.wander) }
    let usualLength = Double(VibeRules.usualLength)
    // without a vibe to follow there is no reason to be choosy
    return part * pow(usualLength / max(Double(songCount), usualLength), min(strength, 0.5))
  }

  // MARK: Vectors

  static func dot(_ first: [Double], _ second: [Double]) -> Double {
    first.withUnsafeBufferPointer { first in
      second.withUnsafeBufferPointer { second in
        var sum = 0.0
        for index in 0 ..< min(first.count, second.count) { sum += first[index] * second[index] }
        return sum
      }
    }
  }

  private static func add(_ vector: [Double], times weight: Double, to sum: inout [Double]) {
    if sum.isEmpty { sum = [Double](repeating: 0, count: vector.count) }
    for index in 0 ..< min(sum.count, vector.count) { sum[index] += weight * vector[index] }
  }

  private static func getUnit(_ vector: [Double]) -> [Double]? {
    let length = dot(vector, vector).squareRoot()
    return length > 1e-9 ? vector.map { $0 / length } : nil
  }

  /// "Song (Live)" and "Song - 2011 Remaster" are both "song"
  static func getHead(of title: String) -> String {
    var head = Substring(title.folding(options: .caseInsensitive, locale: nil))
    for mark in [" (", " [", " - "] {
      if let range = head.range(of: mark) { head = head[..<range.lowerBound] }
    }
    return head.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

// MARK: - Entry

/// A song that can come next
private struct Entry {
  /// In the queue
  let index: Int
  let turn: Int
  /// Nil without a vector
  let fit: Double?
  /// How many of the sounds to stay away from come before the first one it is close to
  let distance: Int

  static func isTurnBefore(_ first: Entry, _ second: Entry) -> Bool {
    (first.turn, first.index) < (second.turn, second.index)
  }
}

// MARK: - Candidate

/// A song with everything that is compared again and again
private struct Candidate {
  let id: String
  let artists: Set<String>
  let head: String
  let vector: [Double]?

  init(_ song: VibeSong) {
    self.id = song.id
    self.artists = song.artists
    self.head = VibeSteering.getHead(of: song.title)
    self.vector = song.vector.flatMap { $0.isEmpty ? nil : $0 }
  }
}

// MARK: - Choice

/// Chooses one song for one place of the queue
private struct Choice {
  /// All songs of the queue
  let candidates: [Candidate]
  /// The songs in front of the place, also those already played
  let before: [Candidate]
  let place: Int
  let strength: Double
  let isWandering: Bool
  let least: Int
  let limits: VibeLimits

  /// - Parameter shunnedCount: from so many of the sounds to stay away from, the first ones
  /// - Returns: a position in the pool, which must not be empty
  func choose(from pool: [Entry], awayFrom shunnedCount: Int) -> Int {
    let fitCount = pool.prefix { $0.fit != nil }.count
    // looking twice as far asks about the same songs again
    var answers = [Bool?](repeating: nil, count: pool.count)
    func isAllowed(_ position: Int) -> Bool {
      if let answer = answers[position] { return answer }
      let entry = pool[position]
      let candidate = candidates[entry.index]
      let isAway = entry.fit == nil || entry.distance >= shunnedCount
      let answer = isAway && !isCrowded(candidate) && !isCopy(candidate)
      answers[position] = answer
      return answer
    }
    func sortByTurn(_ positions: Range<Int>) -> [Int] {
      positions.sorted { Entry.isTurnBefore(pool[$0], pool[$1]) }
    }

    // a song without a vector comes when its turn does, as in a plain shuffle
    let due = sortByTurn(fitCount ..< pool.count).prefix { pool[$0].turn <= place }
    if let position = due.first(where: isAllowed) { return position }

    // the others point away from the vibe
    let towardCount = pool.prefix { $0.fit ?? -1 >= 0 }.count
    let part = VibeSteering.getPart(
      strength: strength, songCount: fitCount, isWandering: isWandering
    )
    var count = max(least, min(Int((part * Double(fitCount)).rounded(.up)), towardCount))
    while fitCount > 0 {
      if let position = sortByTurn(0 ..< min(count, fitCount)).first(where: isAllowed) {
        return position
      }
      guard count < fitCount else { break }
      count *= 2
    }
    // everything left is close to one of the sounds: be less strict
    if shunnedCount > 0 { return choose(from: pool, awayFrom: shunnedCount - 1) }
    // songs without a vector before their turn
    let all = sortByTurn(0 ..< pool.count)
    if let position = all.first(where: isAllowed) { return position }
    // a list of one artist, for example
    return all.first { !isCopy(candidates[pool[$0].index]) } ?? all[0]
  }

  /// Would this be one song too many of an artist?
  private func isCrowded(_ song: Candidate) -> Bool {
    let recent = before.suffix(VibeRules.artistWithin - 1)
    return song.artists.contains { artist in
      recent.count { $0.artists.contains(artist) } >= VibeRules.artistMax
    }
  }

  private func isCopy(_ song: Candidate) -> Bool {
    before.suffix(VibeRules.copyWithin).contains { other in
      if other.id == song.id { return true }
      if !song.head.isEmpty, other.head == song.head,
         !other.artists.isDisjoint(with: song.artists) {
        return true
      }
      guard let vector = song.vector, let otherVector = other.vector else { return false }
      return VibeSteering.dot(vector, otherVector) >= limits.copy
    }
  }
}
