//
//  VibeQueue.swift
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

import CoreData
import Foundation

// MARK: - VibeQueue

/// Lets the shuffled queue follow the vibe: writes down how its songs went and reorders those that
/// are still to come. It never touches the playing song, the songs queued by hand or the order
/// without shuffle.
@MainActor
final class VibeQueue {
  /// What steering compares. Reading it from the library again and again takes time.
  private struct Info {
    let key: String
    let artists: Set<String>
    let title: String
  }

  private let playerStatus: PlayerStatusPersistent
  private let queueHandler: PlayQueueHandler
  private let sounds: SoundsStore
  private let store: VibeSessionStore
  /// Only Magic Shuffle follows the vibe
  private let isOnCB: () -> Bool
  private let isSuggestionCB: (AbstractPlayable) -> Bool
  /// The user has put the song into its place
  private let isFixedCB: (AbstractPlayable) -> Bool
  private var infos = [NSManagedObjectID: Info]()

  var session: VibeSession { store.session }

  init(
    playerStatus: PlayerStatusPersistent,
    queueHandler: PlayQueueHandler,
    sounds: SoundsStore,
    store: VibeSessionStore,
    isOnCB: @escaping () -> Bool,
    isSuggestionCB: @escaping (AbstractPlayable) -> Bool,
    isFixedCB: @escaping (AbstractPlayable) -> Bool
  ) {
    self.playerStatus = playerStatus
    self.queueHandler = queueHandler
    self.sounds = sounds
    self.store = store
    self.isOnCB = isOnCB
    self.isSuggestionCB = isSuggestionCB
    self.isFixedCB = isFixedCB
  }

  // MARK: The queue

  func startNewQueue() {
    infos.removeAll()
    store.startNewQueue()
  }

  /// Every song gets its turn
  func didShuffle() {
    let keys = getUpcoming().map { $0.info.key }
    store.update { $0.setTurns(upcoming: keys) }
  }

  /// A repeated queue is about to start again. All its songs are still to come then.
  func willStartNextRound(_ playables: [AbstractPlayable]) {
    let keys = playables.map { getInfo($0).key }
    store.update { $0.startNextRound(upcoming: keys) }
  }

  func logout(_ account: AccountInfo) {
    infos.removeAll()
    store.update { $0.removeAccount(account) }
  }

  // MARK: The session

  /// `isChosen`: the user has tapped this very song
  func didStart(_ play: ListeningReporter.Play, isChosen: Bool) {
    let info = getInfo(play.song)
    store.update {
      $0.didStart(
        id: play.id, key: info.key, artists: info.artists, title: info.title, isChosen: isChosen
      )
    }
  }

  func didEnd(_ play: ListeningReporter.Play, end: ListeningEnd) {
    didEnd(
      play: play.id, end: end, heard: play.heard, position: play.position,
      duration: play.info.durationS.map { Double($0) }
    )
  }

  func didEnd(
    play id: String, end: ListeningEnd, heard: Double, position: Double, duration: Double?
  ) {
    let how = VibeSession.getHow(end: end, heard: heard, position: position, duration: duration)
    store.update { $0.didEnd(id: id, how: how) }
  }

  func add(_ opinion: VibeSession.Opinion, statement: String, play: String) {
    store.update { $0.add(opinion, statement: statement, id: play) }
  }

  func takeBack(statement: String) {
    store.update { $0.takeBack(statement: statement) }
  }

  // MARK: Steering

  /// - Parameter keep: so many of the next songs stay where they are
  /// - Returns: whether the order has changed
  @discardableResult
  func steer(keep: Int = 0) -> Bool {
    guard isOnCB(), playerStatus.playerMode == .music, playerStatus.isShuffle,
          let account = queueHandler.currentMusicItem?.account?.info,
          let sounds = sounds.getSounds(for: account) else { return false }
    let upcoming = getUpcoming()
    store.update { $0.addTurns(upcoming: upcoming.map { $0.info.key }) }
    let session = store.session
    let prefix = VibeSession.getKey(account: account, id: "")
    func createSong(key: String, artists: Set<String>, title: String) -> VibeSong {
      // sounds of different services can't be compared
      let id = key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil
      return VibeSong(
        id: key, artists: artists, title: title, vector: id.flatMap { sounds.getVector(of: $0) }
      )
    }

    let places = upcoming.indices.filter { !isFixedCB(upcoming[$0].playable) }
    let queue = places.map { place in
      let info = upcoming[place].info
      return VibeSteering.Upcoming(
        song: createSong(key: info.key, artists: info.artists, title: info.title),
        turn: session.getTurn(of: info.key) ?? place,
        isSuggested: isSuggestionCB(upcoming[place].playable)
      )
    }
    let knownCount = queue.count { $0.song.vector != nil }
    guard Double(knownCount) >= VibeRules.leastKnownPart * Double(queue.count) else { return false }
    let order = VibeSteering.steer(
      queue: queue,
      played: session.plays.map {
        .init(song: createSong(key: $0.key, artists: $0.artists, title: $0.title), how: $0.how)
      },
      olderCount: session.olderCount,
      keep: places.count { $0 < keep },
      limits: sounds.limits
    )
    return apply(order, to: places, count: upcoming.count)
  }

  /// Back to what the shuffle has given, for the time without steering
  @discardableResult
  func sortByTurn() -> Bool {
    guard playerStatus.playerMode == .music, playerStatus.isShuffle else { return false }
    let upcoming = getUpcoming()
    let places = upcoming.indices.filter { !isFixedCB(upcoming[$0].playable) }
    let turns = places.map { session.getTurn(of: upcoming[$0].info.key) ?? .max }
    let order = places.indices.sorted { (turns[$0], $0) < (turns[$1], $1) }
    return apply(order, to: places, count: upcoming.count)
  }

  /// `order` is about the songs at `places` only. All others stay.
  private func apply(_ order: [Int], to places: [Int], count: Int) -> Bool {
    var newOrder = Array(0 ..< count)
    for (place, index) in zip(places, order) { newOrder[place] = places[index] }
    return queueHandler.reorderUpcoming(newOrder)
  }

  // MARK: Helper

  private func getUpcoming() -> [(playable: AbstractPlayable, info: Info)] {
    queueHandler.getAllNextQueueItems().map { ($0, getInfo($0)) }
  }

  private func getInfo(_ playable: AbstractPlayable) -> Info {
    if let info = infos[playable.objectID] { return info }
    let info = Info(
      key: VibeSession.getKey(account: playable.account?.info, id: playable.id),
      artists: ArtistNames.split(playable.creatorName),
      title: playable.title
    )
    infos[playable.objectID] = info
    return info
  }
}
