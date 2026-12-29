//
//  AutoplaySongPickerTest.swift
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

class AutoplaySongPickerTest: XCTestCase {
  private func song(
    _ id: String,
    by artist: String? = nil,
    title: String? = nil,
    duration: Int = 200,
    isFamiliar: Bool = false,
    lastPlayed: Date? = nil
  )
    -> AutoplaySong {
    AutoplaySong(
      id: id,
      title: title ?? "Title \(id)",
      artist: artist ?? "Artist \(id)",
      duration: duration,
      isFamiliar: isFamiliar,
      lastPlayed: lastPlayed
    )
  }

  private func songs(_ prefix: String, _ count: Int, by artist: String? = nil) -> [AutoplaySong] {
    (0 ..< count).map { song("\(prefix)\($0)", by: artist) }
  }

  private func isSame(_ a: AutoplaySong, _ b: AutoplaySong) -> Bool {
    AutoplayRecordings([a]).contains(b)
  }

  // MARK: Same recording

  func testSameRecording_OnTwoAlbums() {
    let a = song("1", by: "Björk", title: "Jóga", duration: 305)
    XCTAssertTrue(isSame(a, song("2", by: "Bjork", title: "JOGA", duration: 308)))
    XCTAssertFalse(isSame(a, song("3", by: "Björk", title: "Jóga", duration: 320)))
    XCTAssertFalse(isSame(a, song("4", by: "Someone", title: "Jóga", duration: 305)))
  }

  func testSameRecording_UnknownDuration_IsSame() {
    XCTAssertTrue(isSame(
      song("1", by: "A", title: "T", duration: 0),
      song("2", by: "A", title: "T", duration: 305)
    ))
  }

  func testSameRecording_TitleAdditions() {
    let a = song("1", by: "A", title: "Song")
    for title in [
      "Song (2011 Remaster)", "Song - Remastered 2009", "Song (feat. B)", "Song [Explicit]",
      "Song ft. B", "Song - Single Version", "Song (Digitally Remastered)",
    ] {
      XCTAssertTrue(isSame(a, song("2", by: "A", title: title)), title)
    }
    for title in [
      "Song (Live)", "Song (Remix)", "Song - Live at X, Remastered", "Song 2", "Song (Acoustic)",
      "Song (Live) [Remastered]",
    ] {
      XCTAssertFalse(isSame(a, song("2", by: "A", title: title)), title)
    }
  }

  func testSameRecording_FirstArtistCounts() {
    let a = song("1", by: "Lady Gaga", title: "Song")
    XCTAssertTrue(isSame(a, song("2", by: "Lady Gaga, Doechii", title: "Song")))
    XCTAssertTrue(isSame(a, song("3", by: "Lady Gaga feat. Doechii", title: "Song")))
    XCTAssertFalse(isSame(a, song("4", by: "Lady Gaga & Bradley Cooper", title: "Song")))
    XCTAssertEqual(song("5", by: "AC/DC").artistKey, "ac dc")
  }

  func testSameRecording_NamesWithoutLetters_StayDistinct() {
    XCTAssertFalse(isSame(song("1", by: "A", title: "!!!"), song("2", by: "A", title: "???")))
    XCTAssertFalse(isSame(song("1", by: "", title: "X"), song("2", by: "", title: "X")))
    XCTAssertTrue(isSame(song("1", by: "椎名林檎", title: "丸"), song("2", by: "椎名林檎", title: "丸")))
  }

  // MARK: Picking

  func testPick_KeepsOrder_AndTakesPoolsInTurn() {
    var picker = AutoplaySongPicker(blocked: [], recent: [])
    picker.pick(from: [songs("a", 9), songs("b", 2), songs("c", 9)], upTo: 7)
    XCTAssertEqual(picker.picked.map { $0.id }, ["a0", "b0", "c0", "a1", "b1", "c1", "a2"])
  }

  func testPick_StopsAtBatchSize() {
    var picker = AutoplaySongPicker(blocked: [], recent: [])
    picker.pick(from: [songs("a", 99)])
    XCTAssertEqual(picker.picked.count, 10)
  }

  func testPick_NeverSeedsQueuedOrRecentSongs_NorTheirTwins() {
    let seed = song("seed", by: "A", title: "Seed")
    let queued = song("queued", by: "B", title: "Queued")
    let recent = song("recent", by: "C", title: "Recent")
    var picker = AutoplaySongPicker(blocked: [seed, queued], recent: [recent])
    picker.pick(from: [[
      seed, queued, recent,
      song("t1", by: "A", title: "Seed (Remastered)"),
      song("t2", by: "B", title: "Queued"),
      song("t3", by: "C", title: "Recent", duration: 203),
      song("new"),
      song("new"),
    ]])
    XCTAssertEqual(picker.picked.map { $0.id }, ["new"])
  }

  func testPick_SameRecordingTwiceInResult_OnlyOnce() {
    var picker = AutoplaySongPicker(blocked: [], recent: [])
    picker.pick(from: [
      [song("1", by: "A", title: "Song")],
      [song("2", by: "A", title: "Song"), song("3")],
    ])
    XCTAssertEqual(picker.picked.map { $0.id }, ["1", "3"])
  }

  func testPick_LimitsSongsPerArtist() {
    var picker = AutoplaySongPicker(blocked: [], recent: [])
    picker.pick(from: [songs("r", 73, by: "Rancid") + songs("x", 4)])
    XCTAssertEqual(picker.picked.count(where: { $0.artistKey == "rancid" }), 2)
    XCTAssertEqual(picker.picked.count, 6)
  }

  func testPick_MixesFamiliarAndUnfamiliar() {
    let familiar = (0 ..< 20).map { song("f\($0)", isFamiliar: true) }
    let unfamiliar = (0 ..< 20).map { song("u\($0)") }
    var picker = AutoplaySongPicker(blocked: [], recent: [])
    picker.pick(from: [familiar + unfamiliar])
    XCTAssertEqual(picker.picked.count(where: { $0.isFamiliar }), 7)
    XCTAssertEqual(picker.picked.count, 10)

    var onlyFamiliar = AutoplaySongPicker(blocked: [], recent: [])
    onlyFamiliar.pick(from: [familiar])
    XCTAssertEqual(onlyFamiliar.picked.count, 10)
  }

  // MARK: Relaxing

  func testRelax_GivesUpArtistLimitBeforeRecentPlays() {
    let recent = songs("p", 10)
    var picker = AutoplaySongPicker(blocked: [], recent: recent)
    picker.pick(from: [recent + songs("r", 10, by: "Rancid")])
    XCTAssertEqual(picker.picked.count, 2)
    picker.relax()
    XCTAssertEqual(picker.picked.map { $0.id }, ["r0", "r1", "r2", "r3", "r4"])
  }

  func testRelax_NeverPlayedThenLongestAgoFirst_ButNeverSeeds() {
    let now = Date()
    let played = (1 ... 8).map { song(
      "p\($0)",
      lastPlayed: now.addingTimeInterval(-Double($0) * 60)
    ) }
    let suggestedButRemoved = song("removed")
    var picker = AutoplaySongPicker(blocked: [played[7]], recent: played + [suggestedButRemoved])
    picker.pick(from: [[suggestedButRemoved] + played])
    XCTAssertTrue(picker.picked.isEmpty)
    picker.relax()
    XCTAssertEqual(picker.picked.map { $0.id }, ["removed", "p7", "p6", "p5", "p4"])
  }

  func testRelax_DoesNothingIfThereIsEnough() {
    var picker = AutoplaySongPicker(blocked: [], recent: [])
    picker.pick(from: [songs("r", 9, by: "R") + songs("a", 3)])
    XCTAssertTrue(picker.isEnough)
    picker.relax()
    XCTAssertEqual(picker.picked.count, 5)
  }

  func testArranged_AvoidsSameArtistInARow() {
    var picker = AutoplaySongPicker(blocked: [], recent: [])
    picker.pick(from: [[song("a1", by: "A"), song("a2", by: "A"), song("b"), song("c")]])
    XCTAssertEqual(
      picker.arranged(after: song("x", by: "A")).map { $0.id },
      ["b", "a1", "c", "a2"]
    )
    XCTAssertEqual(picker.arranged(after: nil).map { $0.id }, ["a1", "b", "a2", "c"])
  }

  // MARK: Listening

  private func listen(
    _ tracker: inout AutoplayListeningTracker,
    from: Double,
    to: Double,
    step: Double = 1,
    duration: Double
  )
    -> Bool {
    stride(from: from, through: to, by: step).reduce(false) {
      tracker.update(elapsedTime: $1, duration: duration) || $0
    }
  }

  func testListened_After30Seconds_ReportedOnce() {
    var tracker = AutoplayListeningTracker()
    XCTAssertFalse(listen(&tracker, from: 0, to: 29, duration: 200))
    XCTAssertTrue(listen(&tracker, from: 30, to: 31, duration: 200))
    XCTAssertFalse(listen(&tracker, from: 32, to: 100, duration: 200))
    XCTAssertTrue(tracker.isListened)
    XCTAssertFalse(tracker.finish())
  }

  func testListened_ShortSong_HalfOfIt() {
    var tracker = AutoplayListeningTracker()
    XCTAssertFalse(listen(&tracker, from: 0, to: 19, duration: 40))
    XCTAssertTrue(listen(&tracker, from: 20, to: 20, duration: 40))
  }

  func testListened_SeekingDoesNotCount() {
    var tracker = AutoplayListeningTracker()
    XCTAssertFalse(listen(&tracker, from: 0, to: 5, duration: 200))
    XCTAssertFalse(listen(&tracker, from: 180, to: 190, duration: 200))
    XCTAssertFalse(listen(&tracker, from: 10, to: 20, duration: 200))
    XCTAssertFalse(tracker.isListened)
    XCTAssertTrue(tracker.finish())
  }

  func testListened_DoublePlaybackRate() {
    var tracker = AutoplayListeningTracker()
    XCTAssertTrue(listen(&tracker, from: 0, to: 30, step: 2, duration: 200))
  }
}
