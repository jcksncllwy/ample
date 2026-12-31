//
//  VibeSession.swift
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

// MARK: - VibeSession

/// What was played since the current queue was made, and the turn that each of its songs got then
struct VibeSession: Codable, Equatable {
  enum Opinion: String, Codable {
    case liked
    /// Thumbs down or "Not for Me"
    case disliked
  }

  /// What the user has said during a play. It can be taken back, whatever came after it.
  fileprivate struct Statement: Codable, Equatable {
    let id: String
    let opinion: Opinion
  }

  /// One round of a song as the current song
  struct Play: Codable, Equatable {
    /// The one of the listening reports. Likes refer to it.
    fileprivate(set) var id: String
    let key: String
    let artists: Set<String>
    let title: String
    /// The user picked this very song
    let isChosen: Bool
    fileprivate var statements = [Statement]()
    /// Nil while it is playing
    fileprivate(set) var end: VibeHow?

    /// Only the strongest counts, and the later one of two opinions
    var how: VibeHow {
      switch statements.last?.opinion {
      case .liked: .liked
      // says more than any press of "Next", and more than hearing the song to its end
      case .disliked: .skipped
      case nil: end == .finished ? .finished : isChosen ? .chosen : end ?? .other
      }
    }
  }

  /// The last ones, oldest first
  private(set) var plays = [Play]()
  /// Played before those
  private(set) var olderCount = 0
  private var turns = [String: Int]()
  /// Songs the user has moved within the queue: they stay where they are
  private(set) var moved = Set<String>()
  /// The upcoming songs are not in the order of their turns anymore
  var isSteered = false

  var playCount: Int { olderCount + plays.count }

  init() {}

  /// Song IDs are unique within an account only
  static func getKey(account: AccountInfo?, id: String) -> String {
    "\(account?.ident ?? "")|\(id)"
  }

  // MARK: Turns

  func getTurn(of key: String) -> Int? { turns[key] }

  /// The songs still to come have just been shuffled: each gets the number of its place
  mutating func setTurns(
    upcoming keys: [String], isKnownCB: (String) -> Bool = { _ in false }
  ) {
    turns.removeAll()
    moved.removeAll()
    isSteered = false
    addTurns(upcoming: keys, isKnownCB: isKnownCB)
  }

  /// Songs that came into the queue later get the number of their place too. The others keep theirs.
  /// `isKnownCB`: the turn is saved elsewhere
  mutating func addTurns(
    upcoming keys: [String], isKnownCB: (String) -> Bool = { _ in false }
  ) {
    for (index, key) in keys.enumerated() where turns[key] == nil && !isKnownCB(key) {
      turns[key] = playCount + index
    }
  }

  /// A repeated queue starts again: all songs get new turns. The last ones of the old round don't
  /// come up again at once.
  mutating func startNextRound(
    upcoming keys: [String], using generator: inout some RandomNumberGenerator
  ) {
    setTurns(upcoming: getNextRound(of: keys, using: &generator))
  }

  func getNextRound(
    of keys: [String], using generator: inout some RandomNumberGenerator
  )
    -> [String] {
    let recentCount = min(VibeRules.copyWithin, keys.count / 2)
    let recent = Set(plays.suffix(recentCount).map { $0.key })
    let others = keys.filter { !recent.contains($0) }.shuffled(using: &generator)
    // anywhere in the second half
    let start = others.prefix(keys.count / 2)
    let rest = others.dropFirst(start.count) + keys.filter { recent.contains($0) }
    return start + rest.shuffled(using: &generator)
  }

  mutating func didMove(_ key: String) { moved.insert(key) }

  // MARK: Plays

  mutating func didStart(
    id: String, key: String, artists: Set<String>, title: String, isChosen: Bool
  ) {
    if let last = plays.last, last.end == nil {
      if last.key == key {
        // the app was closed in the middle of the song
        plays[plays.count - 1].id = id
        return
      }
      plays[plays.count - 1].end = .other
    }
    plays.append(Play(id: id, key: key, artists: artists, title: title, isChosen: isChosen))
    let surplus = plays.count - VibeRules.savedPlays
    if surplus > 0 {
      plays.removeFirst(surplus)
      olderCount += surplus
    }
  }

  mutating func didEnd(id: String, how: VibeHow) {
    guard let index = getIndex(of: id) else { return }
    plays[index].end = how
  }

  /// `statement`: the same ID again changes nothing. A burst of likes is one statement.
  mutating func add(_ opinion: Opinion, statement: String, id: String) {
    guard let index = getIndex(of: id),
          !plays[index].statements.contains(where: { $0.id == statement }) else { return }
    plays[index].statements.append(Statement(id: statement, opinion: opinion))
  }

  /// Undo: what was there before counts again
  mutating func takeBack(statement: String) {
    for index in plays.indices { plays[index].statements.removeAll { $0.id == statement } }
  }

  private func getIndex(of id: String) -> Int? { plays.lastIndex { $0.id == id } }

  /// What the end of a song says about its sound. Wider than what counts as a skip in the listening
  /// reports: there, a quick "Next" is only browsing.
  static func getHow(
    end: ListeningEnd, heard: Double, position: Double, duration: Double?
  )
    -> VibeHow {
    guard let duration, duration > 0 else {
      return end == .finished ? .finished : .other
    }
    if heard >= VibeRules.finishedPart * duration { return .finished }
    let limit = VibeRules.skippedPart * duration
    return end == .next && heard <= limit && position <= limit ? .skipped : .other
  }

  mutating func removeAccount(_ info: AccountInfo) {
    let prefix = Self.getKey(account: info, id: "")
    plays.removeAll { $0.key.hasPrefix(prefix) }
    turns = turns.filter { !$0.key.hasPrefix(prefix) }
    moved = moved.filter { !$0.hasPrefix(prefix) }
  }
}

// MARK: - VibeSessionStore

/// Keeps the session on the disk: the queue survives a restart of the app too
@MainActor
final class VibeSessionStore {
  private let file: URL
  private(set) var session: VibeSession

  init(folder: URL) {
    self.file = folder.appendingPathComponent("vibe-session.json")
    self.session = (try? Data(contentsOf: file))
      .flatMap { try? JSONDecoder().decode(VibeSession.self, from: $0) } ?? VibeSession()
  }

  /// Saves once, however much the action changes
  func update(_ action: (inout VibeSession) -> ()) {
    let old = session
    action(&session)
    guard session != old else { return }
    if session == VibeSession() {
      try? FileManager.default.removeItem(at: file)
      return
    }
    try? FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try? JSONEncoder().encode(session).write(to: file, options: .atomic)
  }

  func startNewQueue() {
    update { $0 = VibeSession() }
  }
}
