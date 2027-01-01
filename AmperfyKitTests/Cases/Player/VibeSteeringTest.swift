//
//  VibeSteeringTest.swift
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

// MARK: - VibeSteeringTest

/// The steering against the reference, whose results are in steer-cases.json
final class VibeSteeringTest: XCTestCase {
  private struct Reference: Decodable {
    struct Song: Decodable {
      let id: String
      let artists: Set<String>
      let title: String
      let turn: Int?
      let suggested: Bool?
      let how: VibeHow?
    }

    struct Case: Decodable {
      let name: String
      let queue: [Song]
      let played: [Song]
      let vectors: [String: [Double]]
      let keep: Int
      let limits: VibeLimits
      let order: [String]
    }

    let version: Int
    let cases: [Case]
  }

  private let limits = VibeLimits(unlike: 0.49, copy: 0.98)

  // MARK: Helper

  private func song(
    _ id: String, _ vector: [Double]? = nil, artist: String? = nil, title: String? = nil
  )
    -> VibeSong {
    let length = vector.map { VibeSteering.dot($0, $0).squareRoot() } ?? 1
    return VibeSong(
      id: id, artists: [artist ?? "artist \(id)"], title: title ?? "title \(id)",
      vector: vector?.map { $0 / length }
    )
  }

  private func queue(_ songs: [VibeSong], suggested: Set<Int> = [])
    -> [VibeSteering.Upcoming] {
    songs.enumerated().map {
      .init(song: $0.element, turn: $0.offset, isSuggested: suggested.contains($0.offset))
    }
  }

  private func played(_ song: VibeSong, _ how: VibeHow) -> VibeSteering.Played {
    .init(song: song, how: how)
  }

  // MARK: The reference

  func testReference_AllCasesHaveExactlyItsOrder() throws {
    let reference = try JSONDecoder().decode(
      Reference.self, from: getTestFileData(name: "steer-cases", withExtension: "json")
    )
    XCTAssertEqual(reference.version, 1)
    XCTAssertGreaterThanOrEqual(reference.cases.count, 10)
    for test in reference.cases {
      func convert(_ song: Reference.Song) -> VibeSong {
        VibeSong(
          id: song.id, artists: song.artists, title: song.title, vector: test.vectors[song.id]
        )
      }
      let order = VibeSteering.steer(
        queue: test.queue.map {
          .init(song: convert($0), turn: $0.turn!, isSuggested: $0.suggested!)
        },
        played: test.played.map { .init(song: convert($0), how: $0.how!) },
        keep: test.keep,
        limits: test.limits
      )
      XCTAssertEqual(order.map { test.queue[$0].id }, test.order, test.name)
    }
  }

  // MARK: Rules

  func testEmptyQueue_AndKeepingMoreThanThereIs() {
    XCTAssertEqual(VibeSteering.steer(queue: [], played: [], limits: limits), [])
    let songs = queue([song("a"), song("b")])
    XCTAssertEqual(
      VibeSteering.steer(queue: songs, played: [], keep: 3, limits: limits), [0, 1]
    )
  }

  func testNothingKnown_KeepsTheShuffle() {
    let songs = queue((0 ..< 60).map { song("\($0)", [Double($0 % 7) - 3, 1, 2]) })
    let order = VibeSteering.steer(
      queue: songs, played: [], limits: VibeLimits(unlike: 0.5, copy: 2)
    )
    XCTAssertEqual(order, Array(0 ..< 60))
  }

  func testSuggestions_KeepTheirPlaces() {
    let places: Set<Int> = [3, 7, 11, 30, 41]
    let songs = queue(
      (0 ..< 50).map { song("\($0)", [cos(Double($0)), sin(Double($0))]) }, suggested: places
    )
    let order = VibeSteering.steer(
      queue: songs, played: [played(song("x", [1, 0]), .finished)],
      limits: VibeLimits(unlike: 0.5, copy: 2)
    )
    XCTAssertEqual(order.sorted(), Array(0 ..< 50))
    XCTAssertNotEqual(order, Array(0 ..< 50))
    XCTAssertEqual(Set(order.indices.filter { songs[order[$0]].isSuggested }), places)
  }

  func testAfterASkip_TheNextSongSoundsDifferent() {
    let alike = (0 ..< 30).map { song("a\($0)", [1, Double($0) / 100]) }
    let songs = queue(alike + [song("b", [-1, 0.1])])
    let order = VibeSteering.steer(
      queue: songs, played: [played(song("x", [1, 0]), .skipped)], limits: limits
    )
    XCTAssertEqual(order.first, 30)
  }

  func testOnlySimilarSongsLeft_StillGivesOne() {
    let songs = queue((0 ..< 5).map { song("a\($0)", [1, Double($0) / 100], artist: "one") })
    let order = VibeSteering.steer(
      queue: songs, played: [played(song("x", [1, 0], artist: "one"), .skipped)], limits: limits
    )
    XCTAssertEqual(order.sorted(), Array(0 ..< 5))
  }

  /// Only the last plays are saved, and the number of those before
  func testOlderPlays_CountAsPlaces() {
    let songs = queue((0 ..< 80).map { index -> VibeSong in
      let angle = Double(index)
      return song("\(index)", index % 5 == 0 ? nil : [cos(angle), sin(angle)])
    })
    let all = (0 ..< 100).map { index -> VibeSteering.Played in
      let how: VibeHow = index % 4 == 0 ? .skipped : index % 9 == 0 ? .liked : .finished
      return played(song("p\(index)", [sin(Double(index)), 0.5]), how)
    }
    XCTAssertEqual(
      VibeSteering.steer(queue: songs, played: all, limits: limits),
      VibeSteering.steer(
        queue: songs, played: all.suffix(VibeRules.savedPlays),
        olderCount: all.count - VibeRules.savedPlays, limits: limits
      )
    )
    XCTAssertGreaterThanOrEqual(VibeRules.savedPlays, VibeRules.memory)
    XCTAssertGreaterThanOrEqual(VibeRules.savedPlays, VibeRules.copyWithin)
  }

  // MARK: Skips

  func testHold_GrowsEvenlyWithTheSongsHeard() {
    let first = (0 ... 7).map { VibeSteering.getHold(settled: $0, skips: 1) }
    let second = (0 ... 7).map { VibeSteering.getHold(settled: $0, skips: 2) }
    for (value, expected) in zip(first, [0.65, 0.65, 0.7125, 0.775, 0.8375, 0.9, 0.9, 0.9]) {
      XCTAssertEqual(value, expected, accuracy: 1e-9)
    }
    for (value, expected) in zip(second, [0, 0, 0.1625, 0.325, 0.4875, 0.65, 0.65, 0.65]) {
      XCTAssertEqual(value, expected, accuracy: 1e-9)
    }
    for settled in 0 ... 7 {
      XCTAssertEqual(VibeSteering.getHold(settled: settled, skips: 0), 1)
      XCTAssertEqual(VibeSteering.getHold(settled: settled, skips: 3), 0)
    }
  }

  func testDiscovery_EndsWithASongThatSaysSomething() {
    let sound = song("x", [1, 0])
    func isFound(_ plays: [VibeSteering.Played]) -> Bool {
      VibeSteering.getVibe(of: plays).isFound
    }
    XCTAssertFalse(isFound([]))
    XCTAssertFalse(isFound([played(sound, .other), played(sound, .skipped)]))
    for how in [VibeHow.finished, .liked, .chosen] {
      XCTAssertTrue(isFound([played(sound, how)]))
      XCTAssertFalse(isFound([played(song("y"), how)]), "without a sound")
      XCTAssertTrue(isFound([played(sound, how), played(sound, .skipped)]))
      XCTAssertFalse(
        isFound([played(sound, how), played(sound, .skipped), played(sound, .skipped)])
      )
    }
  }

  func testHeadOfTitle() {
    for title in ["Song", "SONG (Live)", "Song - 2011 Remaster", " Song [Mono] (x)"] {
      XCTAssertEqual(VibeSteering.getHead(of: title), "song", title)
    }
    XCTAssertEqual(VibeSteering.getHead(of: "(Intro)"), "(intro)")
    XCTAssertEqual(VibeSteering.getHead(of: "Straße"), VibeSteering.getHead(of: "STRASSE"))
  }

  // MARK: Time

  func testTime_500Songs() {
    var number: UInt64 = 1
    func random() -> Double {
      number = number &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Double(number >> 40) / Double(1 << 24) - 0.5
    }
    func randomSong(_ id: String) -> VibeSong { song(id, (0 ..< 48).map { _ in random() }) }
    let songs = queue((0 ..< 500).map { randomSong("\($0)") })
    let history = (0 ..< 40).map { played(randomSong("p\($0)"), .finished) }
    let start = Date()
    for _ in 0 ..< 10 {
      _ = VibeSteering.steer(queue: songs, played: history, limits: limits)
    }
    let time = Date().timeIntervalSince(start) / 10
    print("VIBE steering 500 songs: \(time * 1000) ms")
    // a debug build on a busy Mac. A release build takes about a millisecond.
    XCTAssertLessThan(time, 1)
  }
}
