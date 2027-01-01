//
//  DJSetPlayerTest.swift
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
import XCTest

// MARK: - DJSetPlayerTest

/// Sets in the real player: what comes up by chance, its buttons, and what happens after a set
@MainActor
final class DJSetPlayerTest: ListeningPlayerTestCase {
  private var sets: DJSets!
  private var mix: Song!

  override func setUp() async throws {
    try await super.setUp()
    (songs + suggested).forEach { $0.size = 1000 }
    makeSet(songs[3])
    makeSet(songs[7])
    songs[7].isFavorite = true
    mix = songs[3]
    library.saveContext()
  }

  override func tearDown() async throws {
    sets = nil
    NotSongStore.shared.delete(account.info)
    try await super.tearDown()
  }

  override func open() {
    super.open()
    let sets = DJSets(
      library: library, folder: folder, getServerCB: { _ in nil }, isOnlineCB: { false },
      getAccountsCB: { [] }
    )
    sets.connect(to: player) { [unowned self] in backendPlayer.seek(toSecond: $0) }
    player.onSeek = { [weak sets] in sets?.didSeek(to: $0) }
    self.sets = sets
  }

  private func makeSet(_ song: Song) {
    let genre = library.getGenre(for: account, name: DJSet.genreName) ?? {
      let genre = library.createGenre(account: account)
      genre.name = DJSet.genreName
      return genre
    }()
    song.genre = genre
    song.remoteDuration = 3600
  }

  private var place: Double? { sets.places.getPlace(of: mix)?.position }

  // MARK: By chance

  func testShuffles_LeaveSetsOut_AlsoWithAHeart() async {
    NotSongStore.shared.setIds(["f9"], for: account.info)
    let out = Set([songs[3], songs[7], songs[9]])
    XCTAssertTrue(out.isDisjoint(with: player.withoutSuggestions(songs)))
    XCTAssertEqual(player.withoutSuggestions([songs[7]]), [], "a few are checked one by one")
    player.playShuffled(context: PlayContext(name: "List", playables: songs))
    await waitForStart()
    let queued = Set(
      ([player.currentlyPlaying].compactMap { $0 } + player.getAllNextQueueItems())
        .compactMap { $0.asSong }
    )
    XCTAssertEqual(queued, Set(songs).subtracting(out))
  }

  func testShuffleOfSetsOnly_PlaysThem() async {
    player.playShuffled(context: PlayContext(name: "Sets", playables: [songs[3], songs[7]]))
    await waitForStart()
    XCTAssertEqual(player.currentlyPlaying?.isDJSet, true)
    XCTAssertEqual(player.nextQueueCount, 1)
  }

  func testInOrder_SetsKeepTheirPlace_UntilItIsShuffled() async {
    await start()
    XCTAssertEqual(player.getAllNextQueueItems().filter { $0.isDJSet }.count, 2)
    player.toggleShuffle()
    XCTAssertEqual(player.getAllNextQueueItems().filter { $0.isDJSet }.count, 0)
  }

  func testRandomSongs() {
    NotSongStore.shared.setIds(["f9"], for: account.info)
    let ids = Set(library.getRandomSongs(for: account, count: 100, onlyCached: false).map { $0.id })
    XCTAssertEqual(ids.count, songs.count + suggested.count - 3)
    XCTAssertTrue(ids.isDisjoint(with: ["f3", "f7", "f9"]))
  }

  // MARK: Going on

  func testNext_LeavesTheSet_AndComingBackGoesOn() async {
    await start(at: 3)
    listen(200)
    await seek(to: 2000)
    listen(20)
    player.playNext()
    await waitUntil("next") { player.currentlyPlaying == songs[4] && backendPlayer.canBeContinued }
    XCTAssertEqual(place ?? 0, 2020, accuracy: 2)
    listen(2)
    player.playPreviousOrReplay()
    await waitUntil("back") { player.currentlyPlaying == mix && backendPlayer.canBeContinued }
    await waitUntil("where it was") { abs(player.elapsedTime - 2020) < 3 }
    listen(30)
    player.pause()
    XCTAssertEqual(place ?? 0, 2050, accuracy: 3)
  }

  func testAfterARestartOfTheApp() async {
    await start([mix])
    await seek(to: 1500)
    listen(20)
    player.pause()
    reopen()
    mix = songs[3]
    await start([mix])
    await waitUntil("where it was") { abs(player.elapsedTime - 1520) < 3 }
  }

  func testPrevious_RestartsTheSet_AndThePlaceIsNotLost() async {
    await start([mix])
    await seek(to: 2000)
    listen(20)
    player.playPreviousOrReplay()
    await waitUntil("restarted") { player.elapsedTime < 1 }
    listen(3)
    XCTAssertEqual(player.elapsedTime, 3, accuracy: 1)
    XCTAssertEqual(sets.lostPlace ?? 0, 2020, accuracy: 2)
    sets.returnToLostPlace()
    await waitUntil("back") { player.elapsedTime > 1000 }
    XCTAssertEqual(player.elapsedTime, 2020, accuracy: 2)
    XCTAssertNil(sets.lostPlace)
    listen(5)
    XCTAssertEqual(player.currentlyPlaying, mix)
  }

  func testAJumpToTheBeginning_IsMeant() async {
    await start([mix])
    await seek(to: 2000)
    listen(20)
    await seek(to: 0)
    listen(20)
    XCTAssertNil(sets.lostPlace)
    player.pause()
    XCTAssertEqual(place ?? 0, 20, accuracy: 2)
  }

  // MARK: A tap on a track

  private func leaveSet(at position: Double) async {
    await start([mix])
    await seek(to: position)
    listen(20)
    await start([songs[0]])
    await waitUntil("left") { player.currentlyPlaying == songs[0] }
    XCTAssertEqual(place ?? 0, position + 20, accuracy: 2)
  }

  private func checkStart(at position: Double) async {
    sets.play(mix, from: position)
    await waitUntil("set") { player.currentlyPlaying == mix && backendPlayer.canBeContinued }
    await waitUntil("track") { abs(player.elapsedTime - position) < 2 }
    listen(5)
    XCTAssertEqual(player.elapsedTime, position + 5, accuracy: 2)
  }

  func testATrackInTheTail_StartsThere() async {
    await leaveSet(at: 2000)
    await checkStart(at: 3550)
    XCTAssertTrue(player.isPlaying)
  }

  func testATrackInTheFirstSeconds_DoesNotGoToTheOldPlace() async {
    for position in [0.0, 6.0] {
      await leaveSet(at: 2000)
      await checkStart(at: position)
      listen(20)
      player.pause()
      XCTAssertEqual(place ?? 0, position + 25, accuracy: 2)
    }
  }

  func testATrack_AfterARestartOfTheApp() async {
    await start([mix])
    await seek(to: 1500)
    listen(20)
    player.pause()
    reopen()
    mix = songs[3]
    XCTAssertEqual(player.currentlyPlaying, mix, "still there, but not started")
    await checkStart(at: 300)
  }

  func testATrack_CountsOnlyOnce() async {
    await leaveSet(at: 2000)
    await checkStart(at: 300)
    await start([songs[0]])
    await start([mix])
    await waitUntil("where it was") { abs(player.elapsedTime - 305) < 3 }
  }

  // MARK: The end

  func testNextWithNothingQueued_LetsTheSetPlayOn() async {
    storage.settings.user.isAutoplayEnabled = true
    await start([mix])
    listen(100)
    player.playNext()
    listen(5)
    XCTAssertEqual(player.currentlyPlaying, mix)
    XCTAssertTrue(player.isPlaying)
    XCTAssertEqual(player.elapsedTime, 105, accuracy: 1)
  }

  func testAfterASet_NothingPlaysByItself() async {
    storage.settings.user.isAutoplayEnabled = true
    await start([mix])
    await seek(to: 3570)
    listen(30)
    await finishSong()
    await waitUntil("end") { !player.isPlaying }
    XCTAssertEqual(player.nextQueueCount, 0)
    XCTAssertEqual(sets.places.getPlace(of: mix)?.isFinished, true)
    await start([mix])
    listen(3)
    XCTAssertEqual(player.elapsedTime, 3, accuracy: 1, "from the beginning")
  }

  func testAfterASet_ComesWhatIsQueued() async {
    await start([mix])
    player.appendUserQueue(playables: [songs[0]])
    await seek(to: 3570)
    listen(30)
    await finishSong()
    await waitUntil("queued") { player.currentlyPlaying == songs[0] }
  }

  // MARK: Buttons and reports

  func testJumps_DependOnWhatIsPlaying() async {
    songs[1].remoteDuration = 299
    songs[2].remoteDuration = 300
    for (index, isLong, seconds) in [(1, false, 10.0), (2, true, 10.0), (3, true, 30.0)] {
      await start(at: index)
      XCTAssertEqual(player.isLongTrackPlaying, isLong, "\(index)")
      XCTAssertEqual(player.skipForwardMusicInterval, seconds)
      XCTAssertEqual(player.skipBackwardMusicInterval, seconds)
    }
  }

  func testReports_SayWhatItWas() throws {
    NotSongStore.shared.setIds(["f9"], for: account.info)
    func kind(_ song: Song) throws -> String? {
      let data = try JSONEncoder().encode(
        ListeningEvent(.play, at: now, song: ListeningSong(song), play: nil)
      )
      let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      XCTAssertNil((event["song"] as? [String: Any])?["kind"])
      return event["kind"] as? String
    }
    XCTAssertNil(try kind(songs[0]))
    XCTAssertEqual(try kind(mix), "set")
    XCTAssertEqual(try kind(songs[9]), "other")
  }

  func testAHeartWorks_AThumbsDownDoesNot() async throws {
    await start([mix, songs[0]])
    listen(20)
    let reactions = try XCTUnwrap(player.reactions)
    let target = try XCTUnwrap(reactions.getTarget())
    XCTAssertNil(reactions.tapDislike(target))
    XCTAssertEqual(player.currentlyPlaying, mix)
    XCTAssertNotNil(reactions.tapLike(target))
    XCTAssertTrue(mix.isFavorite)
  }
}
