//
//  SuggestionPoolTest.swift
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

// MARK: - SuggestionPoolTest

/// Suggestions of the service instead of a playlist
@MainActor
final class SuggestionPoolTest: ListeningPlayerTestCase {
  private var pool: PoolSuggestionSource!
  private var searched = [String]()
  private var reactions: SongReactions { player.reactions! }

  override func createSource() -> SuggestionSource {
    pool = PoolSuggestionSource(
      library: library,
      folder: folder.appendingPathComponent("Listening", isDirectory: true),
      getReportsCB: { [unowned self] in reporter.getReports(for: $0) },
      hasOpenBurstsCB: { [unowned self] in reporter.hasBursts(for: $0) },
      searchCB: { [unowned self] in searched.append($1) }
    )
    let playlist = super.createSource() as! PlaylistSuggestionSource
    return SelectedSuggestionSource(pool: pool, playlist: playlist)
  }

  override func open() {
    super.open()
    reporter.onAccepted = { [unowned self] _ in
      suggestions.refresh(for: account, isForced: true)
    }
    reporter.onReset = { [unowned self] in suggestions.resetPool(for: $0) }
  }

  // MARK: Helper

  private func entry(_ id: String?, _ values: [String: Any] = [:]) -> [String: Any] {
    var result: [String: Any] = [
      "key": "k-\(id ?? "none")", "id": id ?? NSNull(), "title": "Title \(id ?? "")",
      "artist": "Artist \(id ?? "")", "album": "", "reason": "Because you like X",
      "behind": ["Artist f3"], "added": "2026-12-20T10:00:00Z", "last_played": NSNull(),
      "listens": 1, "listens_to_keep": 3, "skip_days": 0, "skip_days_to_reject": 2, "likes": 0,
    ]
    result.merge(values) { $1 }
    return result
  }

  private func setPool(
    _ songs: [[String: Any]], left: [[String: Any]] = [], keepOut: [String] = [],
    likes: [String: Int] = [:]
  ) {
    let answer: [String: Any] = [
      "version": 1, "songs": songs, "left": left, "keep_out": keepOut, "likes": likes,
    ]
    service.pool = String(
      decoding: try! JSONSerialization.data(withJSONObject: answer), as: UTF8.self
    )
  }

  private func fetch() async throws {
    isOnline = true
    try await pool.refresh(for: account)
  }

  private var poolIds: [String] { suggestions.getPoolSongs(for: account).compactMap { $0.song?.id }
  }

  private var leftIds: [String] { suggestions.getLeftSongs(for: account).compactMap { $0.song?.id }
  }

  private var queuedSuggestions: [String] {
    ([queue.currentlyPlaying].compactMap { $0 } + queue.getAllNextQueueItems())
      .filter { suggestions.getMark(of: $0) != nil }.map { $0.id }
  }

  private func shuffle(_ songs: [Song]? = nil) async {
    player.playShuffledWithSuggestions(
      context: PlayContext(name: "List", playables: songs ?? self.songs)
    )
    await waitForStart()
  }

  // MARK: The answer

  func testWithoutAddress_ThePlaylistIsTheSource() async {
    address = ""
    XCTAssertTrue(suggestions.isAvailable(for: account))
    XCTAssertEqual(suggestions.getPlaylistId(for: account), "p1")
    XCTAssertFalse(suggestions.isPoolChosen(for: account))
    XCTAssertEqual(service.requests.count, 0)
  }

  func testWithAddress_ThePlaylistIsIgnored() async throws {
    XCTAssertFalse(suggestions.isAvailable(for: account))
    XCTAssertNil(suggestions.getPlaylistId(for: account))
    setPool([entry("s1")])
    try await fetch()
    XCTAssertTrue(suggestions.isAvailable(for: account))
    XCTAssertEqual(poolIds, ["s1"])
  }

  func testUnreadableSong_IsLeftOut_AndABrokenAnswerChangesNothing() async throws {
    setPool([entry("s1"), ["key": 3], entry("s2")])
    try await fetch()
    XCTAssertEqual(poolIds, ["s1", "s2"])
    service.pool = "{\"other\":1}"
    do {
      try await fetch()
      XCTFail("accepted")
    } catch {}
    XCTAssertEqual(poolIds, ["s1", "s2"])
  }

  func testAnswer_IsReplacedCompletely() async throws {
    setPool([entry("s1"), entry("s2")], keepOut: ["f1"])
    try await fetch()
    setPool([entry("s3")])
    try await fetch()
    XCTAssertEqual(poolIds, ["s3"])
    XCTAssertEqual(pool.getKeptOutIds(for: account), ["s3"])
  }

  func testSavedAnswer_IsUsedOffline_AfterARestart() async throws {
    setPool([entry("s1"), entry("s2")], left: [], likes: ["f1": 4])
    try await fetch()
    isOnline = false
    service.isDown = true
    reopen()
    XCTAssertEqual(poolIds, ["s1", "s2"])
    XCTAssertEqual(suggestions.getLikes(of: songs[1]), 4)
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s1", "s2"])
  }

  func testOtherAddress_ForgetsTheAnswer() async throws {
    setPool([entry("s1")])
    try await fetch()
    address = "http://other.test:1"
    isOnline = false
    reporter.getReports(for: account.info).didAddressChange()
    XCTAssertFalse(suggestions.isAvailable(for: account))
    reopen()
    XCTAssertFalse(suggestions.isAvailable(for: account))
  }

  func testLogout_RemovesTheSavedAnswer() async throws {
    setPool([entry("s1")])
    try await fetch()
    let file = folder.appendingPathComponent("Listening/\(account.info.ident)/pool.json")
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    reporter.logout(account.info)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }

  func testSongWithoutId_IsFoundByItsNames() async throws {
    let names: [String: Any] = ["title": "Title s4", "artist": "Artist s4"]
    setPool([
      entry(nil, names.merging(["key": "a"]) { $1 }),
      entry(nil, names.merging(["key": "b", "album": "Other"]) { $1 }),
      entry(nil, names.merging(["key": "c", "artist": "artist s4"]) { $1 }),
    ])
    try await fetch()
    XCTAssertEqual(suggestions.getPoolSongs(for: account).map { $0.song?.id }, ["s4", nil, nil])
    // what the library doesn't have is searched on the server, but not each time
    XCTAssertEqual(searched, ["Title s4", "Title s4"])
    try await fetch()
    XCTAssertEqual(searched.count, 2)
    XCTAssertEqual(pool.getSuggestions(for: account).map { $0.song.id }, ["s4"])
  }

  // MARK: Into the queue

  func testOrderOfTheService_IsKept_WithItsReason() async throws {
    let ids = ["s7", "s2", "s9", "s1", "s5", "s3"]
    // heard and new ones don't alternate here
    suggested[2].playCount = 3
    setPool(ids.map { entry($0) })
    try await fetch()
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ids)
    XCTAssertEqual(suggestions.getMark(of: suggested[7])?.reason, "Because you like X")
  }

  func testOnlySongsThatFitTheList() async throws {
    songs[3].artist?.name = "Beyoncé & Jay"
    setPool([
      entry("s1", ["behind": ["Nobody"]]),
      entry("s2", ["behind": ["Nobody", "BEYONCE"]]),
      entry("s3", ["behind": [String]()]),
      entry("s4", ["behind": ["Beyoncé & Jay"]]),
      entry("s5", ["behind": ["Jay-Z"]]),
    ])
    try await fetch()
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s2", "s3", "s4"])
  }

  func testNothingFits_IsToldApartFromNothingLeftToday() async throws {
    setPool([entry("s1", ["behind": ["Nobody"]]), entry("s2", ["behind": ["No One"]])])
    try await fetch()
    await shuffle()
    XCTAssertTrue(suggestions.isOn)
    XCTAssertEqual(queuedSuggestions, [])
    XCTAssertEqual(suggestions.magicShuffleState, .nothingFits)
    setPool([entry("s1", ["behind": ["Nobody"]]), entry("s2")])
    try await fetch()
    suggestions.didSourceChange()
    XCTAssertEqual(suggestions.magicShuffleState, .mixing)
    // the only one that fits has had its turn
    let today = ISO8601DateFormatter().string(from: Date())
    setPool([entry("s1", ["behind": ["Nobody"]]), entry("s2", ["last_played": today])])
    try await fetch()
    await shuffle()
    XCTAssertEqual(suggestions.magicShuffleState, .nothingForNow)
  }

  func testFavorites_FitAllSuggestions() async throws {
    songs.forEach { $0.isFavorite = true }
    setPool([entry("s1", ["behind": ["Nobody"]]), entry("s2")])
    try await fetch()
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s1", "s2"])
  }

  func testOnceADay() async throws {
    let formatter = ISO8601DateFormatter()
    let today = formatter.string(from: Date())
    let yesterday = formatter.string(
      from: Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    )
    suggested[3].lastTimePlayed = Date()
    suggested[4].lastTimePlayed = Calendar.current.date(byAdding: .day, value: -1, to: Date())
    setPool([
      entry("s1", ["last_played": today]), entry("s2", ["last_played": yesterday]),
      entry("s3"), entry("s4"), entry("s5"),
    ])
    try await fetch()
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s2", "s4", "s5"])
    // removed: not today anymore. Only queued: again with the next shuffle.
    suggestions.remove(suggested[4])
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s2", "s5"])
  }

  func testCameUpForAMoment_NotAgainToday() async throws {
    setPool([entry("s1"), entry("s2")])
    try await fetch()
    await shuffle()
    while player.currentlyPlaying?.id != "s1" { player.playNext() }
    player.playNext()
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s2"])
  }

  func testKeepOut_StaysOutOfPlainShuffle() async throws {
    setPool([entry("s1")], keepOut: ["f1", "f2"])
    try await fetch()
    songs[2].isFavorite = true
    let ids = suggestions.withoutSuggestions([suggested[1], suggested[2]] + songs[0 ... 3])
      .map { $0.id }
    XCTAssertEqual(ids, ["s2", "f0", "f2", "f3"])
  }

  func testNewAnswer_ChangesTheUpcomingSongs() async throws {
    setPool([entry("s1"), entry("s2")])
    try await fetch()
    await shuffle()
    setPool([entry("s2"), entry("s3")])
    suggestions.refresh(for: account, isForced: true)
    await waitUntil("new answer") { queuedSuggestions.contains("s3") }
    XCTAssertEqual(Set(queuedSuggestions), ["s2", "s3"])
  }

  // MARK: Decisions the service doesn't know yet

  func testNotForMe_StaysAway_AfterARestart_Offline() async throws {
    setPool([entry("s1"), entry("s2")])
    try await fetch()
    isOnline = false
    service.isDown = true
    _ = reactions.rejectSuggestion(suggested[1])
    XCTAssertEqual(events.last?.type, .notForMe)
    XCTAssertEqual(poolIds, ["s2"])
    reopen()
    XCTAssertEqual(poolIds, ["s2"])
    XCTAssertEqual(leftIds, ["s1"])
    XCTAssertEqual(suggestions.getLeftSongs(for: account).first?.entry.why, "Not for Me")
    XCTAssertEqual(suggestions.withoutSuggestions([suggested[1], songs[0]]).map { $0.id }, ["f0"])
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s2"])
    // even if its rating is lost
    suggested[1].rating = 0
    await shuffle()
    XCTAssertEqual(queuedSuggestions, ["s2"])
  }

  func testDecision_OutlivesAnAnswerThatDoesNotKnowIt() async throws {
    setPool([entry("s1"), entry("s2")])
    try await fetch()
    isOnline = false
    _ = reactions.rejectSuggestion(suggested[1])
    // the event still waits
    try await fetch()
    XCTAssertEqual(poolIds, ["s2"])
    // accepted: from now on, the service decides
    reporter.getReports(for: account.info).sendNow()
    await reporter.getReports(for: account.info).waitUntilSent()
    XCTAssertEqual(service.stored.count, 1)
    await waitUntil("known") { pool.getDecision(for: suggested[1]) == nil }
    XCTAssertEqual(poolIds, ["s1", "s2"])
  }

  func testLikeAndDislike_EndTheSuggestion_AndUndoBringsItBack() async throws {
    setPool([entry("s1"), entry("s2")], likes: ["s1": 5])
    try await fetch()
    isOnline = false
    _ = reactions.like(suggested[1])
    let like = reactions.like(suggested[1])!
    XCTAssertEqual(poolIds, ["s2"])
    XCTAssertEqual(suggestions.getLeftSongs(for: account).first?.entry.isKept, true)
    XCTAssertEqual(reactions.getTotalLikeCount(of: suggested[1]), 7)
    let unlike = reactions.removeFavorite(suggested[1])!
    XCTAssertEqual(reactions.getTotalLikeCount(of: suggested[1]), 0)
    reactions.undo(unlike)
    XCTAssertEqual(reactions.getTotalLikeCount(of: suggested[1]), 7)
    XCTAssertEqual(poolIds, ["s2"])
    reactions.undo(like)
    XCTAssertEqual(poolIds, ["s1", "s2"])
    XCTAssertEqual(reactions.getTotalLikeCount(of: suggested[1]), 5)
  }

  func testKeep_IsAnEvent_AndTheSongStaysInTheQueue() async throws {
    setPool([entry("s1"), entry("s2")])
    try await fetch()
    await shuffle()
    isOnline = false
    let reaction = reactions.keep(suggested[1])!
    let event = events.last
    XCTAssertEqual(event?.type, .keep)
    XCTAssertEqual(event?.song?.id, "s1")
    XCTAssertFalse(suggested[1].isFavorite)
    XCTAssertNil(suggestions.getMark(of: suggested[1]))
    XCTAssertTrue(queue.getAllNextQueueItems().contains { $0 == suggested[1] })
    XCTAssertEqual(poolIds, ["s2"])
    // a song of the library now
    XCTAssertEqual(suggestions.withoutSuggestions([suggested[1]]).count, 1)
    XCTAssertEqual(suggestions.getLeftSongs(for: account).first?.entry.why, "You kept it")

    reactions.undo(reaction)
    XCTAssertEqual(events.last?.type, .undo)
    XCTAssertEqual(events.last?.of, event?.id)
    XCTAssertNotNil(suggestions.getMark(of: suggested[1]))
    XCTAssertEqual(poolIds, ["s1", "s2"])
  }

  func testBringBack_IsAnEvent_AndRemovesTheStar() async throws {
    let left: [String: Any] = [
      "key": "k-s6", "id": "s6", "title": "Title s6", "artist": "Artist s6", "album": "",
      "how": "rejected", "why": "Not for Me", "at": "2026-12-29T10:00:00Z", "can_bring_back": true,
    ]
    suggested[6].rating = 1
    setPool([entry("s1")], left: [left], keepOut: ["s6"])
    try await fetch()
    isOnline = false
    XCTAssertEqual(leftIds, ["s6"])
    let reaction = reactions.bringBack(suggested[6])!
    let event = events.last
    XCTAssertEqual(event?.type, .bringBack)
    XCTAssertEqual(event?.song?.id, "s6")
    XCTAssertEqual(suggested[6].rating, 0)
    XCTAssertEqual(leftIds, [])
    reactions.undo(reaction)
    XCTAssertEqual(events.last?.of, event?.id)
    XCTAssertEqual(suggested[6].rating, 1)
    XCTAssertEqual(leftIds, ["s6"])
  }

  func testBringBack_AfterNotForMe_IsSuggestedAgain() async throws {
    setPool([entry("s1"), entry("s2")])
    try await fetch()
    isOnline = false
    _ = reactions.rejectSuggestion(suggested[1])
    let reaction = reactions.bringBack(suggested[1])!
    XCTAssertEqual(poolIds, ["s1", "s2"])
    XCTAssertEqual(suggested[1].rating, 0)
    // back to what was before, not to nothing
    reactions.undo(reaction)
    XCTAssertEqual(poolIds, ["s2"])
    XCTAssertEqual(suggested[1].rating, 1)
  }

  // MARK: When it is fetched

  func testFetchedAfterEventsWereAccepted() async throws {
    isOnline = true
    setPool([entry("s1")])
    _ = reactions.like(songs[1])
    pass(2.1)
    reactions.closeExpiredBursts()
    await reporter.getReports(for: account.info).waitUntilSent()
    await waitUntil("fetched") { poolIds == ["s1"] }
  }

  func testFetchedHourly_OrWhenTheAppOpens() {
    XCTAssertEqual(pool.getRefreshInterval(for: account, isAppOpened: false), 3600)
    XCTAssertLessThan(pool.getRefreshInterval(for: account, isAppOpened: true), 60)
  }

  // MARK: Library

  func testSuggestedInTheLibrary_BelowTheFavoriteSongs() {
    let settings = LibraryDisplaySettings(inUse: [.artists, .favoriteSongs, .songs])
    XCTAssertFalse(settings.isVisible(libraryType: .suggested))
    XCTAssertEqual(
      settings.adding(.suggested).inUse, [.artists, .favoriteSongs, .suggested, .songs]
    )
  }
}
