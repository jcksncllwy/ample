//
//  ListeningPlayerTest.swift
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

// MARK: - ListeningTestService

/// Stands in for the service. No request leaves the process.
final class ListeningTestService: @unchecked Sendable {
  struct Request {
    let url: String
    let headers: [String: String]
    let body: [String: Any]
    var events: [[String: Any]] { body["events"] as? [[String: Any]] ?? [] }
  }

  private let lock = NSLock()
  private var _requests = [Request]()
  private var _answers = [(status: Int, body: String)]()
  private var _seen = [String: [String: Any]]()
  private var _order = [String]()
  private var _isDown = false
  private var _pool = "{\"songs\":[]}"

  var requests: [Request] { lock.withLock { _requests } }
  var posts: [Request] { requests.filter { $0.url.hasSuffix("/api/events") } }
  /// Every event once, as the service keeps them
  var stored: [[String: Any]] { lock.withLock { _order.compactMap { _seen[$0] } } }
  /// The answer to `GET /api/pool`
  var pool: String {
    get { lock.withLock { _pool } }
    set { lock.withLock { _pool = newValue } }
  }

  var isDown: Bool {
    get { lock.withLock { _isDown } }
    set { lock.withLock { _isDown = newValue } }
  }

  /// The next answers. Without any, events are stored like the service does it.
  func answer(_ status: Int, _ body: String = "{}") {
    lock.withLock { _answers.append((status, body)) }
  }

  func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
    let (status, text) = try lock.withLock { () throws -> (Int, String) in
      let body = request.httpBody
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
      let new = Request(
        url: request.url?.absoluteString ?? "",
        headers: request.allHTTPHeaderFields ?? [:],
        body: body
      )
      _requests.append(new)
      if _isDown { throw URLError(.cannotConnectToHost) }
      if !_answers.isEmpty { return _answers.removeFirst() }
      guard request.httpMethod == "POST" else { return (200, _pool) }
      var stored = 0
      var repeated = 0
      for event in new.events {
        guard let id = event["id"] as? String else { continue }
        if _seen[id] == nil {
          _seen[id] = event
          _order.append(id)
          stored += 1
        } else {
          repeated += 1
        }
      }
      return (200, "{\"stored\":\(stored),\"repeated\":\(repeated),\"refused\":[]}")
    }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
    )!
    return (Data(text.utf8), response)
  }
}

// MARK: - ListeningPlayerTestCase

/// The real player, queue and suggestions with a clock that the test moves
@MainActor
class ListeningPlayerTestCase: XCTestCase {
  static let address = "http://service.test:1234"

  var library: LibraryStorage!
  var account: Account!
  var queue: PlayQueueHandler!
  var musicPlayer: AmperfyKit.AudioPlayer!
  var backendPlayer: BackendAudioPlayer!
  var player: PlayerFacadeImpl!
  var suggestions: QueueSuggestions!
  var reporter: ListeningReporter!
  var favoriteUploader: FavoriteUploader!
  var stream: MOCK_AudioStreamingPlayer!
  var autoplaySource: MOCK_AutoplaySongSource!
  var defaults: UserDefaults!
  var storage: PersistentStorage!
  var folder: URL!
  var songs = [Song]()
  var suggested = [Song]()
  var service = ListeningTestService()

  var address = ListeningPlayerTestCase.address
  var isOnline = false
  var now = Date(timeIntervalSince1970: 1_800_000_000)
  var uptime: TimeInterval = 1000
  var sentFavorites = [String]()
  var favoriteError: Error?
  private var oldSettings = (autoplay: false, manual: false)

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defaults = UserDefaults(suiteName: folder.lastPathComponent)
    open()
    songs = createSongs("f", 30)
    suggested = createSongs("s", 20)
    let playlist = library.createPlaylist(account: account)
    playlist.id = "p1"
    playlist.name = "Suggested"
    playlist.append(playables: suggested)
    library.saveContext()
    oldSettings = (
      storage.settings.user.isAutoplayEnabled, storage.settings.user.isPlaybackStartOnlyOnPlay
    )
    storage.settings.user.isAutoplayEnabled = false
    storage.settings.user.isPlaybackStartOnlyOnPlay = false
  }

  override func tearDown() async throws {
    player.stop()
    storage.settings.user.isAutoplayEnabled = oldSettings.autoplay
    storage.settings.user.isPlaybackStartOnlyOnPlay = oldSettings.manual
    defaults.removePersistentDomain(forName: folder.lastPathComponent)
    try? FileManager.default.removeItem(at: folder)
  }

  /// Like the start of the app. What was in memory only is gone, as after a kill.
  func open() {
    let container = NSPersistentContainer(
      name: "Amperfy", managedObjectModel: CoreDataPersistentManager.managedObjectModel
    )
    let description = NSPersistentStoreDescription(
      url: folder.appendingPathComponent("test.sqlite")
    )
    description.shouldAddStoreAsynchronously = false
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in XCTAssertNil(error) }
    storage = PersistentStorage(
      coreDataManager: MOCK_CoreDataManager(persistentContainer: container)
    )
    library = LibraryStorage(context: container.viewContext)
    account = library.getAccount(info: TestAccountInfo.create1())
    let userStatistics = library.getUserStatistics(appVersion: "")
    stream = MOCK_AudioStreamingPlayer()
    backendPlayer = BackendAudioPlayer(
      createAudioStreamingPlayerCB: { self.stream },
      audioSessionHandler: AudioSessionHandler(),
      eventLogger: EventLogger(storage: storage),
      getBackendApiCB: { _ in MOCK_BackendApi() },
      networkMonitor: MOCK_NetworkMonitor(),
      getPlayableDownloaderCB: { _ in MOCK_SongDownloader() },
      cacheProxy: library,
      userStatistics: userStatistics
    )
    let playerData = library.getPlayerData()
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
      source: createSource(),
      defaults: defaults,
      isOnlineCB: { [weak self] in self?.isOnline ?? false },
      isPlayableCB: { _ in true },
      sendRatingCB: { _, _ in }
    )
    autoplaySource = MOCK_AutoplaySongSource()
    musicPlayer.autoplayFiller = AutoplayQueueFiller(source: autoplaySource)
    let clock = ListeningClock(
      now: { [unowned self] in now }, uptime: { [unowned self] in uptime }
    )
    reporter = ListeningReporter(
      folder: folder.appendingPathComponent("Listening", isDirectory: true),
      install: ListeningReporter.getInstall(defaults: defaults),
      appVersion: "Test",
      clock: clock,
      getAddressCB: { [weak self] _ in self?.address ?? "" },
      isOnlineCB: { [weak self] in self?.isOnline ?? false },
      load: { [service] in try await service.load($0) }
    )
    favoriteUploader = FavoriteUploader(
      library: library,
      defaults: defaults,
      isOnlineCB: { [weak self] in self?.isOnline ?? false },
      sendCB: { [weak self] song, isFavorite in
        if let error = self?.favoriteError { throw error }
        self?.sentFavorites.append("\(song.id)=\(isFavorite)")
      }
    )
    player = PlayerFacadeImpl(
      playerStatus: playerData,
      queueHandler: queue,
      musicPlayer: musicPlayer,
      library: library,
      backendAudioPlayer: backendPlayer,
      userStatistics: userStatistics,
      suggestions: suggestions,
      reporter: reporter,
      favorites: favoriteUploader,
      vibe: createVibe()
    )
  }

  func createVibe() -> VibeQueue? { nil }

  func createSource() -> SuggestionSource {
    PlaylistSuggestionSource(
      library: library,
      getChosenPlaylistIdCB: { _ in nil },
      getLibrarySyncerCB: { _ in MOCK_LibrarySyncer() }
    )
  }

  func reopen() {
    library.saveContext()
    open()
    songs = songs.map { library.getSong(for: account, id: $0.id)! }
    suggested = suggested.map { library.getSong(for: account, id: $0.id)! }
  }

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
      return song
    }
    library.saveContext()
    return songs
  }

  // MARK: Helper

  /// The stream starts some moments after the player has been told to play
  func waitForStart(file: StaticString = #filePath, line: UInt = #line) async {
    await waitUntil("playing", file: file, line: line) { backendPlayer.canBeContinued }
  }

  func start(_ songs: [Song]? = nil, at index: Int = 0) async {
    player.play(context: PlayContext(name: "List", index: index, playables: songs ?? self.songs))
    await waitForStart()
  }

  /// The song plays on, second by second
  func listen(_ seconds: Int) {
    for _ in 0 ..< seconds {
      pass(1)
      stream.mockElapsedTime += 1
      musicPlayer.didElapsedTimeChange()
    }
  }

  func pass(_ seconds: TimeInterval) {
    now += seconds
    uptime += seconds
  }

  /// Transcoded streams start again at the new position
  func seek(to second: Double, file: StaticString = #filePath, line: UInt = #line) async {
    player.seek(toSecond: second)
    await waitUntil("at \(second)", file: file, line: line) {
      backendPlayer.canBeContinued && abs(player.elapsedTime - second) < 0.5
    }
  }

  /// The stream ends. The real player is at the start of the next song by then.
  func finishSong() async {
    pass(1)
    stream.mockElapsedTime = 0
    stream.finishPlaying()
    let reporter = reporter!
    let play = reporter.current?.id
    await waitUntil("finished") { reporter.current?.id != play }
  }

  func waitUntil(
    _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
  ) async {
    let end = Date().addingTimeInterval(5)
    while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertTrue(condition(), "timeout: \(what)", file: file, line: line)
  }

  /// What is on the disk, in the order it was recorded
  var events: [ListeningEvent] {
    let file = folder.appendingPathComponent("Listening/\(account.info.ident)/events.jsonl")
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").map {
      try! JSONDecoder().decode(ListeningEvent.self, from: Data($0.utf8))
    }
  }

  var plays: [ListeningEvent] { events.filter { $0.type == .play } }
  var drafts: ListeningEventStore.Drafts? {
    let file = folder.appendingPathComponent("Listening/\(account.info.ident)/drafts.json")
    return (try? Data(contentsOf: file))
      .flatMap { try? JSONDecoder().decode(ListeningEventStore.Drafts.self, from: $0) }
  }

  func startSuggestion() async {
    player.playShuffledWithSuggestions(context: PlayContext(name: "List", playables: songs))
    await waitForStart()
    while !player.currentlyPlaying!.id.hasPrefix("s") {
      player.play(playerIndex: PlayerIndex(queueType: .next, index: 0))
      await waitForStart()
    }
  }
}

// MARK: - ListeningPlayerTest

/// Every way a song can end
@MainActor
final class ListeningPlayerTest: ListeningPlayerTestCase {
  private func checkOnlyPlay(
    _ end: ListeningEnd, heard: Double, position: Double? = nil, id: String = "f0",
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(plays.count, 1, file: file, line: line)
    guard let play = plays.first else { return }
    XCTAssertEqual(play.ended, end, file: file, line: line)
    XCTAssertEqual(play.song?.id, id, file: file, line: line)
    XCTAssertEqual(play.heardS ?? -1, heard, accuracy: 0.2, file: file, line: line)
    XCTAssertEqual(play.positionS ?? -1, position ?? heard, accuracy: 0.2, file: file, line: line)
  }

  // MARK: finished

  func testFinished() async {
    await start()
    listen(199)
    await finishSong()
    checkOnlyPlay(.finished, heard: 200)
    XCTAssertNil(plays[0].control)
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
    XCTAssertEqual(reporter.current?.song.id, "f1")
    XCTAssertEqual(reporter.current?.heard, 0)
  }

  func testFinished_WhilePlayerIsAtTheNextSongAlready() async {
    await start()
    listen(199)
    pass(0.5)
    stream.mockElapsedTime = 0.3
    musicPlayer.didElapsedTimeChange()
    await finishSong()
    checkOnlyPlay(.finished, heard: 200)
  }

  func testFinished_LastSongOfQueue() async {
    await start([songs[0]])
    listen(199)
    await finishSong()
    checkOnlyPlay(.finished, heard: 200)
    XCTAssertNil(reporter.current)
  }

  func testFinished_Repeated_IsOnePlayPerRound() async {
    player.setRepeatMode(.single)
    await start()
    for _ in 0 ..< 2 {
      await waitForStart()
      listen(199)
      await finishSong()
    }
    XCTAssertEqual(plays.map { $0.ended }, [.finished, .finished])
    XCTAssertEqual(Set(plays.map { $0.id }).count, 2)
    XCTAssertEqual(reporter.current?.song.id, "f0")
    player.setRepeatMode(.off)
  }

  func testStreamThatBreaksOff_IsOther() async {
    await start()
    listen(80)
    await finishSong()
    checkOnlyPlay(.other, heard: 81)
  }

  // MARK: next

  func testNext() async {
    await start()
    listen(30)
    player.playNext()
    checkOnlyPlay(.next, heard: 30)
    XCTAssertEqual(plays[0].control, .app)
  }

  func testNext_AtTheEndOfTheQueue() async {
    await start([songs[0]])
    listen(30)
    player.playNext()
    checkOnlyPlay(.next, heard: 30)
  }

  func testNext_FromHeadphonesOrLockScreen() async {
    await start()
    listen(30)
    player.from(nil).playNext()
    checkOnlyPlay(.next, heard: 30)
    XCTAssertNil(plays[0].control)
    // only for one command
    await waitForStart()
    listen(5)
    player.playNext()
    XCTAssertEqual(plays[1].control, .app)
  }

  func testNext_WhileAutoplayLooksForSongs() async {
    storage.settings.user.isAutoplayEnabled = true
    autoplaySource.answers["f0"] = .waiting([suggested[0]])
    await start([songs[0]])
    listen(30)
    player.playNext()
    XCTAssertEqual(plays.count, 0)
    autoplaySource.release()
    await waitUntil("next song") { !plays.isEmpty }
    checkOnlyPlay(.next, heard: 30)
  }

  func testFinished_WhileAutoplayLooksForSongsAfterNext() async {
    storage.settings.user.isAutoplayEnabled = true
    autoplaySource.answers["f0"] = .waiting([suggested[0]])
    await start([songs[0]])
    listen(198)
    player.playNext()
    listen(1)
    await finishSong()
    autoplaySource.release()
    await waitUntil("next song") { reporter.current != nil }
    checkOnlyPlay(.finished, heard: 200)
  }

  func testShortcut_IsNoPressOfNext() async {
    await start()
    listen(30)
    player.from(.siri).playNext()
    checkOnlyPlay(.other, heard: 30)
    XCTAssertEqual(plays[0].control, .siri)
  }

  // MARK: previous

  func testPrevious() async {
    await start(at: 1)
    listen(3)
    player.playPreviousOrReplay()
    checkOnlyPlay(.previous, heard: 3, id: "f1")
    XCTAssertEqual(reporter.current?.song.id, "f0")
  }

  func testPrevious_ThatReplays_IsANewPlay() async {
    await start(at: 1)
    listen(60)
    player.playPreviousOrReplay()
    checkOnlyPlay(.previous, heard: 60, id: "f1")
    XCTAssertEqual(reporter.current?.song.id, "f1")
    XCTAssertNotEqual(reporter.current?.id, plays[0].id)
  }

  // MARK: picked

  func testPicked_Queue() async {
    await start()
    listen(30)
    player.play(playerIndex: PlayerIndex(queueType: .next, index: 4))
    checkOnlyPlay(.picked, heard: 30)
  }

  func testPicked_List() async {
    await start()
    listen(30)
    await start(suggested)
    checkOnlyPlay(.picked, heard: 30)
  }

  func testPicked_Shuffled() async {
    await start()
    listen(30)
    player.playShuffled(context: PlayContext(name: "Other", playables: songs))
    checkOnlyPlay(.picked, heard: 30)
    XCTAssertEqual(plays[0].shuffleOn, false)
  }

  func testPicked_SameSongAgain() async {
    await start()
    listen(30)
    await start()
    checkOnlyPlay(.picked, heard: 30)
    XCTAssertEqual(reporter.current?.song.id, "f0")
  }

  // MARK: disliked

  func testDisliked() async throws {
    await start()
    listen(30)
    let reactions = try XCTUnwrap(player.reactions)
    XCTAssertNotNil(try reactions.tapDislike(XCTUnwrap(reactions.getTarget())))
    checkOnlyPlay(.disliked, heard: 30)
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
  }

  // MARK: stopped

  func testStopped_ClearedQueue() async {
    await start()
    listen(30)
    player.clearQueues()
    checkOnlyPlay(.stopped, heard: 30)
  }

  func testStopped_ClearedContextQueue() async {
    await start()
    player.appendUserQueue(playables: [songs[9]])
    listen(30)
    player.clearContextQueue()
    checkOnlyPlay(.stopped, heard: 30)
    XCTAssertEqual(reporter.current?.song.id, "f9")
  }

  func testStopped_KilledApp() async throws {
    await start()
    listen(47)
    let id = try XCTUnwrap(reporter.current?.id)
    pass(8 * 60 * 60)
    reopen()
    XCTAssertEqual(plays.count, 0)
    XCTAssertEqual(reporter.getReports(for: account.info).waitingCount, 1)
    // saved every 15 seconds
    checkOnlyPlay(.stopped, heard: 45)
    XCTAssertEqual(plays[0].id, id)
    XCTAssertEqual(plays[0].at, ListeningEvent.format(now - 8 * 60 * 60 - 47))
    reopen()
    XCTAssertEqual(reporter.getReports(for: account.info).waitingCount, 1)
  }

  func testStopped_SleepTimer() async {
    await start()
    listen(30)
    player.pauseBySleepTimer()
    pass(8 * 60 * 60)
    player.playNext()
    checkOnlyPlay(.stopped, heard: 30)
  }

  func testNext_AfterSleepTimerAndPlayingOn() async {
    await start()
    listen(30)
    player.pauseBySleepTimer()
    pass(8 * 60 * 60)
    player.play()
    listen(10)
    player.playNext()
    checkOnlyPlay(.next, heard: 40)
  }

  // MARK: error

  func testError_OfflineAndNotOnThePhone() async {
    player.isOfflineMode = true
    player.play(context: PlayContext(name: "List", playables: songs))
    player.playNext()
    checkOnlyPlay(.error, heard: 0)
    player.isOfflineMode = false
  }

  func testError_ThatStaysThenNext() async {
    await start()
    listen(30)
    musicPlayer.notifyErrorOccurred(error: URLError(.timedOut))
    player.playNext()
    checkOnlyPlay(.error, heard: 30)
  }

  func testError_ThatRecovers_IsTheSamePlay() async {
    await start()
    listen(30)
    let id = reporter.current?.id
    musicPlayer.notifyErrorOccurred(error: URLError(.timedOut))
    backendPlayer.stop()
    player.play()
    await waitForStart()
    XCTAssertEqual(reporter.current?.id, id)
    listen(30)
    player.playNext()
    checkOnlyPlay(.next, heard: 60, position: 30)
  }

  // MARK: other

  func testOther_SwitchToPodcasts() async {
    await start()
    listen(30)
    player.setPlayerMode(.podcast)
    checkOnlyPlay(.other, heard: 30)
    player.setPlayerMode(.music)
  }

  func testOther_NextWithoutTheUser() async {
    await start()
    listen(30)
    musicPlayer.playNext()
    checkOnlyPlay(.other, heard: 30)
  }

  // MARK: What was heard

  func testHeard_WithoutPausesAndJumps() async {
    await start()
    listen(20)
    player.pause()
    pass(600)
    player.play()
    listen(10)
    await seek(to: 150)
    listen(10)
    player.playNext()
    checkOnlyPlay(.next, heard: 40, position: 160)
  }

  func testHeard_PartPlayedTwiceCountsTwice() async {
    await start()
    listen(60)
    await seek(to: 0)
    listen(60)
    player.playNext()
    checkOnlyPlay(.next, heard: 120, position: 60)
  }

  func testHeard_JumpToTheEnd_IsFinishedButNotHeard() async {
    await start()
    listen(5)
    await seek(to: 195)
    listen(4)
    await finishSong()
    checkOnlyPlay(.finished, heard: 10, position: 200)
  }

  func testHeard_SeekWhilePaused() async {
    await start()
    listen(20)
    player.pause()
    for second in [40.0, 41, 42, 80] {
      pass(1)
      await seek(to: second)
    }
    player.playNext()
    checkOnlyPlay(.next, heard: 20, position: 80)
  }

  func testHeard_FasterPlayback() async {
    await start()
    player.setPlaybackRate(.two)
    for _ in 0 ..< 10 {
      pass(1)
      stream.mockElapsedTime += 2
      musicPlayer.didElapsedTimeChange()
    }
    player.playNext()
    player.setPlaybackRate(.one)
    checkOnlyPlay(.next, heard: 20)
  }

  func testHeard_AppWithoutTimerInBackground() async {
    await start()
    listen(1)
    pass(90)
    stream.mockElapsedTime += 90
    player.playNext()
    checkOnlyPlay(.next, heard: 91)
  }

  // MARK: Fields

  func testFields() async {
    let startTime = now
    await startSuggestion()
    let before = plays.count
    let song = player.currentlyPlaying!.asSong!
    let playId = reporter.current!.id
    XCTAssertEqual(now, startTime)
    reporter.didTouch()
    listen(20)
    player.playNext()
    let play = plays[before]
    XCTAssertEqual(play.id, playId)
    XCTAssertEqual(play.at, ListeningEvent.format(startTime))
    XCTAssertEqual(play.endedAt, ListeningEvent.format(startTime + 20))
    XCTAssertEqual(play.song, ListeningSong(song))
    XCTAssertEqual(play.song?.artist, "Artist \(song.id)")
    XCTAssertEqual(play.song?.durationS, 200)
    XCTAssertEqual(play.suggested, true)
    XCTAssertEqual(play.suggestionsOn, true)
    XCTAssertEqual(play.shuffleOn, true)
    XCTAssertEqual(play.untouchedS, 20)
  }

  func testRadioAndPodcast_AreNotReported() async {
    let radio = library.createRadio(account: account)
    radio.id = "r"
    radio.url = "http://radio.test/stream"
    player.play(context: PlayContext(containable: radio))
    player.playNext()
    XCTAssertNil(reporter.current)
    XCTAssertEqual(events.count, 0)
  }

  // MARK: Without an address

  func testWithoutAddress_NothingIsSaved() async throws {
    address = ""
    await start()
    listen(30)
    let reactions = try XCTUnwrap(player.reactions)
    XCTAssertEqual(try reactions.tapLike(XCTUnwrap(reactions.getTarget()))?.count, 1)
    XCTAssertTrue(songs[0].isFavorite)
    pass(3)
    XCTAssertNotNil(try reactions.tapDislike(XCTUnwrap(reactions.getTarget())))
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
    XCTAssertFalse(FileManager.default.fileExists(
      atPath: folder.appendingPathComponent("Listening").path
    ))
    XCTAssertEqual(service.requests.count, 0)
  }

  func testLogout_DeletesEverything() async {
    await start()
    listen(30)
    player.playNext()
    await waitForStart()
    listen(30)
    XCTAssertNotNil(drafts?.play)
    XCTAssertEqual(plays.count, 1)
    // the settings of the account are deleted first
    address = ""
    reporter.logout(account.info)
    player.playNext()
    let account = folder.appendingPathComponent("Listening/\(account.info.ident)")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: account.appendingPathComponent("drafts.json").path)
    )
    XCTAssertEqual(plays.count, 0)
  }
}
