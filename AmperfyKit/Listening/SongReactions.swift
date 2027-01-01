//
//  SongReactions.swift
//  AmperfyKit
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

import Foundation

// MARK: - Reaction

/// What the user has just said about a song, and what is needed to take it back
public struct Reaction {
  public enum Kind {
    case like
    case dislike
    case notForMe
    case unlike
    case keep
    case bringBack
  }

  /// The same for all taps of a burst
  public let id = UUID()
  public let kind: Kind
  public let song: Song
  /// Taps of the burst so far
  public internal(set) var count = 1
  public let wasFavorite: Bool
  public let wasSuggested: Bool
  var events: [String]
  let play: String?
  var removal: SuggestionRemoval?
  // what the others need to be taken back
  var oldMark: QueueSuggestions.Mark?
  var oldState: (rating: Int, wasRejected: Bool)?
  var oldLikes = 0
  var oldDecision: SuggestionDecision?
}

// MARK: - ReactionTarget

/// The song a finger was put down for. It can have ended when the finger is lifted.
public struct ReactionTarget {
  public let song: Song
  let play: String?
}

// MARK: - SongReactions

/// Likes and dislikes. A burst of taps belongs to one song and one button.
@MainActor
public final class SongReactions {
  /// A burst ends after this time without a tap
  static let burstDuration: TimeInterval = 2
  /// Taps on the wrong song or button this soon after another one are slips
  static let guardDuration: TimeInterval = 1
  /// Nobody hears a song and reacts to it this quickly: the tap is for the one before
  static let reactionTime: TimeInterval = 0.4

  /// Taps that will become one event
  private struct Burst {
    var reaction: Reaction
    let account: AccountInfo
    let startUptime: TimeInterval
    var lastTap: TimeInterval
    var event: ListeningEvent
  }

  private let reporter: ListeningReporter
  private let suggestions: QueueSuggestions?
  private let vibe: VibeQueue?
  private let favorites: FavoriteUploader
  /// Brings the reporter up to date before a position is needed
  private let updateReporterCB: () -> ()
  private let skipCB: () -> ()

  private var likeBurst: Burst?
  /// The event has its own end: a new one begins with a new song
  private var isLikeEventOpen = false
  private var dislikeBurst: Burst?
  private var lastLikeTap = -TimeInterval.infinity
  private var lastDislikeTap = -TimeInterval.infinity
  /// All likes of a play, newest reaction last
  private var likesOfPlay = [String: [Reaction]]()
  private var timer: Task<(), Never>?

  init(
    reporter: ListeningReporter,
    suggestions: QueueSuggestions?,
    vibe: VibeQueue? = nil,
    favorites: FavoriteUploader,
    updateReporterCB: @escaping () -> (),
    skipCB: @escaping () -> ()
  ) {
    self.reporter = reporter
    self.suggestions = suggestions
    self.vibe = vibe
    self.favorites = favorites
    self.updateReporterCB = updateReporterCB
    self.skipCB = skipCB
  }

  private var uptime: TimeInterval { reporter.clock.uptime() }

  // MARK: Targets

  /// Call when the finger is put down
  public func getTarget() -> ReactionTarget? {
    if let current = reporter.current, let previous = reporter.previous,
       uptime - current.startUptime < Self.reactionTime {
      return ReactionTarget(song: previous.song, play: previous.id)
    }
    return getCurrentTarget()
  }

  private func getCurrentTarget() -> ReactionTarget? {
    if let current = reporter.current {
      return ReactionTarget(song: current.song, play: current.id)
    }
    return nil
  }

  private func getTarget(for song: Song) -> ReactionTarget {
    if let current = getCurrentTarget(), current.song == song { return current }
    return ReactionTarget(song: song, play: nil)
  }

  private func getPosition(of target: ReactionTarget) -> Double {
    updateReporterCB()
    let play = [reporter.current, reporter.previous].compactMap { $0 }
      .first { $0.id == target.play }
    return ListeningEvent.round(play?.position ?? 0)
  }

  // MARK: Likes

  /// One tap on the heart. Nil if the tap was a slip.
  @discardableResult
  public func tapLike(_ target: ReactionTarget) -> Reaction? {
    guard uptime - lastDislikeTap >= Self.guardDuration else { return nil }
    // still hammering while the song changes
    if let burst = likeBurst, burst.reaction.play != nil, burst.reaction.play != target.play,
       uptime - lastLikeTap < Self.guardDuration {
      return addLike(ReactionTarget(song: burst.reaction.song, play: burst.reaction.play))
    }
    return addLike(target)
  }

  /// From a menu, the lock screen or the car
  @discardableResult
  public func like(_ song: Song) -> Reaction? {
    addLike(getTarget(for: song))
  }

  private func addLike(_ target: ReactionTarget) -> Reaction? {
    let song = target.song
    guard let account = song.account?.info else { return nil }
    let now = uptime
    closeExpiredBursts()
    let isContinued = likeBurst.map {
      $0.reaction.song == song && $0.reaction.play == target.play
    } ?? false
    if !isContinued { finishLikes() }

    var burst: Burst
    if isContinued, var old = likeBurst {
      old.reaction.count += 1
      if isLikeEventOpen, old.event.taps?.count ?? 0 < ListeningEvent.maxTaps {
        let offset = ListeningEvent.round(now - old.startUptime, digits: 2)
        old.event.taps?.append(offset)
        old.lastTap = now
        burst = old
      } else {
        reporter.finish(burst: old.event.id)
        burst = createBurst(reaction: old.reaction, target: target, account: account)
        burst.reaction.events.append(burst.event.id)
      }
    } else {
      var reaction = Reaction(
        kind: .like,
        song: song,
        wasFavorite: song.isFavorite,
        wasSuggested: suggestions?.getMark(of: song) != nil,
        events: [],
        play: target.play
      )
      reaction.oldDecision = suggestions?.getDecision(for: song)
      burst = createBurst(reaction: reaction, target: target, account: account)
      burst.reaction.events.append(burst.event.id)
    }
    likeBurst = burst
    isLikeEventOpen = true
    lastLikeTap = now
    // on the disk before anything else happens
    reporter.save(burst: burst.event, for: account)
    if let play = target.play {
      var likes = likesOfPlay[play] ?? []
      if isContinued { _ = likes.popLast() }
      likes.append(burst.reaction)
      likesOfPlay = likesOfPlay.filter {
        $0.key == reporter.current?.id || $0.key == reporter.previous?.id
      }
      likesOfPlay[play] = likes
    }
    suggestions?.addLikes(1, for: song)
    if !isContinued {
      suggestions?.didDecide(.liked, for: song)
      say(.liked, burst.reaction)
    }
    if !song.isFavorite { favorites.set(true, for: song) }
    startTimer()
    return burst.reaction
  }

  private func createBurst(reaction: Reaction, target: ReactionTarget, account: AccountInfo)
    -> Burst {
    var event = ListeningEvent(
      reaction.kind == .like ? .like : .dislike,
      at: reporter.clock.now(),
      song: ListeningSong(target.song),
      play: target.play
    )
    event.taps = [0]
    event.positionS = getPosition(of: target)
    let now = uptime
    return Burst(
      reaction: reaction, account: account, startUptime: now, lastTap: now, event: event
    )
  }

  /// Taps on the heart during this play
  public func getLikeCount(of song: Song) -> Int {
    guard let current = reporter.current, current.song == song else { return 0 }
    return likesOfPlay[current.id]?.reduce(0) { $0 + $1.count } ?? 0
  }

  /// All taps ever if the service knows them, otherwise those during this play
  public func getTotalLikeCount(of song: Song) -> Int {
    max(suggestions?.getLikes(of: song) ?? 0, getLikeCount(of: song))
  }

  /// Takes back every like of this play
  @discardableResult
  public func takeBackLikes(of song: Song) -> Int {
    guard let current = reporter.current, current.song == song,
          let likes = likesOfPlay[current.id], !likes.isEmpty else { return 0 }
    likes.reversed().forEach { undo($0) }
    return likes.reduce(0) { $0 + $1.count }
  }

  /// Forgets all likes and removes the favorite
  @discardableResult
  public func removeFavorite(_ song: Song) -> Reaction? {
    guard let account = song.account?.info else { return nil }
    finishLikes()
    let target = getTarget(for: song)
    let id = record(.unlike, target: target, account: account)
    let oldLikes = suggestions?.getUncountedLikes(of: song) ?? 0
    suggestions?.setUnliked(true, for: song)
    let oldDecision = suggestions?.didDecide(nil, for: song)
    var reaction = Reaction(
      kind: .unlike,
      song: song,
      wasFavorite: song.isFavorite,
      wasSuggested: false,
      events: [id],
      play: target.play
    )
    reaction.oldLikes = oldLikes
    reaction.oldDecision = oldDecision ?? nil
    if let play = target.play {
      likesOfPlay[play]?.forEach { vibe?.takeBack(statement: $0.id.uuidString) }
      likesOfPlay[play] = nil
    }
    favorites.set(false, for: song)
    return reaction
  }

  // MARK: Dislikes

  /// One tap on thumbs down: skips at once. Nil if there is nothing new to tell the user.
  @discardableResult
  public func tapDislike(_ target: ReactionTarget) -> Reaction? {
    // sets and skits are never picked by chance anyway
    guard target.song.trackKind == .song else { return nil }
    let now = uptime
    // a slip while hammering the heart
    guard now - lastLikeTap >= Self.guardDuration else { return nil }
    if var burst = dislikeBurst, now - lastDislikeTap < Self.guardDuration {
      lastDislikeTap = now
      if burst.event.taps?.count ?? 0 < ListeningEvent.maxTaps {
        let offset = ListeningEvent.round(now - burst.startUptime, digits: 2)
        burst.event.taps?.append(offset)
        burst.lastTap = now
        dislikeBurst = burst
        reporter.save(burst: burst.event, for: burst.account)
        startTimer()
      }
      return nil
    }
    let song = target.song
    guard let account = song.account?.info else { return nil }
    finishDislikes()
    finishLikes()
    lastDislikeTap = now
    let isSuggested = suggestions?.getMark(of: song) != nil
    var burst = createBurst(
      reaction: Reaction(
        kind: .dislike,
        song: song,
        wasFavorite: song.isFavorite,
        wasSuggested: isSuggested,
        events: [],
        play: target.play
      ),
      target: target,
      account: account
    )
    burst.reaction.events.append(burst.event.id)
    dislikeBurst = burst
    reporter.save(burst: burst.event, for: account)
    startTimer()

    var reaction = burst.reaction
    reaction.oldDecision = suggestions?.didDecide(.disliked, for: song) ?? nil
    say(.disliked, reaction)
    if isSuggested {
      reaction.removal = suggestions?.reject(song, end: .disliked)
    } else if target.play != nil, target.play == reporter.current?.id {
      skipCB()
    }
    return reaction
  }

  /// "Not for Me" at a suggestion in the queue
  public func rejectSuggestion(_ song: Song, isNotifying: Bool = true) -> Reaction? {
    guard let suggestions, let account = song.account?.info else { return nil }
    let target = getTarget(for: song)
    let id = record(.notForMe, target: target, account: account)
    let oldDecision = suggestions.didDecide(.notForMe, for: song)
    var reaction = Reaction(
      kind: .notForMe,
      song: song,
      wasFavorite: song.isFavorite,
      wasSuggested: true,
      events: [id],
      play: target.play,
      oldDecision: oldDecision
    )
    say(.disliked, reaction)
    reaction.removal = suggestions.reject(song, isNotifying: isNotifying)
    return reaction
  }

  /// "Keep": no suggestion anymore, but no favorite either
  public func keep(_ song: Song) -> Reaction? {
    guard let suggestions, let account = song.account?.info else { return nil }
    let target = getTarget(for: song)
    var reaction = Reaction(
      kind: .keep,
      song: song,
      wasFavorite: song.isFavorite,
      wasSuggested: true,
      events: [record(.keep, target: target, account: account)],
      play: target.play
    )
    reaction.oldMark = suggestions.keep(song)
    reaction.oldDecision = suggestions.didDecide(.kept, for: song)
    return reaction
  }

  /// "Bring Back" for a song that was rejected or let go
  public func bringBack(_ song: Song) -> Reaction? {
    guard let suggestions, let account = song.account?.info else { return nil }
    let target = getTarget(for: song)
    var reaction = Reaction(
      kind: .bringBack,
      song: song,
      wasFavorite: song.isFavorite,
      wasSuggested: false,
      events: [record(.bringBack, target: target, account: account)],
      play: target.play
    )
    reaction.oldState = suggestions.bringBack(song)
    reaction.oldDecision = suggestions.didDecide(.broughtBack, for: song)
    return reaction
  }

  // MARK: Undo

  public func undo(_ reaction: Reaction) {
    let song = reaction.song
    guard song.managedObject.managedObjectContext != nil, !song.managedObject.isDeleted,
          let account = song.account?.info else { return }
    switch reaction.kind {
    case .like:
      // the newest state: it can have got more taps than the caller knows of
      if likeBurst?.reaction.events.first == reaction.events.first { finishLikes() }
    case .dislike:
      finishDislikes()
    case .bringBack, .keep, .notForMe, .unlike:
      break
    }
    var events = reaction.events
    var count = reaction.count
    if let play = reaction.play, let likes = likesOfPlay[play] {
      let known = likes.first { $0.events.first == reaction.events.first }
      events = known?.events ?? events
      count = known?.count ?? count
      likesOfPlay[play] = likes.filter { $0.events.first != reaction.events.first }
    }
    for id in events {
      var event = ListeningEvent(.undo, at: reporter.clock.now())
      event.of = id
      reporter.record(event, for: account)
    }
    // before the song gets its old place back
    vibe?.takeBack(statement: reaction.id.uuidString)
    if [.like, .dislike, .notForMe].contains(reaction.kind) { vibe?.didOpinionChange() }
    switch reaction.kind {
    case .like:
      suggestions?.addLikes(-count, for: song)
      if !reaction.wasFavorite { favorites.set(false, for: song) }
    case .unlike:
      suggestions?.setUnliked(false, for: song, likes: reaction.oldLikes)
      if reaction.wasFavorite { favorites.set(true, for: song) }
    case .keep:
      suggestions?.undoKeep(song, mark: reaction.oldMark)
    case .bringBack:
      if let oldState = reaction.oldState { suggestions?.undoBringBack(song, old: oldState) }
    case .dislike, .notForMe:
      if let removal = reaction.removal { suggestions?.undo(removal) }
    }
    suggestions?.didDecide(reaction.oldDecision, for: song)
  }

  /// The app was opened or can use the network again
  public func sendFavorites() {
    Task { await favorites.send() }
  }

  // MARK: Helper

  /// What the queue learns from it. After a thumbs down it follows with the next song.
  private func say(_ opinion: VibeSession.Opinion, _ reaction: Reaction) {
    guard let vibe, let play = reaction.play else { return }
    vibe.add(opinion, statement: reaction.id.uuidString, play: play)
    if opinion == .liked || play != reporter.current?.id { vibe.didOpinionChange() }
  }

  private func record(
    _ type: ListeningEvent.Kind,
    target: ReactionTarget,
    account: AccountInfo
  )
    -> String {
    let event = ListeningEvent(
      type, at: reporter.clock.now(), song: ListeningSong(target.song), play: target.play
    )
    reporter.record(event, for: account)
    return event.id
  }

  /// A new song: likes from now on are a new event, even if they still are for the old one
  func didPlayEnd() {
    guard isLikeEventOpen, let likeBurst else { return }
    reporter.finish(burst: likeBurst.event.id)
    isLikeEventOpen = false
  }

  private func finishLikes() {
    guard let likeBurst else { return }
    reporter.finish(burst: likeBurst.event.id)
    self.likeBurst = nil
    isLikeEventOpen = false
  }

  private func finishDislikes() {
    guard let dislikeBurst else { return }
    reporter.finish(burst: dislikeBurst.event.id)
    self.dislikeBurst = nil
  }

  func closeExpiredBursts() {
    if let likeBurst, uptime - likeBurst.lastTap >= Self.burstDuration { finishLikes() }
    if let dislikeBurst, uptime - dislikeBurst.lastTap >= Self.burstDuration { finishDislikes() }
  }

  private func startTimer() {
    timer?.cancel()
    timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.burstDuration + 0.05))
      guard !Task.isCancelled else { return }
      self?.closeExpiredBursts()
    }
  }
}
