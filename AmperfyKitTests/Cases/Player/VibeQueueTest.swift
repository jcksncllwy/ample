//
//  VibeQueueTest.swift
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

// MARK: - VibeTestCase

/// Songs of three groups that sound clearly different
@MainActor
class VibeTestCase: ListeningPlayerTestCase {
  struct TestGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var value = state
      value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
      value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
      return value ^ (value >> 31)
    }
  }

  var vibe: VibeQueue!
  var sounds: SoundsStore!
  var isListOnline = true
  var generator = TestGenerator(state: 1)

  func createVibe(
    isOnCB: @escaping () -> Bool,
    isSuggestionCB: @escaping (AbstractPlayable) -> Bool,
    isFixedCB: @escaping (AbstractPlayable) -> Bool
  )
    -> VibeQueue {
    let listeningFolder = folder.appendingPathComponent("Listening", isDirectory: true)
    sounds = SoundsStore(
      folder: listeningFolder,
      getReportsCB: { [unowned self] in reporter.getReports(for: $0) },
      isOnlineCB: { true }
    )
    return VibeQueue(
      playerStatus: library.getPlayerData(),
      queueHandler: queue,
      sounds: sounds,
      store: VibeSessionStore(folder: listeningFolder),
      list: VibeList(folder: listeningFolder, loadCB: storage.loadVibeListSongs),
      isOnCB: isOnCB,
      isSuggestionCB: isSuggestionCB,
      isFixedCB: isFixedCB,
      isOnlineCB: { [unowned self] in isListOnline },
      isAllowedCB: { [unowned self] in !suggestions.withoutSuggestions([$0]).isEmpty },
      getKeptOutIdsCB: { [unowned self] in suggestions.getKeptOutIds(for: $0) }
    )
  }

  // MARK: Helper

  /// "a7" is the 8th song of group a. Two songs per artist.
  func createGroups(_ names: [String], _ count: Int, perArtist: Int = 2) -> [Song] {
    let songs = names.flatMap { name in
      (0 ..< count).map { index in
        let song = library.createSong(account: account)
        song.id = "\(name)\(index)"
        song.title = "Title \(name)\(index)"
        let artist = library.createArtist(account: account)
        artist.id = "artist-\(name)\(index / perArtist)"
        artist.name = "Artist \(name)\(index / perArtist)"
        song.artist = artist
        song.remoteDuration = 200
        // without a size it isn't available to the user
        song.size = 1000
        return song
      }
    }
    library.saveContext()
    return songs
  }

  /// Every group has its own direction
  func load(
    _ songs: [Song], without unknown: Set<String> = [],
    directionCB: (String) -> Int = { Int($0.unicodeScalars.first!.value) % 3 }
  ) async {
    let known = songs.map { $0.id }.filter { !unknown.contains($0) }.sorted()
    var bytes = Data()
    for id in known {
      let direction = directionCB(id)
      for number in 0 ..< 18 {
        let noise = Int.random(in: -25 ... 25, using: &generator)
        bytes.append(UInt8(bitPattern: Int8(number % 3 == direction ? 70 + noise : noise)))
      }
    }
    let answer: [String: Any] = [
      "version": 1, "set": "s", "dims": 18, "limits": ["unlike": 0.5, "copy": 0.9999],
      "ids": known, "vectors": bytes.base64EncodedString(),
    ]
    service.pool = String(
      decoding: try! JSONSerialization.data(withJSONObject: answer), as: UTF8.self
    )
    await sounds.refresh(for: account.info)
    XCTAssertEqual(sounds.getSounds(for: account.info)?.count, known.count)
  }

  var currentId: String { player.currentlyPlaying?.id ?? "" }
  var currentGroup: String { String(currentId.prefix(1)) }
  var upcoming: [String] { queue.getAllNextQueueItems().map { $0.id } }
  var activeIds: [String] {
    library.getPlayerData().activeQueue.playables.map { $0.id }
  }

  var inactiveIds: [String] {
    library.getPlayerData().inactiveQueue.playables.map { $0.id }
  }

  func groups(_ ids: some Sequence<String>) -> String {
    ids.map { String($0.prefix(1)) }.joined()
  }
}

// MARK: - VibeQueueTest

/// The queue alone: the test says what happens to the songs
@MainActor
final class VibeQueueTest: VibeTestCase {
  private var isOn = true
  private var fixed = Set<String>()

  override func open() {
    super.open()
    vibe = createVibe(
      isOnCB: { [unowned self] in isOn },
      isSuggestionCB: { $0.id.hasPrefix("s") },
      isFixedCB: { [unowned self] in fixed.contains($0.id) }
    )
  }

  // MARK: Helper

  private func startShuffled(_ songs: [Song]) {
    fixed.removeAll()
    vibe.startNewQueue()
    player.playShuffled(context: PlayContext(name: "List", playables: songs))
    vibe.didShuffle()
    didStart()
  }

  private func didStart(isChosen: Bool = false) {
    guard let play = reporter.current else { return }
    vibe.didStart(play, isChosen: isChosen)
  }

  private func end(_ end: ListeningEnd, heard: Double) {
    guard let play = reporter.current else { return }
    vibe.didEnd(play: play.id, end: end, heard: heard, position: heard, duration: 200)
  }

  private func skip() {
    end(.next, heard: 3)
    vibe.steer()
    player.playNext()
    didStart()
  }

  private func finish() {
    end(.finished, heard: 200)
    player.playNext()
    didStart()
    vibe.steer(keep: VibeRules.keptAfterFinished)
  }

  // MARK: The vibe

  func testSkipUntilItFits_ThenItStays_AndASkipLeadsToAnotherOne() async {
    let songs = createGroups(["a", "b", "c"], 60)
    await load(songs)
    startShuffled(songs)
    print("VIBE shuffled:            \(currentGroup) | \(groups(upcoming.prefix(20)))")
    for _ in 0 ..< 2 {
      // what doesn't fit is skipped, also among the kept songs
      var count = 0
      while currentGroup != "b", count < 20 {
        skip()
        count += 1
        print("VIBE skipped:             \(currentGroup) | \(groups(upcoming.prefix(20)))")
      }
      XCTAssertEqual(currentGroup, "b")
      finish()
      print("VIBE finished:            \(currentGroup) | \(groups(upcoming.prefix(20)))")
    }
    // from the fourth on. One in six may wander.
    let next = groups(upcoming.dropFirst(VibeRules.keptAfterFinished).prefix(12))
    XCTAssertGreaterThanOrEqual(next.count { $0 == "b" }, 9, next)
    // one of the three kept songs may play now
    while currentGroup != "b" { skip() }
    skip()
    print("VIBE skipped:             \(currentGroup) | \(groups(upcoming.prefix(20)))")
    XCTAssertNotEqual(currentGroup, "b")
  }

  /// One skip is mild, two in a row leave a new vibe
  func testTwoSkipsInARow_LeaveANewVibe() async {
    let songs = createGroups(["a", "b", "c"], 60)
    await load(songs)
    startShuffled(songs)
    while currentGroup != "b" { skip() }
    finish()
    while currentGroup != "b" { end(.other, heard: 1); player.playNext(); didStart() }
    print("VIBE one of b finished:   \(currentGroup) | \(groups(upcoming.prefix(20)))")
    skip()
    print("VIBE one skip:            \(currentGroup) | \(groups(upcoming.prefix(20)))")
    XCTAssertNotEqual(currentGroup, "b")
    XCTAssertGreaterThan(groups(upcoming.prefix(20)).count { $0 == "b" }, 10)
    let second = currentGroup
    skip()
    print("VIBE two skips:           \(currentGroup) | \(groups(upcoming.prefix(20)))")
    // neither the old vibe nor what was skipped after it
    let others = Set(["a", "b", "c"]).subtracting(["b", second])
    XCTAssertTrue(others.contains(currentGroup))
    XCTAssertEqual(Set(groups(upcoming.prefix(15)).map { String($0) }), others)
    finish()
    print("VIBE one finished:        \(currentGroup) | \(groups(upcoming.prefix(20)))")
  }

  func testLike_CountsAtOnce() async {
    let songs = createGroups(["a", "b", "c"], 40)
    await load(songs)
    startShuffled(songs)
    let group = currentGroup
    let current = currentId
    vibe.add(.liked, statement: "1", play: reporter.current!.id)
    XCTAssertTrue(vibe.steer())
    XCTAssertEqual(currentId, current)
    let next = groups(upcoming.prefix(10))
    XCTAssertGreaterThanOrEqual(next.count { String($0) == group }, 7, next)
  }

  func testAfterFinished_TheNextThreeStay() async {
    let songs = createGroups(["a", "b", "c"], 40)
    await load(songs)
    startShuffled(songs)
    let before = upcoming
    finish()
    XCTAssertEqual(Array(upcoming.prefix(3)), Array(before[1 ... 3]))
    XCTAssertNotEqual(upcoming, Array(before.dropFirst()))
  }

  func testSortByTurn_IsTheShuffleAgain() async {
    let songs = createGroups(["a", "b", "c"], 40)
    await load(songs)
    startShuffled(songs)
    let shuffled = activeIds
    for _ in 0 ..< 4 { skip() }
    XCTAssertNotEqual(activeIds, shuffled)
    vibe.sortByTurn()
    let played = Set(activeIds.prefix(5))
    XCTAssertEqual(upcoming, shuffled.filter { !played.contains($0) })
  }

  // MARK: No steering

  func testWithoutSoundsOrMagic_TheShuffleStays() async {
    let songs = createGroups(["a", "b", "c"], 20)
    startShuffled(songs)
    var shuffled = activeIds
    skip()
    finish()
    XCTAssertEqual(activeIds, shuffled, "nothing downloaded")

    await load(songs, without: Set(songs.map { $0.id }.shuffled().prefix(45)))
    startShuffled(songs)
    shuffled = activeIds
    skip()
    XCTAssertEqual(activeIds, shuffled, "too few sounds")

    isOn = false
    now += SoundsStore.refreshInterval + 1
    sounds.reset(account.info)
    await load(songs)
    startShuffled(songs)
    shuffled = activeIds
    skip()
    finish()
    XCTAssertEqual(activeIds, shuffled, "plain shuffle")

    isOn = true
    player.toggleShuffle()
    let ordered = activeIds
    XCTAssertFalse(vibe.steer())
    XCTAssertFalse(vibe.sortByTurn())
    XCTAssertEqual(activeIds, ordered, "no shuffle")
  }

  /// Autoplay appends songs, and then the sparkle goes off before anything is steered again
  func testMagicOff_AppendedSongsStayBehind() async {
    let songs = createGroups(["a", "b", "c"], 20)
    let extra = createGroups(["x"], 3)
    await load(songs)
    startShuffled(songs)
    let shuffled = activeIds
    skip()
    skip()
    player.appendContextQueue(playables: extra)
    let appended = Array(upcoming.suffix(3))
    XCTAssertEqual(Set(appended), Set(extra.map { $0.id }))
    let played = Set(activeIds.dropLast(upcoming.count))
    XCTAssertTrue(vibe.sortByTurn())
    XCTAssertEqual(upcoming, shuffled.filter { !played.contains($0) } + appended)
  }

  // MARK: Everything at random

  /// Whatever happens: no song is lost or doubled, and the playing song stays the same
  /// At most 2 songs of an artist among 10, with 8 artists of 5 songs in every group
  func testSongsOfAnArtist_AreNotCloseTogether() async {
    let songs = createGroups(["a", "b", "c"], 40, perArtist: 5)
    let artists = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.artist!.id) })
    await load(songs)
    for round in 0 ..< 20 {
      generator = TestGenerator(state: UInt64(round))
      startShuffled(songs)
      // the first song after a plain shuffle is chosen with nothing before it
      skip()
      for step in 0 ..< 10 {
        if Bool.random(using: &generator) { skip() } else { finish() }
        let played = activeIds.prefix(activeIds.count - upcoming.count)
        let line = (played.suffix(10) + upcoming.prefix(17)).map { artists[$0]! }
        for start in 0 ... line.count - 10 {
          let counts = Dictionary(grouping: line[start ..< start + 10]) { $0 }.mapValues(\.count)
          XCTAssertLessThanOrEqual(counts.values.max()!, 2, "\(round) \(step) \(line)")
        }
      }
    }
  }

  private func check(_ note: String) {
    XCTAssertEqual(activeIds.sorted(), inactiveIds.sorted(), note)
    XCTAssertEqual(Set(activeIds).count, activeIds.count, note)
  }

  func testRandomSequences() async {
    let songs = createGroups(["a", "b", "c"], 20)
    let suggestions = createGroups(["s"], 8)
    let extra = createGroups(["x"], 12)
    await load(songs + suggestions + extra, without: ["a3", "b7", "c11", "s2", "s5"])
    // each start and move is saved to a file, so a sequence takes some time
    for round in 0 ..< 40 {
      generator = TestGenerator(state: UInt64(round))
      isOn = true
      startShuffled(songs)
      var unusedSuggestions = suggestions.shuffled(using: &generator)
      var unusedExtra = extra.shuffled(using: &generator)
      var log = [String]()
      for _ in 0 ..< 15 {
        let action = Int.random(in: 0 ..< 10, using: &generator)
        log.append("\(action)")
        let members = Set(activeIds)
        switch action {
        case 0, 1, 2:
          guard !upcoming.isEmpty else { continue }
          skip()
          XCTAssertEqual(Set(activeIds), members)
        case 3, 4:
          guard !upcoming.isEmpty else { continue }
          finish()
          XCTAssertEqual(Set(activeIds), members)
        case 5:
          let current = currentId
          vibe.add(.liked, statement: "\(log.count)", play: reporter.current!.id)
          vibe.steer()
          XCTAssertEqual(currentId, current)
          XCTAssertEqual(Set(activeIds), members)
        case 6:
          end(.previous, heard: 3)
          player.playPrevious()
          didStart()
          XCTAssertEqual(Set(activeIds), members)
        case 7:
          guard upcoming.count > 1 else { continue }
          let index = Int.random(in: 0 ..< upcoming.count, using: &generator)
          let removed = upcoming[index]
          player.removePlayable(at: PlayerIndex(queueType: .next, index: index))
          XCTAssertEqual(Set(activeIds), members.subtracting([removed]))
        case 8:
          guard let song = unusedExtra.popLast() else { continue }
          fixed.insert(song.id)
          player.insertContextQueue(playables: [song])
          XCTAssertEqual(upcoming.first, song.id)
          vibe.steer()
          XCTAssertEqual(upcoming.first, song.id, "stays where the user has put it")
        default:
          if Bool.random(using: &generator), let song = unusedSuggestions.popLast() {
            let index = Int.random(in: 0 ... upcoming.count, using: &generator)
            queue.insertIntoContextQueue([(song, index)])
            let places = upcoming.indices.filter { upcoming[$0].hasPrefix("s") }
            vibe.steer()
            XCTAssertEqual(upcoming.indices.filter { upcoming[$0].hasPrefix("s") }, places)
          } else {
            isOn.toggle()
            if !isOn { vibe.sortByTurn() }
          }
        }
        check("\(round) \(log)")
      }
      // songs start a moment later: not after the database is gone
      await waitForStart()
      player.toggleShuffle()
      XCTAssertEqual(
        activeIds.filter { !$0.hasPrefix("s") && !$0.hasPrefix("x") },
        songs.map { $0.id }.filter { activeIds.contains($0) }, "original order, \(round) \(log)"
      )
    }
  }

  func testRestart_GoesOnWithTheSameSession() async {
    let songs = createGroups(["a", "b", "c"], 40)
    await load(songs)
    startShuffled(songs)
    skip()
    finish()
    finish()
    let session = vibe.session
    let before = activeIds
    let current = currentId
    reopen()
    XCTAssertEqual(vibe.session, session)
    XCTAssertEqual(activeIds, before)
    XCTAssertEqual(currentId, current)
    await sounds.load(for: account.info)
    XCTAssertTrue(vibe.steer())
    XCTAssertEqual(Set(activeIds), Set(before))
    XCTAssertEqual(currentId, current)
  }

  // MARK: Time

  /// All of a skip that happens before the next song can start
  func testTime_SkipWith500Songs() async {
    let songs = createGroups(["a", "b", "c", "d", "e"], 100)
    await load(songs)
    startShuffled(songs)
    var times = [Double]()
    for _ in 0 ..< 10 {
      end(.next, heard: 3)
      let start = Date()
      XCTAssertTrue(vibe.steer())
      times.append(Date().timeIntervalSince(start) * 1000)
      player.playNext()
      didStart()
    }
    print("VIBE steer and save, 500 songs: \(times.map { Int($0) }) ms")
  }
}
