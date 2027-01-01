//
//  VibePlayerTest.swift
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

// MARK: - VibePlayerTest

/// Everything through the real player: its buttons, likes and the ends of songs
@MainActor
final class VibePlayerTest: VibeTestCase {
  private var groupSongs = [Song]()

  override func setUp() async throws {
    try await super.setUp()
    groupSongs = createGroups(["a", "b", "c"], 40)
    // suggestions of the playlist: "s0" and so on, without a favorite of the list behind them
    await load(groupSongs + suggested)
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

  private var hows: [VibeHow] { vibe.session.plays.map { $0.how } }
  private var upcomingSongs: [String] { upcoming.filter { !$0.hasPrefix("s") } }
  private var suggestionPlaces: [Int] { upcoming.indices.filter { upcoming[$0].hasPrefix("s") } }

  private func next() async {
    player.playNext()
    await waitForStart()
  }

  /// To the end, without the user's doing
  private func finish() async {
    await seekFree(200)
    await finishSong()
    await waitForStart()
  }

  /// All of the song is heard, in larger steps
  private func seekFree(_ seconds: Int) async {
    await waitForStart()
    listen(seconds - 1)
  }

  private func like() {
    pass(3)
    _ = player.reactions?.tapLike(player.reactions!.getTarget()!)
  }

  private func check(_ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(activeIds.sorted(), inactiveIds.sorted(), note, file: file, line: line)
    XCTAssertEqual(Set(activeIds).count, activeIds.count, note, file: file, line: line)
  }

  // MARK: Next

  func testNext_PlaysASongThatSoundsDifferent() async {
    await startMagic()
    for _ in 0 ..< 5 {
      listen(5)
      let skipped = currentGroup
      await next()
      XCTAssertEqual(vibe.session.plays.dropLast().last?.how, .skipped)
      if !currentId.hasPrefix("s"), skipped != "s" { XCTAssertNotEqual(currentGroup, skipped) }
      check()
    }
  }

  func testNextInTheSecondHalf_ChangesNothing() async {
    await startMagic()
    let expected = upcoming
    listen(120)
    await next()
    XCTAssertEqual(hows, [.other, .other])
    XCTAssertEqual([currentId] + upcoming.filter { expected.contains($0) }, expected)
  }

  /// The first song of the vibe changes the next one already: VibeDiscoveryTest
  func testFinished_LeadsToTheSameGroup_FromTheFourthOn() async {
    await startMagic()
    let group = currentGroup
    await finish()
    let before = upcoming
    await finish()
    XCTAssertEqual(hows.prefix(2), [.finished, .finished])
    XCTAssertEqual([currentId] + upcoming.prefix(3), Array(before.prefix(4)))
    let songs = groups(upcoming.dropFirst(3).filter { !$0.hasPrefix("s") }.prefix(8))
    XCTAssertGreaterThanOrEqual(songs.count { String($0) == group }, 5, "\(group): \(songs)")
    check()
  }

  func testRandomFirstSong_IsOther_ATappedOneIsChosen() async {
    await startMagic()
    XCTAssertEqual(hows, [.other])
    await next()
    XCTAssertEqual(hows, [.skipped, .other])
    player.play(playerIndex: PlayerIndex(queueType: .next, index: 7))
    await waitForStart()
    XCTAssertEqual(vibe.session.plays.last?.how, .chosen)
    var context = PlayContext(name: "List", index: 4, playables: groupSongs)
    context.isKeepIndexDuringShuffle = true
    player.playShuffledWithSuggestions(context: context)
    await waitForStart()
    XCTAssertEqual(currentId, groupSongs[4].id)
    XCTAssertEqual(hows, [.chosen])
  }

  /// Who picks a song wants its sound now
  func testTappedSong_LeadsToItsGroup_FromTheNextOneOn() async {
    await startMagic()
    await next()
    let index = upcoming.firstIndex { !$0.hasPrefix("s") && $0.prefix(1) != currentId.prefix(1) }!
    player.play(playerIndex: PlayerIndex(queueType: .next, index: index))
    await waitForStart()
    let songs = groups(upcomingSongs.prefix(8))
    XCTAssertGreaterThanOrEqual(songs.count { String($0) == currentGroup }, 6, songs)
  }

  func testSongQueuedByHand_ComesFirst() async {
    await startMagic()
    player.insertUserQueue(playables: [songs[0]])
    player.insertContextQueue(playables: [songs[1]])
    await next()
    XCTAssertEqual(currentId, songs[0].id)
    await next()
    XCTAssertEqual(currentId, songs[1].id)
    check()
  }

  func testMovedSong_StaysWhereItIs() async {
    await startMagic()
    let moved = upcomingSongs[20]
    let from = upcoming.firstIndex(of: moved)!
    player.movePlayable(
      from: PlayerIndex(queueType: .next, index: from), to: PlayerIndex(queueType: .next, index: 4)
    )
    XCTAssertEqual(upcoming[4], moved)
    await next()
    XCTAssertEqual(upcoming[3], moved)
    await next()
    XCTAssertEqual(upcoming[2], moved)
  }

  // MARK: Opinions

  func testLike_CountsAtOnce_AndUndoTakesItBack() async {
    await startMagic()
    listen(30)
    let group = currentGroup
    let current = currentId
    pass(3)
    let reaction = player.reactions!.tapLike(player.reactions!.getTarget()!)!
    XCTAssertEqual(hows, [.liked])
    XCTAssertEqual(currentId, current)
    if group != "s" {
      let next = groups(upcomingSongs.prefix(8))
      XCTAssertGreaterThanOrEqual(next.count { String($0) == group }, 5, next)
    }
    player.reactions?.undo(reaction)
    XCTAssertEqual(hows, [.other])
    XCTAssertEqual(currentId, current)
    check()
  }

  func testThumbsDown_BeatsALike_AndUndoRestoresIt() async {
    await startMagic()
    listen(150)
    let play = reporter.current!.id
    let group = currentGroup
    like()
    pass(3)
    let down = player.reactions!.tapDislike(player.reactions!.getTarget()!)!
    await waitForStart()
    func how() -> VibeHow? { vibe.session.plays.first { $0.id == play }?.how }
    XCTAssertEqual(how(), .skipped)
    if group != "s", currentGroup != "s" { XCTAssertNotEqual(currentGroup, group) }
    player.reactions!.undo(down)
    XCTAssertEqual(how(), .liked)
    check()
  }

  /// It waits in the stream already: anything else would play after a gap, or the wrong song
  func testPreloadedSong_StaysTheNextOne() async {
    await startMagic()
    await waitForStart()
    listen(195)
    let next = upcoming[0]
    // checked by a timer
    await waitUntil("preloaded") { backendPlayer.nextPreloadedPlayable != nil }
    XCTAssertEqual(backendPlayer.nextPreloadedPlayable?.id, next)
    like()
    XCTAssertEqual(upcoming[0], next)
    await finishSong()
    XCTAssertEqual(currentId, next)
  }

  /// The first song after a start has no finished one before it
  func testNextWithAPreloadedSong_StartsAtOnce() async {
    await startMagic()
    listen(195)
    await waitUntil("preloaded") { backendPlayer.nextPreloadedPlayable != nil }
    let preloaded = upcoming[0]
    await next()
    XCTAssertEqual(currentId, preloaded, "late in the song, this is no skip")
    XCTAssertEqual(stream.mockElapsedTime, 0, "the old song would play on")
  }

  // MARK: Repeat

  func testRepeatOne_StaysAtTheSong() async {
    await startMagic()
    player.setRepeatMode(.single)
    let before = Set(activeIds)
    let current = currentId
    await finish()
    await finish()
    XCTAssertEqual(currentId, current)
    XCTAssertEqual(hows.prefix(2), [.finished, .finished])
    XCTAssertEqual(Set(activeIds), before)
    check()
  }

  func testRepeatAll_StartsANewRound_WithoutLosingASong() async {
    for isNextPressed in [true, false] {
      let songs = Array(groupSongs.prefix(6) + groupSongs.suffix(6))
      await startMagic(songs)
      player.setRepeatMode(.all)
      while !upcoming.isEmpty { await next() }
      let last = currentId
      if isNextPressed { await next() } else { await finish() }
      XCTAssertNotEqual(currentId, last)
      XCTAssertEqual(
        Set(activeIds.filter { !$0.hasPrefix("s") }), Set(songs.map { $0.id }), "\(isNextPressed)"
      )
      XCTAssertGreaterThanOrEqual(upcomingSongs.count, 10)
      check()
    }
  }

  /// The first song of the next round waits in the stream already
  func testThumbsDownBeforeTheNextRound_LeadsToAnotherSound() async {
    // In a short list, no song coming again so soon is more important than another sound
    let songs = Array(groupSongs.prefix(30) + groupSongs.suffix(30))
    for _ in 0 ..< 5 {
      await startMagic(songs)
      suggestions.setOn(true)
      player.setRepeatMode(.all)
      while !upcoming.isEmpty { await next() }
      guard currentGroup != "s" else { continue }
      let last = currentGroup
      listen(195)
      await waitUntil("preloaded") { backendPlayer.nextPreloadedPlayable != nil }
      _ = player.reactions!.tapDislike(player.reactions!.getTarget()!)
      await waitForStart()
      XCTAssertNotEqual(currentGroup, last)
      XCTAssertEqual(upcomingSongs.count, songs.count - 1)
      check()
    }
  }

  // MARK: Switches

  func testSuggestions_KeepTheirPlacesAndMarks() async {
    await startMagic()
    let places = suggestionPlaces
    XCTAssertFalse(places.isEmpty)
    like()
    XCTAssertEqual(suggestionPlaces, places)
    for song in queue.getAllNextQueueItems() {
      XCTAssertEqual(suggestions.getMark(of: song) != nil, song.id.hasPrefix("s"))
    }
  }

  func testMagicOff_IsThePlainShuffleAgain() async {
    player.playShuffled(context: PlayContext(name: "List", playables: groupSongs))
    await waitForStart()
    let shuffled = activeIds
    suggestions.setOn(true)
    like()
    XCTAssertNotEqual(upcomingSongs, Array(shuffled.dropFirst()))
    suggestions.setOn(false)
    XCTAssertEqual(activeIds, shuffled)
    check()
  }

  func testPlainShuffle_NeverChanges() async {
    player.playShuffled(context: PlayContext(name: "List", playables: groupSongs))
    await waitForStart()
    let shuffled = activeIds
    await next()
    like()
    await finish()
    await next()
    XCTAssertEqual(activeIds, shuffled)
  }

  func testShuffleOff_GivesTheOriginalOrder() async {
    await startMagic()
    for _ in 0 ..< 3 { await next() }
    like()
    let current = currentId
    player.toggleShuffle()
    XCTAssertEqual(currentId, current)
    XCTAssertEqual(
      activeIds.filter { !$0.hasPrefix("s") },
      groupSongs.map { $0.id }.filter { activeIds.contains($0) }
    )
    XCTAssertEqual(activeIds.count { !$0.hasPrefix("s") }, groupSongs.count)
  }

  func testTouchedList_IsLeftAlone_ButASkipCounts() async {
    await startMagic()
    vibe.touchChecks["test"] = { true }
    let before = upcoming
    like()
    XCTAssertEqual(upcoming, before)
    XCTAssertEqual(hows, [.liked])
  }

  func testLogout_ForgetsTheSession() async {
    await startMagic()
    await next()
    reporter.onReset = { [unowned self] in
      sounds.reset($0)
      vibe.forget($0)
    }
    reporter.logout(account.info)
    XCTAssertEqual(hows, [])
    XCTAssertNil(sounds.getSounds(for: account.info))
  }

  /// Without an address, nothing is written down
  func testWithoutAddress_NoSession() async {
    address = ""
    await startMagic()
    await next()
    XCTAssertEqual(vibe.session, VibeSession())
  }

  // MARK: Everything at random

  func testRandomSequences_1() async { await playAtRandom(0 ..< 50) }
  func testRandomSequences_2() async { await playAtRandom(50 ..< 100) }
  func testRandomSequences_3() async { await playAtRandom(100 ..< 150) }
  func testRandomSequences_4() async { await playAtRandom(150 ..< 200) }

  func testRandomSequences_PlainShuffleStays() async {
    for round in 0 ..< 20 {
      generator = TestGenerator(state: UInt64(round))
      player.playShuffled(context: PlayContext(name: "List", playables: groupSongs))
      await waitForStart()
      let shuffled = activeIds
      for _ in 0 ..< 10 {
        switch Int.random(in: 0 ..< 4, using: &generator) {
        case 0: await next()
        case 1: await finish()
        case 2: like()
        default:
          player.playPrevious()
          await waitForStart()
        }
        XCTAssertEqual(activeIds, shuffled, "\(round)")
      }
    }
  }

  private func playAtRandom(_ rounds: Range<Int>) async {
    let extraIds = songs.map { $0.id }
    for round in rounds {
      generator = TestGenerator(state: UInt64(round))
      await startMagic(Array(groupSongs.shuffled(using: &generator).prefix(40)))
      var members = Set(activeIds.filter { !$0.hasPrefix("s") })
      var log = [String]()
      for _ in 0 ..< 12 {
        let action = Int.random(in: 0 ..< 10, using: &generator)
        log.append("\(action)")
        let current = currentId
        switch action {
        case 0, 1, 2: await next()
        case 3: await finish()
        case 4:
          like()
          XCTAssertEqual(currentId, current)
        case 5:
          player.playPrevious()
          await waitForStart()
        case 6:
          guard let index = upcoming.firstIndex(where: { !$0.hasPrefix("s") }) else { continue }
          members.remove(upcoming[index])
          player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
          XCTAssertEqual(currentId, current)
        case 8:
          let id = extraIds.randomElement(using: &generator)!
          guard !activeIds.contains(id) else { continue }
          player.insertContextQueue(playables: [library.getSong(for: account, id: id)!])
          members.insert(id)
          XCTAssertEqual(upcoming.first, id)
          XCTAssertEqual(currentId, current)
        case 7:
          suggestions.setOn(!suggestions.isOn)
          XCTAssertEqual(currentId, current)
        default:
          reopen()
          groupSongs = groupSongs.map { library.getSong(for: account, id: $0.id)! }
          await sounds.load(for: account.info)
          XCTAssertEqual(currentId, current)
          player.play()
          await waitForStart()
        }
        check("\(round) \(log)")
        XCTAssertEqual(
          Set(activeIds.filter { !$0.hasPrefix("s") }), members,
          "\(round) \(log)"
        )
        XCTAssertTrue(
          activeIds.filter { $0.hasPrefix("s") && $0 != currentId }.allSatisfy { id in
            // with a like it is a favorite, no longer a suggestion
            let song = library.getSong(for: account, id: id)!
            return song.isFavorite || suggestions.getMark(of: song) != nil
          }, "\(round) \(log)"
        )
      }
    }
  }
}
