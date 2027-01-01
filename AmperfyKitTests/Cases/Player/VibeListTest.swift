//
//  VibeListTest.swift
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

// MARK: - VibeListTest

/// The queue has room for a part of the list only, but Magic Shuffle chooses from all of it
@MainActor
final class VibeListTest: VibeTestCase {
  private static let queued = 120
  private var listSongs = [Song]()

  override func createVibe() -> VibeQueue? {
    vibe = createVibe(
      isOnCB: { [unowned self] in suggestions.isOn },
      isSuggestionCB: { [unowned self] in suggestions.isSuggestion($0) },
      isFixedCB: { [unowned self] in suggestions.isChosen($0) }
    )
    return vibe
  }

  // MARK: Helper

  private var listIds: [String] { listSongs.map { $0.id } }
  private var queued: [String] { withoutSuggested(activeIds) }
  private func withoutSuggested(_ ids: some Sequence<String>) -> [String] {
    ids.filter { !$0.hasPrefix("s") }
  }

  private func prepare(_ countOfEach: Int = 100) async {
    listSongs = createGroups(["a", "b", "c"], countOfEach)
    await load(listSongs + suggested)
  }

  private func startList(isMagic: Bool = true, maxCount: Int = queued) async {
    let context = PlayContext(
      name: "List", songs: listSongs.map { $0.managedObject }, maxCount: maxCount
    )
    if isMagic {
      player.playShuffledWithSuggestions(context: context)
    } else {
      player.playShuffled(context: context)
    }
    await vibe.list.loading?.value
    await waitForStart()
    XCTAssertEqual(vibe.list.count, listSongs.count)
  }

  private func next() async {
    player.playNext()
    await waitForStart()
  }

  private func finish() async {
    listen(199)
    await finishSong()
    await waitForStart()
  }

  private func reopenList() async {
    await vibe.list.loading?.value
    reopen()
    listSongs = listSongs.map { library.getSong(for: account, id: $0.id)! }
    await sounds.load(for: account.info)
    vibe.open(accounts: [account.info])
    await vibe.list.loading?.value
  }

  private func check(_ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(activeIds.sorted(), inactiveIds.sorted(), note, file: file, line: line)
    XCTAssertEqual(Set(activeIds).count, activeIds.count, note, file: file, line: line)
    // without shuffle, the songs come in the order of the list
    let places = Dictionary(uniqueKeysWithValues: listIds.enumerated().map { ($1, $0) })
    let order = inactiveIds.compactMap { places[$0] }
    XCTAssertEqual(order, order.sorted(), note, file: file, line: line)
  }

  // MARK: Choosing

  func testSongsComeFromTheWholeList() async {
    await prepare()
    await startList()
    let before = Set(queued)
    XCTAssertEqual(before.count, Self.queued)
    // At first, almost anything fits, and the songs of the queue come first. The clearer the vibe,
    // the more come from the rest of the list.
    var new = Set<String>()
    var count = 0
    while new.isEmpty, count < 10 {
      await finish()
      count += 1
      new = Set(queued).subtracting(before)
    }
    XCTAssertEqual(queued.count, Self.queued)
    XCTAssertFalse(new.isEmpty)
    XCTAssertTrue(new.isSubset(of: listIds))
    XCTAssertTrue(upcoming.prefix(30).contains { new.contains($0) })
    check()
  }

  func testMagicOff_IsThePlainShuffleAgain() async {
    await prepare()
    await startList(isMagic: false)
    let shuffled = activeIds
    suggestions.setOn(true)
    var count = 0
    while Set(queued).isSubset(of: shuffled), count < 10 {
      await finish()
      count += 1
    }
    XCTAssertFalse(Set(queued).isSubset(of: shuffled))
    let played = Set(activeIds.dropLast(upcoming.count))
    suggestions.setOn(false)
    let expected = shuffled.filter { !played.contains($0) }
    XCTAssertEqual(Array(upcoming.prefix(expected.count)), Array(expected.prefix(upcoming.count)))
    check()
  }

  func testPlainShuffle_NeverChanges() async {
    await prepare()
    await startList(isMagic: false)
    let shuffled = activeIds
    await next()
    await finish()
    await next()
    XCTAssertEqual(activeIds, shuffled)
  }

  func testShuffleOff_GivesTheOrderOfTheList() async {
    await prepare()
    await startList()
    for _ in 0 ..< 3 { await next() }
    let current = currentId
    player.toggleShuffle()
    XCTAssertEqual(currentId, current)
    let order = withoutSuggested(activeIds)
    XCTAssertEqual(order, listIds.filter { order.contains($0) })
  }

  /// More than fits into the queue, and every song exactly once
  func testWholeListIsPlayed_ThenTheNextRound() async {
    await prepare(70)
    await startList()
    player.setRepeatMode(.all)
    var played = [currentId]
    while !upcoming.isEmpty, played.count < 400 {
      await next()
      played.append(currentId)
    }
    XCTAssertEqual(withoutSuggested(played).sorted(), listIds.sorted())
    let last = currentId
    await next()
    XCTAssertNotEqual(currentId, last)
    XCTAssertEqual(queued.sorted(), listIds.sorted())
    check()
  }

  // MARK: What must not come

  func testRemovedAndDeletedSongs_DontComeBack() async {
    await prepare(60)
    await startList()
    var gone = Set<String>()
    for _ in 0 ..< 10 {
      let index = upcoming.firstIndex { !$0.hasPrefix("s") }!
      gone.insert(upcoming[index])
      player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
    }
    let deleted = listSongs.first { !activeIds.contains($0.id) && !gone.contains($0.id) }!
    let deletedId = deleted.id
    deleted.managedObject.managedObjectContext!.delete(deleted.managedObject)
    library.saveContext()
    listSongs.removeAll { $0 === deleted }
    await reopenList()
    player.play()
    await waitForStart()
    var played = [currentId]
    while !upcoming.isEmpty, played.count < 300 {
      await next()
      played.append(currentId)
    }
    XCTAssertTrue(gone.isDisjoint(with: played))
    XCTAssertFalse(played.contains(deletedId))
    XCTAssertEqual(withoutSuggested(played).count, listSongs.count - gone.count)
  }

  func testOffline_OnlyDownloadedSongsAreChosen() async {
    await prepare()
    let cached = Set(listIds.filter { Int($0.dropFirst())! % 2 == 0 })
    for song in listSongs where cached.contains(song.id) {
      song.relFilePath = URL(string: "song-\(song.id)")
    }
    library.saveContext()
    await startList()
    isListOnline = false
    vibe.steer()
    let songs = withoutSuggested(upcoming)
    XCTAssertTrue(songs.prefix(100).allSatisfy { cached.contains($0) }, "\(songs)")
    XCTAssertEqual(queued.count, Self.queued)
    check()
    isListOnline = true
    vibe.steer()
    XCTAssertFalse(withoutSuggested(upcoming).allSatisfy { cached.contains($0) })
  }

  // MARK: Saving

  func testRestart_GoesOnWithTheSameList() async {
    await prepare()
    await startList()
    await next()
    let before = activeIds
    await reopenList()
    XCTAssertEqual(vibe.list.count, listSongs.count)
    XCTAssertEqual(activeIds, before)
    player.play()
    await waitForStart()
    var count = 0
    while Set(activeIds).isSubset(of: before), count < 10 {
      await finish()
      count += 1
    }
    XCTAssertFalse(Set(activeIds).isSubset(of: before))
    check()
  }

  func testNewQueueAndLogout_ForgetTheList() async {
    await prepare()
    await startList()
    player.playShuffled(context: PlayContext(name: "Short", playables: Array(listSongs.prefix(9))))
    await waitForStart()
    XCTAssertFalse(vibe.list.isLoaded)
    await startList()
    vibe.forget(account.info)
    XCTAssertFalse(vibe.list.isLoaded)
    await reopenList()
    XCTAssertFalse(vibe.list.isLoaded)
  }

  /// Without an address, nothing is written down
  func testWithoutAddress_NoList() async {
    await prepare()
    address = ""
    player.playShuffledWithSuggestions(context: PlayContext(
      name: "List", songs: listSongs.map { $0.managedObject }, maxCount: Self.queued
    ))
    await waitForStart()
    XCTAssertNil(vibe.list.loading)
  }

  // MARK: At random

  func testRandomSequences() async {
    await prepare(80)
    for round in 0 ..< 15 {
      generator = TestGenerator(state: UInt64(round))
      await startList()
      var removed = Set<String>()
      var log = [String]()
      for _ in 0 ..< 20 {
        let action = Int.random(in: 0 ..< 10, using: &generator)
        log.append("\(action)")
        let current = currentId
        let count = queued.count
        switch action {
        case 0, 1, 2, 3: await next()
        case 4, 5: await finish()
        case 6:
          player.playPrevious()
          await waitForStart()
        case 7:
          guard let index = upcoming.firstIndex(where: { !$0.hasPrefix("s") }) else { continue }
          removed.insert(upcoming[index])
          player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
          XCTAssertEqual(queued.count, count - 1)
        case 8:
          suggestions.setOn(!suggestions.isOn)
          XCTAssertEqual(currentId, current)
        default:
          await reopenList()
          XCTAssertEqual(currentId, current)
          player.play()
          await waitForStart()
        }
        check("\(round) \(log)")
        XCTAssertTrue(removed.isDisjoint(with: activeIds), "\(round) \(log)")
        XCTAssertTrue(Set(queued).isSubset(of: listIds), "\(round) \(log)")
        XCTAssertGreaterThanOrEqual(withoutSuggested(upcoming).count, 60, "\(round) \(log)")
      }
    }
  }

  // MARK: Time

  func testTime_2300Songs() async { await measureSkips(767) }
  func testTime_5500Songs() async { await measureSkips(1834) }

  private func measureSkips(_ count: Int) async {
    do {
      await prepare(count)
      let begin = Date()
      let context = PlayContext(
        name: "List", songs: listSongs.map { $0.managedObject }, maxCount: 500
      )
      player.playShuffledWithSuggestions(context: context)
      let started = Date()
      await vibe.list.loading?.value
      print(
        "VIBE start \(count * 3): \(Int(started.timeIntervalSince(begin) * 1000)) ms, list ready after \(Int(Date().timeIntervalSince(started) * 1000)) ms"
      )
      await waitForStart()
      var times = [Int]()
      // both possible next songs, then the same question every second
      var forecasts = [Int](), again = [Int]()
      for _ in 0 ..< 10 {
        listen(3)
        for isFirst in [true, false] {
          let begin = Date()
          _ = musicPlayer.getSongsToPrepare()
          let time = Int(Date().timeIntervalSince(begin) * 1_000_000)
          if isFirst { forecasts.append(time / 1000) } else { again.append(time) }
        }
        let begin = Date()
        reporter.current.map { vibe.didEnd($0, end: .next) }
        vibe.willPlayNext()
        times.append(Int(Date().timeIntervalSince(begin) * 1000))
        await next()
      }
      print("VIBE skip, 500 of \(count * 3) songs queued: \(times) ms")
      print("VIBE forecast: \(forecasts) ms, unchanged: \(again) µs")
    }
  }
}
