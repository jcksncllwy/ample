//
//  ListeningReportsTest.swift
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

// MARK: - ListeningReportsTest

/// Saving the events and handing them to the service
@MainActor
final class ListeningReportsTest: XCTestCase {
  private var folder: URL!
  private var reports: ListeningReports!
  private var service = ListeningTestService()
  private var address = "http://service.test:1234/"
  private var isOnline = true
  private var now = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    open()
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func open() {
    reports = ListeningReports(
      folder: folder,
      install: "install-1",
      appVersion: "Ample 1",
      clock: ListeningClock(now: { [unowned self] in now }, uptime: { 0 }),
      getAddressCB: { [weak self] in self?.address ?? "" },
      isOnlineCB: { [weak self] in self?.isOnline ?? false },
      load: { [service] in try await service.load($0) }
    )
  }

  private func createEvent(_ id: String) -> ListeningEvent {
    var event = ListeningEvent(.undo, at: now)
    event.id = id
    event.of = "x"
    return event
  }

  private func record(_ ids: [String]) { ids.forEach { reports.record(createEvent($0)) } }

  private func send() async {
    reports.sendNow()
    await reports.waitUntilSent()
  }

  private func storedIds() -> [String] { service.stored.compactMap { $0["id"] as? String } }
  private var file: URL { folder.appendingPathComponent("events.jsonl") }

  // MARK: Request

  func testRequest() async {
    record(["a", "b"])
    await send()
    let post = service.posts[0]
    XCTAssertEqual(post.url, "http://service.test:1234/api/events")
    XCTAssertEqual(post.headers["X-Wishlist"], "1")
    XCTAssertEqual(post.headers["Content-Type"], "application/json")
    XCTAssertNil(post.headers["Origin"])
    XCTAssertEqual(post.body["install"] as? String, "install-1")
    XCTAssertEqual(post.body["app"] as? String, "Ample 1")
    XCTAssertEqual(post.events.compactMap { $0["id"] as? String }, ["a", "b"])
    XCTAssertEqual(post.events[0]["type"] as? String, "undo")
    XCTAssertEqual(reports.waitingCount, 0)
    XCTAssertEqual(reports.status.lastSuccess, now)
    XCTAssertNil(reports.status.problem)
  }

  func testTime_HasFractionsAndOffset() throws {
    let zone = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3600))
    XCTAssertEqual(
      ListeningEvent.format(Date(timeIntervalSince1970: 1_800_000_000.12), timeZone: zone),
      "2027-01-15T00:00:00.120-08:00"
    )
    XCTAssertTrue(
      ListeningEvent.format(now, timeZone: TimeZone(secondsFromGMT: 0)!).hasSuffix("+00:00")
    )
  }

  func testAddress() {
    func url(_ text: String) -> String? { ListeningService.getURL(from: text)?.absoluteString }
    XCTAssertEqual(url(" service.test:1234/ "), "http://service.test:1234")
    XCTAssertEqual(url("https://service.test"), "https://service.test")
    XCTAssertEqual(url("http://service.test/ample/"), "http://service.test/ample")
    for wrong in ["", "  ", "http://", "ftp://service.test", "http://service.test?a=b"] {
      XCTAssertNil(url(wrong), wrong)
    }
  }

  // MARK: Answers

  func testNoAnswer_KeepsEvents_AndSendsThemUnchanged() async throws {
    service.isDown = true
    record(["a"])
    let before = try Data(contentsOf: file)
    await send()
    XCTAssertEqual(reports.waitingCount, 1)
    XCTAssertEqual(reports.status.problem, .unreachable)
    XCTAssertEqual(try Data(contentsOf: file), before)
    service.isDown = false
    await send()
    XCTAssertEqual(storedIds(), ["a"])
    XCTAssertNil(reports.status.problem)
  }

  func testLostAnswer_IsNotCountedTwice() async {
    record(["a", "b"])
    await send()
    // the app was killed before it could remove them
    open()
    record(["a", "b", "c"])
    await send()
    XCTAssertEqual(service.posts.count, 2)
    XCTAssertEqual(service.posts[1].events.count, 3)
    XCTAssertEqual(storedIds(), ["a", "b", "c"])
    XCTAssertEqual(reports.waitingCount, 0)
  }

  func testRefusedEvents_AreNotSentAgain() async {
    service.answer(
      200,
      "{\"stored\":1,\"repeated\":0,\"refused\":[{\"id\":\"a\",\"why\":\"at: no UTC offset\"}]}"
    )
    record(["a", "b"])
    await send()
    XCTAssertEqual(reports.waitingCount, 0)
    XCTAssertEqual(reports.status.refusedCount, 1)
    XCTAssertEqual(reports.status.lastRefusal, "at: no UTC offset")
    open()
    XCTAssertEqual(reports.status.refusedCount, 1)
  }

  func testAddressNotAccepted() async {
    for status in [403, 404] {
      service.answer(status)
      record(["\(status)"])
      await send()
      XCTAssertEqual(reports.status.problem, .addressNotAccepted)
    }
    XCTAssertEqual(reports.waitingCount, 2)
  }

  func testLoginPageOfAWiFi_KeepsEvents() async {
    service.answer(200, "<html>Welcome</html>")
    record(["a"])
    await send()
    service.answer(200, "{\"welcome\":true}")
    await send()
    XCTAssertEqual(reports.waitingCount, 1)
    XCTAssertEqual(reports.status.problem, .addressNotAccepted)
  }

  func testNotUnderstood_IsTriedOnceADay() async {
    service.answer(400)
    record(["a"])
    await send()
    XCTAssertEqual(reports.status.problem, .notUnderstood)
    now += 60 * 60
    await send()
    open()
    await send()
    XCTAssertEqual(service.posts.count, 1)
    now += 24 * 60 * 60
    await send()
    XCTAssertEqual(service.posts.count, 2)
    XCTAssertEqual(reports.waitingCount, 0)
  }

  func testTooLarge_SendsHalf() async {
    service.answer(413)
    service.answer(413)
    record((0 ..< 8).map { "\($0)" })
    await send()
    XCTAssertEqual(service.posts.map { $0.events.count }, [8, 4, 2, 2, 2, 2])
    XCTAssertEqual(reports.waitingCount, 0)
  }

  func testManyEvents_GoInBatches_OldestFirst() async {
    record((0 ..< 1100).map { "\($0)" })
    await send()
    XCTAssertEqual(service.posts.map { $0.events.count }, [500, 500, 100])
    XCTAssertEqual(storedIds(), (0 ..< 1100).map { "\($0)" })
  }

  func testRetryDelays() {
    XCTAssertEqual(ListeningReports.retryDelays, [60, 300, 1800, 3600])
  }

  // MARK: When

  func testOffline_SendsNothing() async {
    isOnline = false
    record(["a"])
    await send()
    XCTAssertEqual(service.requests.count, 0)
    isOnline = true
    await send()
    XCTAssertEqual(storedIds(), ["a"])
  }

  func testRecordedEvent_IsSentByItself() async {
    record(["a"])
    let end = Date().addingTimeInterval(ListeningReports.collectDelay + 5)
    while service.stored.isEmpty, Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
    XCTAssertEqual(storedIds(), ["a"])
  }

  func testWithoutAddress_NothingIsSavedOrSent() async {
    address = " "
    XCTAssertFalse(reports.isOn)
    record(["a"])
    await send()
    XCTAssertEqual(service.requests.count, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
  }

  // MARK: Disk

  func testEvent_IsOnTheDiskAtOnce() {
    record(["a", "b"])
    open()
    XCTAssertEqual(reports.waitingCount, 2)
  }

  func testTornLine_LosesOnlyItself() async throws {
    record(["a", "b"])
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{\"id\":\"c\",\"ty".utf8))
    try handle.close()
    open()
    XCTAssertEqual(reports.waitingCount, 2)
    record(["d"])
    open()
    XCTAssertEqual(reports.waitingCount, 3)
    await send()
    XCTAssertEqual(storedIds(), ["a", "b", "d"])
  }

  func testTenThousandEvents_StayFast() {
    let store = ListeningEventStore(folder: folder)
    let start = Date()
    for index in 0 ..< 10_000 { store.append(createEvent("\(index)")) }
    let duration = Date().timeIntervalSince(start)
    XCTAssertEqual(ListeningEventStore(folder: folder).count, 10_000)
    XCTAssertLessThan(duration / 10_000, 0.02)
  }

  /// The service refuses events over 8 KB
  func testLargestEvent_IsSmallEnough() throws {
    let helper = CoreDataHelper()
    let library = helper.createSeededStorage()
    let song = library.createSong(account: library.getAccount(info: TestAccountInfo.create1()))
    song.id = "1"
    song.title = String(repeating: "\u{1F1E9}", count: 2000)
    var event = ListeningEvent(.like, at: now, song: ListeningSong(song), play: UUID().uuidString)
    event.taps = (0 ..< ListeningEvent.maxTaps).map { Double($0) * 1.37 }
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(event))
    let text = try String(decoding: JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    // everything that isn't ASCII is escaped there
    let size = text.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : $1.value > 0xFFFF ? 12 : 6) }
    XCTAssertLessThan(size, 8192)
    XCTAssertEqual(event.song?.title.unicodeScalars.count, 200)
  }

  // MARK: Check of the address

  func testCheck() async {
    reports.check()
    let end = Date().addingTimeInterval(5)
    while reports.status.lastSuccess == nil, Date() < end {
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    XCTAssertEqual(service.requests.map { $0.url }, ["http://service.test:1234/api/pool"])
    XCTAssertNil(reports.status.lastArrival)
    XCTAssertNil(reports.status.problem)
  }
}
