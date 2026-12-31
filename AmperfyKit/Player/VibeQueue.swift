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
  /// A song that has to stay the next one
  var getPreloadedCB: (() -> AbstractPlayable?)?
  /// Rows must not move under a finger
  var touchChecks = [String: () -> Bool]()
  /// The order has changed while no song did
  var onReordered: (() -> ())?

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

  private var account: AccountInfo? { queueHandler.currentMusicItem?.account?.info }

  /// Without an address there are no sounds, and nothing is written down
  private var isRecording: Bool { account.map { sounds.isOn(for: $0) } ?? false }

  // MARK: The queue

  func startNewQueue() {
    infos.removeAll()
    store.startNewQueue()
  }

  /// Every song gets its turn
  func didShuffle() {
    guard isRecording else { return }
    let keys = getUpcoming().map { $0.info.key }
    store.update { $0.setTurns(upcoming: keys) }
  }

  /// The user has moved a song within the queue
  func didMove(_ playable: AbstractPlayable) {
    guard isRecording else { return }
    store.update { $0.didMove(getInfo(playable).key) }
  }

  func forget(_ account: AccountInfo) {
    infos.removeAll()
    store.update { $0.removeAccount(account) }
  }

  // MARK: The session

  /// `isChosen`: the user has tapped this very song
  func didStart(_ play: ListeningReporter.Play, isChosen: Bool) {
    guard sounds.isOn(for: play.account) else { return }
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

  // MARK: When to steer

  /// Call before the next song is chosen: it already has to be the right one
  func willPlayNext() {
    guard session.plays.last?.how == .skipped else { return }
    steer()
  }

  /// Returns whether the order has changed
  func didStartSong() -> Bool {
    guard !isTouched, let last = session.plays.last else { return false }
    let before = session.plays.dropLast().last?.how
    guard before == .finished || before == .liked || last.how == .chosen else { return false }
    return steer(keep: VibeRules.keptAfterFinished)
  }

  /// A like, a thumbs down or an Undo
  func didOpinionChange() {
    guard !isTouched, steer(keep: preloadedCount) else { return }
    onReordered?()
  }

  func didSwitch(on isOn: Bool) {
    if isOn { steer(keep: preloadedCount) } else { sortByTurn(keep: preloadedCount) }
  }

  /// Call at the last song of a repeated queue. All others get new turns and are still to come.
  func startNextRound() {
    guard isSteering, let account, let sounds = sounds.getSounds(for: account) else { return }
    let previous = queueHandler.getAllPrevQueueItems().map { ($0, getInfo($0)) }
    let current = queueHandler.isUserQueuePlaying ? nil : queueHandler.currentMusicItem
    let keys = previous.map { $0.1.key } + [current].compactMap { $0 }.map { getInfo($0).key }
    store.update { $0.startNextRound(upcoming: keys) }
    guard let order = getOrder(of: previous, keep: 0, sounds: sounds, account: account)
    else { return }
    queueHandler.reorderPrevious(order)
    store.update { $0.isSteered = true }
  }

  private var isTouched: Bool { touchChecks.values.contains { $0() } }

  private var preloadedCount: Int {
    guard let preloaded = getPreloadedCB?(), queueHandler.userQueueCount == 0,
          queueHandler.getNextQueueItem(at: 0) == preloaded else { return 0 }
    return 1
  }

  // MARK: Steering

  var isSteering: Bool {
    isOnCB() && playerStatus.playerMode == .music && playerStatus.isShuffle
  }

  /// - Parameter keep: so many of the next songs stay where they are
  /// - Returns: whether the order has changed
  @discardableResult
  func steer(keep: Int = 0) -> Bool {
    guard isSteering, let account, let sounds = sounds.getSounds(for: account)
    else { return false }
    let upcoming = getUpcoming()
    guard let order = getOrder(of: upcoming, keep: keep, sounds: sounds, account: account),
          queueHandler.reorderUpcoming(order) else { return false }
    store.update { $0.isSteered = true }
    return true
  }

  /// Nil with sounds for too few songs
  private func getOrder(
    of upcoming: [(playable: AbstractPlayable, info: Info)], keep: Int, sounds: SongSounds,
    account: AccountInfo
  )
    -> [Int]? {
    let keys = upcoming.map { $0.info.key }
    store.update { $0.addTurns(upcoming: keys) }
    let session = store.session
    let prefix = VibeSession.getKey(account: account, id: "")
    func createSong(key: String, artists: Set<String>, title: String) -> VibeSong {
      // sounds of different services can't be compared
      let id = key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil
      return VibeSong(
        id: key, artists: artists, title: title, vector: id.flatMap { sounds.getVector(of: $0) }
      )
    }

    let places = getFreePlaces(in: upcoming)
    let queue = places.map { place in
      let info = upcoming[place].info
      return VibeSteering.Upcoming(
        song: createSong(key: info.key, artists: info.artists, title: info.title),
        turn: session.getTurn(of: info.key) ?? place,
        isSuggested: isSuggestionCB(upcoming[place].playable)
      )
    }
    let knownCount = queue.count { $0.song.vector != nil }
    guard !queue.isEmpty,
          Double(knownCount) >= VibeRules.leastKnownPart * Double(queue.count) else { return nil }
    let order = VibeSteering.steer(
      queue: queue,
      played: session.plays.map {
        .init(song: createSong(key: $0.key, artists: $0.artists, title: $0.title), how: $0.how)
      },
      olderCount: session.olderCount,
      keep: places.count { $0 < keep },
      limits: sounds.limits
    )
    return expand(order, places: places, count: upcoming.count)
  }

  /// Back to what the shuffle has given, for the time without steering
  @discardableResult
  func sortByTurn(keep: Int = 0) -> Bool {
    guard session.isSteered, playerStatus.playerMode == .music, playerStatus.isShuffle
    else { return false }
    let upcoming = getUpcoming()
    let places = getFreePlaces(in: upcoming).filter { $0 >= keep }
    let turns = places.map { session.getTurn(of: upcoming[$0].info.key) ?? .max }
    let order = places.indices.sorted { (turns[$0], $0) < (turns[$1], $1) }
    store.update { $0.isSteered = false }
    return queueHandler.reorderUpcoming(expand(order, places: places, count: upcoming.count))
  }

  /// What the user has put somewhere stays there
  private func getFreePlaces(in upcoming: [(playable: AbstractPlayable, info: Info)]) -> [Int] {
    let moved = session.moved
    return upcoming.indices.filter {
      !moved.contains(upcoming[$0].info.key) && !isFixedCB(upcoming[$0].playable)
    }
  }

  /// `order` is about the songs at `places` only. All others stay.
  private func expand(_ order: [Int], places: [Int], count: Int) -> [Int] {
    var result = Array(0 ..< count)
    for (place, index) in zip(places, order) { result[place] = places[index] }
    return result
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
