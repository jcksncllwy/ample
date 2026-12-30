//
//  SoundsStoreTest.swift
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

// MARK: - SoundsTestService

/// Answers `GET /api/sounds` like the service. No request leaves the process.
private final class SoundsTestService: @unchecked Sendable {
  struct Answer {
    var status = 200
    var body = Data()
    var tag: String?
  }

  private let lock = NSLock()
  private var _answer = Answer()
  private var _isDown = false
  private var _requests = [URLRequest]()
  private var _onRequest: (@MainActor () -> ())?

  var answer: Answer {
    get { lock.withLock { _answer } }
    set { lock.withLock { _answer = newValue } }
  }

  var isDown: Bool {
    get { lock.withLock { _isDown } }
    set { lock.withLock { _isDown = newValue } }
  }

  /// While the request is on its way
  var onRequest: (@MainActor () -> ())? {
    get { lock.withLock { _onRequest } }
    set { lock.withLock { _onRequest = newValue } }
  }

  var requests: [URLRequest] { lock.withLock { _requests } }

  func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
    lock.withLock { _requests.append(request) }
    await onRequest?()
    if isDown { throw URLError(.cannotConnectToHost) }
    var answer = answer
    if answer.status == 200, let tag = answer.tag,
       request.value(forHTTPHeaderField: "If-None-Match") == tag {
      answer.status = 304
      answer.body = Data()
    }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: answer.status, httpVersion: nil,
      headerFields: answer.tag.map { ["ETag": $0] }
    )!
    return (answer.body, response)
  }
}

// MARK: - SoundsStoreTest

/// Downloading and keeping the sounds
@MainActor
final class SoundsStoreTest: XCTestCase {
  private var folder: URL!
  private var store: SoundsStore!
  private var reports: ListeningReports!
  private var service = SoundsTestService()
  private var address = "http://service.test:1234/"
  private var isOnline = true
  private var now = Date()
  private var changeCount = 0
  private let info = TestAccountInfo.create1()

  private var file: URL {
    folder.appendingPathComponent(info.ident).appendingPathComponent("sounds.plist")
  }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    open()
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
  }

  /// Like the start of the app
  private func open() {
    let clock = ListeningClock(now: { [unowned self] in now }, uptime: { 0 })
    reports = ListeningReports(
      folder: folder.appendingPathComponent("reports"),
      install: "install-1",
      appVersion: "Ample 1",
      clock: clock,
      getAddressCB: { [weak self] in self?.address ?? "" },
      isOnlineCB: { [weak self] in self?.isOnline ?? false },
      load: { [service] in try await service.load($0) }
    )
    store = SoundsStore(
      folder: folder,
      clock: clock,
      getReportsCB: { [unowned self] _ in reports },
      isOnlineCB: { [unowned self] in isOnline }
    )
    store.onChanged = { [unowned self] _ in changeCount += 1 }
  }

  // MARK: Helper

  private func createBody(
    _ songs: [String: [Int8]] = ["a": [3, 4], "b": [0, -127]], _ values: [String: Any] = [:]
  )
    -> Data {
    let ids = songs.keys.sorted()
    var answer: [String: Any] = [
      "version": 1, "set": "set-1", "at": "2026-12-30T17:20:11-08:00", "model": "made-up",
      "dims": songs.values.first?.count ?? 2, "limits": ["unlike": 0.4, "copy": 0.9], "ids": ids,
      "vectors": Data(ids.flatMap { songs[$0]! }.map { UInt8(bitPattern: $0) })
        .base64EncodedString(),
    ]
    answer.merge(values) { $1 }
    return try! JSONSerialization.data(withJSONObject: answer)
  }

  private func answer(_ body: Data, tag: String? = "\"1\"", status: Int = 200) {
    service.answer = .init(status: status, body: body, tag: tag)
  }

  /// The app is opened again later
  private func refreshLater(_ interval: TimeInterval = SoundsStore.refreshInterval + 1) async {
    now += interval
    await store.refresh(for: info)
  }

  private var sounds: SongSounds? { store.getSounds(for: info) }

  private func checkSaved(
    _ id: String = "a", _ tag: String? = "\"1\"",
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    XCTAssertTrue(sounds?.contains(id) ?? false, file: file, line: line)
    open()
    XCTAssertNil(sounds, file: file, line: line)
    await store.load(for: info)
    XCTAssertTrue(sounds?.contains(id) ?? false, "after a restart", file: file, line: line)
    let count = service.requests.count
    let isDown = service.isDown
    service.isDown = true
    await refreshLater()
    XCTAssertEqual(service.requests.count, count + 1, file: file, line: line)
    XCTAssertEqual(
      service.requests.last?.value(forHTTPHeaderField: "If-None-Match"), tag,
      file: file, line: line
    )
    service.isDown = isDown
  }

  // MARK: Reading

  func testVectors_AreDividedByTheirLength() async throws {
    let sounds = try SongSounds(answer: createBody())
    XCTAssertEqual(sounds.count, 2)
    XCTAssertEqual(sounds.set, "set-1")
    XCTAssertEqual(sounds.model, "made-up")
    XCTAssertEqual(sounds.limits, VibeLimits(unlike: 0.4, copy: 0.9))
    XCTAssertNotNil(sounds.date)
    let vector = try XCTUnwrap(sounds.getVector(of: "a"))
    XCTAssertEqual(vector[0], 0.6, accuracy: 1e-12)
    XCTAssertEqual(vector[1], 0.8, accuracy: 1e-12)
    XCTAssertEqual(sounds.getVector(of: "b"), [0, -1])
    XCTAssertNil(sounds.getVector(of: "c"))
  }

  func testAnswersThatMakeNoSense() {
    func problem(_ body: Data) -> SongSounds.Problem? {
      do {
        _ = try SongSounds(answer: body)
        return nil
      } catch { return error as? SongSounds.Problem }
    }
    XCTAssertEqual(problem(Data("<html>Log in".utf8)), .notTheService)
    XCTAssertEqual(problem(createBody(["a": [1, 2]], ["version": 2])), .otherVersion)
    XCTAssertEqual(problem(Data("{\"version\":2}".utf8)), .otherVersion)
    let broken: [[String: Any]] = [
      ["dims": 3], ["dims": 0], ["dims": -2], ["dims": Int.max], ["ids": []],
      ["ids": ["a", "a"]], ["ids": ["a"]], ["vectors": "no base64!"], ["limits": ["copy": 1]],
    ]
    for values in broken {
      XCTAssertEqual(problem(createBody(["a": [1, 2], "b": [1, 2]], values)), .broken, "\(values)")
    }
  }

  func testVectorOfZeros_IsNone() throws {
    XCTAssertNil(try SongSounds(answer: createBody(["a": [0, 0]])).getVector(of: "a"))
  }

  // MARK: Answers

  func test200_IsSavedWithItsTag() async {
    answer(createBody())
    await store.refresh(for: info)
    let request = service.requests[0]
    XCTAssertEqual(request.url?.absoluteString, "http://service.test:1234/api/sounds")
    XCTAssertEqual(request.httpMethod, "GET")
    XCTAssertNil(request.httpBody)
    XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
    XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
    XCTAssertEqual(changeCount, 1)
    await checkSaved()
  }

  func test200_WithoutATag() async {
    answer(createBody(), tag: nil)
    await store.refresh(for: info)
    await checkSaved("a", nil)
  }

  func test304_ChangesNothing() async {
    answer(createBody())
    await store.refresh(for: info)
    await refreshLater()
    XCTAssertEqual(service.requests.count, 2)
    XCTAssertEqual(changeCount, 1)
    await checkSaved()
  }

  func testNewAnswer_ReplacesTheOldOneCompletely() async {
    answer(createBody())
    await store.refresh(for: info)
    answer(createBody(["c": [1, 2, 3]], ["set": "set-2"]), tag: "\"2\"")
    await refreshLater()
    XCTAssertEqual(sounds?.set, "set-2")
    XCTAssertEqual(sounds?.contains("a"), false)
    XCTAssertEqual(sounds?.getVector(of: "c")?.count, 3)
    XCTAssertEqual(changeCount, 2)
    await checkSaved("c", "\"2\"")
  }

  func testOtherAnswers_KeepTheSavedOne() async {
    answer(createBody())
    await store.refresh(for: info)
    let answers: [(Int, Data)] = [
      (503, Data("{\"error\":\"none yet\"}".utf8)), (500, Data()), (404, Data()), (302, Data()),
      (200, createBody(["c": [1, 2]], ["version": 2])),
      (200, createBody(["c": [1, 2]], ["dims": 3])),
      (200, Data("<html>".utf8)),
    ]
    for (status, body) in answers {
      answer(body, tag: "\"new\"", status: status)
      await refreshLater()
      XCTAssertEqual(service.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"1\"")
      await checkSaved()
    }
    XCTAssertEqual(service.requests.count, 1 + 2 * answers.count)
  }

  func testNoSoundsYet_AsksAgain() async {
    answer(Data("{\"error\":\"none yet\"}".utf8), tag: nil, status: 503)
    await store.refresh(for: info)
    XCTAssertNil(sounds)
    answer(createBody())
    await refreshLater(SoundsStore.retryInterval + 1)
    await checkSaved()
  }

  func testOffline_AsksNothing_AndKeepsTheSavedOne() async {
    answer(createBody())
    await store.refresh(for: info)
    isOnline = false
    await refreshLater()
    XCTAssertEqual(service.requests.count, 1)
    open()
    await refreshLater()
    XCTAssertEqual(service.requests.count, 1)
    XCTAssertEqual(sounds?.count, 2)
  }

  // MARK: How often

  func testAsksOnceEveryFewHours_AlsoAfterARestart() async {
    answer(createBody())
    await store.refresh(for: info)
    await refreshLater(60 * 60)
    open()
    await refreshLater(60 * 60)
    XCTAssertEqual(service.requests.count, 1)
    XCTAssertEqual(sounds?.count, 2)
    await refreshLater(2 * 60 * 60 + 1)
    XCTAssertEqual(service.requests.count, 2)
    // an unchanged answer counts too
    open()
    await refreshLater(60 * 60)
    XCTAssertEqual(service.requests.count, 2)
  }

  func testUnusableAnswer_IsNotLoadedAgainAtOnce() async {
    answer(createBody(["c": [1, 2]], ["version": 2]))
    await store.refresh(for: info)
    await refreshLater(60 * 60)
    XCTAssertEqual(service.requests.count, 1)
    await refreshLater()
    XCTAssertEqual(service.requests.count, 2)
  }

  func testTwoAtOnce_AreOneRequest() async {
    answer(createBody())
    let tasks = (0 ..< 2).map { _ in Task { await store.refresh(for: info) } }
    for task in tasks { await task.value }
    XCTAssertEqual(service.requests.count, 1)
    XCTAssertEqual(sounds?.count, 2)
  }

  // MARK: Address and account

  func testWithoutAddress_ThereIsNothing() async {
    address = ""
    await store.refresh(for: info)
    XCTAssertEqual(service.requests.count, 0)
    XCTAssertNil(sounds)
  }

  func testReset_ForgetsEverything() async {
    answer(createBody())
    await store.refresh(for: info)
    store.reset(info)
    XCTAssertNil(sounds)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    XCTAssertEqual(changeCount, 2)
    // the new address is asked at once, without the tag of the old one
    address = "http://other.test:1"
    await store.refresh(for: info)
    XCTAssertEqual(service.requests.last?.url?.host(), "other.test")
    XCTAssertNil(service.requests.last?.value(forHTTPHeaderField: "If-None-Match"))
    XCTAssertEqual(sounds?.count, 2)
  }

  func testAnswerForTheOldAddress_IsThrownAway() async {
    answer(createBody())
    service.onRequest = { [weak self] in
      guard let self else { return }
      address = "http://other.test:1"
      store.reset(info)
    }
    await store.refresh(for: info)
    XCTAssertNil(sounds)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    service.onRequest = nil
    await store.refresh(for: info)
    XCTAssertEqual(service.requests.last?.url?.host(), "other.test")
    await checkSaved()
  }

  func testLogoutDuringADownload_LeavesNothing() async {
    answer(createBody())
    service.onRequest = { [weak self] in
      guard let self else { return }
      reports.delete()
      store.reset(info)
    }
    await store.refresh(for: info)
    XCTAssertNil(sounds)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }

  func testDamagedFile_IsLoadedAgain() async throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data("half a fi".utf8).write(to: file)
    answer(createBody())
    await store.refresh(for: info)
    XCTAssertNil(service.requests[0].value(forHTTPHeaderField: "If-None-Match"))
    await checkSaved()
  }

  // MARK: Size

  func testTimeAndMemory_5500Songs() async throws {
    let ids = (0 ..< 5500).map { String(format: "song%018d", $0) }
    let bytes = Data((0 ..< 5500 * 48).map { UInt8(truncatingIfNeeded: ($0 * 7919) >> 3) | 1 })
    let body = try JSONSerialization.data(withJSONObject: [
      "version": 1, "set": "s", "dims": 48, "limits": ["unlike": 0.5, "copy": 0.97], "ids": ids,
      "vectors": bytes.base64EncodedString(),
    ] as [String: Any])
    func measure(_ what: String, _ action: () throws -> ()) rethrows {
      let start = Date()
      try action()
      print("VIBE \(what): \(Date().timeIntervalSince(start) * 1000) ms")
    }
    let before = getMemory()
    var sounds: SongSounds!
    try measure("reading 5500 sounds, \(body.count) bytes") {
      sounds = try SongSounds(answer: body)
    }
    print("VIBE memory of the sounds: \((getMemory() - before) / 1024) KB")
    measure("500 vectors") { ids.prefix(500).forEach { _ = sounds.getVector(of: $0) } }
    XCTAssertEqual(sounds.count, 5500)
    XCTAssertEqual(sounds.getVector(of: ids[5499])?.count, 48)
  }

  private func getMemory() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
    )
    _ = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return Int(info.phys_footprint)
  }
}
