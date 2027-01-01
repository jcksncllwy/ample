//
//  DJSetSyncerTest.swift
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

@MainActor
final class DJSetSyncerTest: DJSetTestCase {
  /// Stands in for the server
  @MainActor
  private final class Server: DJSetServer {
    var bookmarks = [String: (position: Double, at: Double)]()
    var calls = [String]()
    var error: Error?
    var onSet: (() -> ())?
    var notSongIds: Set<String>? = []

    func syncDJSets() async throws {
      calls.append("sets")
      if let error { throw error }
    }

    func requestNotSongIds() async throws -> Set<String>? {
      if let error { throw error }
      return notSongIds
    }

    func requestBookmarks() async throws -> [DJSetBookmark] {
      calls.append("get")
      if let error { throw error }
      return bookmarks.map {
        DJSetBookmark(
          songId: $0, position: $1.position, changedAt: Date(timeIntervalSince1970: $1.at)
        )
      }
    }

    func setBookmark(songId: String, position: Double) async throws {
      calls.append("set \(songId) \(Int(position))")
      if let error { throw error }
      onSet?()
      bookmarks[songId] = (position, Date().timeIntervalSince1970)
    }

    func deleteBookmark(songId: String) async throws {
      calls.append("delete \(songId)")
      if let error { throw error }
      bookmarks[songId] = nil
    }
  }

  private var folder: URL!
  private var store: DJSetPlaceStore!
  private var notSongs: NotSongStore!
  private var syncer: DJSetSyncer!
  private var server: Server!
  private var isOnline = true
  private var clock = 0.0
  private var info: AccountInfo { account.info }

  override func setUp() async throws {
    try await super.setUp()
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    store = DJSetPlaceStore(folder: folder)
    notSongs = NotSongStore(folder: folder)
    server = Server()
    song("a", "DJ Set", minutes: 60)
    song("b", "DJ Set", minutes: 60)
    song("c")
    syncer = DJSetSyncer(
      library: library,
      store: store,
      notSongs: notSongs,
      getServerCB: { [unowned self] _ in server },
      isOnlineCB: { [unowned self] in isOnline },
      uptime: { [unowned self] in clock }
    )
  }

  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  private func listen(_ id: String, to position: Double) {
    store.setPlace(id: id, position: position, duration: 3600, for: info)
  }

  func testANewPhone_LearnsThePlaces() async throws {
    server.bookmarks = ["a": (700, 1), "c": (60, 1)]
    try await syncer.refresh(for: info)
    XCTAssertEqual(store.getPlace(id: "a", for: info)?.position, 700)
    XCTAssertNil(store.getPlace(id: "c", for: info), "a bookmark in a song is not ours")
  }

  func testLearnsWhatIsNoSong_AndKeepsItIfTheServerCantTell() async throws {
    server.notSongIds = ["c"]
    try await syncer.refresh(for: info)
    XCTAssertEqual(notSongs.getIds(for: info), ["c"])
    server.error = URLError(.timedOut)
    try? await syncer.refresh(for: info)
    server.error = nil
    server.notSongIds = nil
    try await syncer.refresh(for: info)
    XCTAssertEqual(notSongs.getIds(for: info), ["c"])
    server.notSongIds = []
    try await syncer.refresh(for: info)
    XCTAssertEqual(notSongs.getIds(for: info), [], "songs again")
  }

  func testOffline_EverythingWaits_ThenTheLastPlaceIsSent() async throws {
    isOnline = false
    listen("a", to: 100)
    await syncer.send(for: info)
    listen("a", to: 200)
    listen("b", to: 3599)
    await syncer.send(for: info)
    XCTAssertEqual(server.calls, [])
    isOnline = true
    server.bookmarks = ["a": (50, 1), "b": (1000, 1)]
    try await syncer.refresh(for: info)
    XCTAssertEqual(Set(server.calls.prefix(2)), ["set a 200", "delete b"])
    XCTAssertEqual(Array(server.calls.suffix(2)), ["sets", "get"])
    XCTAssertEqual(store.getPlace(id: "a", for: info)?.position, 200)
    XCTAssertEqual(store.getPlace(id: "b", for: info)?.isFinished, true)
    XCTAssertTrue(store.getUnsent(for: info).isEmpty)
  }

  func testAFailedRequest_IsRepeatedLater() async {
    listen("a", to: 100)
    server.error = URLError(.timedOut)
    await syncer.send(for: info)
    XCTAssertEqual(store.getUnsent(for: info).count, 1)
    server.error = ResponseError(type: .api, statusCode: 40)
    await syncer.send(for: info)
    XCTAssertEqual(store.getUnsent(for: info).count, 1, "a wrong password is no reason to forget")
    server.error = nil
    await syncer.send(for: info)
    XCTAssertEqual(server.bookmarks["a"]?.position, 100)
    XCTAssertTrue(store.getUnsent(for: info).isEmpty)
  }

  func testASetThatIsGone_IsNotSentForever() async {
    listen("a", to: 100)
    server.error = ResponseError(type: .api, statusCode: 70)
    await syncer.send(for: info)
    XCTAssertTrue(store.getUnsent(for: info).isEmpty)
  }

  func testThePlaceChangesWhileItIsSent() async {
    listen("a", to: 100)
    server.onSet = { [unowned self] in
      server.onSet = nil
      listen("a", to: 160)
    }
    await syncer.send(for: info)
    XCTAssertEqual(store.getUnsent(for: info)["a"]?.position, 160)
    await syncer.send(for: info)
    XCTAssertEqual(server.bookmarks["a"]?.position, 160)
  }

  func testOpeningTheApp_AsksOnlyNowAndThen() async {
    await syncer.refreshIfNeeded(for: info)
    await syncer.refreshIfNeeded(for: info)
    XCTAssertEqual(server.calls, ["sets", "get"])
    clock += 601
    server.error = URLError(.timedOut)
    await syncer.refreshIfNeeded(for: info)
    server.error = nil
    await syncer.refreshIfNeeded(for: info)
    XCTAssertEqual(server.calls, ["sets", "get", "sets", "sets", "get"], "a failure doesn't count")
  }

  // MARK: The answers of the server

  private func parse<T: SsXmlParser>(_ delegate: T, _ xml: String) -> T {
    let parser = XMLParser(data: Data(xml.utf8))
    parser.delegate = delegate
    XCTAssertTrue(parser.parse())
    return delegate
  }

  func testBookmarks() {
    let result = parse(SsBookmarkParserDelegate(performanceMonitor: MOCK_PerformanceMonitor()), """
    <subsonic-response status="ok"><bookmarks>
    <bookmark position="5999500" changed="2027-01-01T08:27:13.672-08:00"><entry id="a" title="x"/></bookmark>
    <bookmark position="1000"><entry id="b"/></bookmark><bookmark><entry id="c"/></bookmark>
    </bookmarks></subsonic-response>
    """).bookmarks
    XCTAssertEqual(result.map { $0.songId }, ["a", "b"])
    XCTAssertEqual(result.map { $0.position }, [5999.5, 1])
    XCTAssertEqual(result.first?.changedAt, Date(timeIntervalSince1970: 1_798_820_833))
    XCTAssertEqual(result.map { $0.changedAt == nil }, [false, true])
    XCTAssertNotNil(SsBookmarkParserDelegate.parseDate("2027-01-01T16:27:13Z"))
    XCTAssertNotNil(SsBookmarkParserDelegate.parseDate("2027-01-01T16:27:13.123456789Z"))
  }

  private func parseSong(_ id: String, genre: String?) {
    let xml = """
    <subsonic-response status="ok"><song id="\(id)" title="T" size="1000" isDir="false" \
    \(genre.map { "genre=\"\($0)\"" } ?? "")/></subsonic-response>
    """
    let ids = parse(SsIDsParserDelegate(performanceMonitor: MOCK_PerformanceMonitor()), xml)
    _ = parse(SsSongParserDelegate(
      performanceMonitor: MOCK_PerformanceMonitor(),
      prefetch: library.getElements(account: account, prefetchIDs: ids.prefetchIDs),
      account: account, library: library
    ), xml)
  }

  /// A library synced before the update learns it from any answer with the song in it
  func testAKnownSong_BecomesASet_AndASongAgain() {
    parseSong("c", genre: "DJ Set")
    XCTAssertEqual(Set(library.getDJSets(for: account).map { $0.id }), ["a", "b", "c"])
    parseSong("c", genre: nil)
    XCTAssertEqual(Set(library.getDJSets(for: account).map { $0.id }), ["a", "b"])
    parseSong("a", genre: "House")
    XCTAssertEqual(library.getDJSets(for: account).map { $0.id }, ["b"])
    parseSong("a", genre: nil)
    XCTAssertEqual(library.getSong(for: account, id: "a")?.genre?.name, "House", "as before")
  }
}
