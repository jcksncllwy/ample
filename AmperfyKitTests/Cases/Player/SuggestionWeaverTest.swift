//
//  SuggestionWeaverTest.swift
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

class SuggestionWeaverTest: XCTestCase {
  private func candidates(new: Int, heard: Int = 0) -> [SuggestionCandidate] {
    (0 ..< new).map { SuggestionCandidate(id: "n\($0)", isNew: true, lastTurn: nil) } +
      (0 ..< heard).map {
        let days = Double(2 + $0)
        return SuggestionCandidate(
          id: "h\($0)",
          isNew: false,
          lastTurn: Date().addingTimeInterval(-days * 24 * 60 * 60)
        )
      }
  }

  /// The queue with the insertions, true for a suggestion
  private func apply(_ insertions: [SuggestionWeaver.Insertion], to queue: [Bool]) -> [Bool] {
    var result = queue
    for insertion in insertions.reversed() { result.insert(true, at: insertion.index) }
    return result
  }

  /// Number of songs in front of each suggestion
  private func gaps(_ queue: [Bool]) -> [Int] {
    queue.split(separator: true, omittingEmptySubsequences: false).dropLast().map { $0.count }
  }

  private func weave(
    _ upcoming: [Bool],
    since: Int = 1,
    gap: Int = 3,
    gaps: [Int] = [],
    count: Int = 100
  )
    -> [SuggestionWeaver.Insertion] {
    var gap = gap
    var gaps = gaps
    var picker = SuggestionPicker(candidates: candidates(new: count), wasLastNew: nil)
    return SuggestionWeaver.weave(
      upcoming: upcoming,
      songsSinceLast: since,
      gap: &gap,
      randomGap: { gaps.isEmpty ? 3 : gaps.removeFirst() }
    ) { picker.next() }
  }

  // MARK: Places

  func testGaps_CountTheCurrentSong() {
    let insertions = weave(plain(12), since: 1, gap: 2, gaps: [4, 3, 2])
    XCTAssertEqual(insertions.map { $0.index }, [1, 5, 8, 10, 13].filter { $0 <= 12 })
  }

  func testGaps_AreTwoToFour_AboutOneInFour() {
    var all = [Int]()
    for _ in 0 ..< 300 {
      var gap = SuggestionWeaver.randomGap()
      var picker = SuggestionPicker(candidates: candidates(new: 100), wasLastNew: nil)
      let insertions = SuggestionWeaver.weave(
        upcoming: plain(500), songsSinceLast: 0, gap: &gap
      ) { picker.next() }
      all += gaps(apply(insertions, to: plain(500)))
    }
    XCTAssertEqual(Set(all), [2, 3, 4])
    XCTAssertEqual(Double(all.reduce(0, +)) / Double(all.count), 3, accuracy: 0.1)
  }

  func testOnlyTheNextFortySongs() {
    let insertions = weave(plain(500))
    XCTAssertEqual(insertions.last!.index, 38)
    XCTAssertEqual(insertions.count, 13)
  }

  func testShortQueue_SuggestionAtTheEndOnlyWhenDue() {
    XCTAssertEqual(weave([], since: 1, gap: 2).count, 0)
    XCTAssertEqual(weave([], since: 2, gap: 2).map { $0.index }, [0])
    XCTAssertEqual(weave(plain(1), since: 1, gap: 2).map { $0.index }, [1])
  }

  func testTopUp_KeepsWhatIsThere_AndTheRate() {
    // plays 400 songs one by one
    var gap = SuggestionWeaver.randomGap()
    var queue = plain(500)
    var picker = SuggestionPicker(candidates: candidates(new: 500), wasLastNew: nil)
    var position = 0
    while position < 400 {
      let upcoming = Array(queue[(position + 1)...])
      let since = queue[...position].reversed().prefix { !$0 }.count
      let insertions = SuggestionWeaver
        .weave(upcoming: upcoming, songsSinceLast: since, gap: &gap) { picker.next() }
      if position > 0 { XCTAssertLessThanOrEqual(insertions.count, 1) }
      queue = Array(queue[...position]) + apply(insertions, to: upcoming)
      position += 1
    }
    let all = gaps(Array(queue[..<400]))
    XCTAssertEqual(Set(all), [2, 3, 4])
    XCTAssertEqual(Double(all.reduce(0, +)) / Double(all.count), 3, accuracy: 0.35)
  }

  func testSuggestionAtTheEdge_IsNotOverlooked() {
    var queue = plain(100)
    queue.insert(true, at: 40)
    XCTAssertEqual(weave(queue, gap: 2), [])
  }

  /// The user has gone back some songs
  func testSuggestionsBeyondTheEnd_NothingIsAdded() {
    var queue = plain(100)
    for index in [44, 41] { queue.insert(true, at: index) }
    XCTAssertEqual(weave(queue, since: 30), [])
  }

  func testRemovedSuggestion_IsNotReplaced() {
    var queue = plain(39)
    for index in [30, 20, 10] { queue.insert(true, at: index) }
    let insertions = weave(queue, since: 30)
    XCTAssertGreaterThan(insertions.first!.index, 32)
  }

  func testNoCandidates() {
    XCTAssertEqual(weave(plain(50), count: 0), [])
    XCTAssertEqual(weave(plain(50), count: 2).count, 2)
  }

  private func plain(_ count: Int) -> [Bool] { Array(repeating: false, count: count) }

  // MARK: Choice

  private func pick(
    _ candidates: [SuggestionCandidate],
    wasLastNew: Bool? = nil,
    now: Date = Date()
  )
    -> [String] {
    var picker = SuggestionPicker(candidates: candidates, wasLastNew: wasLastNew, now: now)
    var ids = [String]()
    while let next = picker.next() { ids.append(next.id) }
    return ids
  }

  func testNewAlternatesWithHeard_LongestUnheardFirst() {
    XCTAssertEqual(pick(candidates(new: 3, heard: 3)), ["n0", "h2", "n1", "h1", "n2", "h0"])
    XCTAssertEqual(
      pick(candidates(new: 2, heard: 2), wasLastNew: true), ["h1", "n0", "h0", "n1"]
    )
    XCTAssertEqual(
      pick(candidates(new: 2, heard: 2), wasLastNew: false), ["n0", "h1", "n1", "h0"]
    )
  }

  func testOneKindRunsOut() {
    XCTAssertEqual(pick(candidates(new: 1, heard: 3)), ["n0", "h2", "h1", "h0"])
    XCTAssertEqual(pick(candidates(new: 3)), ["n0", "n1", "n2"])
  }

  func testOnceADay() {
    let calendar = Calendar.current
    let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    func isDue(_ hoursAgo: Double, now: Date) -> Bool {
      SuggestionPicker.isDue(
        lastTurn: now.addingTimeInterval(-hoursAgo * 60 * 60), now: now, calendar: calendar
      )
    }
    XCTAssertFalse(isDue(1, now: noon))
    XCTAssertFalse(isDue(11, now: noon))
    XCTAssertTrue(isDue(13, now: noon))
    // shortly after midnight
    let night = calendar.date(bySettingHour: 0, minute: 30, second: 0, of: Date())!
    XCTAssertFalse(isDue(1, now: night))
    XCTAssertTrue(isDue(9, now: night))
    XCTAssertTrue(SuggestionPicker.isDue(lastTurn: nil, now: noon, calendar: calendar))
  }

  func testTakenOutToday_IsNotPicked_EvenIfNeverHeard() {
    let now = Date()
    XCTAssertEqual(
      pick([
        SuggestionCandidate(id: "a", isNew: true, lastTurn: now),
        SuggestionCandidate(id: "b", isNew: true, lastTurn: nil),
      ], now: now),
      ["b"]
    )
  }
}
