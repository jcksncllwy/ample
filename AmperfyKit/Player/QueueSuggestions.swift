//
//  QueueSuggestions.swift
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
import os.log

// MARK: - SuggestionMark

/// Shown at a suggested song in the queue
public struct SuggestionMark: Equatable, Sendable {
  /// Why the song is suggested, nil if unknown
  public let reason: String?
  public var text: String { reason ?? "Suggested" }
}

// MARK: - SuggestionRemoval

/// What is needed to take back a removal from the queue or a "Not for Me"
public struct SuggestionRemoval {
  let song: Song
  /// Only for "Not for Me"
  let oldRating: Int?
  let oldTurn: Date?
  /// Place in the upcoming songs, nil if the song was not in the queue
  let index: Int?
  let mark: QueueSuggestions.Mark?
  let queueNumber: Int

  /// A removed song that has already been played has no place to go back to
  public var isUndoPossible: Bool { oldRating != nil || index != nil }
}

// MARK: - MagicShuffleState

/// Magic Shuffle is shuffle with suggestions
public enum MagicShuffleState: Equatable, Sendable {
  case off
  /// Suggestions are coming up
  case mixing
  /// There are suggestions, but none has an artist of the list behind it
  case nothingFits
  /// All have had their turn today, are not on the device, or there are none
  case nothingForNow
}

// MARK: - QueueSuggestions

/// Adds suggested songs to the shuffled queue and knows which songs of the queue are suggestions
@MainActor
public final class QueueSuggestions {
  struct Mark: Codable, Equatable {
    var reason: String?
    var isNew: Bool
    /// Put back by the user: stays, even if the source doesn't have it anymore
    var isRestored = false

    init(reason: String?, isNew: Bool) {
      self.reason = reason
      self.isNew = isNew
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
      self.isNew = try container.decodeIfPresent(Bool.self, forKey: .isNew) ?? true
      self.isRestored = try container.decodeIfPresent(Bool.self, forKey: .isRestored) ?? false
    }
  }

  /// The queue is saved with the library and survives a restart. This is the part of it that
  /// belongs to suggestions.
  struct State: Codable, Equatable {
    var isOn = false
    /// Suggestions in the queue, played or not
    var marks = [String: Mark]()
    /// Songs the user has added to the queue
    var chosen = Set<String>()
    /// The queue was started from the list of suggestions itself
    var isSuggestionList = false
    var gap = SuggestionRules.songsBetween.lowerBound
    // The following is independent of the current queue
    /// When suggestions were taken out of a queue
    var removed = [String: Date]()
    /// "Not for Me"
    var rejected = Set<String>()
    /// Ratings the server doesn't know yet
    var unsentRatings = [String: Int]()

    init() {}

    /// State of another version of the app can lack values. Without its marks, the suggestions in
    /// the queue would become ordinary songs.
    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      func decode<T: Decodable>(_ key: CodingKeys, _ defaultValue: T) throws -> T {
        try container.decodeIfPresent(T.self, forKey: key) ?? defaultValue
      }
      self.isOn = try decode(.isOn, isOn)
      self.marks = try decode(.marks, marks)
      self.chosen = try decode(.chosen, chosen)
      self.isSuggestionList = try decode(.isSuggestionList, isSuggestionList)
      self.gap = try decode(.gap, gap)
      self.removed = try decode(.removed, removed)
      self.rejected = try decode(.rejected, rejected)
      self.unsentRatings = try decode(.unsentRatings, unsentRatings)
    }
  }

  private static let stateKey = "suggestions.state"

  private let library: LibraryStorage
  private let playerStatus: PlayerStatusPersistent
  private let queueHandler: PlayQueueHandler
  private let source: SuggestionSource
  private let defaults: UserDefaults
  private let isOnlineCB: () -> Bool
  private let isPlayableCB: (Song) -> Bool
  private let sendRatingCB: @MainActor (Song, Int) async throws -> ()
  private let log = OSLog(subsystem: "Amperfy", category: "Suggestions")

  weak var player: AudioPlayer?
  weak var vibe: VibeQueue?
  /// While a list of the queue is dragged or scrolled, its rows must not move
  public func setTouchCheck(for list: String, _ isTouchedCB: @escaping () -> Bool) {
    vibe?.touchChecks[list] = isTouchedCB
  }

  private(set) var state: State {
    didSet {
      guard state != oldValue else { return }
      defaults.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
    }
  }

  /// Changes with every new queue
  private var queueNumber = 0
  /// The last song of a repeated queue. It comes up again at the end of the next round.
  private var lastOfRoundKey: String?
  private var lastRefresh = [AccountInfo: Date]()
  private var refreshTasks = [AccountInfo: Task<(), Never>]()
  private var isRefreshNeeded = Set<AccountInfo>()
  private var isSendingRatings = false

  init(
    library: LibraryStorage,
    playerStatus: PlayerStatusPersistent,
    queueHandler: PlayQueueHandler,
    source: SuggestionSource,
    defaults: UserDefaults = .standard,
    isOnlineCB: @escaping () -> Bool,
    isPlayableCB: @escaping (Song) -> Bool,
    sendRatingCB: @escaping @MainActor (Song, Int) async throws -> ()
  ) {
    self.library = library
    self.playerStatus = playerStatus
    self.queueHandler = queueHandler
    self.source = source
    self.defaults = defaults
    self.isOnlineCB = isOnlineCB
    self.isPlayableCB = isPlayableCB
    self.sendRatingCB = sendRatingCB
    self.state = defaults.data(forKey: Self.stateKey)
      .flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
  }

  // MARK: State for the user interface

  public func isAvailable(for account: Account) -> Bool {
    source.isAvailable(for: account)
  }

  /// The playlist the suggestions are from, if they are from one
  public func getPlaylistId(for account: Account) -> String? {
    source.getPlaylistId(for: account)
  }

  /// Whether the current queue can have suggestions
  public var isAvailable: Bool {
    guard !state.isSuggestionList, let account = queueAccount else { return false }
    return isAvailable(for: account)
  }

  /// Whether a playlist offers a Magic Shuffle. The suggestions themselves don't.
  public func isAvailable(for playlist: Playlist) -> Bool {
    guard let account = playlist.account, isAvailable(for: account),
          playlist.songCount >= SuggestionRules.minPlaylistSongs else { return false }
    return playlist.id != getPlaylistId(for: account) &&
      playlist.name != SuggestionRules.defaultPlaylistName
  }

  public var isOn: Bool { state.isOn }

  /// The sounds of the songs are known, but not yet which of them the user wants to hear
  public var isLookingForVibe: Bool { state.isOn && vibe?.isDiscovering ?? false }

  public var magicShuffleState: MagicShuffleState {
    guard state.isOn, let account = queueAccount else { return .off }
    if hasUpcomingSuggestions { return .mixing }
    let known = source.getSuggestions(for: account)
    guard !known.isEmpty else { return .nothingForNow }
    return known.contains(where: createFitCheck()) ? .nothingForNow : .nothingFits
  }

  /// Nil if the song is not in the queue as a suggestion. With a heart it is a favorite like any
  /// other.
  public func getMark(of playable: AbstractPlayable?) -> SuggestionMark? {
    guard let song = playable?.asSong, isSuggestion(song) else { return nil }
    return state.marks[getKey(song)].map { SuggestionMark(reason: $0.reason) }
  }

  public var hasUpcomingSuggestions: Bool {
    isMusic && queueHandler.getAllNextQueueItems().contains { isSuggestion($0) }
  }

  public func isUpcoming(_ song: Song) -> Bool {
    isMusic && isSuggestion(song) && queueHandler.getAllNextQueueItems().contains { $0 == song }
  }

  // MARK: Switching on and off

  /// Switching on doesn't change the order of a shuffled queue, unless it follows the vibe
  public func setOn(_ isOn: Bool) {
    guard isOn != state.isOn, isMusic else { return }
    if isOn {
      guard isAvailable else { return }
      if !playerStatus.isShuffle {
        prepareShuffle()
        playerStatus.setShuffle(true)
        vibe?.didShuffle()
      }
      state.isOn = true
      state.gap = SuggestionWeaver.randomGap()
      // however long the queue is already playing, the next song is not a suggestion
      addSuggestions(songsSinceLast: isSuggestion(playingContextItem) ? 0 : 1)
      vibe?.didSwitch(on: true)
      refresh(for: queueAccount)
    } else {
      state.isOn = false
      removeSuggestions(onlyUpcoming: true)
      vibe?.didSwitch(on: false)
    }
    notifyShuffleUpdated()
  }

  // MARK: Plain shuffle

  /// All songs that are neither a suggestion nor rejected, or a favorite. Without sets and all else
  /// that isn't a song, even if it is a favorite.
  public func withoutSuggestions(_ playables: [AbstractPlayable]) -> [AbstractPlayable] {
    let isKeptOut = createPlainShuffleFilter(count: playables.count)
    return playables.filter { !isKeptOut($0) }
  }

  /// A context to be shuffled. If the user asks for suggestions only, they are kept.
  func prepareForPlainShuffle(context: PlayContext) -> PlayContext {
    guard context.type == .music, !isSuggestionList(context) else { return context }
    let isKeptOut = createPlainShuffleFilter(count: context.playables.count)
    var index = 0
    var playables = [AbstractPlayable]()
    for (position, playable) in context.playables.enumerated() {
      let isTapped = position == context.index && context.isKeepIndexDuringShuffle
      if isTapped { index = playables.count }
      if isTapped || !isKeptOut(playable) { playables.append(playable) }
    }
    guard !playables.isEmpty, playables.count < context.playables.count else { return context }
    var result = PlayContext(name: context.name, index: index, playables: playables)
    result.isKeepIndexDuringShuffle = context.isKeepIndexDuringShuffle
    return result
  }

  /// Call before the queue is shuffled: played suggestions would come up again
  func prepareShuffle() {
    guard isMusic else { return }
    removeSuggestions(onlyUpcoming: false)
    guard !state.isSuggestionList else { return }
    let isKeptOut = createPlainShuffleFilter()
    let isRemoved = { (playable: AbstractPlayable) in
      !self.state.chosen.contains(self.getKey(playable)) && isKeptOut(playable)
    }
    let others = queueHandler.getAllPrevQueueItems() + queueHandler.getAllNextQueueItems()
    guard others.contains(where: { !isRemoved($0) }) else { return }
    queueHandler.removeFromContextQueue(onlyUpcoming: false, where: isRemoved)
  }

  /// Call before shuffle is switched off: played suggestions can be ahead in the other order
  func prepareShuffleOff() {
    guard isMusic else { return }
    state.isOn = false
    removeSuggestions(onlyUpcoming: false)
  }

  /// Unless they are favorites
  func getKeptOutIds(for info: AccountInfo) -> Set<String> {
    source.getKeptOutIds(for: library.getAccount(info: info))
  }

  /// - Parameter count: about how many will be asked for
  private func createPlainShuffleFilter(count: Int = .max) -> (AbstractPlayable) -> Bool {
    var ids = [Account: Set<String>]()
    // for a few, this is faster than reading all sets
    let nonSongs = count > 10 ? library.getNonSongObjectIDs() : nil
    return { playable in
      if nonSongs?.contains(playable.objectID) ?? (playable.trackKind != .song) { return true }
      guard let song = playable.asSong, !song.isFavorite, let account = song.account
      else { return false }
      if self.isRejected(song) { return true }
      if ids[account] == nil {
        ids[account] = self.source.getKeptOutIds(for: account)
      }
      return ids[account]?.contains(song.id) ?? false
    }
  }

  // MARK: Changes of the queue

  /// A new queue always starts without suggestions
  func startNewQueue(context: PlayContext? = nil) {
    vibe?.startNewQueue()
    queueNumber += 1
    lastOfRoundKey = nil
    var newState = State()
    newState.isSuggestionList = context.map { isSuggestionList($0) } ?? false
    let oldest = Date().addingTimeInterval(-3 * 24 * 60 * 60)
    newState.removed = state.removed.filter { $0.value > oldest }
    newState.rejected = state.rejected
    newState.unsentRatings = state.unsentRatings
    state = newState
  }

  private func isSuggestionList(_ context: PlayContext) -> Bool {
    guard let id = context.playlistId, let account = context.playables.first?.account
    else { return false }
    return source.getPlaylistId(for: account) == id
  }

  /// Songs the user puts into the queue are not suggestions. If one is already coming up as a
  /// suggestion, it would play twice.
  func willUserAdd(_ playables: [AbstractPlayable]) {
    let keys = Set(playables.map { getKey($0) })
    removeSuggestions(onlyUpcoming: true) { song, _ in keys.contains(self.getKey(song)) }
    didUserChoose(playables)
  }

  func didUserChoose(_ playables: [AbstractPlayable]) {
    let keys = playables.map { getKey($0) }
    var newState = state
    newState.chosen.formUnion(keys)
    keys.forEach { newState.marks[$0] = nil }
    state = newState
  }

  /// Only skips a suggestion this time
  func didUserRemove(_ playable: AbstractPlayable) {
    let key = getKey(playable)
    guard state.marks[key] != nil else { return }
    var newState = state
    newState.marks[key] = nil
    newState.removed[key] = Date()
    state = newState
  }

  /// It has left the queue without the user's doing
  func didDrop(_ playable: AbstractPlayable) {
    let key = getKey(playable)
    if state.marks[key] != nil { state.marks[key] = nil }
  }

  func didStartSong() {
    if update() { player?.notifyPlaylistUpdated() }
    refresh(for: queueAccount)
  }

  /// Call before a repeated queue starts again
  func willStartNextRound() {
    // with nothing but suggestions left, they have to be repeated
    guard isMusic, queueHandler.getAllPrevQueueItems().contains(where: { !isSuggestion($0) })
    else { return }
    if isSuggestion(playingContextItem), let playingContextItem {
      lastOfRoundKey = getKey(playingContextItem)
    }
    removeSuggestions(onlyUpcoming: false)
  }

  /// The queue has been set back to its start
  func didStopAtEnd() {
    guard isMusic, state.isOn else { return }
    removeSuggestions(onlyUpcoming: false)
    update()
    player?.notifyPlaylistUpdated()
  }

  /// Removes upcoming suggestions that don't fit anymore and adds new ones.
  /// Returns whether the queue has been changed.
  @discardableResult
  func update() -> Bool {
    guard state.isOn, isMusic, let account = queueAccount else { return false }
    guard playerStatus.isShuffle, isAvailable(for: account) else {
      state.isOn = false
      removeSuggestions(onlyUpcoming: true)
      vibe?.didSwitch(on: false)
      notifyShuffleUpdated()
      return true
    }
    let keys = Set(source.getSuggestions(for: account).map { getKey($0.song) })
    let lastOfRoundKey = lastOfRoundKey
    self.lastOfRoundKey = nil
    let isRemoved = removeSuggestions(onlyUpcoming: true) { song, mark in
      let key = self.getKey(song)
      return key == lastOfRoundKey || self.getRating(song) == 1 || !self.isPlayableCB(song) ||
        !(keys.contains(key) || mark.isRestored)
    }
    return addSuggestions() || isRemoved
  }

  @discardableResult
  private func removeSuggestions(
    onlyUpcoming: Bool,
    where isAffected: (Song, Mark) -> Bool = { _, _ in true }
  )
    -> Bool {
    guard !state.marks.isEmpty else { return false }
    let removed = queueHandler.removeFromContextQueue(onlyUpcoming: onlyUpcoming) { playable in
      guard let song = playable.asSong, isSuggestion(song), let mark = state.marks[getKey(song)]
      else { return false }
      return isAffected(song, mark)
    }
    var newState = state
    removed.forEach { newState.marks[getKey($0)] = nil }
    state = newState
    return !removed.isEmpty
  }

  @discardableResult
  private func addSuggestions(songsSinceLast: Int? = nil) -> Bool {
    guard let account = queueAccount else { return false }
    let previous = queueHandler.getAllPrevQueueItems()
    let upcoming = queueHandler.getAllNextQueueItems()
    let queued = Set(
      (
        previous + upcoming + [playingContextItem].compactMap { $0 } +
          [queueHandler.currentlyPlaying].compactMap { $0 } + queueHandler.getAllUserQueueItems()
      )
      .map { getKey($0) }
    )
    var suggestions = [String: Suggestion]()
    var candidates = [SuggestionCandidate]()
    let fits = createFitCheck()
    for suggestion in source.getSuggestions(for: account) where fits(suggestion) {
      let song = suggestion.song
      let key = getKey(song)
      guard !queued.contains(key), !song.isFavorite, getRating(song) != 1, isPlayableCB(song)
      else { continue }
      suggestions[key] = suggestion
      candidates.append(SuggestionCandidate(
        id: key,
        isNew: song.playCount == 0 && song.lastTimePlayed == nil,
        lastTurn: [song.lastTimePlayed, suggestion.lastPlayed, state.removed[key]]
          .compactMap { $0 }.max()
      ))
    }

    let flags = upcoming.map { isSuggestion($0) }
    // a playing song of the user queue is not part of the order
    let played = previous + (
      queueHandler.isUserQueuePlaying ? [] :
        [playingContextItem].compactMap { $0 }
    )
    let last = (played + upcoming.prefix(flags.count)).last { isSuggestion($0) }
    var picker = source.isInOrder(for: account) ? SuggestionPicker(inOrder: candidates) :
      SuggestionPicker(
        candidates: candidates,
        wasLastNew: last.flatMap { state.marks[getKey($0)]?.isNew }
      )
    var newState = state
    let insertions = SuggestionWeaver.weave(
      upcoming: flags,
      songsSinceLast: songsSinceLast ??
        played.reversed().prefix { !isSuggestion($0) }.count,
      gap: &newState.gap
    ) { picker.next() }
    guard !insertions.isEmpty else { return false }
    // first the marks: without its mark, a suggestion would stay in the queue for good
    for insertion in insertions {
      let key = insertion.candidate.id
      newState.marks[key] = Mark(
        reason: suggestions[key]?.reason, isNew: insertion.candidate.isNew
      )
    }
    state = newState
    queueHandler.insertIntoContextQueue(insertions.compactMap { insertion in
      suggestions[insertion.candidate.id].map { ($0.song, insertion.index) }
    })
    return true
  }

  /// A suggestion fits if an artist behind it is in the list the queue was started from
  private func createFitCheck() -> (Suggestion) -> Bool {
    var artists: Set<String>?
    return { suggestion in
      guard !suggestion.behind.isEmpty else { return true }
      if artists == nil { artists = self.getArtistsOfList() }
      guard let artists else { return true }
      return suggestion.behind.contains { artists.contains(ArtistNames.normalize($0)) }
    }
  }

  /// Nil if every suggestion fits: they all come from favorites, and the queue is a part of those
  private func getArtistsOfList() -> Set<String>? {
    let songs = (
      queueHandler.getAllPrevQueueItems() + [playingContextItem].compactMap { $0 } +
        queueHandler.getAllNextQueueItems()
    )
    .filter { state.marks[getKey($0)] == nil }
    guard songs.contains(where: { !$0.isFavorite }) else { return nil }
    var artists = Set<String>()
    var names = Set<String>()
    for song in songs where names.insert(song.creatorName).inserted {
      artists.formUnion(ArtistNames.split(song.creatorName))
    }
    return artists
  }

  // MARK: The service's suggestions

  private var pool: PoolSuggestionSource? { (source as? SelectedSuggestionSource)?.pool }

  /// Whether there are details about the suggestions, and a list of those that have left
  public func isPoolAvailable(for account: Account) -> Bool {
    pool?.isAvailable(for: account) ?? false
  }

  /// Whether the suggestions are from the service, even if it has not answered yet
  public func isPoolChosen(for account: Account) -> Bool { pool?.isOn(for: account.info) ?? false }

  /// `song`: nil if the library doesn't have it yet
  public func getPoolSongs(for account: Account) -> [(entry: PoolSong, song: Song?)] {
    pool?.getPoolSongs(for: account) ?? []
  }

  public func getLeftSongs(for account: Account) -> [(entry: LeftSong, song: Song?)] {
    pool?.getLeftSongs(for: account) ?? []
  }

  /// Why the song is suggested and how far it has come, nil if it is no suggestion
  public func getPoolSong(of song: Song) -> PoolSong? {
    guard let account = song.account else { return nil }
    return getPoolSongs(for: account).first { $0.song == song }?.entry
  }

  /// All taps on the heart ever, nil if unknown
  public func getLikes(of song: Song) -> Int? { pool?.getLikes(of: song) }

  /// Another address or no account anymore
  func resetPool(for info: AccountInfo) {
    pool?.reset(info)
    // an answer on its way is for the old address
    if refreshTasks[info] != nil { isRefreshNeeded.insert(info) }
    lastRefresh[info] = nil
  }

  /// Returns the decision before
  @discardableResult
  func didDecide(_ decision: SuggestionDecision?, for song: Song) -> SuggestionDecision? {
    guard let pool, let info = song.account?.info, pool.isOn(for: info) else { return nil }
    let old = pool.getDecision(for: song)
    pool.setDecision(decision, for: song)
    NotificationCenter.default.post(name: .suggestionsChanged, object: nil)
    return old
  }

  func getDecision(for song: Song) -> SuggestionDecision? { pool?.getDecision(for: song) }

  func addLikes(_ count: Int, for song: Song) { pool?.addLikes(count, for: song) }

  func setUnliked(_ isUnliked: Bool, for song: Song, likes: Int = 0) {
    pool?.setUnliked(isUnliked, for: song, likes: likes)
  }

  func getUncountedLikes(of song: Song) -> Int { pool?.getUncountedLikes(of: song) ?? 0 }

  /// Stays in the queue, but as a song like any other. Returns what `undoKeep` needs.
  func keep(_ song: Song) -> Mark? {
    let mark = state.marks[getKey(song)]
    didUserChoose([song])
    player?.notifyPlaylistUpdated()
    return mark
  }

  func undoKeep(_ song: Song, mark: Mark?) {
    let key = getKey(song)
    var newState = state
    newState.chosen.remove(key)
    newState.marks[key] = mark
    state = newState
    player?.notifyPlaylistUpdated()
  }

  /// A rejected song is suggested again and loses its star. Returns what `undoBringBack` needs.
  func bringBack(_ song: Song) -> (rating: Int, wasRejected: Bool) {
    let key = getKey(song)
    let old = (rating: getRating(song), wasRejected: state.rejected.contains(key))
    state.rejected.remove(key)
    if old.rating == 1 { setRating(0, of: song) }
    return old
  }

  func undoBringBack(_ song: Song, old: (rating: Int, wasRejected: Bool)) {
    if old.wasRejected { state.rejected.insert(getKey(song)) }
    if old.rating == 1 { setRating(1, of: song) }
  }

  // MARK: Taking one out

  /// Takes a suggestion out of the queue this time.
  /// `isNotifying`: false if the caller updates its list itself
  @discardableResult
  public func remove(_ song: Song, isNotifying: Bool = true) -> SuggestionRemoval {
    let removal = createRemoval(of: song, isRejection: false)
    queueHandler.removeFromContextQueue(onlyUpcoming: false) { $0 == song }
    didUserRemove(song)
    if isNotifying { player?.notifyPlaylistUpdated() }
    return removal
  }

  /// "Not for Me": rates the song with one star and takes it out of the queue
  @discardableResult
  func reject(_ song: Song, end: ListeningEnd = .other, isNotifying: Bool = true)
    -> SuggestionRemoval {
    let removal = createRemoval(of: song, isRejection: true)
    let key = getKey(song)
    var newState = state
    newState.rejected.insert(key)
    newState.removed[key] = Date()
    state = newState
    setRating(1, of: song)
    vibe?.didRemove(song)

    if isMusic {
      if queueHandler.currentlyPlaying == song {
        player?.perform(end: end, control: .app) { player?.playNext() }
      }
      queueHandler.removeFromContextQueue(onlyUpcoming: false) { $0 == song }
      if queueHandler.currentlyPlaying != song { state.marks[key] = nil }
    }
    if isNotifying { player?.notifyPlaylistUpdated() }
    return removal
  }

  private func createRemoval(of song: Song, isRejection: Bool) -> SuggestionRemoval {
    let key = getKey(song)
    var index: Int?
    if isMusic {
      if queueHandler.currentlyPlaying == song {
        // Undo makes it the next song
        index = queueHandler.isUserQueuePlaying ? nil : 0
      } else {
        index = queueHandler.getAllNextQueueItems().firstIndex { $0 == song }
      }
    }
    return SuggestionRemoval(
      song: song,
      oldRating: isRejection ? song.rating : nil,
      oldTurn: state.removed[key],
      index: index,
      mark: state.marks[key],
      queueNumber: queueNumber
    )
  }

  /// The song gets its old rating and its old place in the queue
  public func undo(_ removal: SuggestionRemoval) {
    let song = removal.song
    guard song.managedObject.managedObjectContext != nil, !song.managedObject.isDeleted
    else { return }
    vibe?.didRestore(song)
    let key = getKey(song)
    var newState = state
    newState.removed[key] = removal.oldTurn
    if removal.oldRating != nil { newState.rejected.remove(key) }
    let isInQueue = isMusic && (
      queueHandler.currentlyPlaying == song ||
        (queueHandler.getAllPrevQueueItems() + queueHandler.getAllNextQueueItems())
        .contains { $0 == song }
    )
    // not into another queue, or after suggestions have been switched off
    let index = isMusic && state.isOn && removal.queueNumber == queueNumber && !isInQueue &&
      removal.mark != nil ? removal.index : nil
    if index != nil || isInQueue, var mark = removal.mark {
      mark.isRestored = true
      newState.marks[key] = mark
    }
    state = newState
    if let oldRating = removal.oldRating { setRating(oldRating, of: song) }
    if let index {
      queueHandler
        .insertIntoContextQueue([(song, min(index, queueHandler.nextQueueCount))])
    }
    player?.notifyPlaylistUpdated()
  }

  /// The server's old rating can come back until it has the new one
  private func getRating(_ song: Song) -> Int {
    state.unsentRatings[getKey(song)] ?? song.rating
  }

  /// Songs with one star are never suggested, but only those rated by "Not for Me" also stay out
  /// of plain shuffles. Any other rating is a later decision of the user.
  private func isRejected(_ song: Song) -> Bool {
    !song.isFavorite && state.rejected.contains(getKey(song)) && getRating(song) == 1
  }

  private func setRating(_ rating: Int, of song: Song) {
    song.rating = rating
    library.saveContext()
    state.unsentRatings[getKey(song)] = rating
    Task { @MainActor in await sendRatings() }
  }

  /// One after the other, so that an Undo can't overtake its rating. What fails without an answer
  /// of the server is tried again later.
  func sendRatings() async {
    guard !isSendingRatings else { return }
    isSendingRatings = true
    defer { isSendingRatings = false }
    while isOnlineCB(), let (key, rating) = state.unsentRatings.first {
      if let song = findSong(key: key) {
        do {
          try await sendRatingCB(song, rating)
          // the server's old rating can have arrived in the meantime
          if state.unsentRatings[key] == rating, song.rating != rating {
            song.rating = rating
            library.saveContext()
          }
        } catch let error as ResponseError where error.type != .xml {
          os_log("Rating refused: %s", log: log, type: .error, error.localizedDescription)
        } catch {
          os_log("Rating failed: %s", log: log, type: .error, error.localizedDescription)
          return
        }
      }
      if state.unsentRatings[key] == rating { state.unsentRatings[key] = nil }
    }
  }

  // MARK: Refresh

  /// Asks the source for changes, unless that has been done recently
  public func refresh(for account: Account?, isForced: Bool = false, isAppOpened: Bool = false) {
    guard let account else { return }
    if !state.unsentRatings.isEmpty { Task { @MainActor in await sendRatings() } }
    let info = account.info
    if isForced { lastRefresh[info] = nil }
    let age = -(lastRefresh[info] ?? .distantPast).timeIntervalSinceNow
    let interval = source.getRefreshInterval(for: account, isAppOpened: isAppOpened)
    guard isOnlineCB(), age > interval else { return }
    guard refreshTasks[info] == nil else {
      // the answer that is on its way can be too old already
      if isForced { isRefreshNeeded.insert(info) }
      return
    }
    lastRefresh[info] = Date()
    refreshTasks[info] = Task { @MainActor in
      let old = getSourceState(for: account)
      await sendRatings()
      do {
        try await source.refresh(for: account)
      } catch {
        os_log("Refresh failed: %s", log: log, type: .error, error.localizedDescription)
        // soon again, but not with every song while there is no connection
        lastRefresh[info] = Date().addingTimeInterval(60 - interval)
      }
      refreshTasks[info] = nil
      guard account.managedObject.managedObjectContext != nil else { return }
      if isRefreshNeeded.remove(info) != nil { refresh(for: account, isForced: true) }
      if getSourceState(for: account) != old { didSourceChange() }
    }
  }

  /// The songs of the source or the setting that chooses it have changed
  public func didSourceChange() {
    if update() { player?.notifyPlaylistUpdated() }
    NotificationCenter.default.post(name: .suggestionsChanged, object: nil)
  }

  private func getSourceState(for account: Account) -> [String]? {
    guard source.isAvailable(for: account) else { return nil }
    return source.getSuggestions(for: account).map { $0.song.id } +
      getPoolSongs(for: account).map { "\($0.entry)" } +
      getLeftSongs(for: account).map { "\($0.entry)" }
  }

  // MARK: Helper

  private var isMusic: Bool { playerStatus.playerMode == .music }

  private var queueAccount: Account? {
    guard isMusic, let song = queueHandler.currentMusicItem?.asSong else { return nil }
    return song.account
  }

  /// The song of the shuffled queue that is playing. While a song of the user queue is playing,
  /// it is the one before.
  private var playingContextItem: AbstractPlayable? {
    queueHandler.isUserQueuePlaying ? queueHandler.getAllPrevQueueItems().last :
      queueHandler.currentlyPlaying
  }

  /// The user has put it into the queue
  func isChosen(_ playable: AbstractPlayable) -> Bool {
    state.chosen.contains(getKey(playable))
  }

  func isSuggestion(_ playable: AbstractPlayable?) -> Bool {
    guard !state.marks.isEmpty, let playable, !playable.isFavorite else { return false }
    return state.marks[getKey(playable)] != nil
  }

  private func getKey(_ playable: AbstractPlayable) -> String {
    "\(playable.account?.info.ident ?? "")|\(playable.id)"
  }

  private func findSong(key: String) -> Song? {
    let parts = key.split(separator: "|", maxSplits: 1).map { String($0) }
    guard parts.count == 2,
          let account = library.getAllAccounts().first(where: { $0.info.ident == parts[0] })
    else { return nil }
    return library.getSong(for: account, id: parts[1])
  }

  private func notifyShuffleUpdated() {
    player?.notifyShuffleUpdated()
    player?.notifyPlaylistUpdated()
  }
}
