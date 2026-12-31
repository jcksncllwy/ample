//
//  SuggestionPlayerTest.swift
//  AmperfyKitTests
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

@testable import AmperfyKit
import CoreData
import XCTest

// MARK: - SuggestionPlayerTest

/// Suggestions in the real player and queue, with a real playlist
@MainActor
class SuggestionPlayerTest: XCTestCase {
  private var library: LibraryStorage!
  private var account: Account!
  private var playerData: PlayerData!
  private var queue: PlayQueueHandler!
  private var musicPlayer: AmperfyKit.AudioPlayer!
  private var player: PlayerFacadeImpl!
  private var suggestions: QueueSuggestions!
  private var streamingPlayer: MOCK_AudioStreamingPlayer!
  private var autoplaySource: MOCK_AutoplaySongSource!
  private var defaults: UserDefaults!
  private var storage: PersistentStorage!
  private var folder: URL!
  private var favorites = [Song]()
  private var suggested = [Song]()
  private var playlist: Playlist!

  private var chosenPlaylistId: String?
  private var isOnline = true
  private var isRatingRefused = false
  private var sentRatings = [String]()
  private var wasAutoplayEnabled = false
  private var wasManualPlayback = false

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defaults = UserDefaults(suiteName: folder.lastPathComponent)
    open()
    favorites = createSongs("f", 100)
    favorites.forEach { $0.isFavorite = true }
    suggested = createSongs("s", 60)
    // every second one has been heard before
    for (index, song) in suggested.enumerated() where index % 2 == 1 {
      song.playCount = 3
      song.lastTimePlayed = Date().addingTimeInterval(-Double(100 - index) * 24 * 60 * 60)
    }
    playlist = createPlaylist("Suggested", id: "p1", songs: suggested)
    wasAutoplayEnabled = storage.settings.user.isAutoplayEnabled
    wasManualPlayback = storage.settings.user.isPlaybackStartOnlyOnPlay
    storage.settings.user.isAutoplayEnabled = false
    storage.settings.user.isPlaybackStartOnlyOnPlay = false
  }

  override func tearDown() async throws {
    player.stop()
    storage.settings.user.isAutoplayEnabled = wasAutoplayEnabled
    storage.settings.user.isPlaybackStartOnlyOnPlay = wasManualPlayback
    defaults.removePersistentDomain(forName: folder.lastPathComponent)
    try? FileManager.default.removeItem(at: folder)
  }

  /// Builds everything like the app does at its start, on a database file
  private func open() {
    let container = NSPersistentContainer(
      name: "Amperfy",
      managedObjectModel: CoreDataPersistentManager.managedObjectModel
    )
    let description = NSPersistentStoreDescription(
      url: folder.appendingPathComponent("test.sqlite")
    )
    description.type = NSSQLiteStoreType
    description.shouldAddStoreAsynchronously = false
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in XCTAssertNil(error) }
    storage = PersistentStorage(
      coreDataManager: MOCK_CoreDataManager(persistentContainer: container)
    )
    library = LibraryStorage(context: container.viewContext)
    account = library.getAccount(info: TestAccountInfo.create1())
    let userStatistics = library.getUserStatistics(appVersion: "")
    streamingPlayer = MOCK_AudioStreamingPlayer()
    let backendPlayer = BackendAudioPlayer(
      createAudioStreamingPlayerCB: { self.streamingPlayer },
      audioSessionHandler: AudioSessionHandler(),
      eventLogger: EventLogger(storage: storage),
      getBackendApiCB: { _ in MOCK_BackendApi() },
      networkMonitor: MOCK_NetworkMonitor(),
      getPlayableDownloaderCB: { _ in MOCK_SongDownloader() },
      cacheProxy: library,
      userStatistics: userStatistics
    )
    playerData = library.getPlayerData()
    queue = PlayQueueHandler(playerData: playerData)
    musicPlayer = AudioPlayer(
      coreData: playerData,
      queueHandler: queue,
      backendAudioPlayer: backendPlayer,
      settings: storage.settings,
      userStatistics: userStatistics
    )
    suggestions = QueueSuggestions(
      library: library,
      playerStatus: playerData,
      queueHandler: queue,
      source: PlaylistSuggestionSource(
        library: library,
        getChosenPlaylistIdCB: { [weak self] _ in self?.chosenPlaylistId },
        getLibrarySyncerCB: { _ in MOCK_LibrarySyncer() }
      ),
      defaults: defaults,
      isOnlineCB: { [weak self] in self?.isOnline ?? false },
      isPlayableCB: { [weak self] in $0.isCached || self?.isOnline ?? false },
      sendRatingCB: { [weak self] song, rating in
        guard let self, !isRatingRefused else { throw URLError(.timedOut) }
        sentRatings.append("\(song.id)=\(rating)")
      }
    )
    autoplaySource = MOCK_AutoplaySongSource()
    musicPlayer.autoplayFiller = AutoplayQueueFiller(source: autoplaySource) { [weak self] in
      self?.suggestions.withoutSuggestions($0).compactMap { $0.asSong } ?? $0
    }
    player = PlayerFacadeImpl(
      playerStatus: playerData,
      queueHandler: queue,
      musicPlayer: musicPlayer,
      library: library,
      backendAudioPlayer: backendPlayer,
      userStatistics: userStatistics,
      suggestions: suggestions
    )
  }

  private func reopen() {
    library.saveContext()
    open()
    favorites = favorites.map { library.getSong(for: account, id: $0.id)! }
    suggested = suggested.map { library.getSong(for: account, id: $0.id)! }
    playlist = library.getPlaylist(for: account, id: "p1")
  }

  // MARK: Helper

  private func createSongs(_ prefix: String, _ count: Int) -> [Song] {
    let songs = (0 ..< count).map { index in
      let song = library.createSong(account: account)
      song.id = "\(prefix)\(index)"
      song.title = "Title \(prefix)\(index)"
      let artist = library.createArtist(account: account)
      artist.id = "artist-\(prefix)\(index)"
      artist.name = "Artist \(prefix)\(index)"
      song.artist = artist
      song.remoteDuration = 200
      song.relFilePath = URL(string: "testSong")!
      return song
    }
    library.saveContext()
    return songs
  }

  @discardableResult
  private func createPlaylist(_ name: String, id: String, songs: [Song]) -> Playlist {
    let playlist = library.createPlaylist(account: account)
    playlist.id = id
    playlist.name = name
    playlist.append(playables: songs)
    library.saveContext()
    return playlist
  }

  private var upcoming: [AbstractPlayable] { queue.getAllNextQueueItems() }
  private var upcomingIds: [String] { upcoming.map { $0.id } }
  private var allIds: [String] {
    queue.getAllPrevQueueItems().map { $0.id } + [player.currentlyPlaying?.id ?? ""] + upcomingIds
  }

  private func isSuggested(_ id: String) -> Bool { id.hasPrefix("s") }
  private var upcomingSuggestions: [String] { upcomingIds.filter { isSuggested($0) } }

  private func startWithSuggestions(_ songs: [Song]? = nil) {
    player.playShuffledWithSuggestions(
      context: PlayContext(name: "Favorite Songs", playables: songs ?? favorites)
    )
  }

  private func shufflePlain(_ songs: [Song]? = nil) {
    player.playShuffled(context: PlayContext(name: "All", playables: songs ?? favorites))
  }

  /// Both orders hold the same songs, and all marks belong to songs of the queue
  private func checkQueues(file: StaticString = #filePath, line: UInt = #line) {
    let active = playerData.activeQueue.playables.map { $0.id }
    let inactive = playerData.inactiveQueue.playables.map { $0.id }
    XCTAssertEqual(active.sorted(), inactive.sorted(), file: file, line: line)
    let marked = Set(suggestions.state.marks.keys.map { String($0.split(separator: "|")[1]) })
    XCTAssertTrue(
      marked.isSubset(of: active),
      "\(marked.subtracting(active))",
      file: file,
      line: line
    )
    for playlist in [playerData.activeQueue, playerData.inactiveQueue] {
      let orders = playlist.items.map { $0.order }
      XCTAssertEqual(orders, orders.sorted(), file: file, line: line)
      XCTAssertEqual(Set(orders).count, orders.count, file: file, line: line)
    }
  }

  private func finishSong() { musicPlayer.didItemFinishedPlaying() }

  private func waitUntil(
    _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
  ) async {
    let end = Date().addingTimeInterval(5)
    while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertTrue(condition(), "timeout: \(what)", file: file, line: line)
  }

  // MARK: Switching

  func testOnAndOff_KeepOrderAndCurrentSong() {
    shufflePlain()
    for _ in 0 ..< 5 { player.playNext() }
    let before = allIds
    XCTAssertFalse(before.contains { isSuggested($0) })
    suggestions.setOn(true)
    XCTAssertTrue(suggestions.isOn)
    XCTAssertEqual(allIds.filter { !isSuggested($0) }, before)
    XCTAssertGreaterThan(upcomingSuggestions.count, 9)
    XCTAssertLessThan(upcomingSuggestions.count, 21)
    XCTAssertFalse(isSuggested(upcomingIds[0]))
    checkQueues()
    suggestions.setOn(false)
    XCTAssertFalse(suggestions.isOn)
    XCTAssertTrue(player.isShuffle)
    XCTAssertEqual(allIds, before)
    checkQueues()
  }

  func testOff_KeepsPlayedAndCurrentSuggestion() {
    startWithSuggestions()
    while !isSuggested(player.currentlyPlaying!.id) { player.playNext() }
    let first = player.currentlyPlaying!
    player.playNext()
    while !isSuggested(player.currentlyPlaying!.id) { player.playNext() }
    let second = player.currentlyPlaying!
    suggestions.setOn(false)
    XCTAssertEqual(player.currentlyPlaying, second)
    XCTAssertNotNil(suggestions.getMark(of: first))
    XCTAssertEqual(suggestions.getMark(of: second)?.text, "Suggested")
    XCTAssertEqual(upcomingSuggestions, [])
    checkQueues()
  }

  func testOn_WithoutShuffle_SwitchesShuffleOn() {
    player.play(context: PlayContext(name: "Favorite Songs", index: 3, playables: favorites))
    suggestions.setOn(true)
    XCTAssertTrue(player.isShuffle)
    XCTAssertEqual(player.currentlyPlaying?.id, "f3")
    XCTAssertFalse(upcomingSuggestions.isEmpty)
    checkQueues()
  }

  func testShuffleOff_RemovesSuggestions() {
    startWithSuggestions()
    for _ in 0 ..< 6 { player.playNext() }
    let current = player.currentlyPlaying
    player.toggleShuffle()
    XCTAssertFalse(player.isShuffle)
    XCTAssertFalse(suggestions.isOn)
    XCTAssertEqual(player.currentlyPlaying, current)
    XCTAssertEqual(
      allIds.filter { $0 != current?.id },
      favorites.map { $0.id }.filter { $0 != current?.id }
    )
    checkQueues()
  }

  func testShuffleOff_WhileSuggestionPlays_GoesOnBehindTheSongBefore() {
    startWithSuggestions()
    while !isSuggested(upcomingIds[0]) { player.playNext() }
    let before = Int(player.currentlyPlaying!.id.dropFirst())!
    player.playNext()
    player.toggleShuffle()
    XCTAssertEqual(upcomingIds, favorites.dropFirst(before + 1).map { $0.id })
    checkQueues()
  }

  func testSwitchingTenTimes_KeepsOrderSongAndPosition() {
    shufflePlain()
    for _ in 0 ..< 5 { player.playNext() }
    let before = allIds
    let current = player.currentlyPlaying
    let starts = userStatisticsPlayCount
    for round in 1 ... 10 {
      suggestions.setOn(!suggestions.isOn)
      XCTAssertEqual(suggestions.isOn, round % 2 == 1)
      XCTAssertEqual(suggestions.magicShuffleState, round % 2 == 1 ? .mixing : .off)
      XCTAssertTrue(player.isShuffle)
      XCTAssertEqual(player.currentlyPlaying, current)
      XCTAssertEqual(allIds.filter { !isSuggested($0) }, before)
      XCTAssertEqual(upcomingSuggestions.isEmpty, round % 2 == 0)
      checkQueues()
    }
    XCTAssertEqual(allIds, before)
    // the song has not been started again
    XCTAssertEqual(userStatisticsPlayCount, starts)
  }

  private var userStatisticsPlayCount: Int { player.currentlyPlaying?.playCount ?? -1 }

  func testState_WithoutAnythingToMixIn() {
    XCTAssertEqual(suggestions.magicShuffleState, .off)
    playlist.removeAllItems()
    startWithSuggestions()
    XCTAssertEqual(suggestions.magicShuffleState, .nothingForNow)
  }

  func testState_AllHadTheirTurnToday() {
    suggested.forEach { $0.lastTimePlayed = Date() }
    startWithSuggestions()
    XCTAssertEqual(suggestions.magicShuffleState, .nothingForNow)
  }

  func testEmptyQueueAndEmptyList() {
    XCTAssertFalse(suggestions.isAvailable)
    suggestions.setOn(true)
    XCTAssertFalse(suggestions.isOn)
    startWithSuggestions([])
    XCTAssertFalse(suggestions.isOn)
    XCTAssertEqual(suggestions.magicShuffleState, .off)
  }

  func testRadioAndPodcast_AreNotAvailable() {
    startWithSuggestions()
    XCTAssertTrue(suggestions.isAvailable)
    let radio = library.createRadio(account: account)
    radio.id = "r1"
    player.play(context: PlayContext(name: "Radios", playables: [radio]))
    XCTAssertFalse(suggestions.isAvailable)
    suggestions.setOn(true)
    XCTAssertFalse(suggestions.isOn)
    startWithSuggestions()
    player.setPlayerMode(.podcast)
    XCTAssertFalse(suggestions.isAvailable)
    XCTAssertEqual(suggestions.magicShuffleState, .off)
    player.setPlayerMode(.music)
    XCTAssertTrue(suggestions.isAvailable)
    XCTAssertEqual(suggestions.magicShuffleState, .mixing)
  }

  func testPlaylists_From15SongsOn_ButNotTheSuggestions() {
    let short = createPlaylist("Short", id: "p14", songs: Array(favorites.prefix(14)))
    let long = createPlaylist("Long", id: "p15", songs: Array(favorites.prefix(15)))
    XCTAssertFalse(suggestions.isAvailable(for: short))
    XCTAssertTrue(suggestions.isAvailable(for: long))
    XCTAssertFalse(suggestions.isAvailable(for: playlist))
    // another list with the suggestions
    chosenPlaylistId = "p15"
    XCTAssertFalse(suggestions.isAvailable(for: long))
    XCTAssertFalse(suggestions.isAvailable(for: playlist))
    chosenPlaylistId = ""
    XCTAssertFalse(suggestions.isAvailable(for: long))
  }

  // MARK: Plain shuffle

  func testPlainShuffle_NeverHasSuggestions_BeforeAndAfter() {
    let all = favorites + suggested
    for _ in 0 ..< 20 {
      shufflePlain(all)
      XCTAssertEqual(allIds.filter { isSuggested($0) }, [])
      XCTAssertEqual(allIds.count, 100)
    }
    startWithSuggestions(all)
    XCTAssertFalse(upcomingSuggestions.isEmpty)
    for _ in 0 ..< 8 { player.playNext() }
    for _ in 0 ..< 20 {
      shufflePlain(all)
      XCTAssertFalse(suggestions.isOn)
      XCTAssertEqual(allIds.filter { isSuggested($0) }, [])
    }
  }

  func testPlainShuffle_KeepsSuggestedFavoritesAndTappedSong() {
    suggested[0].isFavorite = true
    var context = PlayContext(name: "All", index: 5, playables: suggested + favorites)
    context.isKeepIndexDuringShuffle = true
    player.playShuffled(context: context)
    XCTAssertEqual(player.currentlyPlaying?.id, "s5")
    XCTAssertEqual(allIds.filter { isSuggested($0) }.sorted(), ["s0", "s5"])
  }

  func testShuffleSwitchedOnInTheQueue_IsPlain() {
    player.play(context: PlayContext(name: "All", index: 2, playables: suggested + favorites))
    player.appendContextQueue(playables: [suggested[7]])
    player.toggleShuffle()
    XCTAssertEqual(player.currentlyPlaying?.id, "s2")
    XCTAssertEqual(Set(allIds.filter { isSuggested($0) }), ["s2", "s7"])
    checkQueues()
  }

  func testShufflingTheSuggestionsThemselves() {
    player.playShuffled(context: PlayContext(containable: playlist))
    XCTAssertEqual(Set(allIds).count, 60)
    // nothing to mix in
    XCTAssertFalse(suggestions.isAvailable)
    player.toggleShuffle()
    player.toggleShuffle()
    XCTAssertEqual(Set(allIds).count, 60)
  }

  // MARK: Playback

  func testTopUp_WhilePlaying_NoRepetition() {
    startWithSuggestions()
    var played = [String]()
    for _ in 0 ..< 110 {
      played.append(player.currentlyPlaying!.id)
      if queue.nextQueueCount == 0 { break }
      finishSong()
    }
    checkQueues()
    XCTAssertEqual(Set(played).count, played.count)
    let gaps = played.split(whereSeparator: { isSuggested($0) }).dropLast().map { $0.count }
    XCTAssertTrue(gaps.allSatisfy { (2 ... 4).contains($0) }, "\(gaps)")
    // new ones and heard ones take turns
    let isNew = played.filter { isSuggested($0) }.map { Int($0.dropFirst())! % 2 == 0 }
    XCTAssertGreaterThan(isNew.count, 15)
    XCTAssertTrue(zip(isNew, isNew.dropFirst()).allSatisfy { $0 != $1 }, "\(isNew)")
  }

  func testRepeatAll_NextRoundHasOtherSuggestions() {
    player.setRepeatMode(.all)
    startWithSuggestions(Array(favorites.prefix(10)))
    var rounds = [[String]]()
    for _ in 0 ..< 3 {
      var round = [String]()
      repeat {
        round.append(player.currentlyPlaying!.id)
        finishSong()
      } while queue.prevQueueCount > 0
      rounds.append(round)
      checkQueues()
    }
    for round in rounds {
      XCTAssertEqual(round.filter { !isSuggested($0) }.count, 10)
      XCTAssertGreaterThan(round.filter { isSuggested($0) }.count, 1)
    }
    let all = rounds.flatMap { $0 }.filter { isSuggested($0) }
    XCTAssertEqual(Set(all).count, all.count, "\(rounds)")
  }

  func testRepeatAll_OnlySuggestionsLeft_StillPlays() {
    player.setRepeatMode(.all)
    startWithSuggestions(Array(favorites.prefix(6)))
    while !isSuggested(player.currentlyPlaying!.id) { player.playNext() }
    for index in upcomingIds.indices.reversed() where !isSuggested(upcomingIds[index]) {
      player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
    }
    while queue.prevQueueCount > 0 {
      player.removePlayable(at: PlayerIndex(queueType: .prev, index: 0))
    }
    for _ in 0 ..< 5 {
      finishSong()
      XCTAssertNotNil(player.currentlyPlaying)
      checkQueues()
    }
  }

  func testEndOfQueue_StartsFreshWithoutRepetition() {
    startWithSuggestions(Array(favorites.prefix(10)))
    let first = Set(upcomingSuggestions)
    while queue.nextQueueCount > 0 { finishSong() }
    finishSong()
    XCTAssertEqual(queue.prevQueueCount, 0)
    XCTAssertFalse(upcomingSuggestions.isEmpty)
    XCTAssertTrue(first.isDisjoint(with: upcomingSuggestions))
    checkQueues()
  }

  func testPrevious_KeepsSuggestions() {
    startWithSuggestions()
    for _ in 0 ..< 12 { player.playNext() }
    let before = allIds
    for _ in 0 ..< 6 { player.playPrevious() }
    XCTAssertEqual(allIds, before)
  }

  func testUserQueue() {
    startWithSuggestions()
    let next = upcomingIds
    player.appendUserQueue(playables: [favorites[1], suggested[59]])
    player.playNext()
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
    player.playNext()
    // chosen by the user, so it is not marked
    XCTAssertEqual(player.currentlyPlaying?.id, "s59")
    XCTAssertNil(suggestions.getMark(of: suggested[59]))
    XCTAssertEqual(upcomingIds, next)
    suggestions.setOn(false)
    suggestions.setOn(true)
    XCTAssertFalse(upcomingIds.contains("s59"))
    XCTAssertFalse(upcomingSuggestions.isEmpty)
    checkQueues()
    player.playNext()
    XCTAssertEqual(player.currentlyPlaying?.id, next[0])
  }

  func testSuggestionMovedToUserQueue_BecomesTheUsersChoice() {
    startWithSuggestions()
    let index = upcomingIds.firstIndex { isSuggested($0) }!
    let song = upcoming[index]
    player.movePlayable(
      from: PlayerIndex(queueType: .next, index: index), to: PlayerIndex(queueType: .user, index: 0)
    )
    XCTAssertNil(suggestions.getMark(of: song))
    XCTAssertFalse(upcoming.contains(song))
    checkQueues()
  }

  func testAddingASuggestionThatIsComingUp_PlaysOnce() {
    startWithSuggestions()
    let song = upcoming.first { isSuggested($0.id) }!
    player.insertUserQueue(playables: [song])
    XCTAssertFalse(upcoming.contains(song))
    XCTAssertEqual(player.userQueueCount, 1)
    checkQueues()
  }

  func testHeart_MakesItAnOrdinaryFavorite() {
    startWithSuggestions()
    let song = upcoming.first { isSuggested($0.id) }!.asSong!
    song.isFavorite = true
    XCTAssertNil(suggestions.getMark(of: song))
    suggestions.setOn(false)
    XCTAssertEqual(upcomingSuggestions, [song.id])
    suggestions.setOn(true)
    XCTAssertEqual(upcomingSuggestions.filter { $0 == song.id }.count, 1)
  }

  // MARK: Restart

  func testRestart_MarksRemovalAndRejectionStillWork() {
    startWithSuggestions()
    while !isSuggested(player.currentlyPlaying!.id) { player.playNext() }
    let before = allIds
    let marked = upcoming.filter { suggestions.getMark(of: $0) != nil }.map { $0.id }
    reopen()
    XCTAssertTrue(suggestions.isOn)
    XCTAssertEqual(allIds, before)
    XCTAssertNotNil(suggestions.getMark(of: player.currentlyPlaying))
    XCTAssertEqual(upcoming.filter { suggestions.getMark(of: $0) != nil }.map { $0.id }, marked)
    let song = library.getSong(for: account, id: marked[0])!
    let undo = suggestions.reject(song)
    XCTAssertFalse(upcoming.contains(song))
    suggestions.undo(undo)
    XCTAssertEqual(allIds, before)
    reopen()
    suggestions.setOn(false)
    XCTAssertEqual(upcomingSuggestions, [])
    checkQueues()
  }

  func testState_OfAnotherVersion_KeepsMarks() throws {
    let json = #"{"isOn": true, "marks": {"a|1": {"isNew": false}}, "later": 1}"#
    let state = try JSONDecoder().decode(QueueSuggestions.State.self, from: Data(json.utf8))
    XCTAssertTrue(state.isOn)
    XCTAssertEqual(state.marks["a|1"]?.isNew, false)
    XCTAssertEqual(state.rejected, [])
  }

  // MARK: Source

  func testChosenPlaylist() {
    createPlaylist("Other", id: "p2", songs: [favorites[0]])
    createPlaylist("suggested", id: "p3", songs: [])
    XCTAssertTrue(suggestions.isAvailable(for: account))
    chosenPlaylistId = ""
    XCTAssertFalse(suggestions.isAvailable(for: account))
    chosenPlaylistId = "gone"
    XCTAssertFalse(suggestions.isAvailable(for: account))
    shufflePlain(favorites + suggested)
    XCTAssertEqual(allIds.count, 160)
    XCTAssertFalse(suggestions.isAvailable)
    suggestions.setOn(true)
    XCTAssertFalse(suggestions.isOn)
    chosenPlaylistId = nil
    library.deletePlaylist(playlist)
    library.saveContext()
    XCTAssertFalse(suggestions.isAvailable(for: account))
  }

  func testEmptyPlaylist_ShufflesNormally() {
    playlist.removeAllItems()
    startWithSuggestions()
    XCTAssertTrue(suggestions.isOn)
    XCTAssertEqual(Set(allIds).count, 100)
    XCTAssertEqual(upcomingSuggestions, [])
    // and gets suggestions as soon as there are some
    playlist.append(playables: suggested)
    suggestions.didSourceChange()
    XCTAssertFalse(upcomingSuggestions.isEmpty)
  }

  func testPlaylistChanges_LeftSongsDisappear_CurrentStays() {
    startWithSuggestions()
    while !isSuggested(player.currentlyPlaying!.id) { player.playNext() }
    let current = player.currentlyPlaying!
    let old = upcomingSuggestions
    playlist.removeAllItems()
    playlist.append(playables: Array(suggested.suffix(10)) + [library.getSong(
      for: account,
      id: old[0]
    )!])
    suggestions.didSourceChange()
    XCTAssertEqual(player.currentlyPlaying, current)
    XCTAssertNotNil(suggestions.getMark(of: current))
    XCTAssertEqual(upcomingSuggestions.first, old[0])
    let kept = Set(old.dropFirst()).intersection(upcomingSuggestions)
    XCTAssertTrue(kept.isSubset(of: suggested.suffix(10).map { $0.id }), "\(kept)")
    checkQueues()
  }

  func testPlaylistDisappears_SwitchesOff() {
    startWithSuggestions()
    library.deletePlaylist(playlist)
    library.saveContext()
    finishSong()
    XCTAssertFalse(suggestions.isOn)
    XCTAssertEqual(upcomingSuggestions, [])
    XCTAssertTrue(player.isShuffle)
    checkQueues()
  }

  func testOffline_OnlySongsOnThePhone() {
    isOnline = false
    for song in suggested.prefix(20) { song.relFilePath = nil }
    startWithSuggestions()
    let ids = Set(suggested.prefix(20).map { $0.id })
    XCTAssertGreaterThan(upcomingSuggestions.count, 9)
    XCTAssertTrue(ids.isDisjoint(with: upcomingSuggestions))
  }

  // MARK: Take one out

  func testRemove_OnlyThisTime() {
    startWithSuggestions()
    let index = upcomingIds.firstIndex { isSuggested($0) }!
    let song = upcoming[index].asSong!
    player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
    XCTAssertNil(suggestions.getMark(of: song))
    let count = upcomingSuggestions.count
    for _ in 0 ..< 3 { player.playNext() }
    XCTAssertFalse(allIds.contains(song.id))
    // four more places in sight, with room for two
    XCTAssertLessThanOrEqual(upcomingSuggestions.count, count + 2)
    // not again today
    startWithSuggestions()
    XCTAssertFalse(allIds.contains(song.id))
    XCTAssertEqual(song.rating, 0)
    // from the menu
    let other = upcoming.first { isSuggested($0.id) }!.asSong!
    let before = allIds
    let removal = suggestions.remove(other)
    XCTAssertTrue(removal.isUndoPossible)
    XCTAssertFalse(allIds.contains(other.id))
    checkQueues()
    suggestions.undo(removal)
    XCTAssertEqual(allIds, before)
    XCTAssertNotNil(suggestions.getMark(of: other))
    XCTAssertEqual(other.rating, 0)
    checkQueues()
  }

  func testNotForMe_AndUndo() async {
    startWithSuggestions()
    let before = allIds
    let song = upcoming.first { isSuggested($0.id) }!.asSong!
    song.rating = 3
    let undo = suggestions.reject(song)
    XCTAssertEqual(song.rating, 1)
    XCTAssertEqual(allIds, before.filter { $0 != song.id })
    XCTAssertEqual(suggestions.withoutSuggestions([song, favorites[0]]), [favorites[0]])
    await waitUntil("rating") { sentRatings == ["\(song.id)=1"] }
    suggestions.undo(undo)
    XCTAssertEqual(song.rating, 3)
    XCTAssertEqual(allIds, before)
    XCTAssertNotNil(suggestions.getMark(of: song))
    await waitUntil("old rating") { sentRatings.last == "\(song.id)=3" }
    suggestions.reject(song)
    startWithSuggestions()
    XCTAssertFalse(allIds.contains(song.id))
    checkQueues()
  }

  func testNotForMe_CurrentSong_PlaysTheNext() {
    startWithSuggestions()
    while !isSuggested(player.currentlyPlaying!.id) { player.playNext() }
    let song = player.currentlyPlaying!.asSong!
    let next = upcomingIds[0]
    let undo = suggestions.reject(song)
    XCTAssertEqual(player.currentlyPlaying?.id, next)
    XCTAssertFalse(allIds.contains(song.id))
    checkQueues()
    suggestions.undo(undo)
    XCTAssertEqual(upcomingIds[0], song.id)
    checkQueues()
  }

  func testNotForMe_Offline_IsSentLater_AlsoAfterRestart() async {
    startWithSuggestions()
    let song = upcoming.first { isSuggested($0.id) }!.asSong!
    isOnline = false
    suggestions.reject(song)
    await suggestions.sendRatings()
    XCTAssertEqual(sentRatings, [])
    reopen()
    isOnline = true
    isRatingRefused = true
    await suggestions.sendRatings()
    XCTAssertEqual(suggestions.state.unsentRatings.count, 1)
    isRatingRefused = false
    // a refresh has brought back the server's rating in the meantime
    library.getSong(for: account, id: song.id)!.rating = 0
    await suggestions.sendRatings()
    XCTAssertEqual(sentRatings, ["\(song.id)=1"])
    XCTAssertEqual(suggestions.state.unsentRatings, [:])
    XCTAssertEqual(library.getSong(for: account, id: song.id)!.rating, 1)
  }

  func testOneStar_IsNeverSuggested_ButStaysInPlainShuffles() {
    suggested.prefix(55).forEach { $0.rating = 1 }
    let other = createSongs("o", 1)[0]
    other.rating = 1
    startWithSuggestions(favorites + [other])
    XCTAssertEqual(Set(upcomingSuggestions), Set(suggested.suffix(5).map { $0.id }))
    shufflePlain(favorites + [other])
    XCTAssertTrue(allIds.contains("o0"))
  }

  // MARK: Autoplay

  private func listen() {
    for second in 0 ... 31 {
      streamingPlayer.mockElapsedTime = Double(second)
      musicPlayer.didElapsedTimeChange()
    }
  }

  func testAutoplay_OffersSuggestionsOnlyAfterAQueueThatHadThem() async {
    storage.settings.user.isAutoplayEnabled = true
    let more = createSongs("x", 10)
    autoplaySource.answers["f0"] = .songs(Array(suggested.prefix(5)) + more)
    player.play(context: PlayContext(name: "One", playables: [favorites[0]]))
    listen()
    await waitUntil("plain refill") { queue.nextQueueCount > 0 }
    XCTAssertEqual(upcomingIds, more.map { $0.id })

    let others = createSongs("y", 10)
    autoplaySource.answers["f1"] = .songs(Array(suggested.prefix(5)) + others)
    startWithSuggestions([favorites[1]])
    listen()
    await waitUntil("refill") { queue.nextQueueCount > 0 }
    XCTAssertEqual(upcomingIds.filter { !isSuggested($0) }, others.map { $0.id })
    XCTAssertGreaterThan(upcomingSuggestions.count, 1)
    checkQueues()
    storage.settings.user.isAutoplayEnabled = false
    player.playNext()
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
    XCTAssertFalse(upcomingIds.contains { $0.hasPrefix("y") })
    XCTAssertLessThanOrEqual(upcomingSuggestions.count, 1)
    checkQueues()
  }

  // MARK: Speed

  func testFiveHundredSongs_SwitchingIsInstant() {
    let many = createSongs("m", 400)
    many.forEach { $0.isFavorite = true }
    library.saveContext()
    shufflePlain(favorites + many)
    reopen()
    let before = allIds
    XCTAssertEqual(before.count, 500)
    var times = [String]()
    var slowest = 0.0
    func measure(_ name: String, _ work: () -> ()) {
      let start = Date()
      work()
      let time = Date().timeIntervalSince(start)
      slowest = max(slowest, time)
      times.append("\(name) \(Int(time * 1000)) ms")
    }
    for _ in 0 ..< 3 {
      measure("on") { suggestions.setOn(true) }
      XCTAssertGreaterThan(upcomingSuggestions.count, 9)
      measure("off") { suggestions.setOn(false) }
      XCTAssertEqual(allIds, before)
    }
    suggestions.setOn(true)
    for _ in 0 ..< 5 { measure("song start") { suggestions.didStartSong() } }
    let song = upcoming.first { isSuggested($0.id) }!.asSong!
    measure("not for me") { suggestions.reject(song) }
    print("SPEED", times.joined(separator: ", "))
    XCTAssertLessThan(slowest, 0.5)
  }
}
