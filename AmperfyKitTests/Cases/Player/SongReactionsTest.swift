//
//  SongReactionsTest.swift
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

// MARK: - SongReactionsTest

/// The heart and thumbs down, and their events
@MainActor
final class SongReactionsTest: ListeningPlayerTestCase {
  private var reactions: SongReactions { player.reactions! }

  private func tapHeart() -> Reaction? {
    reactions.getTarget().flatMap { reactions.tapLike($0) }
  }

  private func tapThumb() -> Reaction? {
    reactions.getTarget().flatMap { reactions.tapDislike($0) }
  }

  private func finishBurst() {
    pass(2.1)
    reactions.closeExpiredBursts()
  }

  private func events(_ type: ListeningEvent.Kind) -> [ListeningEvent] {
    events.filter { $0.type == type }
  }

  // MARK: Heart

  func testTwentyFastTaps_AreTwentyLikesAndOneFavorite() async {
    isOnline = true
    await start()
    listen(30)
    var counts = [Int]()
    for _ in 0 ..< 20 {
      counts.append(tapHeart()?.count ?? 0)
      pass(0.1)
    }
    XCTAssertEqual(counts, Array(1 ... 20))
    XCTAssertTrue(songs[0].isFavorite)
    XCTAssertEqual(reactions.getLikeCount(of: songs[0]), 20)
    XCTAssertEqual(events(.like).count, 0)
    // but on the disk already
    XCTAssertEqual(drafts?.bursts.first?.taps?.count, 20)
    finishBurst()
    let like = events(.like).first
    XCTAssertEqual(events(.like).count, 1)
    XCTAssertEqual(like?.taps?.count, 20)
    XCTAssertEqual(like?.taps?.first, 0)
    XCTAssertEqual(like?.taps?.last ?? 0, 1.9, accuracy: 0.01)
    XCTAssertEqual(like?.positionS ?? 0, 30, accuracy: 0.2)
    XCTAssertEqual(like?.play, reporter.current?.id)
    XCTAssertEqual(like?.song?.id, "f0")
    await waitUntil("sent") { favoriteUploader.unsent.isEmpty }
    XCTAssertEqual(sentFavorites, ["f0=true"])
  }

  func testBurst_EndsAfterTwoSeconds() async {
    await start()
    XCTAssertEqual(tapHeart()?.count, 1)
    pass(1.9)
    XCTAssertEqual(tapHeart()?.count, 2)
    pass(2)
    XCTAssertEqual(tapHeart()?.count, 1)
    finishBurst()
    XCTAssertEqual(events(.like).map { $0.taps?.count }, [2, 1])
    XCTAssertEqual(Set(events(.like).map { $0.play }).count, 1)
    XCTAssertEqual(reactions.getLikeCount(of: songs[0]), 3)
  }

  func testTapOnFavorite_NeverRemovesIt() async {
    songs[0].isFavorite = true
    await start()
    let reaction = tapHeart()
    XCTAssertEqual(reaction?.wasFavorite, true)
    XCTAssertTrue(songs[0].isFavorite)
    // nor does taking the like back
    reactions.undo(reaction!)
    XCTAssertTrue(songs[0].isFavorite)
  }

  func testHammering_WhileTheSongChanges_StaysWithTheSong() async {
    await start()
    listen(30)
    let playId = reporter.current?.id
    for _ in 0 ..< 3 {
      _ = tapHeart()
      pass(0.2)
    }
    player.playNext()
    pass(0.5)
    XCTAssertEqual(reactions.getTarget()?.song.id, "f1")
    XCTAssertEqual(tapHeart()?.song.id, "f0")
    pass(0.5)
    XCTAssertEqual(tapHeart()?.count, 5)
    XCTAssertFalse(songs[1].isFavorite)
    finishBurst()
    XCTAssertEqual(events(.like).map { $0.taps?.count }, [3, 2])
    XCTAssertEqual(events(.like).map { $0.play }, [playId, playId])
    XCTAssertEqual(events(.like).map { $0.song?.id }, ["f0", "f0"])
    XCTAssertEqual(tapHeart()?.song.id, "f1")
  }

  func testTap_RightAfterTheSongChange_IsForTheSongBefore() async {
    await start()
    listen(30)
    player.playNext()
    pass(0.3)
    XCTAssertEqual(reactions.getTarget()?.song.id, "f0")
    pass(0.2)
    XCTAssertEqual(reactions.getTarget()?.song.id, "f1")
  }

  func testFingerDown_DecidesTheSong() async {
    await start()
    listen(30)
    let target = reactions.getTarget()!
    player.playNext()
    pass(5)
    XCTAssertEqual(reactions.tapLike(target)?.song.id, "f0")
    XCTAssertFalse(songs[1].isFavorite)
  }

  func testMoreThanMaxTaps_IsMoreThanOneEvent() async {
    await start()
    for _ in 0 ..< ListeningEvent.maxTaps + 5 {
      _ = tapHeart()
      pass(0.01)
    }
    finishBurst()
    XCTAssertEqual(events(.like).map { $0.taps?.count }, [ListeningEvent.maxTaps, 5])
    XCTAssertEqual(reactions.getLikeCount(of: songs[0]), ListeningEvent.maxTaps + 5)
  }

  func testLike_OfAnotherSong_HasNoPlay() async {
    await start()
    XCTAssertEqual(reactions.like(songs[7])?.count, 1)
    finishBurst()
    XCTAssertEqual(events(.like).count, 1)
    XCTAssertNil(events(.like).first?.play)
    XCTAssertTrue(songs[7].isFavorite)
  }

  func testLike_KilledApp_IsNotLost() async {
    await start()
    listen(20)
    for _ in 0 ..< 4 { _ = tapHeart() }
    reopen()
    XCTAssertEqual(reporter.getReports(for: account.info).waitingCount, 2)
    XCTAssertEqual(events(.like).first?.taps?.count, 4)
    XCTAssertEqual(events(.like).first?.play, plays.first?.id)
    XCTAssertEqual(plays.first?.ended, .stopped)
  }

  // MARK: Undo

  func testUndoLike() async {
    await start()
    let first = tapHeart()!
    pass(0.2)
    _ = tapHeart()
    // the message of the first tap also takes back the second one
    reactions.undo(first)
    XCTAssertFalse(songs[0].isFavorite)
    XCTAssertEqual(reactions.getLikeCount(of: songs[0]), 0)
    XCTAssertEqual(events.map { $0.type }, [.like, .undo])
    XCTAssertEqual(events[1].of, events[0].id)
    XCTAssertNil(events[1].song)
  }

  func testTakeBackLikes_OfAllBursts() async {
    await start()
    for _ in 0 ..< 3 {
      _ = tapHeart()
      _ = tapHeart()
      pass(3)
    }
    XCTAssertEqual(reactions.getLikeCount(of: songs[0]), 6)
    XCTAssertEqual(reactions.takeBackLikes(of: songs[0]), 6)
    XCTAssertFalse(songs[0].isFavorite)
    XCTAssertEqual(Set(events(.undo).compactMap { $0.of }), Set(events(.like).map { $0.id }))
    XCTAssertEqual(events(.undo).count, 3)
    XCTAssertEqual(reactions.takeBackLikes(of: songs[0]), 0)
  }

  func testRemoveFavorite_AndUndo() async {
    songs[0].isFavorite = true
    await start()
    let reaction = reactions.removeFavorite(songs[0])!
    XCTAssertFalse(songs[0].isFavorite)
    XCTAssertEqual(events.map { $0.type }, [.unlike])
    XCTAssertEqual(events[0].play, reporter.current?.id)
    reactions.undo(reaction)
    XCTAssertTrue(songs[0].isFavorite)
    XCTAssertEqual(events.last?.of, reaction.events[0])
  }

  // MARK: Thumbs down

  func testDislike_NoTapReachesTheNextSong() async {
    await start()
    listen(30)
    let playId = reporter.current?.id
    XCTAssertNotNil(tapThumb())
    for _ in 0 ..< 6 {
      pass(0.6)
      XCTAssertNil(tapThumb())
    }
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
    XCTAssertEqual(plays.count, 1)
    finishBurst()
    XCTAssertEqual(events(.dislike).count, 1)
    XCTAssertEqual(events(.dislike)[0].taps?.count, 7)
    XCTAssertEqual(events(.dislike)[0].song?.id, "f0")
    XCTAssertEqual(events(.dislike)[0].play, playId)
    XCTAssertNotNil(tapThumb())
    XCTAssertEqual(player.currentlyPlaying?.id, "f2")
  }

  func testDislike_AfterHeart_IsASlip() async {
    await start()
    listen(30)
    _ = tapHeart()
    pass(0.9)
    XCTAssertNil(tapThumb())
    XCTAssertEqual(player.currentlyPlaying?.id, "f0")
    pass(0.1)
    XCTAssertNotNil(tapThumb())
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
  }

  func testHeart_AfterDislike_IsASlip() async {
    await start()
    listen(30)
    _ = tapThumb()
    pass(0.6)
    XCTAssertNil(tapHeart())
    XCTAssertFalse(songs[0].isFavorite)
    XCTAssertFalse(songs[1].isFavorite)
    pass(0.5)
    XCTAssertEqual(tapHeart()?.song.id, "f1")
  }

  func testDislike_JustAfterTheSongEnded_DoesNotSkip() async {
    await start()
    listen(199)
    await finishSong()
    pass(0.3)
    XCTAssertEqual(tapThumb()?.song.id, "f0")
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
    XCTAssertEqual(plays.map { $0.ended }, [.finished])
  }

  func testDislike_LibrarySong_IsOnlyRecorded() async {
    songs[0].isFavorite = true
    await start()
    listen(30)
    let reaction = tapThumb()!
    XCTAssertFalse(reaction.wasSuggested)
    XCTAssertEqual(songs[0].rating, 0)
    XCTAssertTrue(songs[0].isFavorite)
    reactions.undo(reaction)
    XCTAssertEqual(events.last?.type, .undo)
    XCTAssertEqual(events.last?.of, events(.dislike)[0].id)
    XCTAssertEqual(player.currentlyPlaying?.id, "f1")
  }

  func testDislike_Suggestion_IsRejected_AndUndo() async {
    await startSuggestion()
    let song = player.currentlyPlaying!.asSong!
    let before = plays.count
    listen(30)
    let reaction = tapThumb()!
    XCTAssertTrue(reaction.wasSuggested)
    XCTAssertEqual(song.rating, 1)
    XCTAssertNotEqual(player.currentlyPlaying, song)
    XCTAssertFalse(queue.getAllPrevQueueItems().contains(song))
    XCTAssertEqual(plays[before].ended, .disliked)
    XCTAssertEqual(plays[before].suggested, true)
    finishBurst()
    XCTAssertEqual(events(.dislike).count, 1)
    XCTAssertEqual(events(.notForMe).count, 0)
    reactions.undo(reaction)
    XCTAssertEqual(song.rating, 0)
    XCTAssertEqual(events.last?.of, events(.dislike)[0].id)
    XCTAssertNotNil(suggestions.getMark(of: song))
  }

  func testNotForMe_InTheQueue() async throws {
    await startSuggestion()
    let song = try XCTUnwrap(
      player.getAllNextQueueItems().first { $0.id.hasPrefix("s") }?.asSong
    )
    let current = player.currentlyPlaying
    let reaction = try XCTUnwrap(reactions.rejectSuggestion(song))
    XCTAssertEqual(events.last?.type, .notForMe)
    XCTAssertNil(events.last?.play)
    XCTAssertEqual(song.rating, 1)
    XCTAssertFalse(player.getAllNextQueueItems().contains(song))
    XCTAssertEqual(player.currentlyPlaying, current)
    reactions.undo(reaction)
    XCTAssertEqual(events.last?.type, .undo)
    XCTAssertEqual(events.last?.of, reaction.events[0])
    XCTAssertEqual(song.rating, 0)
  }

  func testRemoveFromQueue_IsNotReported() async throws {
    await startSuggestion()
    let count = events.count
    let song = try XCTUnwrap(
      player.getAllNextQueueItems().first { $0.id.hasPrefix("s") }?.asSong
    )
    suggestions.remove(song)
    XCTAssertEqual(events.count, count)
  }

  // MARK: Favorites on the server

  func testFavorite_Offline_IsSentLater_AlsoAfterARestart() async {
    await start()
    _ = reactions.like(songs[3])
    XCTAssertTrue(songs[3].isFavorite)
    // the attempt of this run, before the app is gone
    try? await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertEqual(sentFavorites, [])
    reopen()
    isOnline = true
    reactions.sendFavorites()
    await waitUntil("sent") { favoriteUploader.unsent.isEmpty }
    XCTAssertEqual(sentFavorites, ["f3=true"])
  }

  func testFavorite_FailedRequest_IsKept() async {
    isOnline = true
    favoriteError = URLError(.timedOut)
    favoriteUploader.set(true, for: songs[3])
    await favoriteUploader.send()
    XCTAssertEqual(favoriteUploader.unsent.count, 1)
    favoriteError = nil
    // taken back before it arrived
    favoriteUploader.set(false, for: songs[3])
    await waitUntil("sent") { favoriteUploader.unsent.isEmpty }
    XCTAssertEqual(sentFavorites, ["f3=false"])
    XCTAssertFalse(songs[3].isFavorite)
  }

  func testFavorite_OldStateOfTheServer_DoesNotWin() async {
    await start()
    _ = reactions.like(songs[3])
    // a sync before the like was sent
    songs[3].isFavorite = false
    isOnline = true
    await favoriteUploader.send()
    XCTAssertTrue(songs[3].isFavorite)
    XCTAssertEqual(sentFavorites, ["f3=true"])
  }
}
