//
//  DJSetResumerTest.swift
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

// MARK: - DJSetPlaceTest

@MainActor
final class DJSetPlaceTest: DJSetTestCase {
  private var folder: URL!
  private var time = 1000.0
  private var store: DJSetPlaceStore!
  private var info: AccountInfo { account.info }

  override func setUp() async throws {
    try await super.setUp()
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    reopen()
  }

  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  private func reopen() {
    store = DJSetPlaceStore(folder: folder) { [unowned self] in Date(timeIntervalSince1970: time) }
  }

  private func place(_ position: Double, of duration: Double = 3600) -> DJSetPlace {
    DJSetPlace(position: position, duration: duration, changedAt: Date())
  }

  func testStartAndEnd() {
    XCTAssertFalse(place(9).isStarted)
    XCTAssertTrue(place(11).isStarted)
    XCTAssertEqual(place(1800).progress, 0.5)
    XCTAssertEqual(place(1800).remaining, 1800)
    XCTAssertTrue(place(3479).isStarted)
    let end = place(3481)
    XCTAssertTrue(end.isFinished)
    XCTAssertFalse(end.isStarted, "starts from the beginning next time")
    XCTAssertEqual(end.progress, 1)
    XCTAssertTrue(place(1130, of: 1200).isStarted, "a short set has a shorter end")
    XCTAssertFalse(place(.nan).isStarted)
    XCTAssertTrue(place(500, of: 0).isStarted, "unknown length")
  }

  func testPlaces_SurviveARestart() {
    store.setPlace(id: "a", position: 700, duration: 3600, for: info)
    reopen()
    XCTAssertEqual(store.getPlace(id: "a", for: info)?.position, 700)
    XCTAssertEqual(store.getUnsent(for: info).count, 1)
    XCTAssertNil(store.getPlace(id: "a", for: TestAccountInfo.create2()))
    store.delete(info)
    reopen()
    XCTAssertNil(store.getPlace(id: "a", for: info))
  }

  func testADamagedFile_IsNoDisaster() throws {
    store.setPlace(id: "a", position: 700, duration: 3600, for: info)
    let file = folder.appendingPathComponent(info.ident).appendingPathComponent("set-places.json")
    try Data("no".utf8).write(to: file)
    reopen()
    XCTAssertNil(store.getPlace(id: "a", for: info))
    store.setPlace(id: "a", position: 800, duration: 3600, for: info)
    reopen()
    XCTAssertEqual(store.getPlace(id: "a", for: info)?.position, 800)
  }

  func testWhatChangesWhileSending_StaysUnsent() {
    store.setPlace(id: "a", position: 700, duration: 3600, for: info)
    let sent = store.getUnsent(for: info)["a"]!
    time += 5
    store.setPlace(id: "a", position: 705, duration: 3600, for: info)
    store.didSend(sent, id: "a", for: info)
    XCTAssertEqual(store.getUnsent(for: info)["a"]?.position, 705)
    store.didSend(store.getUnsent(for: info)["a"]!, id: "a", for: info)
    XCTAssertTrue(store.getUnsent(for: info).isEmpty)
    store.setPlace(id: "a", position: 705, duration: 3600, for: info)
    XCTAssertTrue(store.getUnsent(for: info).isEmpty, "the same place is no news")
  }

  private func merge(_ id: String, _ position: Double, at time: Double) {
    store.merge(
      [DJSetBookmark(
        songId: id, position: position, changedAt: Date(timeIntervalSince1970: time)
      )],
      durations: ["a": 3600, "b": 3600], for: info
    )
  }

  func testTheNewerPlaceWins() {
    store.setPlace(id: "a", position: 700, duration: 3600, for: info)
    merge("a", 300, at: 900)
    XCTAssertEqual(store.getPlace(id: "a", for: info)?.position, 700)
    merge("a", 1300, at: 1100)
    XCTAssertEqual(store.getPlace(id: "a", for: info)?.position, 1300)
    XCTAssertTrue(store.getUnsent(for: info).isEmpty)
    merge("b", 50, at: 1)
    XCTAssertEqual(store.getPlace(id: "b", for: info)?.position, 50, "a new phone")
    merge("song", 50, at: 1)
    XCTAssertNil(store.getPlace(id: "song", for: info), "not a set")
  }

  func testAFinishedSet_DoesNotComeBackFromAnOldBookmark() {
    merge("a", 1300, at: 900)
    store.setPlace(id: "a", position: 3590, duration: 3600, for: info)
    merge("a", 1300, at: 900)
    XCTAssertEqual(store.getPlace(id: "a", for: info)?.isFinished, true)
  }
}

// MARK: - DJSetResumerTest

@MainActor
final class DJSetResumerTest: DJSetTestCase {
  private var folder: URL!
  private var store: DJSetPlaceStore!
  private var resumer: DJSetResumer!
  private var current: Song?
  private var position = 0.0
  private var clock = 0.0
  private var seeks = [Double]()
  private var sendCount = 0
  /// The player needs a moment for a jump
  private var isSeekSlow = false
  private var mix: Song!
  private var other: Song!

  override func setUp() async throws {
    try await super.setUp()
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    mix = song("mix", "DJ Set", minutes: 60)
    other = song("other")
    reopen()
  }

  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  private func reopen() {
    current = nil
    store = DJSetPlaceStore(folder: folder)
    resumer = DJSetResumer(
      store: store,
      player: .init(
        getCurrent: { [unowned self] in current },
        getElapsedTime: { [unowned self] in position },
        seek: { [unowned self] in
          seeks.append($0)
          if !isSeekSlow { position = $0 }
        }
      ),
      uptime: { [unowned self] in clock },
      sendCB: { [unowned self] _ in sendCount += 1 }
    )
  }

  private func start(_ song: Song) {
    current = song
    position = 0
    resumer.didStartPlayingFromBeginning()
  }

  private func listen(_ seconds: Int) {
    for _ in 0 ..< seconds {
      clock += 1
      position += 1
      resumer.didElapsedTimeChange()
    }
  }

  private var saved: Double? { store.getPlace(of: mix)?.position }

  func testASetGoesOn_AfterOtherSongs() {
    start(mix)
    XCTAssertEqual(seeks, [])
    listen(100)
    start(other)
    XCTAssertEqual(saved, 100)
    listen(50)
    XCTAssertEqual(seeks, [], "songs start from the beginning")
    start(mix)
    XCTAssertEqual(seeks, [100])
    listen(20)
    resumer.didStopPlaying()
    XCTAssertEqual(saved, 120)
  }

  func testTheAppIsKilled_AtMost15SecondsAreLost() {
    start(mix)
    listen(100)
    reopen()
    XCTAssertGreaterThanOrEqual(saved ?? 0, 85)
    start(mix)
    XCTAssertEqual(seeks.count, 1)
  }

  func testPause_SavesAndSendsAtOnce() {
    start(mix)
    listen(33)
    let before = sendCount
    resumer.didPause()
    XCTAssertEqual(saved, 33)
    XCTAssertEqual(sendCount, before + 1)
  }

  func testAPlayingSet_IsSentOnceAMinute() {
    start(mix)
    listen(1)
    let before = sendCount
    listen(300)
    XCTAssertEqual(sendCount, before + 5)
  }

  func testASlowOrFailedJump_DoesNotLoseThePlace() {
    start(mix)
    listen(1000)
    start(other)
    isSeekSlow = true
    start(mix)
    listen(30)
    resumer.didPause()
    XCTAssertEqual(saved, 1000)
    position = 1001
    listen(20)
    resumer.didPause()
    XCTAssertEqual(saved, 1021)
    // it never arrives, and the user listens from there
    start(other)
    start(mix)
    listen(120)
    resumer.didPause()
    XCTAssertEqual(saved, 120)
  }

  func testAfterTheEnd_ItStartsFromTheBeginning() {
    start(mix)
    position = 3500
    listen(90)
    resumer.didStopPlaying()
    XCTAssertEqual(store.getPlace(of: mix)?.isFinished, true)
    start(mix)
    XCTAssertEqual(seeks, [])
    listen(40)
    resumer.didPause()
    XCTAssertEqual(saved, 40)
    XCTAssertEqual(store.getPlace(of: mix)?.isFinished, false)
  }

  func testStartOver() {
    start(mix)
    listen(100)
    resumer.startOver(mix)
    XCTAssertEqual(seeks, [0])
    XCTAssertEqual(saved, 0)
    listen(30)
    start(other)
    XCTAssertEqual(saved, 30)
    resumer.startOver(mix)
    start(mix)
    XCTAssertEqual(seeks, [0], "nothing to go on with")
  }

  func testTheUserJumps() {
    start(mix)
    listen(1000)
    start(other)
    isSeekSlow = true
    start(mix)
    resumer.didSeek(to: 2000)
    XCTAssertEqual(saved, 2000)
  }

  func testPrevious_DoesNotLoseThePlace() {
    start(mix)
    position = 2000
    listen(50)
    position = 0
    listen(3)
    XCTAssertEqual(resumer.lostPlace, 2050)
    listen(30)
    resumer.didPause()
    XCTAssertEqual(saved, 2050, "also when the app ends now")
    resumer.returnToLostPlace()
    XCTAssertEqual(seeks, [2050])
    XCTAssertNil(resumer.lostPlace)
    listen(5)
    resumer.didPause()
    XCTAssertEqual(saved, 2055)
  }

  func testWhoeverListensFromTheBeginning_WantedTo() {
    start(mix)
    position = 2000
    listen(50)
    position = 0
    listen(130)
    XCTAssertNil(resumer.lostPlace)
    resumer.didPause()
    XCTAssertEqual(saved, 130)
  }

  func testOtherJumps_AreNoAccident() {
    start(mix)
    position = 2000
    listen(50)
    position = 1500
    listen(5)
    XCTAssertNil(resumer.lostPlace)
    resumer.startOver(mix)
    listen(5)
    XCTAssertNil(resumer.lostPlace)
    position = 30
    listen(5)
    position = 0
    listen(2)
    XCTAssertNil(resumer.lostPlace, "nothing much to lose")
  }

  func testAnError_StartsTheSameSetAgain() {
    start(mix)
    listen(200)
    start(mix)
    XCTAssertEqual(seeks, [200])
    XCTAssertEqual(saved, 200)
  }
}
