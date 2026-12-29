//
//  AutoplayPlayerTest.swift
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

// MARK: - MOCK_AutoplaySongSource

@MainActor
final class MOCK_AutoplaySongSource: AutoplaySongSource {
  enum Answer {
    case songs([Song])
    case failure
    /// answers with the songs only after `release` has been called
    case waiting([Song])
  }

  var answers = [String: Answer]()
  var requestedIds = [String]()
  var artistSongs = [Song]()
  var favoriteSongs = [Song]()
  var randomSongs = [Song]()
  var recentSongs = [Song]()
  var unplayableIds = Set<String>()
  private var isReleased = false

  func release() { isReleased = true }

  func requestSimilarSongs(to song: Song, count: Int) async throws -> [Song] {
    requestedIds.append(song.id)
    switch answers[song.id] {
    case let .songs(songs): return songs
    case let .waiting(songs):
      let end = Date().addingTimeInterval(15)
      while !isReleased, Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
      return songs
    case .failure: throw URLError(.timedOut)
    case nil: return []
    }
  }

  func getSongs(ofArtistOf song: Song) -> [Song] { artistSongs }
  func getFavoriteSongs(for account: Account) -> [Song] { favoriteSongs }
  func getRandomSongs(for account: Account) -> [Song] { randomSongs }
  func getSongs(for account: Account, playedSince date: Date) -> [Song] { recentSongs }
  func load(_ songs: [Song]) {}
  func isPlayable(song: Song) -> Bool { !unplayableIds.contains(song.id) }
}

// MARK: - AutoplayPlayerTest

/// Autoplay in the real player and queue, only the songs come from a mock
@MainActor
class AutoplayPlayerTest: XCTestCase {
  var library: LibraryStorage!
  var account: Account!
  var storage: PersistentStorage!
  var backendPlayer: BackendAudioPlayer!
  var streamingPlayer: MOCK_AudioStreamingPlayer!
  var playerData: PlayerData!
  var queue: PlayQueueHandler!
  var musicPlayer: AmperfyKit.AudioPlayer!
  var player: PlayerFacadeImpl!
  var source: MOCK_AutoplaySongSource!
  var wasAutoplayEnabled = false
  var wasManualPlayback = false

  override func setUp() async throws {
    let cdHelper = CoreDataHelper()
    library = cdHelper.createSeededStorage()
    account = library.getAccount(info: TestAccountInfo.create1())
    streamingPlayer = MOCK_AudioStreamingPlayer()
    let coreDataManager =
      MOCK_CoreDataManager(persistentContainer: cdHelper.persistentContainer)
    storage = PersistentStorage(coreDataManager: coreDataManager)
    let userStatistics = library.getUserStatistics(appVersion: "")
    backendPlayer = BackendAudioPlayer(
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
    player = PlayerFacadeImpl(
      playerStatus: playerData,
      queueHandler: queue,
      musicPlayer: musicPlayer,
      library: library,
      backendAudioPlayer: backendPlayer,
      userStatistics: userStatistics
    )
    source = MOCK_AutoplaySongSource()
    musicPlayer.autoplayFiller = AutoplayQueueFiller(source: source)
    wasAutoplayEnabled = storage.settings.user.isAutoplayEnabled
    wasManualPlayback = storage.settings.user.isPlaybackStartOnlyOnPlay
    storage.settings.user.isAutoplayEnabled = true
    storage.settings.user.isPlaybackStartOnlyOnPlay = false
  }

  override func tearDown() async throws {
    source.release()
    player.stop()
    storage.settings.user.isAutoplayEnabled = wasAutoplayEnabled
    storage.settings.user.isPlaybackStartOnlyOnPlay = wasManualPlayback
  }

  // MARK: Helper

  private func createSongs(_ prefix: String, _ count: Int) -> [Song] {
    let songs = (0 ..< count).map { index in
      let artist = library.createArtist(account: account)
      artist.id = "artist-\(prefix)\(index)"
      artist.name = "Artist \(prefix)\(index)"
      let song = library.createSong(account: account)
      song.id = "\(prefix)\(index)"
      song.title = "Title \(prefix)\(index)"
      song.artist = artist
      song.remoteDuration = 200
      song.relFilePath = URL(string: "testSong")!
      return song
    }
    library.saveContext()
    return songs
  }

  private func play(_ songs: [Song], index: Int = 0) {
    player.play(context: PlayContext(name: "Album", index: index, playables: songs))
  }

  /// Plays the current song for some seconds
  private func listen(_ seconds: Int = 31, from start: Int = 0) {
    for second in start ... start + seconds {
      streamingPlayer.mockElapsedTime = Double(second)
      musicPlayer.didElapsedTimeChange()
    }
  }

  private func waitUntil(
    _ what: String,
    timeout: TimeInterval = 5,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertTrue(condition(), "timeout: \(what)", file: file, line: line)
  }

  /// Gives a refill the time to do something it should not do
  private func settle() async {
    try? await Task.sleep(nanoseconds: 200_000_000)
  }

  private var upcomingIds: [String] { queue.getAllNextQueueItems().map { $0.id } }

  // MARK: Refilling

  func testSingleSong_NextSongsAreQueuedBeforeItEnds() async {
    let song = createSongs("s", 1)[0]
    source.answers["s0"] = .songs([song] + createSongs("x", 30))
    play([song])
    listen(29)
    await settle()
    XCTAssertTrue(source.requestedIds.isEmpty)
    listen(3, from: 30)
    await waitUntil("refill") { queue.nextQueueCount > 0 }
    XCTAssertEqual(source.requestedIds, ["s0"])
    XCTAssertEqual(upcomingIds, (0 ..< 10).map { "x\($0)" })
    XCTAssertEqual(player.currentlyPlaying, song)
    XCTAssertEqual(player.contextName, "Album")

    musicPlayer.didItemFinishedPlaying()
    XCTAssertEqual(player.currentlyPlaying?.id, "x0")
    XCTAssertEqual(player.contextName, "Mixed Context")
  }

  func testRefill_AdaptsToWhatIsListenedTo_AndIgnoresSkippedSongs() async {
    let song = createSongs("s", 1)[0]
    source.answers["s0"] = .songs(createSongs("x", 30))
    for index in 0 ..< 10 { source.answers["x\(index)"] = .songs(createSongs("y\(index)-", 9)) }
    play([song])
    listen()
    await waitUntil("first refill") { queue.nextQueueCount == 10 }
    // listen to x0, x5 and x7, skip the others
    for index in 0 ..< 7 {
      player.playNext()
      if [0, 5].contains(index) { listen() } else { listen(5) }
    }
    await settle()
    XCTAssertEqual(source.requestedIds, ["s0"])
    player.playNext()
    XCTAssertEqual(player.currentlyPlaying?.id, "x7")
    XCTAssertEqual(queue.nextQueueCount, 2)
    listen()
    await waitUntil("second refill") { queue.nextQueueCount == 12 }
    XCTAssertEqual(source.requestedIds, ["s0", "x7", "x5", "x0"])
    XCTAssertEqual(
      upcomingIds,
      ["x8", "x9", "y7-0", "y5-0", "y0-0", "y7-1", "y5-1", "y0-1", "y7-2", "y7-3", "y5-2", "y0-2"]
    )
  }

  func testServerAnswersItselfAndOneOther_NoLoop() async {
    let songs = createSongs("s", 2)
    source.answers["s0"] = .songs(songs)
    source.answers["s1"] = .songs(songs)
    source.randomSongs = createSongs("r", 20)
    play([songs[0]])
    var played = [player.currentlyPlaying!.id]
    for _ in 0 ..< 14 {
      listen()
      await waitUntil("next song") { queue.nextQueueCount > 0 }
      await settle()
      musicPlayer.didItemFinishedPlaying()
      played.append(player.currentlyPlaying!.id)
    }
    XCTAssertEqual(Set(played).count, 15, "\(played)")
    XCTAssertEqual(played[1], "s1")
  }

  func testEmptyOrFailedAnswer_FallsBackToArtistThenFavoritesThenRandom() async {
    for (round, answer) in [MOCK_AutoplaySongSource.Answer.songs([]), .failure].enumerated() {
      let song = createSongs("s\(round)-", 1)[0]
      source.answers[song.id] = answer
      source.artistSongs = createSongs("a\(round)-", 1)
      source.favoriteSongs = createSongs("f\(round)-", 2)
      source.randomSongs = createSongs("r\(round)-", 20)
      play([song])
      listen()
      await waitUntil("refill") { queue.nextQueueCount > 0 }
      XCTAssertEqual(upcomingIds.map { $0.prefix(1) }.sorted(), ["a", "f", "f", "r", "r"])
    }
  }

  func testShortAnswer_AsksEarlierSeedsBeforeFallback() async {
    let songs = createSongs("s", 5)
    source.answers["s4"] = .songs(createSongs("x", 1))
    source.answers["s1"] = .songs(createSongs("e", 8))
    source.randomSongs = createSongs("r", 20)
    play(songs)
    for _ in 0 ..< 4 {
      listen()
      musicPlayer.didItemFinishedPlaying()
    }
    listen()
    await waitUntil("refill") { queue.nextQueueCount > 0 }
    await settle()
    // the refill started at the third song because only two songs were left
    XCTAssertFalse(source.requestedIds.isEmpty)
    XCTAssertEqual(Set(source.requestedIds).count, source.requestedIds.count, "asked twice")
    XCTAssertTrue(upcomingIds.contains { $0.hasPrefix("e") }, "\(upcomingIds)")
    XCTAssertFalse(upcomingIds.contains { $0.hasPrefix("r") }, "\(upcomingIds)")
  }

  func testSeeds_OnlyPlayedSongsOfTheQueue() async {
    let songs = createSongs("s", 5)
    source.answers["s4"] = .songs(createSongs("x", 10))
    // played before the app was started, the others were never played
    songs[1].lastTimePlayed = Date().addingTimeInterval(-60 * 60)
    play(songs, index: 4)
    listen()
    await waitUntil("refill") { queue.nextQueueCount == 10 }
    XCTAssertEqual(source.requestedIds, ["s4", "s1"])
  }

  func testRecentlyPlayedAndUnplayableSongs_AreNotQueued() async {
    let songs = createSongs("x", 9)
    source.answers["s0"] = .songs(songs)
    source.recentSongs = [songs[0]]
    source.unplayableIds = ["x1"]
    play(createSongs("s", 1))
    listen()
    await waitUntil("refill") { queue.nextQueueCount > 0 }
    XCTAssertEqual(upcomingIds, (2 ..< 9).map { "x\($0)" })
  }

  func testRemovedSong_DoesNotComeBack() async {
    source.answers["s0"] = .songs(createSongs("x", 10))
    source.answers["x9"] = .songs(createSongs("y", 5) + [library.getSong(for: account, id: "x3")!])
    play(createSongs("s", 1))
    listen()
    await waitUntil("refill") { queue.nextQueueCount == 10 }
    player.removePlayable(at: PlayerIndex(queueType: .next, index: 3))
    player.play(playerIndex: PlayerIndex(queueType: .next, index: 8))
    XCTAssertEqual(player.currentlyPlaying?.id, "x9")
    listen()
    await waitUntil("second refill") { queue.nextQueueCount > 0 }
    XCTAssertFalse(upcomingIds.contains("x3"))
  }

  // MARK: Waiting for the next song

  func testNextOnLastSong_WaitsForAnswer_AndPlaysOnce() async {
    source.answers["s0"] = .waiting(createSongs("x", 10))
    play(createSongs("s", 1))
    player.playNext()
    player.playNext()
    await settle()
    XCTAssertEqual(player.currentlyPlaying?.id, "s0")
    source.release()
    await waitUntil("next song") { player.currentlyPlaying?.id == "x0" }
    XCTAssertEqual(source.requestedIds, ["s0"])
    XCTAssertEqual(queue.nextQueueCount, 9)
  }

  func testNothingFound_Stops() async {
    play(createSongs("s", 1))
    XCTAssertTrue(player.isPlaying)
    player.playNext()
    await waitUntil("stop") { !player.isPlaying }
    XCTAssertEqual(queue.nextQueueCount, 0)
  }

  func testStopWhileWaiting_NothingStartsLater() async {
    source.answers["s0"] = .waiting(createSongs("x", 10))
    play(createSongs("s", 1))
    player.playNext()
    await settle()
    player.stop()
    source.release()
    await settle()
    XCTAssertFalse(player.isPlaying)
    XCTAssertEqual(queue.nextQueueCount, 0)
  }

  func testOtherAlbumStartedWhileWaiting_IsNotInterrupted() async {
    source.answers["s0"] = .waiting(createSongs("x", 10))
    play(createSongs("s", 1))
    player.playNext()
    await settle()
    let album = createSongs("o", 6)
    play(album)
    source.release()
    await settle()
    XCTAssertEqual(player.currentlyPlaying?.id, "o0")
    XCTAssertEqual(upcomingIds, ["o1", "o2", "o3", "o4", "o5"])
  }

  func testUserQueuesSongsWhileWaiting_TheyArePlayedInstead() async {
    source.answers["s0"] = .waiting(createSongs("x", 10))
    play(createSongs("s", 1))
    player.playNext()
    await settle()
    player.appendUserQueue(playables: createSongs("u", 3))
    source.release()
    await waitUntil("next song") { player.currentlyPlaying?.id == "u0" }
    XCTAssertEqual(queue.nextQueueCount, 0)
    XCTAssertEqual(queue.userQueueCount, 2)
  }

  func testSongDeletedWhileWaiting_IsSkipped() async {
    let songs = createSongs("x", 10)
    source.answers["s0"] = .waiting(songs)
    play(createSongs("s", 1))
    player.playNext()
    await settle()
    songs[0].managedObject.managedObjectContext!.delete(songs[0].managedObject)
    library.saveContext()
    source.release()
    await waitUntil("next song") { player.currentlyPlaying?.id == "x1" }
  }

  func testPauseAfterLastSongEnded_ResumesWithNextSong() async {
    source.answers["s0"] = .waiting(createSongs("x", 10))
    play(createSongs("s", 1))
    await waitUntil("start") { backendPlayer.canBeContinued && player.isPlaying }
    await settle()
    streamingPlayer.finishPlaying()
    await waitUntil("end") { !backendPlayer.canBeContinued }
    player.play() // must not start the finished song again
    XCTAssertFalse(player.isPlaying)
    player.pause()
    source.release()
    await waitUntil("refill") { queue.nextQueueCount == 10 }
    await settle()
    XCTAssertFalse(player.isPlaying)
    XCTAssertEqual(player.currentlyPlaying?.id, "s0")
    player.play()
    await waitUntil("next song") { player.currentlyPlaying?.id == "x0" && player.isPlaying }
  }

  // MARK: Modes

  func testDisabledOfflineOrRepeat_NoRefill() async {
    source.answers["s0"] = .songs(createSongs("x", 10))
    let song = createSongs("s", 1)
    storage.settings.user.isAutoplayEnabled = false
    play(song)
    listen()
    await settle()
    storage.settings.user.isAutoplayEnabled = true
    player.isOfflineMode = true
    listen(5, from: 40)
    await settle()
    player.isOfflineMode = false
    for mode in [RepeatMode.all, .single] {
      player.setRepeatMode(mode)
      listen(5, from: 50)
      await settle()
    }
    XCTAssertTrue(source.requestedIds.isEmpty)
    XCTAssertEqual(queue.nextQueueCount, 0)
    // all of that is only temporary
    player.setRepeatMode(.off)
    listen(1, from: 60)
    await waitUntil("refill") { queue.nextQueueCount == 10 }
  }

  func testOfflineAtTheEnd_Stops() async {
    source.answers["s0"] = .songs(createSongs("x", 10))
    play(createSongs("s", 1))
    player.isOfflineMode = true
    player.playNext()
    XCTAssertFalse(player.isPlaying)
    XCTAssertTrue(source.requestedIds.isEmpty)
  }

  func testAutoplaySwitchedOff_RemovesOnlyItsOwnSongs() async {
    source.answers["s0"] = .songs(createSongs("x", 10))
    play(createSongs("s", 1))
    listen()
    await waitUntil("refill") { queue.nextQueueCount == 10 }
    player.appendContextQueue(playables: createSongs("m", 1))
    storage.settings.user.isAutoplayEnabled = false
    listen(1, from: 40)
    XCTAssertEqual(upcomingIds, ["m0"])
    // switched on again, the same songs are still the best ones
    storage.settings.user.isAutoplayEnabled = true
    listen(1, from: 42)
    await waitUntil("refill") { queue.nextQueueCount == 11 }
    XCTAssertEqual(source.requestedIds, ["s0"])
    XCTAssertEqual(upcomingIds.first, "m0")
    XCTAssertEqual(upcomingIds[1], "x0")
  }

  func testManualPlayback_DoesNotAdvanceByItself() async {
    storage.settings.user.isPlaybackStartOnlyOnPlay = true
    source.answers["s0"] = .songs(createSongs("x", 10))
    play(createSongs("s", 1))
    listen()
    await waitUntil("refill") { queue.nextQueueCount == 10 }
    musicPlayer.didItemFinishedPlaying()
    await settle()
    XCTAssertEqual(player.currentlyPlaying?.id, "s0")
    player.playNext()
    XCTAssertEqual(player.currentlyPlaying?.id, "x0")
  }

  func testUserQueueOnly_FirstSongIsNotLost() async {
    let song = createSongs("u", 1)[0]
    source.answers["u0"] = .songs(createSongs("x", 10))
    player.appendUserQueue(playables: [song])
    player.play()
    XCTAssertEqual(player.currentlyPlaying, song)
    listen()
    await waitUntil("refill") { queue.nextQueueCount > 0 }
    XCTAssertEqual(queue.nextQueueCount, 10)
    XCTAssertEqual(queue.prevQueueCount, 0)
    musicPlayer.didItemFinishedPlaying()
    XCTAssertEqual(player.currentlyPlaying?.id, "x0")
  }

  func testShuffle_AutoplaySongsFollowTheShuffledQueue() async {
    let songs = createSongs("s", 3)
    source.answers["s0"] = .songs(createSongs("x", 10))
    source.answers["s1"] = .songs([])
    source.answers["s2"] = .songs([])
    player.playShuffled(context: PlayContext(name: "Album", playables: songs))
    source.answers[player.currentlyPlaying!.id] = .songs(createSongs("z", 10))
    listen()
    await waitUntil("refill") { queue.nextQueueCount == 12 }
    XCTAssertTrue(upcomingIds.prefix(2).allSatisfy { $0.hasPrefix("s") })
    XCTAssertTrue(upcomingIds.dropFirst(2).allSatisfy { $0.hasPrefix("z") })
  }

  /// Shuffling shuffles the whole queue, wherever its songs are from
  func testShuffleAfterRefill_MixesAlbumAndAutoplaySongs() async {
    source.answers["s7"] = .songs(createSongs("x", 10))
    play(createSongs("s", 10), index: 7)
    listen()
    await waitUntil("refill") { queue.nextQueueCount == 12 }
    XCTAssertEqual(Array(upcomingIds.prefix(3)), ["s8", "s9", "x0"])
    player.toggleShuffle()
    XCTAssertEqual(player.currentlyPlaying?.id, "s7")
    XCTAssertEqual(upcomingIds.count, 19)
    XCTAssertEqual(upcomingIds.count { $0.hasPrefix("x") }, 10)
    player.toggleShuffle()
    XCTAssertEqual(Array(upcomingIds.prefix(3)), ["s8", "s9", "x0"])
  }

  func testManySongsQueuedDuringRefill_NothingIsAdded() async {
    source.answers["s0"] = .waiting(createSongs("x", 10))
    play(createSongs("s", 1))
    listen()
    await settle()
    player.appendContextQueue(playables: createSongs("m", 20))
    source.release()
    await settle()
    XCTAssertEqual(queue.nextQueueCount, 20)
  }

  // MARK: Large library

  /// A database file like in the app: the in-memory store of the other tests is slow in finding IDs
  private func openDatabase(_ url: URL) -> NSPersistentContainer {
    let container = NSPersistentContainer(
      name: "Amperfy",
      managedObjectModel: CoreDataPersistentManager.managedObjectModel
    )
    let description = NSPersistentStoreDescription(url: url)
    description.type = NSSQLiteStoreType
    description.shouldAddStoreAsynchronously = false
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in XCTAssertNil(error) }
    return container
  }

  private func createLargeLibrary(_ library: LibraryStorage) {
    let account = library.getAccount(info: TestAccountInfo.create1())
    let artists = (0 ..< 500).map { index in
      let artist = library.createArtist(account: account)
      artist.id = "artist-\(index)"
      artist.name = "Artist \(index)"
      return artist
    }
    let now = Date()
    for index in 0 ..< 3_500 {
      let song = library.createSong(account: account)
      song.id = "large\(index)"
      song.title = "Song \(index) (feat. Somebody Else) [2011 Remaster]"
      // the first artist is a prolific one
      song.artist = artists[index < 400 ? 0 : index % 500]
      song.remoteDuration = 200
      song.relFilePath = URL(string: "testSong")!
      song.isFavorite = index < 2_500
      // few candidates remain among the favorites
      song.lastTimePlayed = index % 5 == 0 ? now.addingTimeInterval(-Double(index)) : nil
    }
    library.saveContext()
  }

  /// Longest time the main actor is blocked while a refill needs all fallbacks
  func testLargeLibrary_RefillDoesNotBlockMainActor() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("large.sqlite")
    let creation = openDatabase(url)
    let createdLibrary = LibraryStorage(context: creation.viewContext)
    createLargeLibrary(createdLibrary)

    // opened again, so that nothing has been read yet
    let container = openDatabase(url)
    let library = LibraryStorage(context: container.viewContext)
    let account = library.getAccount(info: TestAccountInfo.create1())
    let songs = library.getFavoriteSongs(for: account)
    XCTAssertEqual(songs.count, 2_500)
    let source = LibraryAutoplaySongSource(
      library: library,
      networkMonitor: MOCK_NetworkMonitor(),
      getLibrarySyncerCB: { _ in MOCK_LibrarySyncer() },
      isTranscodingActiveCB: { false }
    )
    let filler = AutoplayQueueFiller(source: source)
    songs.prefix(5).forEach { filler.markAsListened($0) }
    container.viewContext.refreshAllObjects()

    var longestBlock = 0.0
    let heartbeat = Task { @MainActor in
      var last = Date()
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000)
        longestBlock = max(longestBlock, -last.timeIntervalSinceNow)
        last = Date()
      }
    }
    await settle()
    let idleBlock = longestBlock
    longestBlock = 0
    let start = Date()
    filler.startTimeout()
    let result = await filler.findSongs(currentSong: songs[0]) { (Array(songs), [songs[0]]) }
    let duration = -start.timeIntervalSinceNow
    try? await Task.sleep(nanoseconds: 20_000_000)
    heartbeat.cancel()
    print(String(
      format: "TIMING refill %.0f ms, longest block %.0f ms (idle %.0f ms), %d songs",
      duration * 1_000, longestBlock * 1_000, idleBlock * 1_000, result.count
    ))
    XCTAssertGreaterThanOrEqual(result.count, AutoplayRules.minBatchSize)
    XCTAssertLessThan(longestBlock, 0.25)
  }

  // MARK: Library

  func testLibrary_RandomSample() {
    let songs = createSongs("x", 30)
    songs.prefix(20).forEach { $0.isFavorite = true }
    library.saveContext()
    let favorites = library.getRandomSongs(for: account, count: 15, onlyFavorites: true)
    XCTAssertEqual(Set(favorites.map { $0.id }).count, 15)
    XCTAssertTrue(favorites.allSatisfy { $0.isFavorite })
    let artistSongs = library.getRandomSongs(for: account, count: 15, by: songs[3].artist)
    XCTAssertEqual(artistSongs.map { $0.id }, ["x3"])
  }

  func testLibrary_SongsPlayedSince() {
    let songs = createSongs("x", 3)
    songs[0].lastTimePlayed = Date()
    songs[1].lastTimePlayed = Date().addingTimeInterval(-3 * 24 * 60 * 60)
    library.saveContext()
    let since = Date().addingTimeInterval(-AutoplayRules.recentlyPlayedInterval)
    XCTAssertEqual(
      library.getSongs(for: account, playedSince: since, limit: 9).map { $0.id },
      ["x0"]
    )
  }

  func testLibrarySource_IsPlayable() {
    let source = LibraryAutoplaySongSource(
      library: library,
      networkMonitor: MOCK_NetworkMonitor(),
      getLibrarySyncerCB: { _ in MOCK_LibrarySyncer() },
      isTranscodingActiveCB: { false }
    )
    let song = createSongs("x", 1)[0]
    XCTAssertTrue(source.isPlayable(song: song))
    song.relFilePath = nil
    XCTAssertFalse(source.isPlayable(song: song), "deleted on the server")
    song.size = 1_000
    let album = library.createAlbum(account: account)
    song.album = album
    XCTAssertTrue(source.isPlayable(song: song))
    song.contentType = "audio/x-ms-wma"
    XCTAssertFalse(source.isPlayable(song: song), "not playable on iOS")
    song.contentType = "audio/mpeg"
    album.remoteStatus = .deleted
    XCTAssertFalse(source.isPlayable(song: song), "deleted on the server")
  }
}
