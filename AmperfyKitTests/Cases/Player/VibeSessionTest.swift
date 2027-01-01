//
//  VibeSessionTest.swift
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

// MARK: - VibeSessionTest

/// What is known about the songs of the current queue
@MainActor
final class VibeSessionTest: XCTestCase {
  private var folder: URL!
  private var session = VibeSession()

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func start(_ id: String, key: String? = nil, isChosen: Bool = false) {
    session.didStart(
      id: id, key: key ?? "key-\(id)", artists: ["artist"], title: "Title", isChosen: isChosen
    )
  }

  private var hows: [VibeHow] { session.plays.map { $0.how } }

  // MARK: How a song went

  func testEnds() {
    typealias Test = (ListeningEnd, heard: Double, position: Double, VibeHow)
    let tests: [Test] = [
      (.finished, 200, 200, .finished),
      (.next, 180, 180, .finished), // 90% are enough, whatever ended it
      (.next, 179, 179, .other),
      (.next, 100, 100, .skipped),
      (.next, 101, 101, .other),
      (.next, 0, 0, .skipped), // in the reports this is only browsing
      (.next, 10, 150, .other), // jumped into the second half
      (.next, 150, 10, .other), // and back
      (.finished, 20, 200, .other), // jumped to the end
      (.previous, 5, 5, .other),
      (.picked, 5, 5, .other),
      (.stopped, 5, 5, .other),
      (.error, 0, 0, .other),
      (.other, 5, 5, .other),
    ]
    for (end, heard, position, how) in tests {
      XCTAssertEqual(
        VibeSession.getHow(end: end, heard: heard, position: position, duration: 200), how,
        "\(end) \(heard) \(position)"
      )
    }
  }

  func testEnds_WithoutALength() {
    for duration in [nil, 0.0] {
      func how(_ end: ListeningEnd) -> VibeHow {
        VibeSession.getHow(end: end, heard: 3, position: 3, duration: duration)
      }
      XCTAssertEqual(how(.finished), .finished)
      XCTAssertEqual(how(.next), .other)
    }
  }

  func testTheStrongestCounts() {
    start("1")
    XCTAssertEqual(hows, [.other])
    session.didEnd(id: "1", how: .skipped)
    start("2", isChosen: true)
    XCTAssertEqual(hows, [.skipped, .chosen])
    session.didEnd(id: "2", how: .skipped)
    XCTAssertEqual(hows, [.skipped, .chosen])
    start("3", isChosen: true)
    session.didEnd(id: "3", how: .finished)
    XCTAssertEqual(hows, [.skipped, .chosen, .finished])
    session.add(.liked, statement: "a", id: "3")
    session.add(.liked, statement: "b", id: "1") // a like can come late
    XCTAssertEqual(hows, [.liked, .chosen, .liked])
    session.takeBack(statement: "a")
    XCTAssertEqual(hows, [.liked, .chosen, .finished])
    session.add(.disliked, statement: "c", id: "2")
    XCTAssertEqual(hows, [.liked, .skipped, .finished])
    session.add(.liked, statement: "d", id: "unknown")
    session.didEnd(id: "unknown", how: .finished)
    XCTAssertEqual(hows, [.liked, .skipped, .finished])
  }

  func testLaterOpinionWins_AndUndoRestoresWhatWasThere() {
    start("1", isChosen: true)
    session.didEnd(id: "1", how: .finished)
    session.add(.liked, statement: "like", id: "1")
    session.add(.disliked, statement: "down", id: "1")
    XCTAssertEqual(hows, [.skipped])
    session.add(.liked, statement: "like", id: "1") // the same burst
    XCTAssertEqual(hows, [.skipped])
    session.takeBack(statement: "down")
    XCTAssertEqual(hows, [.liked])
    session.add(.disliked, statement: "down 2", id: "1")
    session.takeBack(statement: "like")
    XCTAssertEqual(hows, [.skipped])
    session.add(.liked, statement: "like 2", id: "1")
    XCTAssertEqual(hows, [.liked])
    session.takeBack(statement: "like 2")
    session.takeBack(statement: "down 2")
    XCTAssertEqual(hows, [.finished])
  }

  func testTheSameSongAgain_IsAnotherPlay() {
    start("1", key: "a")
    session.didEnd(id: "1", how: .finished)
    start("2", key: "a")
    XCTAssertEqual(session.plays.map { $0.id }, ["1", "2"])
  }

  func testAppClosedInTheMiddle_IsTheSamePlay() {
    start("1", key: "a", isChosen: true)
    session.add(.liked, statement: "a", id: "1")
    start("2", key: "a")
    XCTAssertEqual(session.plays.map { $0.id }, ["2"])
    XCTAssertEqual(hows, [.liked])
    XCTAssertTrue(session.plays[0].isChosen)
    // never ended, but something else is playing
    start("3", key: "b")
    XCTAssertEqual(session.plays.map { $0.end }, [.other, nil])
  }

  func testLongSession_KeepsTheCount() {
    for index in 0 ..< 500 {
      start("\(index)")
      session.didEnd(id: "\(index)", how: .finished)
    }
    XCTAssertEqual(session.playCount, 500)
    XCTAssertEqual(session.plays.count, VibeRules.savedPlays)
    XCTAssertEqual(session.plays.last?.id, "499")
  }

  // MARK: Turns

  func testTurns_StayWhenTheQueueChanges() {
    session.setTurns(upcoming: ["a", "b", "c"])
    XCTAssertEqual(["a", "b", "c"].map { session.getTurn(of: $0) }, [0, 1, 2])
    start("1", key: "a")
    session.addTurns(upcoming: ["c", "new", "b"])
    XCTAssertEqual(["a", "b", "c", "new"].map { session.getTurn(of: $0) }, [0, 1, 2, 2])
    session.setTurns(upcoming: ["c", "b"])
    XCTAssertEqual(["a", "b", "c"].map { session.getTurn(of: $0) }, [nil, 2, 1])
  }

  func testNextRound_DrawsNewTurns_AndTheLastSongsWait() {
    for count in [1, 2, 3, 10, 200] {
      let keys = (0 ..< count).map { "song\($0)" }
      session = VibeSession()
      session.setTurns(upcoming: keys)
      for (index, key) in keys.enumerated() { start("\(index)", key: key) }
      var system = SystemRandomNumberGenerator()
      session.startNextRound(upcoming: keys, using: &system)
      // all are still to come, none twice
      let turns = keys.compactMap { session.getTurn(of: $0) }
      XCTAssertEqual(turns.sorted(), Array(count ..< 2 * count))
      if count == 200 { XCTAssertNotEqual(turns, turns.sorted()) }
      let recent = turns.suffix(min(VibeRules.copyWithin, count / 2))
      XCTAssertTrue(recent.allSatisfy { $0 >= count + count / 2 }, "\(count)")
    }
  }

  // MARK: Saving

  func testRestart_KeepsEverything() {
    let store = VibeSessionStore(folder: folder)
    store.update {
      $0.setTurns(upcoming: ["a", "b"])
      $0.didStart(id: "1", key: "a", artists: ["x", "y"], title: "T", isChosen: true)
      $0.add(.disliked, statement: "a", id: "1")
      $0.didEnd(id: "1", how: .skipped)
    }
    let restarted = VibeSessionStore(folder: folder)
    XCTAssertEqual(restarted.session, store.session)
    XCTAssertEqual(restarted.session.plays.map { $0.how }, [.skipped])
    XCTAssertEqual(restarted.session.getTurn(of: "b"), 1)
    restarted.startNewQueue()
    XCTAssertEqual(VibeSessionStore(folder: folder).session, VibeSession())
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
  }

  /// Build 10 knew neither discoveries nor "Previous"
  func testSessionOfBuild10_IsRead() throws {
    let text = """
    {"plays":[{"id":"1","key":"k|a","artists":["x"],"title":"A","isChosen":false,
    "statements":[{"id":"s","opinion":"liked"}],"end":"finished"},
    {"id":"2","key":"k|b","artists":["y"],"title":"B","isChosen":true,"statements":[]}],
    "olderCount":3,"turns":{"k|c":5},"moved":["k|d"],"isSteered":true}
    """
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: folder.appendingPathComponent("vibe-session.json"))
    let store = VibeSessionStore(folder: folder)
    XCTAssertEqual(store.session.plays.map { $0.how }, [.liked, .chosen])
    XCTAssertEqual(store.session.plays.map { $0.steeringHow }, [.liked, .chosen])
    XCTAssertEqual(store.session.playCount, 5)
    XCTAssertEqual(store.session.getTurn(of: "k|c"), 5)
    store.update { $0.startDiscovery() }
    XCTAssertEqual(
      VibeSessionStore(folder: folder).session.plays.map { $0.steeringHow }, [.other, .chosen]
    )
  }

  func testDamagedFile_IsANewSession() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{\"plays\":3}".utf8).write(to: folder.appendingPathComponent("vibe-session.json"))
    let store = VibeSessionStore(folder: folder)
    XCTAssertEqual(store.session, VibeSession())
    store.update { $0.setTurns(upcoming: ["a"]) }
    XCTAssertEqual(VibeSessionStore(folder: folder).session.getTurn(of: "a"), 0)
  }

  func testLogout_ForgetsOnlyThisAccount() {
    let first = TestAccountInfo.create1()
    let second = TestAccountInfo.create2()
    let keys = [first, second].map { VibeSession.getKey(account: $0, id: "s") }
    XCTAssertNotEqual(keys[0], keys[1])
    session.setTurns(upcoming: keys)
    start("1", key: keys[0])
    start("2", key: keys[1])
    session.removeAccount(first)
    XCTAssertEqual(session.plays.map { $0.id }, ["2"])
    XCTAssertNil(session.getTurn(of: keys[0]))
    XCTAssertEqual(session.getTurn(of: keys[1]), 1)
  }

  /// Saved with every song on the main thread
  func testTimeAndSizeOfSaving() throws {
    let store = VibeSessionStore(folder: folder)
    let key = VibeSession.getKey(account: TestAccountInfo.create1(), id: "0123456789012345678901")
    store.update { session in
      session.setTurns(upcoming: (0 ..< 650).map { "\(key)\($0)" })
      for index in 0 ..< VibeRules.savedPlays {
        session.didStart(
          id: UUID().uuidString, key: "\(key)\(index)", artists: ["some artist", "another"],
          title: "The title of a song", isChosen: false
        )
      }
    }
    let start = Date()
    for index in 0 ..<
      10 { store.update { $0.setTurns(upcoming: ["\(index)"] + (0 ..< 650).map { "\(key)\($0)" }) }
    }
    let time = Date().timeIntervalSince(start) / 10
    let file = folder.appendingPathComponent("vibe-session.json")
    let size = try Data(contentsOf: file).count
    print("VIBE saving the session: \(time * 1000) ms, \(size) bytes")
    XCTAssertLessThan(size, 150_000)
    XCTAssertLessThan(time, 0.5)
  }
}
