//
//  VibeDiscoveryTest.swift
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
import MediaPlayer
import XCTest

// MARK: - VibeDiscoveryTest

/// Magic Shuffle with nothing but Next and Previous, in the real player
@MainActor
final class VibeDiscoveryTest: VibeTestCase {
  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var value: Int { lock.withLock { _count } }
    func add() { lock.withLock { _count += 1 } }
  }

  private var groupSongs = [Song]()
  private var downloads = MOCK_SongDownloader()
  private var preparation: PlayerDownloadPreparationHandler!
  /// iOS doesn't expect that one of them goes away
  private static var remotes = [MPRemoteCommandCenter]()

  override func setUp() async throws {
    try await super.setUp()
    groupSongs = createGroups(["a", "b", "c"], 40)
    await load(groupSongs + suggested) { Self.getSound($0) }
  }

  override func open() {
    super.open()
    downloads = MOCK_SongDownloader()
    preparation = PlayerDownloadPreparationHandler(
      playerStatus: library.getPlayerData(),
      queueHandler: queue,
      getPlayableDownloaderCB: { [unowned self] _ in downloads },
      isOnlineCB: { [unowned self] in isListOnline },
      uptimeCB: { [unowned self] in uptime }
    )
    preparation.getUndecidedCB = { [unowned self] in musicPlayer.getSongsToPrepare() }
    musicPlayer.addNotifier(notifier: preparation)
  }

  override func createVibe() -> VibeQueue? {
    vibe = createVibe(
      isOnCB: { [unowned self] in suggestions.isOn },
      isSuggestionCB: { [unowned self] in suggestions.isSuggestion($0) },
      isFixedCB: { [unowned self] in suggestions.isChosen($0) }
    )
    return vibe
  }

  // MARK: Helper

  private func startMagic(_ songs: [Song]? = nil) async {
    player.playShuffledWithSuggestions(
      context: PlayContext(name: "List", playables: songs ?? groupSongs)
    )
    await waitForStart()
  }

  /// 0, 1 and 2. There are suggestions of every sound.
  private static func getSound(_ id: String) -> Int {
    let first = id.unicodeScalars.first!
    return first == "s" ? Int(id.dropFirst())! % 3 : Int(first.value) % 3
  }

  private func sound(_ id: String) -> Int { Self.getSound(id) }
  private var currentSound: Int { sound(currentId) }
  private func count(_ sound: Int, in ids: some Sequence<String>) -> Int {
    ids.count { self.sound($0) == sound }
  }

  private var hows: [VibeHow] { vibe.session.plays.map { $0.how } }
  private func how(_ id: String) -> [VibeHow] {
    vibe.session.plays.filter { $0.key.hasSuffix("|\(id)") }.map { $0.how }
  }

  private func next(after seconds: Int = 2) async {
    listen(seconds)
    player.playNext()
    await waitForStart()
  }

  /// The button: it restarts the song, or goes back if the song has just begun
  private func previous(after seconds: Int = 0) async {
    listen(seconds)
    player.playPreviousOrReplay()
    await waitForStart()
  }

  private func finish() async {
    listen(199)
    await finishSong()
    await waitForStart()
  }

  /// Heard to the end or skipped until this sound plays. Returns the skips.
  @discardableResult
  private func skip(until sound: Int) async -> Int {
    var count = 0
    while currentSound != sound, count < 30 {
      await next()
      count += 1
    }
    XCTAssertEqual(currentSound, sound)
    return count
  }

  private func check(_ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(activeIds.sorted(), inactiveIds.sorted(), note, file: file, line: line)
    XCTAssertEqual(Set(activeIds).count, activeIds.count, note, file: file, line: line)
  }

  /// Also in the place of a suggestion, if one of the few in the queue fits
  private func checkNextSongFits(
    _ note: String = "", file: StaticString = #filePath, line: UInt = #line
  ) {
    let next = upcoming[0]
    if next.hasPrefix("s"),
       !upcoming.contains(where: { $0.hasPrefix("s") && sound($0) == currentSound }) { return }
    XCTAssertEqual(sound(next), currentSound, note, file: file, line: line)
  }

  /// After a skip. `others`: the suggestions that were in the queue.
  private func checkSoundsDifferent(
    from skipped: Int, others: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    if currentId.hasPrefix("s"), !others.contains(where: { sound($0) != skipped }) { return }
    XCTAssertNotEqual(currentSound, skipped, file: file, line: line)
  }

  private func log(_ text: String) {
    print(
      "VIBE \(text.padding(toLength: 26, withPad: " ", startingAt: 0)) " +
        "\(currentSound) | " + upcoming.prefix(20).map { "\(sound($0))" }.joined()
    )
  }

  // MARK: The story

  func testStory_WithNothingButNextAndPrevious() async {
    for round in 0 ..< 10 {
      await startMagic()
      log("started")
      let wanted = (currentSound + 1) % 3
      while currentSound != wanted {
        await next()
        log("skipped")
      }
      listen(180)
      log("90% heard")
      checkNextSongFits("\(round)")
      XCTAssertGreaterThanOrEqual(count(wanted, in: upcoming.prefix(10)), 7, "\(round)")
      for _ in 0 ..< 4 {
        await finish()
        log("finished")
      }
      await skip(until: wanted)
      await finish()
      // five in a row, so that the vibe is settled
      while hows.suffix(6).dropLast()
        .contains(.skipped) || currentSound != wanted { await finish() }

      var others = upcoming.filter { $0.hasPrefix("s") }
      await next()
      log("one skip")
      checkSoundsDifferent(from: wanted, others: others)
      XCTAssertGreaterThanOrEqual(count(wanted, in: upcoming.prefix(10)), 6, "\(round)")
      XCTAssertFalse(vibe.isDiscovering)
      await next()
      log("two")
      XCTAssertFalse(vibe.isDiscovering)
      others = upcoming.filter { $0.hasPrefix("s") }
      await next()
      log("three")
      XCTAssertTrue(vibe.isDiscovering)
      checkSoundsDifferent(from: wanted, others: others)

      // with three groups, all are ruled out by now: what is heard counts anyway
      let new = currentSound
      await previous(after: 30)
      log("restarted")
      XCTAssertFalse(vibe.isDiscovering)
      checkNextSongFits("\(round)")
      XCTAssertGreaterThanOrEqual(count(new, in: upcoming.prefix(10)), 7, "\(round)")
      check()
    }
  }

  // MARK: Discovery

  func testDiscovery_90PercentReorderAtOnce_AndAreNoRealLike() async {
    await startMagic()
    let current = currentId
    let song = player.currentlyPlaying!.asSong!
    listen(179)
    let before = upcoming
    XCTAssertTrue(vibe.isDiscovering)
    listen(1)
    XCTAssertFalse(vibe.isDiscovering)
    XCTAssertNotEqual(upcoming, before)
    XCTAssertEqual(currentId, current)
    checkNextSongFits()
    XCTAssertGreaterThanOrEqual(count(currentSound, in: upcoming.prefix(10)), 7)
    XCTAssertEqual(hows, [.finished])
    checkNothingIsLiked([song])
    let fitting = upcoming[0]
    listen(19)
    await finishSong()
    XCTAssertEqual(currentId, fitting)
    check()
  }

  /// Once there is a vibe, the visible list is quiet
  func testLaterSongs_ChangeNothingBeforeTheirEnd() async {
    await startMagic()
    await finish()
    let before = upcoming
    listen(199)
    XCTAssertEqual(upcoming, before)
    await finishSong()
    XCTAssertEqual([currentId] + upcoming.prefix(3), Array(before.prefix(4)))
  }

  func testEachSkip_RulesOutAllSkippedSounds() async {
    for _ in 0 ..< 10 {
      await startMagic()
      var heard = Set([currentSound])
      for _ in 0 ..< 2 {
        await next()
        XCTAssertFalse(heard.contains(currentSound))
        heard.insert(currentSound)
        XCTAssertTrue(vibe.isDiscovering)
      }
      XCTAssertEqual(heard.count, 3)
    }
  }

  func testTapAndHeart_EndTheDiscovery() async {
    await startMagic()
    player.play(playerIndex: PlayerIndex(queueType: .next, index: 5))
    await waitForStart()
    XCTAssertFalse(vibe.isDiscovering)
    await startMagic()
    XCTAssertTrue(vibe.isDiscovering)
    pass(3)
    let reaction = player.reactions!.tapLike(player.reactions!.getTarget()!)!
    XCTAssertFalse(vibe.isDiscovering)
    player.reactions!.undo(reaction)
    XCTAssertTrue(vibe.isDiscovering)
  }

  func testSwitchedOn_WhatWasHeardBeforeDoesNotCount() async {
    player.playShuffled(context: PlayContext(name: "List", playables: groupSongs))
    await waitForStart()
    await finish()
    await finish()
    listen(50)
    suggestions.setOn(true)
    XCTAssertTrue(vibe.isDiscovering)
    XCTAssertEqual(vibe.session.plays.map { $0.steeringHow }, [.other, .other, .other])
    // the song that plays is the first of the discovery
    listen(130)
    XCTAssertFalse(vibe.isDiscovering)
    checkNextSongFits()
    // off and on again: anew
    await next()
    suggestions.setOn(false)
    XCTAssertFalse(vibe.isDiscovering, "plain shuffle")
    suggestions.setOn(true)
    XCTAssertTrue(vibe.isDiscovering)
    check()
  }

  func testRestartOfTheApp_GoesOnWithTheDiscovery() async {
    await startMagic()
    let first = currentSound
    await next()
    let second = currentSound
    listen(100)
    let order = activeIds
    reopen()
    groupSongs = groupSongs.map { library.getSong(for: account, id: $0.id)! }
    await sounds.load(for: account.info)
    XCTAssertEqual(activeIds, order)
    XCTAssertTrue(vibe.isDiscovering)
    player.play()
    await waitForStart()
    await next()
    XCTAssertFalse([first, second].contains(currentSound))
    listen(180)
    XCTAssertFalse(vibe.isDiscovering)
    reopen()
    await sounds.load(for: account.info)
    XCTAssertFalse(vibe.isDiscovering)
  }

  // MARK: Songs that are different

  func testSongWithoutSound_CantSetTheVibe() async {
    let extra = createGroups(["x"], 1)
    await startMagic()
    player.insertContextQueue(playables: extra)
    listen(120)
    player.playNext()
    await waitForStart()
    XCTAssertEqual(currentId, "x0")
    let before = upcoming
    listen(195)
    XCTAssertTrue(vibe.isDiscovering)
    XCTAssertEqual(upcoming, before)
    await finishSong()
    await waitForStart()
    XCTAssertTrue(vibe.isDiscovering)
    listen(180)
    XCTAssertFalse(vibe.isDiscovering)
  }

  /// Heard counts, not the position
  func testSeekingAhead_DoesNotEndTheDiscovery() async {
    await startMagic()
    listen(20)
    await seek(to: 150)
    listen(45)
    XCTAssertTrue(vibe.isDiscovering)
    await finishSong()
    XCTAssertTrue(vibe.isDiscovering)
  }

  func testSongWithoutLength_SetsTheVibeAtItsEnd() async {
    for song in groupSongs { song.remoteDuration = 0 }
    await startMagic()
    let heard = currentSound
    listen(100)
    XCTAssertTrue(vibe.isDiscovering)
    await finishSong()
    XCTAssertFalse(vibe.isDiscovering)
    XCTAssertEqual(currentSound, heard, "the very next one fits")
  }

  func testRepeatOne_TheSongSetsTheVibe_AndPlaysOn() async {
    await startMagic()
    player.setRepeatMode(.single)
    let current = currentId
    await finish()
    XCTAssertEqual(currentId, current)
    XCTAssertFalse(vibe.isDiscovering)
    checkNextSongFits()
    await next()
    XCTAssertNotEqual(currentSound, sound(current), "a skip right after that")
    check()
  }

  func testSongQueuedByHand_ComesFirst_AndCanSetTheVibe() async {
    await startMagic()
    let extra = groupSongs.first { upcoming.contains($0.id) && sound($0.id) != currentSound }!
    player.insertUserQueue(playables: [songs[0], extra])
    listen(180)
    XCTAssertFalse(vibe.isDiscovering)
    checkNextSongFits()
    listen(19)
    await finishSong()
    XCTAssertEqual(currentId, songs[0].id)
  }

  func testSongOfAnotherAccount_CantSetTheVibe() {
    let other = VibeSession.getKey(account: TestAccountInfo.create2(), id: "a1")
    let own = VibeSession.getKey(account: account.info, id: "a1")
    XCTAssertNotEqual(other, own)
    var session = VibeSession()
    session.didStart(id: "1", key: other, artists: [], title: "", isChosen: false)
    session.didStart(id: "2", key: own, artists: [], title: "", isChosen: false)
    session.didStart(
      id: "3", key: other, artists: [], title: "", isChosen: false, rewind: .wentBack
    )
    XCTAssertEqual(session.plays.map { $0.how }, [.other, .other, .liked])
    session.removeAccount(TestAccountInfo.create2())
    XCTAssertEqual(session.plays.map { $0.id }, ["2"])
  }

  // MARK: The preloaded song

  /// A preloaded song can't be replaced. So it is only chosen when the vibe is known.
  func testPreloading_WaitsForTheVibe() async {
    for duration in [200, 100, 80, 50] {
      for song in groupSongs + suggested { song.remoteDuration = duration }
      await startMagic()
      let end = duration * 9 / 10
      listen(end - 1)
      XCTAssertNil(backendPlayer.nextPlayablePreloadCB?(), "\(duration)")
      XCTAssertTrue(vibe.isDiscovering)
      listen(1)
      let next = backendPlayer.nextPlayablePreloadCB?()
      XCTAssertEqual(next?.id, upcoming[0], "\(duration)")
      XCTAssertEqual(next.map { sound($0.id) }, currentSound, "\(duration)")
    }
  }

  /// The player may ask before the clock of the song has moved on
  func testPreloading_KnowsTheVibeInTheSameSecond() async {
    await startMagic()
    listen(179)
    pass(1)
    stream.mockElapsedTime += 1
    let next = backendPlayer.nextPlayablePreloadCB?()
    XCTAssertEqual(next.map { sound($0.id) }, currentSound)
    XCTAssertFalse(vibe.isDiscovering)
  }

  /// A file on the device needs less time than a stream
  func testPreloading_WaitsInShortSongsToo_WithTheFileOnTheDevice() async {
    for song in groupSongs + suggested {
      song.remoteDuration = 30
      song.relFilePath = URL(string: "some/\(song.id)")
    }
    await startMagic()
    listen(1)
    XCTAssertNotNil(musicPlayer.getSongsToPrepare())
    listen(25)
    XCTAssertNil(backendPlayer.nextPlayablePreloadCB?())
    listen(1)
    XCTAssertEqual(backendPlayer.nextPlayablePreloadCB?().map { sound($0.id) }, currentSound)
  }

  func testPreloading_DoesNotWaitInVain() async {
    for song in groupSongs + suggested { song.remoteDuration = 30 }
    await startMagic()
    listen(21)
    XCTAssertNotNil(backendPlayer.nextPlayablePreloadCB?(), "too short to wait")
    for song in groupSongs + suggested { song.remoteDuration = 200 }
    await startMagic()
    await seek(to: 150)
    listen(41)
    XCTAssertNotNil(backendPlayer.nextPlayablePreloadCB?(), "can't become 90% anymore")
  }

  /// It is in the stream already. The one after it fits.
  func testPreloadedSongOfAShortSong_StaysTheNextOne() async {
    for song in groupSongs + suggested { song.remoteDuration = 30 }
    await startMagic()
    listen(21)
    await waitUntil("preloaded") { backendPlayer.nextPreloadedPlayable != nil }
    let next = upcoming[0]
    XCTAssertEqual(backendPlayer.nextPreloadedPlayable?.id, next)
    let heard = currentSound
    listen(7)
    XCTAssertFalse(vibe.isDiscovering)
    XCTAssertEqual(upcoming[0], next)
    XCTAssertEqual(sound(upcoming[1]), heard)
    await finishSong()
    XCTAssertEqual(currentId, next)
  }

  /// Rows must not move under a finger
  func testTouchedList_ChangesAsSoonAsItIsLetGo() async {
    await startMagic()
    var isTouched = true
    vibe.touchChecks["test"] = { isTouched }
    let before = upcoming
    listen(182)
    XCTAssertEqual(upcoming, before)
    isTouched = false
    listen(1)
    checkNextSongFits()
    // never let go: the song that plays next fits anyway
    vibe.touchChecks["test"] = { true }
    await startMagic()
    let heard = currentSound
    listen(199)
    await finishSong()
    XCTAssertEqual(currentSound, heard)
  }

  // MARK: Loading both possible next songs

  private var forecast: [String]? { musicPlayer.getSongsToPrepare()?.map { $0.id } }
  private var requested: [String] { downloads.downloadables.map { ($0 as! AbstractPlayable).id } }

  /// The start of a song is announced before the queue has reacted to it
  private func settle() async {
    for _ in 0 ..< 5 { await Task.yield() }
  }

  func testForecast_IsWhatComes_AndChangesNothing() async {
    for round in 0 ..< 24 {
      await startMagic()
      for _ in 0 ..< round % 4 { await next() }
      let before = (activeIds, hows, events.count)
      listen(5)
      let songs = forecast
      XCTAssertEqual(songs?.count, 2)
      XCTAssertEqual(activeIds, before.0)
      XCTAssertEqual(hows, before.1)
      XCTAssertEqual(events.count, before.2)
      switch round / 4 % 3 {
      case 0:
        player.playNext()
        XCTAssertEqual(currentId, songs?[0], "\(round)")
        await waitForStart()
      case 1:
        listen(175)
        XCTAssertEqual(upcoming[0], songs?[1], "\(round)")
        XCTAssertNil(forecast, "the queue knows it now")
      default:
        // in the second half, "Next" is no skip
        listen(110)
        let later = forecast
        XCTAssertEqual(later, [songs![1]], "not a third song")
        let first = upcoming[0]
        player.playNext()
        XCTAssertEqual(currentId, first)
        await waitForStart()
      }
    }
  }

  func testForecast_FollowsEveryChange() async {
    await startMagic()
    listen(5)
    let first = forecast!
    // removed
    for id in Set(first) {
      let index = upcoming.firstIndex(of: id)!
      player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
    }
    let second = forecast!
    XCTAssertTrue(Set(first).isDisjoint(with: second))
    // put in by hand: comes in any case
    player.insertContextQueue(playables: [songs[0]])
    XCTAssertEqual(forecast, [songs[0].id, songs[0].id])
    player.insertUserQueue(playables: [songs[1]])
    XCTAssertEqual(forecast, [songs[1].id])
    player.clearUserQueue()
    player.removePlayable(at: PlayerIndex(queueType: .next, index: 0))
    XCTAssertEqual(forecast, second)
    // a skip of before is taken back or the song is repeated
    player.setRepeatMode(.single)
    XCTAssertEqual(forecast, [second[0]])
    player.setRepeatMode(.off)
    // the suggestions are gone
    suggestions.setOn(false)
    XCTAssertNil(forecast)
    suggestions.setOn(true)
    XCTAssertNotNil(forecast)
    pass(3)
    let like = player.reactions!.tapLike(player.reactions!.getTarget()!)!
    XCTAssertNil(forecast)
    player.reactions!.undo(like)
    XCTAssertNotNil(forecast)
    await previous(after: 20)
    XCTAssertNil(forecast)
  }

  func testLoading_BothSongsEarly_OneAfterTheOther() async {
    await startMagic()
    await settle()
    let songs = forecast!
    XCTAssertEqual(requested, [songs[0]], "not the next three of the queue")
    listen(5)
    XCTAssertEqual(requested, [songs[0]], "it gets the whole connection")
    library.getSong(for: account, id: songs[0])!.relFilePath = URL(string: "some/file")
    listen(1)
    XCTAssertEqual(requested, songs)
    listen(150)
    XCTAssertEqual(requested, songs, "never a third one, also where Next is no skip anymore")
    listen(25)
    XCTAssertTrue(requested.contains(upcoming[0]), "loads at once when it is clear")
    XCTAssertEqual(upcoming[0], songs[1])
  }

  func testLoading_DoesNotWaitForeverForTheFirst() async {
    await startMagic()
    await settle()
    let songs = forecast!
    listen(16)
    XCTAssertEqual(requested, songs)
  }

  func testLoading_RespectsTheSettingAndTheConnection() async {
    player.isAutoCachePlayedItems = false
    await startMagic()
    await settle()
    listen(185)
    XCTAssertEqual(requested, [])
    player.isAutoCachePlayedItems = true
    isListOnline = false
    await startMagic()
    await settle()
    listen(100)
    XCTAssertEqual(requested, [])
  }

  /// With a vibe, and in a plain shuffle, it is as before
  func testLoading_TheNextThree_OnceThereIsAVibe() async {
    await startMagic()
    await finish()
    await settle()
    // some can have been asked for before
    XCTAssertTrue(Set(upcoming.prefix(3)).isSubset(of: requested))
    let before = upcoming.prefix(3)
    downloads.downloadables.removeAll()
    await previous(after: 20)
    await settle()
    XCTAssertEqual(
      Set(requested), Set(upcoming.prefix(3)).subtracting(before), "what the new order needs, once"
    )
    XCTAssertEqual(requested.count, Set(requested).count)
    downloads.downloadables.removeAll()
    player.playShuffled(context: PlayContext(name: "List", playables: groupSongs))
    await waitForStart()
    await settle()
    XCTAssertEqual(requested, Array(upcoming.prefix(3)))
  }

  /// One full listen is enough to make a suggestion an ordinary song
  func testSuggestionThatIsKept_DisturbsNothing() async {
    await startMagic()
    while !currentId.hasPrefix("s") { await next(after: 120) }
    let kept = currentId
    await finish()
    let order = upcoming
    let playing = currentId
    let record = hows
    let marks = queue.getAllNextQueueItems().map { suggestions.getMark(of: $0) != nil }
    let playlist = library.getPlaylist(for: account, id: "p1")!
    let index = playlist.playables.firstIndex { $0.id == kept }!
    playlist.remove(at: index)
    library.saveContext()
    suggestions.didSourceChange()
    XCTAssertEqual(upcoming, order)
    XCTAssertEqual(currentId, playing)
    XCTAssertEqual(hows, record)
    XCTAssertEqual(
      queue.getAllNextQueueItems().map { suggestions.getMark(of: $0) != nil }, marks
    )
    XCTAssertFalse(vibe.isDiscovering)
    check()
    await next()
    await previous(after: 2)
    await finish()
    check()
  }

  // MARK: Previous

  private func checkNothingIsLiked(
    _ songs: [Song], file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(songs.allSatisfy { !$0.isFavorite }, file: file, line: line)
    XCTAssertEqual(sentFavorites, [], file: file, line: line)
    XCTAssertTrue(
      events.allSatisfy { $0.type == .play && $0.taps == nil }, file: file, line: line
    )
  }

  func testRestart_CountsAtOnce_AndIsNoRealLike() async {
    await startMagic()
    let current = currentId
    await previous(after: 30)
    XCTAssertEqual(currentId, current)
    XCTAssertEqual(stream.mockElapsedTime, 0)
    XCTAssertEqual(hows, [.other, .liked])
    XCTAssertFalse(vibe.isDiscovering)
    checkNextSongFits()
    checkNothingIsLiked([player.currentlyPlaying!.asSong!])
    XCTAssertEqual(events.map { $0.ended }, [.previous], "as before")
    check()
  }

  func testRestart_ManyTimes_CountsOnce() async {
    await startMagic()
    for _ in 0 ..< 5 { await previous(after: 30) }
    XCTAssertEqual(hows, [.other, .other, .other, .other, .other, .liked])
  }

  func testGoingBack_CountsForThatSong_AndTakesItsSkipBack() async {
    await startMagic()
    let first = currentId
    await next()
    let second = currentId
    XCTAssertEqual(hows, [.skipped, .other])
    await previous(after: 3)
    XCTAssertEqual(currentId, first)
    XCTAssertEqual(how(first), [.other, .liked])
    XCTAssertEqual(how(second), [.other])
    checkNextSongFits()
    checkNothingIsLiked(groupSongs)
    XCTAssertEqual(events.map { $0.ended }, [.next, .previous])
    check()
  }

  func testLeftSong_IsOther_EvenIfItWasTapped() async {
    await startMagic()
    player.play(playerIndex: PlayerIndex(queueType: .next, index: 3))
    await waitForStart()
    let tapped = currentId
    XCTAssertEqual(how(tapped), [.chosen])
    await previous(after: 3)
    XCTAssertEqual(how(tapped), [.other])
  }

  /// The first press restarts the song, the second one goes back
  func testPressingTwice_TheRestartLeavesNoMark() async {
    await startMagic()
    let first = currentId
    await next()
    let second = currentId
    await previous(after: 60)
    XCTAssertEqual(how(second), [.other, .liked])
    await previous(after: 1)
    XCTAssertEqual(currentId, first)
    XCTAssertEqual(how(second), [.other, .other])
    XCTAssertEqual(how(first), [.other, .liked])
  }

  func testWalkingBack_OnlyTheSongWhereTheUserStaysCounts() async {
    await startMagic()
    var walked = [currentId]
    for _ in 0 ..< 3 {
      await next()
      walked.append(currentId)
    }
    XCTAssertEqual(hows, [.skipped, .skipped, .skipped, .other])
    for _ in 0 ..< 3 { await previous(after: 1) }
    XCTAssertEqual(currentId, walked[0])
    // the skips of those in between are as they were
    XCTAssertEqual(how(walked[0]), [.other, .liked])
    XCTAssertEqual(how(walked[1]), [.skipped, .other])
    XCTAssertEqual(how(walked[2]), [.skipped, .other])
    XCTAssertEqual(how(walked[3]), [.other])
  }

  func testSkipAfterPrevious_BeatsIt_ButNotARealHeart() async {
    await startMagic()
    let first = currentId
    await previous(after: 30)
    await next()
    XCTAssertEqual(how(first), [.other, .skipped])
    XCTAssertTrue(vibe.isDiscovering)
    XCTAssertNotEqual(currentSound, sound(first))

    await startMagic()
    let loved = currentId
    await previous(after: 30)
    pass(3)
    _ = player.reactions!.like(player.currentlyPlaying!.asSong!)
    await next()
    XCTAssertEqual(how(loved), [.other, .liked])
  }

  func testHeardAfterPrevious_IsStillOneHeart() async {
    await startMagic()
    await previous(after: 30)
    await finish()
    XCTAssertEqual(hows, [.other, .liked, .other])
  }

  func testSliderAndTenSecondsBack_DoNotCount() async {
    await startMagic()
    let order = upcoming
    listen(60)
    await seek(to: 0)
    listen(8)
    player.skipBackward(interval: player.skipBackwardMusicInterval)
    listen(5)
    XCTAssertEqual(hows, [.other])
    XCTAssertEqual(upcoming, order)
  }

  /// A shortcut can run by itself, and a retry or the press in the morning says nothing
  func testPrevious_ThatIsNoOpinion() async {
    await startMagic()
    listen(30)
    player.from(.siri).playPreviousOrReplay()
    await waitForStart()
    XCTAssertEqual(hows, [.other, .other])

    await startMagic()
    listen(30)
    player.pauseBySleepTimer()
    await previous()
    XCTAssertEqual(hows, [.other, .other])

    await startMagic()
    listen(30)
    reporter.didFail()
    player.playPreviousOrReplay()
    await waitForStart()
    XCTAssertEqual(hows, [.other, .other])
  }

  /// There is no song before the first one. The last of the list has not been heard yet.
  func testPrevious_AtTheFirstSong() async {
    await startMagic()
    let first = currentId
    await previous(after: 2)
    XCTAssertEqual(currentId, first)
    XCTAssertEqual(hows, [.other, .liked])
    player.setRepeatMode(.all)
    await previous(after: 2)
    XCTAssertNotEqual(currentId, first)
    XCTAssertEqual(hows, [.other, .other, .other])
  }

  /// In a plain shuffle nothing moves
  func testPrevious_InAPlainShuffle() async {
    player.playShuffled(context: PlayContext(name: "List", playables: groupSongs))
    await waitForStart()
    let order = activeIds
    await next()
    await previous(after: 30)
    await previous(after: 1)
    await finish()
    XCTAssertEqual(activeIds, order)
  }

  // MARK: Lock screen, headphones and car

  /// An own command center: the one of the process belongs to the app around the tests
  private func createRemote() throws -> MPRemoteCommandCenter {
    typealias Initialize = @convention(c) (NSObject, Selector, NSString) -> Unmanaged<AnyObject>?
    let initialize = NSSelectorFromString("initWithPlayerID:")
    let type: AnyObject = MPRemoteCommandCenter.self
    let object = try XCTUnwrap(
      type.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject
    )
    let center = try XCTUnwrap(
      unsafeBitCast(object.method(for: initialize), to: Initialize.self)(
        object, initialize, UUID().uuidString as NSString
      )?.takeUnretainedValue() as? MPRemoteCommandCenter
    )
    XCTAssertFalse(center === MPRemoteCommandCenter.shared())
    let handler = RemoteCommandCenterHandler(
      musicPlayer: player, backendAudioPlayer: backendPlayer, remoteCommandCenter: center
    )
    handler.configureRemoteCommands()
    Self.remotes.append(center)
    return center
  }

  /// What iOS does when a button is pressed
  private func send(
    _ command: MPRemoteCommand, seekType: MPSeekCommandEventType? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    typealias Create = @convention(c) (NSObject, Selector) -> Unmanaged<AnyObject>?
    typealias CreateSeek = @convention(c) (NSObject, Selector, UInt) -> Unmanaged<AnyObject>?
    typealias Done = @convention(block) (Int) -> ()
    typealias Invoke = @convention(c) (NSObject, Selector, AnyObject, Done?) -> ()
    let create = NSSelectorFromString(
      seekType == nil ? "newCommandEvent" :
        "newSeekCommandEventWithType:"
    )
    let invoke = NSSelectorFromString("invokeCommandWithEvent:completion:")
    guard command.responds(to: create), command.responds(to: invoke) else {
      throw XCTSkip("\(type(of: command)) can't \(create) or \(invoke)")
    }
    let implementation = command.method(for: create)
    let created = if let seekType {
      unsafeBitCast(implementation, to: CreateSeek.self)(command, create, seekType.rawValue)
    } else {
      unsafeBitCast(implementation, to: Create.self)(command, create)
    }
    // one of them stays in memory at worst
    let event = try XCTUnwrap(created, "\(command)", file: file, line: line).takeUnretainedValue()
    let isDone = Counter()
    unsafeBitCast(command.method(for: invoke), to: Invoke.self)(command, invoke, event) { _ in
      isDone.add()
    }
    await waitUntil("command", file: file, line: line) { isDone.value > 0 }
    await waitForStart(file: file, line: line)
  }

  /// The same presses give the same record, whatever they come from
  func testRemoteCommands_DoTheSameAsTheApp() async throws {
    for isRemote in [false, true] {
      let center = try createRemote()
      func press(_ command: MPRemoteCommand, _ action: () -> ()) async throws {
        if isRemote { try await send(command) } else { action() }
        await waitForStart()
      }
      func pressNext(after seconds: Int) async throws {
        listen(seconds)
        try await press(center.nextTrackCommand) { player.playNext() }
      }
      func pressPrevious(after seconds: Int) async throws {
        listen(seconds)
        try await press(center.previousTrackCommand) { player.playPreviousOrReplay() }
      }
      let note = isRemote ? "remote" : "app"
      await startMagic()
      let first = currentId
      try await pressNext(after: 3)
      XCTAssertEqual(hows, [.skipped, .other], note)
      XCTAssertNotEqual(currentSound, sound(first), note)
      let second = currentId
      try await pressPrevious(after: 30)
      XCTAssertEqual(currentId, second, note)
      XCTAssertEqual(hows, [.skipped, .other, .liked], note)
      checkNextSongFits(note)
      try await pressPrevious(after: 1)
      XCTAssertEqual(currentId, first, note)
      XCTAssertEqual(hows, [.other, .other, .other, .liked], note)
      checkNextSongFits(note)
      try await pressNext(after: 2)
      XCTAssertEqual(hows, [.other, .other, .other, .skipped, .other], note)
      XCTAssertTrue(vibe.isDiscovering, note)
      checkNothingIsLiked(groupSongs)
    }
  }

  /// Some cars and headphones seek while a button is held
  func testRemoteSeeking_IsNoPress() async throws {
    let center = try createRemote()
    await startMagic()
    listen(30)
    let order = upcoming
    let current = currentId
    for command in [center.seekBackwardCommand, center.seekForwardCommand] {
      for type in [MPSeekCommandEventType.beginSeeking, .endSeeking] {
        try await send(command, seekType: type)
      }
    }
    XCTAssertEqual(currentId, current)
    XCTAssertEqual(hows, [.other])
    XCTAssertEqual(upcoming, order)
    XCTAssertEqual(stream.mockElapsedTime, 30)
    XCTAssertTrue(events.isEmpty)
  }

  // MARK: Everything at random

  func testRandomSequences_1() async { await playAtRandom(0 ..< 30) }
  func testRandomSequences_2() async { await playAtRandom(30 ..< 60) }
  func testRandomSequences_3() async { await playAtRandom(60 ..< 90) }
  func testRandomSequences_4() async { await playAtRandom(90 ..< 120) }

  private func playAtRandom(_ rounds: Range<Int>) async {
    for round in rounds {
      generator = TestGenerator(state: UInt64(round))
      await startMagic(Array(groupSongs.shuffled(using: &generator).prefix(45)))
      var members = Set(activeIds.filter { !$0.hasPrefix("s") })
      var log = ""
      for _ in 0 ..< 14 {
        let action = Int.random(in: 0 ..< 12, using: &generator)
        log += "\(action) "
        let current = currentId
        let places = upcoming.indices.filter { upcoming[$0].hasPrefix("s") }
        switch action {
        case 0, 1, 2:
          listen(Int.random(in: 1 ..< 130, using: &generator))
          let expected = forecast.flatMap { $0.count == 2 ? $0[0] : upcoming[0] }
          player.playNext()
          if let expected { XCTAssertEqual(currentId, expected, "\(round): \(log)") }
          await waitForStart()
        case 3:
          listen(20)
          let expected = forecast?.last
          listen(165)
          if let expected { XCTAssertEqual(upcoming.first, expected, "\(round): \(log)") }
          listen(14)
          await finishSong()
          await waitForStart()
        case 4:
          listen(185)
          XCTAssertEqual(currentId, current, log)
          XCTAssertEqual(upcoming.indices.filter { upcoming[$0].hasPrefix("s") }, places, log)
        case 5:
          await previous(after: 30)
          XCTAssertEqual(currentId, current, log)
          // like any start, it fills up the suggestions
          XCTAssertGreaterThanOrEqual(upcoming.count { $0.hasPrefix("s") }, places.count, log)
        case 6: await previous(after: 2)
        case 7:
          await previous(after: 30)
          await previous(after: 1)
        case 8:
          pass(3)
          _ = player.reactions?.tapLike(player.reactions!.getTarget()!)
          XCTAssertEqual(currentId, current, log)
        case 9:
          if Bool.random(using: &generator) {
            guard let index = upcoming.firstIndex(where: { !$0.hasPrefix("s") }) else { continue }
            members.remove(upcoming[index])
            player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
          } else {
            let id = songs.randomElement(using: &generator)!.id
            guard !activeIds.contains(id) else { continue }
            player.insertContextQueue(playables: [library.getSong(for: account, id: id)!])
            members.insert(id)
            XCTAssertEqual(upcoming.first, id, log)
          }
          XCTAssertEqual(currentId, current, log)
        case 10:
          suggestions.setOn(!suggestions.isOn)
          XCTAssertEqual(currentId, current, log)
        default:
          reopen()
          groupSongs = groupSongs.map { library.getSong(for: account, id: $0.id)! }
          await sounds.load(for: account.info)
          XCTAssertEqual(currentId, current, log)
          player.play()
          await waitForStart()
          XCTAssertEqual(currentId, current, log)
        }
        check("\(round): \(log)")
        XCTAssertEqual(
          Set(activeIds.filter { !$0.hasPrefix("s") }), members, "\(round): \(log)"
        )
        XCTAssertLessThanOrEqual(
          vibe.session.plays.count { $0.isRewound == true && $0.end == nil }, 1
        )
      }
    }
  }
}
