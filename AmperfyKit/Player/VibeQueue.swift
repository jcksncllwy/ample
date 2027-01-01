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
import os.log

// MARK: - VibeQueue

/// Lets the shuffled queue follow the vibe: writes down how its songs went and reorders those that
/// are still to come. It never touches the playing song, the songs queued by hand or the order
/// without shuffle.
@MainActor
final class VibeQueue {
  /// In a discovery the next song depends on how this one ends. Both are known long before.
  struct Forecast {
    /// After a press of "Next" now, nil if that would be no skip anymore
    let skipped: AbstractPlayable?
    /// After this song, if it isn't skipped
    let heard: AbstractPlayable?
  }

  /// Everything a forecast is based on
  private struct ForecastBasis: Equatable {
    let plays: [VibeSession.Play]
    let moved: Set<String>
    let upcoming: [NSManagedObjectID]
    let listRevision: Int
    let soundsTag: String
    let pressedHow: VibeHow
    let canSetVibe: Bool
  }

  /// What steering compares. Reading it from the library again and again takes time.
  private struct Info {
    let key: String
    let artists: Set<String>
    let title: String
  }

  private let log = OSLog(subsystem: "Amperfy", category: "VibeQueue")
  private let playerStatus: PlayerStatusPersistent
  private let queueHandler: PlayQueueHandler
  private let sounds: SoundsStore
  private let store: VibeSessionStore
  /// Behind the queue, if that has room for a part of it only
  let list: VibeList
  /// Only Magic Shuffle follows the vibe
  private let isOnCB: () -> Bool
  private let isSuggestionCB: (AbstractPlayable) -> Bool
  /// The user has put the song into its place
  private let isFixedCB: (AbstractPlayable) -> Bool
  private let isOnlineCB: () -> Bool
  /// Also whether shuffles leave the song out
  private let isAllowedCB: (Song) -> Bool
  private let getKeptOutIdsCB: (AccountInfo) -> Set<String>
  private var infos = [NSManagedObjectID: Info]()
  /// Unpacking them again and again takes time
  private var vectors = [String: [Double]?]()
  private var vectorsTag = ""
  /// A song has ended the discovery, but the next one doesn't follow from that yet
  private var isReorderDue = false
  private var forecast: (basis: ForecastBasis, forecast: Forecast)?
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
    list: VibeList,
    isOnCB: @escaping () -> Bool,
    isSuggestionCB: @escaping (AbstractPlayable) -> Bool,
    isFixedCB: @escaping (AbstractPlayable) -> Bool,
    isOnlineCB: @escaping () -> Bool,
    isAllowedCB: @escaping (Song) -> Bool,
    getKeptOutIdsCB: @escaping (AccountInfo) -> Set<String>
  ) {
    self.playerStatus = playerStatus
    self.queueHandler = queueHandler
    self.sounds = sounds
    self.store = store
    self.list = list
    self.isOnCB = isOnCB
    self.isSuggestionCB = isSuggestionCB
    self.isFixedCB = isFixedCB
    self.isOnlineCB = isOnlineCB
    self.isAllowedCB = isAllowedCB
    self.getKeptOutIdsCB = getKeptOutIdsCB
  }

  private var account: AccountInfo? { queueHandler.currentMusicItem?.account?.info }

  /// Without an address there are no sounds, and nothing is written down
  private var isRecording: Bool { account.map { sounds.isOn(for: $0) } ?? false }

  // MARK: The queue

  func startNewQueue() {
    isReorderDue = false
    forecast = nil
    infos.removeAll()
    list.clear()
    store.startNewQueue()
  }

  /// The queue has got a random part of these songs. In a plain shuffle it stays with that, but the
  /// user can switch to Magic Shuffle later.
  func setWholeList(_ objectIDs: [NSManagedObjectID]) {
    guard isRecording, let account, objectIDs.count > queueHandler.contextCount else { return }
    list.start(
      objectIDs, account: account,
      getTurnCB: { [weak self] in self?.session.getTurn(of: $0) },
      getKeptOutIdsCB: { [weak self] in self?.getKeptOutIdsCB(account) ?? [] },
      onLoaded: { [weak self] in self?.fillUp() }
    )
  }

  /// After a start of the app
  func open(accounts: [AccountInfo]) {
    list.open(accounts: accounts) { [weak self] in self?.fillUp() }
  }

  /// The user has taken a song out: it doesn't come back in this queue
  func didRemove(_ playable: AbstractPlayable) { setExcluded(true, playable) }
  func didRestore(_ playable: AbstractPlayable) { setExcluded(false, playable) }

  private func setExcluded(_ isExcluded: Bool, _ playable: AbstractPlayable) {
    guard let index = list.getIndex(of: getInfo(playable).key) else { return }
    list.setExcluded(isExcluded, at: index)
  }

  /// Every song gets its turn
  func didShuffle() {
    guard isRecording else { return }
    setTurns(getUpcoming().map { $0.info.key })
  }

  private func setTurns(_ keys: [String]) {
    list.setTurns(keys, from: session.playCount)
    store.update { $0.setTurns(upcoming: keys) { list.getIndex(of: $0) != nil } }
  }

  private func getTurn(of key: String) -> Int? { list.getTurn(of: key) ?? session.getTurn(of: key) }

  /// The user has moved a song within the queue
  func didMove(_ playable: AbstractPlayable) {
    guard isRecording else { return }
    store.update { $0.didMove(getInfo(playable).key) }
  }

  func forget(_ account: AccountInfo) {
    forecast = nil
    infos.removeAll()
    list.clear()
    store.update { $0.removeAccount(account) }
  }

  // MARK: The session

  /// `isChosen`: the user has tapped this very song
  func didStart(
    _ play: ListeningReporter.Play, isChosen: Bool, rewind: VibeSession.Rewind? = nil
  ) {
    guard sounds.isOn(for: play.account) else { return }
    let info = getInfo(play.song)
    store.update {
      $0.didStart(
        id: play.id, key: info.key, artists: info.artists, title: info.title, isChosen: isChosen,
        rewind: rewind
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
    let isCandidate = how == .finished && isDiscovering
    store.update { $0.didEnd(id: id, how: how) }
    if isCandidate, !isDiscovering { isReorderDue = true }
  }

  // MARK: Discovery

  /// Magic Shuffle still has to find out what the user wants to hear
  var isDiscovering: Bool {
    guard isSteering, let account, let sounds = sounds.getSounds(for: account)
    else { return false }
    return !VibeSteering.getVibe(of: getPlayed(sounds: sounds, account: account)).isFound
  }

  /// The song plays on. Once enough of it was heard, it ends the discovery: the very next song
  /// already has to fit.
  /// - Returns: whether the order has changed
  func didListen(to play: ListeningReporter.Play) -> Bool {
    if !isReorderDue {
      guard let last = session.plays.last, last.id == play.id, last.end == nil,
            last.isHeard != true, let duration = play.info.durationS, duration > 0,
            play.heard >= VibeRules.finishedPart * Double(duration), isDiscovering
      else { return false }
      store.update { $0.didHear(id: play.id) }
      // without its sound, a song says nothing
      guard !isDiscovering else { return false }
      isReorderDue = true
    }
    guard !isTouched else { return false }
    return steer(keep: preloadedCount)
  }

  /// A preloaded song can't be replaced. So the player has to wait if this song is about to end the
  /// discovery, as long as enough time is left after that.
  /// - Parameter remaining: seconds until the end of the song
  func isNextSongOpen(during play: ListeningReporter.Play, remaining: Double) -> Bool {
    guard let duration = play.info.durationS, duration > 0 else { return false }
    let missing = VibeRules.finishedPart * Double(duration) - play.heard
    let needed = forecast?.forecast.heard?.isCached ?? false ?
      VibeRules.cachedPreloadSeconds : VibeRules.preloadSeconds
    guard missing > 0, remaining - missing >= needed, isDiscovering,
          let sounds = sounds.getSounds(for: play.account) else { return false }
    return sounds.getVector(of: play.song.id) != nil
  }

  /// The songs that are worth loading now. The queue doesn't change. Steering has no dice: when the
  /// time comes, it arrives at the same songs, unless something has changed since.
  /// - Parameter remaining: seconds until the end of the song
  /// - Returns: nil if this is no discovery
  func getForecast(during play: ListeningReporter.Play, remaining: Double) -> Forecast? {
    guard session.plays.last?.id == play.id, isDiscovering, let account,
          let sounds = sounds.getSounds(for: account) else {
      forecast = nil
      return nil
    }
    let duration = play.info.durationS.map { Double($0) }
    let basis = ForecastBasis(
      plays: session.plays,
      moved: session.moved,
      upcoming: queueHandler.getAllNextQueueItems().map { $0.objectID },
      listRevision: list.revision,
      soundsTag: vectorsTag,
      pressedHow: VibeSession.getHow(
        end: .next, heard: play.heard, position: play.position, duration: duration
      ),
      canSetVibe: sounds.getVector(of: play.song.id) != nil &&
        duration.map { play.heard + remaining >= VibeRules.finishedPart * $0 } ?? true
    )
    if let forecast, forecast.basis == basis { return forecast.forecast }
    let unchanged = queueHandler.getNextQueueItem(at: 0)
    let result = Forecast(
      skipped: basis.pressedHow == .skipped ? getFirst(after: .skipped, account, sounds) : nil,
      heard: basis.canSetVibe ? getFirst(after: .finished, account, sounds) : unchanged
    )
    forecast = (basis, result)
    return result
  }

  /// The next song if the playing one ends like this
  private func getFirst(after how: VibeHow, _ account: AccountInfo, _ sounds: SongSounds)
    -> AbstractPlayable? {
    let plan = createPlan(account: account) { upcoming, rest in
      self.getOrder(
        of: upcoming, rest: rest, keep: 0, sounds: sounds, account: account, assuming: how
      )
    }
    return plan?.playables.first ?? queueHandler.getNextQueueItem(at: 0)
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
    guard isReorderDue || session.plays.last?.how == .skipped else { return }
    steer()
  }

  /// The song has ended by itself. A preloaded one is already playing by now.
  func didFinishSong() {
    if isReorderDue { steer(keep: preloadedCount) }
  }

  /// Returns whether the order has changed
  func didStartSong() -> Bool {
    // at the end only
    let isFilledUp = fillUp()
    guard !isTouched, let last = session.plays.last else { return isFilledUp }
    // who picks a song or goes back to it wants its sound now, not after three songs of the old vibe
    if last.how == .chosen || last
      .isRewound == true { return steer(keep: preloadedCount) || isFilledUp }
    let before = session.plays.dropLast().last?.how
    guard before == .finished || before == .liked else { return isFilledUp }
    return steer(keep: VibeRules.keptAfterFinished) || isFilledUp
  }

  /// A like, a thumbs down or an Undo
  func didOpinionChange() {
    guard !isTouched, steer(keep: preloadedCount) else { return }
    onReordered?()
  }

  func didSwitch(on isOn: Bool) {
    isReorderDue = false
    if isOn {
      store.update { $0.startDiscovery() }
      fillUp()
      steer(keep: preloadedCount)
    } else {
      sortByTurn(keep: preloadedCount)
    }
  }

  /// Call at the last song of a repeated queue. All others get new turns and are still to come.
  func startNextRound() {
    guard isSteering, let account, sounds.getSounds(for: account) != nil else { return }
    let current = queueHandler.isUserQueuePlaying ? nil : queueHandler.currentMusicItem
    let songs = queueHandler.getAllPrevQueueItems() + [current].compactMap { $0 }
    var generator = SystemRandomNumberGenerator()
    setTurns(session.getNextRound(of: songs.map { getInfo($0).key }, using: &generator))
    steerNextRound()
  }

  /// The next round has its order already, but the last song was skipped after that
  func didSkipBeforeNextRound() {
    guard session.plays.last?.how == .skipped else { return }
    steerNextRound()
  }

  private func steerNextRound() {
    guard isSteering, let account, let sounds = sounds.getSounds(for: account) else { return }
    let previous = queueHandler.getAllPrevQueueItems().map { ($0, getInfo($0)) }
    guard let order = getOrder(of: previous, rest: [], keep: 0, sounds: sounds, account: account)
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
    isReorderDue = false
    guard isSteering, let account, let sounds = sounds.getSounds(for: account)
    else { return false }
    let clock = ContinuousClock()
    let start = clock.now
    var choosing = Duration.zero
    var songCount = 0
    let isChanged = change(account: account) { upcoming, rest in
      songCount = upcoming.count + rest.count
      let chooseStart = clock.now
      defer { choosing += clock.now - chooseStart }
      return self.getOrder(
        of: upcoming, rest: rest, keep: keep, sounds: sounds, account: account
      )
    }
    if isChanged { store.update { $0.isSteered = true } }
    // numbers only: what is played stays out of the system log
    os_log(
      "Reordered in %d ms, %d of them to choose from %d songs", log: log, type: .default,
      Int((clock.now - start) / .milliseconds(1)), Int(choosing / .milliseconds(1)), songCount
    )
    return isChanged
  }

  /// Back to what the shuffle has given, for the time without steering
  @discardableResult
  func sortByTurn(keep: Int = 0) -> Bool {
    guard session.isSteered, playerStatus.playerMode == .music, playerStatus.isShuffle, let account
    else { return false }
    store.update { $0.isSteered = false }
    return change(account: account) { upcoming, rest in
      self.addTurns(upcoming)
      let places = self.getFreePlaces(in: upcoming).filter { $0 >= keep }
      let sources = places + rest.indices.map { upcoming.count + $0 }
      let turns = places.map { self.getTurn(of: upcoming[$0].info.key, upcoming[$0].playable) } +
        rest.map { self.list.getTurn(at: $0) }
      let order = sources.indices.sorted { (turns[$0], $0) < (turns[$1], $1) }
      return self.expand(order.map { sources[$0] }, places: places, count: upcoming.count)
    }
  }

  /// As long as the list has more, the queue doesn't run out of songs
  @discardableResult
  private func fillUp() -> Bool {
    guard isSteering, let account, sounds.getSounds(for: account) != nil, list.isLoaded,
          queueHandler.nextQueueCount < VibeRules.atLeastQueued else { return false }
    var songs = [Song]()
    let rest = getRest(account).sorted { list.getTurn(at: $0) < list.getTurn(at: $1) }
    for index in rest where songs.count < VibeRules.atLeastQueued {
      if let song = getAllowedSong(at: index) { songs.append(song) }
    }
    guard !songs.isEmpty else { return false }
    replaceUpcoming(queueHandler.getAllNextQueueItems() + songs)
    return true
  }

  private typealias GetOrderCallback = (
    _ upcoming: [(playable: AbstractPlayable, info: Info)], _ rest: [Int]
  )
    -> [Int]?

  private func change(account: AccountInfo, _ getOrderCB: GetOrderCallback) -> Bool {
    guard let plan = createPlan(account: account, getOrderCB) else { return false }
    guard plan.order.contains(where: { $0 >= plan.order.count }) else {
      return queueHandler.reorderUpcoming(plan.order)
    }
    replaceUpcoming(plan.playables)
    return true
  }

  /// `getOrderCB` gets the upcoming songs and those of the list that are not queued. For each new
  /// place, it says which of all of them comes there. The rest goes back to the list.
  private func createPlan(account: AccountInfo, _ getOrderCB: GetOrderCallback)
    -> (order: [Int], playables: [AbstractPlayable])? {
    let upcoming = getUpcoming()
    // Songs can have been deleted or rejected since the list was read. Then others are chosen.
    for _ in 0 ..< 5 {
      let rest = getRest(account)
      guard let order = getOrderCB(upcoming, rest) else { return nil }
      let playables: [AbstractPlayable?] = order.map {
        $0 < upcoming.count ? upcoming[$0].playable : getAllowedSong(at: rest[$0 - upcoming.count])
      }
      guard !playables.contains(where: { $0 == nil }) else { continue }
      return (order, playables.compactMap { $0 })
    }
    return nil
  }

  private func replaceUpcoming(_ playables: [AbstractPlayable]) {
    queueHandler.replaceUpcoming(playables) { list.getIndex(of: getInfo($0).key) }
  }

  private func getRest(_ account: AccountInfo) -> [Int] {
    guard list.isLoaded else { return [] }
    return list.getRest(
      account: account, queued: queueHandler.contextObjectIDs, isOnline: isOnlineCB()
    )
  }

  /// Nil for a song that can't come into the queue. Then the list doesn't offer it again.
  private func getAllowedSong(at index: Int) -> Song? {
    guard let objectID = list.getSong(at: index)?.objectID,
          let song = queueHandler.getSong(objectID), song.isCached || isOnlineCB() else {
      if isOnlineCB() { list.setExcluded(true, at: index) } else { list.setNotCached(at: index) }
      return nil
    }
    guard isAllowedCB(song) else {
      list.setExcluded(true, at: index)
      return nil
    }
    return song
  }

  /// Songs can have come into the queue since the last time, from autoplay for example
  private func addTurns(_ upcoming: [(playable: AbstractPlayable, info: Info)]) {
    let keys = upcoming.map { $0.info.key }
    store.update { $0.addTurns(upcoming: keys) { list.getIndex(of: $0) != nil } }
  }

  /// Offline, songs that are not downloaded come last. They return to the list if that has others.
  private func getTurn(of key: String, _ playable: AbstractPlayable) -> Int {
    let turn = getTurn(of: key) ?? 0
    return isMissing(playable) ? turn + 1_000_000 : turn
  }

  private func isMissing(_ playable: AbstractPlayable) -> Bool {
    list.isLoaded && !isOnlineCB() && !playable.isCached
  }

  /// Nil with sounds for too few songs. `assuming`: how the playing song will have gone.
  private func getOrder(
    of upcoming: [(playable: AbstractPlayable, info: Info)], rest: [Int], keep: Int,
    sounds: SongSounds, account: AccountInfo, assuming how: VibeHow? = nil
  )
    -> [Int]? {
    addTurns(upcoming)
    let prefix = VibeSession.getKey(account: account, id: "")
    var played = getPlayed(sounds: sounds, account: account)
    if let how, let last = played.popLast() { played.append(.init(song: last.song, how: how)) }
    func createSong(key: String, artists: Set<String>, title: String) -> VibeSong {
      VibeSong(
        id: key, artists: artists, title: title,
        vector: getVector(of: key, prefix: prefix, sounds: sounds)
      )
    }

    let places = getFreePlaces(in: upcoming)
    var knownCount = 0
    var queue = places.map { place in
      let (playable, info) = upcoming[place]
      var song = createSong(key: info.key, artists: info.artists, title: info.title)
      if song.vector != nil { knownCount += 1 }
      if isMissing(playable) {
        song = VibeSong(id: song.id, artists: song.artists, title: song.title, vector: nil)
      }
      return VibeSteering.Upcoming(
        song: song, turn: getTurn(of: info.key, playable), isSuggested: isSuggestionCB(playable)
      )
    }
    guard !queue.isEmpty,
          Double(knownCount) >= VibeRules.leastKnownPart * Double(queue.count) else { return nil }
    for index in rest {
      guard let song = list.getSong(at: index) else { continue }
      queue.append(VibeSteering.Upcoming(
        song: createSong(key: prefix + song.id, artists: song.artists, title: song.title),
        turn: list.getTurn(at: index), isSuggested: false
      ))
    }
    let order = VibeSteering.steer(
      queue: queue,
      played: played,
      olderCount: session.olderCount,
      keep: places.count { $0 < keep },
      limits: sounds.limits
    )
    let sources = places + rest.indices.map { upcoming.count + $0 }
    return expand(order.map { sources[$0] }, places: places, count: upcoming.count)
  }

  private func getPlayed(sounds: SongSounds, account: AccountInfo) -> [VibeSteering.Played] {
    let prefix = VibeSession.getKey(account: account, id: "")
    let tag = "\(prefix)\(sounds.set)\(sounds.count)"
    if tag != vectorsTag {
      vectors.removeAll()
      vectorsTag = tag
    }
    return session.plays.map {
      VibeSteering.Played(
        song: VibeSong(
          id: $0.key, artists: $0.artists, title: $0.title,
          vector: getVector(of: $0.key, prefix: prefix, sounds: sounds)
        ),
        how: $0.steeringHow
      )
    }
  }

  /// Sounds of different services can't be compared
  private func getVector(of key: String, prefix: String, sounds: SongSounds) -> [Double]? {
    if let vector = vectors[key] { return vector }
    let vector = key.hasPrefix(prefix) ?
      sounds.getVector(of: String(key.dropFirst(prefix.count))) : nil
    vectors[key] = .some(vector)
    return vector
  }

  /// What the user has put somewhere stays there
  private func getFreePlaces(in upcoming: [(playable: AbstractPlayable, info: Info)]) -> [Int] {
    let moved = session.moved
    return upcoming.indices.filter {
      !moved.contains(upcoming[$0].info.key) && !isFixedCB(upcoming[$0].playable)
    }
  }

  /// `sources` fill the `places`, as many as there are. All others stay.
  private func expand(_ sources: [Int], places: [Int], count: Int) -> [Int] {
    var result = Array(0 ..< count)
    for (place, source) in zip(places, sources) { result[place] = source }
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
