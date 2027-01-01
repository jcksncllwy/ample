//
//  AudioPlayer.swift
//  AmperfyKit
//
//  Created by Maximilian Bauer on 09.03.19.
//  Copyright (c) 2019 Maximilian Bauer. All rights reserved.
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

import AVFoundation
import CoreData
import Foundation
import MediaPlayer
import os.log

// MARK: - WeakMusicPlayable

final class WeakMusicPlayable {
  weak var value: MusicPlayable?
  init(_ value: MusicPlayable) {
    self.value = value
  }
}

// MARK: - AudioPlayer

@MainActor
public class AudioPlayer: NSObject, BackendAudioPlayerNotifiable {
  public static let replayInsteadPlayPreviousTimeInSec = 5.0
  static let progressTimeStartThreshold: Double = 15.0
  static let progressTimeEndThreshold: Double = 15.0

  var currentlyPlaying: AbstractPlayable? {
    queueHandler.currentlyPlaying
  }

  var currentMusicItem: AbstractPlayable? {
    queueHandler.currentMusicItem
  }

  var currentPodcastItem: AbstractPlayable? {
    queueHandler.currentPodcastItem
  }

  var isShouldPauseAfterFinishedPlaying = false
  /// Where to resume after a playback error tore down the player. Only applies to the
  /// playable it was captured for and is used at most once, so it can't leak into a
  /// different item if the recovery fails or the user plays something else.
  private var errorResumePoint: (playable: AbstractPlayable, time: Double)?

  /// The user or the end of a song asked for the next song, but autoplay has still to find it
  private enum AutoplayWait {
    case no
    case nextSong
    /// paused at the end of the last song: resuming continues with the next song
    case paused
  }

  weak var suggestions: QueueSuggestions?
  weak var vibe: VibeQueue?
  /// The song that starts now is the very one the user has tapped
  private(set) var isSongTapped = false
  /// The song that starts now does so because of "Previous"
  private(set) var rewind: VibeSession.Rewind?
  /// The last play of a repeated queue, once the next round has got its order
  private var playBeforeNextRound: String?
  var reporter: ListeningReporter?
  /// What the user is doing right now that can end the current song
  private var userEnd: (end: ListeningEnd, control: ListeningControl?)?
  /// The same while autoplay is looking for the next song
  private var waitingUserEnd: (end: ListeningEnd, control: ListeningControl?)?
  var autoplayFiller: AutoplayQueueFiller?
  private var autoplayWait = AutoplayWait.no {
    didSet {
      if autoplayWait != .nextSong { waitingUserEnd = nil }
      updateAutoplayBackgroundActivity()
    }
  }

  private var autoplayRefillTask: Task<(), Never>?
  private var autoplayActivityEnd: DispatchSemaphore?
  /// Songs in the queue that were added by autoplay
  private var autoplayQueuedIds = Set<NSManagedObjectID>()
  private var isAutoplayRefillTried = false
  private var listeningTracker = AutoplayListeningTracker()
  private var trackedSong: Song?

  private var playerStatus: PlayerStatusPersistent
  private var queueHandler: PlayQueueHandler
  private let backendAudioPlayer: BackendAudioPlayer
  private let settings: AmperfySettings
  private let userStatistics: UserStatistics
  private var notifierList: [WeakMusicPlayable] = []
  public private(set) var currentRadioNowPlaying: RadioNowPlayingInfo?
  private var lastRadioStreamTitle: String?

  init(
    coreData: PlayerStatusPersistent,
    queueHandler: PlayQueueHandler,
    backendAudioPlayer: BackendAudioPlayer,
    settings: AmperfySettings,
    userStatistics: UserStatistics
  ) {
    self.playerStatus = coreData
    self.queueHandler = queueHandler
    self.backendAudioPlayer = backendAudioPlayer
    self.backendAudioPlayer.isAutoCachePlayedItems = coreData.isAutoCachePlayedItems
    self.settings = settings
    self.userStatistics = userStatistics
    super.init()
    self.backendAudioPlayer.responder = self
    self.backendAudioPlayer.nextPlayablePreloadCB = { () in
      guard !self.isShouldPauseAfterFinishedPlaying else { return nil }
      guard self.playerStatus.repeatMode != .single else { return nil }
      guard let nextPlayerIndex = self.nextPlayerIndex else { return nil }
      guard nextPlayerIndex.queueType == .user || !self.isNextSongOpen() else { return nil }
      if nextPlayerIndex.queueType == .prev { self.prepareNextRound() }
      return self.queueHandler.getPlayable(at: nextPlayerIndex)
    }
  }

  private func shouldCurrentItemReplayedInsteadOfPrevious() -> Bool {
    if let currentlyPlaying = currentlyPlaying,
       currentlyPlaying.isRadio {
      return false
    }
    if !backendAudioPlayer.canBeContinued {
      return false
    }
    return backendAudioPlayer.elapsedTime >= Self.replayInsteadPlayPreviousTimeInSec
  }

  private func replayCurrentItem() {
    os_log(.debug, "Replay")
    if let currentPlayable = currentlyPlaying {
      insertIntoPlayer(playable: currentPlayable)
    }
    notifyItemStartedPlayingFromBeginning()
  }

  // MARK: - Listening reports

  /// Everything the user does that can end a song has to go through here. All other ends are
  /// unknown ones, so that nothing but a press of Next can look like one.
  func perform(end: ListeningEnd, control: ListeningControl?, _ action: () -> ()) {
    guard userEnd == nil else {
      // part of a larger action
      action()
      return
    }
    userEnd = (end, control)
    action()
    if autoplayWait == .nextSong { waitingUserEnd = userEnd }
    userEnd = nil
  }

  /// Tells the reporter where the song is
  func updateReporter() {
    // before that, the position still belongs to the song before
    guard reporter?.current != nil, backendAudioPlayer.canBeContinued else { return }
    reporter?.didReach(
      position: backendAudioPlayer.elapsedTime,
      duration: backendAudioPlayer.duration,
      isPlaying: backendAudioPlayer.isPlaying
    )
  }

  /// Call before the queue changes: the report says how the song was played
  func endPlay() {
    updateReporter()
    reporter?.endPlay(userEnd?.end ?? .other, control: userEnd?.control)
  }

  private func insertIntoPlayer(playable: AbstractPlayable) {
    updateReporter()
    reporter?.willStart(playable, end: userEnd?.end, control: userEnd?.control)
    userStatistics.playedItem(
      repeatMode: playerStatus.repeatMode,
      isShuffle: playerStatus.isShuffle
    )
    playable.countPlayed()
    prepareAutoplay(for: playable)
    backendAudioPlayer.requestToPlay(
      playable: playable,
      playbackRate: playerStatus.playbackRate,
      autoStartPlayback: !settings.user.isPlaybackStartOnlyOnPlay
    )
    updateReporter()
    suggestions?.didStartSong()
    if vibe?.didStartSong() ?? false { notifyPlaylistUpdated() }
  }

  // BackendAudioPlayerNotifiable
  func notifyItemPreparationFinished() {
    // offline and not downloaded, or of an unknown format
    if backendAudioPlayer.isStopped { reporter?.didFail() }
    handleRadioStartIfNeeded()
    notifyItemStartedPlayingFromBeginning()
    notifyItemStartedPlaying()
  }

  // BackendAudioPlayerNotifiable
  func didItemFinishedPlaying() {
    reporter?.didFinish()
    vibe?.didFinishSong()
    if let trackedSong, trackedSong == currentlyPlaying, listeningTracker.finish() {
      autoplayFiller?.markAsListened(trackedSong)
    }
    if isShouldPauseAfterFinishedPlaying {
      isShouldPauseAfterFinishedPlaying = false
      pause()
    } else if playerStatus
      .repeatMode == .single ||
      (
        // repeat mode all and only one song is in player -> repeat
        playerStatus.repeatMode == .all && queueHandler.prevQueueCount == 0 && queueHandler
          .userQueueCount == 0 && queueHandler
          .nextQueueCount == 0
      ) {
      replayCurrentItem()
    } else if !settings.user.isPlaybackStartOnlyOnPlay {
      playNext()
    } else {
      notifyElapsedTimeChanged()
    }
  }

  func play() {
    if !backendAudioPlayer.canBeContinued {
      if autoplayWait == .paused {
        autoplayWait = .no
        playNext()
      } else if autoplayWait == .no, let currentPlayable = currentlyPlaying {
        insertIntoPlayer(playable: currentPlayable)
      }
    } else {
      backendAudioPlayer.continuePlay()
      updateReporter()
      notifyItemStartedPlaying()
    }
  }

  func play(context: PlayContext, isSongTapped: Bool) {
    self.isSongTapped = isSongTapped
    play(context: context)
    self.isSongTapped = false
  }

  /// The user has tapped a song of the queue
  func playTapped(_ playerIndex: PlayerIndex) {
    isSongTapped = true
    play(playerIndex: playerIndex)
    isSongTapped = false
  }

  public func play(context: PlayContext) {
    guard let activePlayable = context.getActivePlayable() else { return }
    cancelAutoplay()
    trackedSong = nil
    autoplayQueuedIds.removeAll()
    let topUserQueueItem = queueHandler.getUserQueueItem(at: 0)
    let wasUserQueuePlaying = queueHandler.isUserQueuePlaying
    queueHandler.clearActiveQueue()
    queueHandler.appendActiveQueue(playables: context.playables)
    if context.type == .music {
      queueHandler.setContextName(context.name)
    }

    if queueHandler.isUserQueuePlaying {
      play(playerIndex: PlayerIndex(queueType: .next, index: context.index))
      if !wasUserQueuePlaying, let topUserQueueItem = topUserQueueItem {
        queueHandler.insertUserQueue(playables: [topUserQueueItem])
      }
    } else if context.index == 0 {
      insertIntoPlayer(playable: activePlayable)
    } else {
      play(playerIndex: PlayerIndex(queueType: .next, index: context.index - 1))
    }
  }

  func play(playerIndex: PlayerIndex) {
    guard let playable = queueHandler.markAndGetPlayableAsPlaying(at: playerIndex) else {
      stop()
      return
    }
    insertIntoPlayer(playable: playable)
  }

  /// For the vibe: whoever presses "Previous" wants to hear the song that plays then
  private func perform(rewind: VibeSession.Rewind, _ action: () -> ()) {
    updateReporter()
    let isPressed = userEnd?.end == .previous && userEnd?.control != .siri
    // at a failed song or in the morning it is no opinion, and starting a stopped song is none
    let isOpinion = reporter?.current.map { reporter?.getEnd(of: $0, .previous) == .previous }
      ?? (rewind != .restarted)
    self.rewind = isPressed && isOpinion ? rewind : nil
    action()
    self.rewind = nil
  }

  func playPreviousOrReplay() {
    if shouldCurrentItemReplayedInsteadOfPrevious() {
      perform(rewind: .restarted) { restartCurrentItem() }
    } else {
      playPrevious()
    }
  }

  // BackendAudioPlayerNotifiable
  func playPrevious() {
    if queueHandler.prevQueueCount > 0 {
      perform(rewind: .wentBack) {
        play(playerIndex: PlayerIndex(queueType: .prev, index: queueHandler.prevQueueCount - 1))
      }
    } else if playerStatus.repeatMode == .all, queueHandler.nextQueueCount > 0 {
      perform(rewind: .leftOnly) {
        play(playerIndex: PlayerIndex(queueType: .next, index: queueHandler.nextQueueCount - 1))
      }
    } else {
      perform(rewind: .restarted) { restartCurrentItem() }
    }
  }

  /// A set that starts anew would go on where the user has left it
  private func restartCurrentItem() {
    if isSetPlaying, backendAudioPlayer.canBeContinued {
      backendAudioPlayer.seek(toSecond: 0)
    } else {
      replayCurrentItem()
    }
  }

  private var isSetPlaying: Bool { currentlyPlaying?.isDJSet ?? false }

  // BackendAudioPlayerNotifiable
  func playNext() {
    removeAutoplaySongsIfDisabled()
    followSkip()
    // repeated from the start
    if nextPlayerIndex?.queueType == .prev { prepareNextRound() }
    if let nextPlayerIndex = nextPlayerIndex {
      play(playerIndex: nextPlayerIndex)
    } else if isSetPlaying, userEnd != nil, backendAudioPlayer.canBeContinued {
      // "Next" without a next one: it would be a long way back into the set
      return
    } else if settings.user.isAutoplayEnabled,
              isAutoplayPossible,
              let autoplayFiller,
              !backendAudioPlayer.isOfflineMode {
      autoplayWait = .nextSong
      refillQueueByAutoplay()
      autoplayFiller.hurry()
    } else {
      stop()
      suggestions?.didStopAtEnd()
    }
  }

  /// The song that comes after a skipped one already has to sound different
  private func followSkip() {
    guard let vibe, let reporter, let userEnd else { return }
    updateReporter()
    guard let play = reporter.current, play.kind == .song else { return }
    vibe.didEnd(play, end: reporter.getEnd(of: play, userEnd.end))
    vibe.willPlayNext()
  }

  /// A song that ends the discovery decides which one comes next
  private func followListening() {
    guard let vibe, let play = reporter?.current else { return }
    if vibe.didListen(to: play) { notifyPlaylistUpdated() }
  }

  /// Whether the next song may still change, so that it is too early to preload it
  private func isNextSongOpen() -> Bool {
    guard let vibe else { return false }
    updateReporter()
    followListening()
    guard let play = reporter?.current else { return false }
    let remaining = backendAudioPlayer.duration - backendAudioPlayer.elapsedTime
    return vibe.isNextSongOpen(during: play, remaining: remaining)
  }

  /// What should be on the device as soon as possible, the most urgent first. In a discovery these are
  /// not the next songs of the queue: one comes if this one is skipped, another if it is heard.
  /// - Returns: nil if the queue knows what comes next
  func getSongsToPrepare() -> [AbstractPlayable]? {
    guard let vibe, let play = reporter?.current, queueHandler.nextQueueCount > 0
    else { return nil }
    let duration = backendAudioPlayer.duration
    // before the start, the position still belongs to the song before
    let remaining = duration > 0 && backendAudioPlayer.canBeContinued ?
      duration - backendAudioPlayer.elapsedTime : .infinity
    guard let forecast = vibe.getForecast(during: play, remaining: remaining) else { return nil }
    if queueHandler.userQueueCount > 0 {
      return [queueHandler.getUserQueueItem(at: 0)].compactMap { $0 }
    }
    let songs = playerStatus.repeatMode == .single ? [forecast.skipped] :
      [forecast.skipped, forecast.heard]
    return songs.compactMap { $0 }
  }

  /// Before the first song of the next round is preloaded: its order has to be known by then
  private func prepareNextRound() {
    if let playBeforeNextRound, playBeforeNextRound == reporter?.current?.id {
      if userEnd != nil { vibe?.didSkipBeforeNextRound() }
      return
    }
    suggestions?.willStartNextRound()
    vibe?.startNextRound()
    playBeforeNextRound = reporter?.current?.id
  }

  // MARK: - Autoplay

  /// After a set nothing plays by itself, and a skit or an interview says nothing about what fits.
  private var isAutoplayPossible: Bool {
    guard let song = currentlyPlaying?.asSong else { return false }
    return switch song.trackKind {
    case .song: true
    case .djSet: false
    case .other: song.account.map { autoplayFiller?.hasListenedSongs(of: $0) ?? false } ?? false
    }
  }

  private func prepareAutoplay(for playable: AbstractPlayable) {
    autoplayWait = .no
    if autoplayQueuedIds.contains(playable.objectID), !queueHandler.contextName.isEmpty {
      queueHandler.setContextName("")
      notifyPlaylistUpdated()
    }
    // the same song again: resumed after an error or repeated
    guard trackedSong == nil || trackedSong != playable else { return }
    if let trackedSong, !listeningTracker.isListened {
      autoplayFiller?.markAsSkipped(trackedSong)
    }
    trackedSong = playable.trackKind == .song ? playable.asSong : nil
    listeningTracker = AutoplayListeningTracker()
    isAutoplayRefillTried = false
  }

  private func cancelAutoplay() {
    autoplayWait = .no
    autoplayRefillTask?.cancel()
    autoplayRefillTask = nil
    isAutoplayRefillTried = false
  }

  /// Called about once per second while playing
  private func updateAutoplay() {
    guard let autoplayFiller, let currentSong = currentlyPlaying?.asSong else { return }
    let elapsedTime = backendAudioPlayer.elapsedTime
    let duration = backendAudioPlayer.duration
    if let trackedSong, trackedSong == currentSong,
       listeningTracker.update(elapsedTime: elapsedTime, duration: duration) {
      autoplayFiller.markAsListened(trackedSong)
    }
    removeAutoplaySongsIfDisabled()

    guard settings.user.isAutoplayEnabled, !backendAudioPlayer.isOfflineMode,
          playerStatus.repeatMode == .off, !isAutoplayRefillTried, isAutoplayPossible
    else { return }
    // Wait until it is clear whether the current song is a seed, unless there is no time for it
    let upcomingCount = queueHandler.userQueueCount + queueHandler.nextQueueCount
    let isLastChance = duration > 0 && duration - elapsedTime < AutoplayRules.lastChanceSeconds
    let hasOtherSeeds = currentSong.account.map { autoplayFiller.hasListenedSongs(of: $0) } ?? false
    if upcomingCount <= AutoplayRules.refillThreshold && listeningTracker.isListened ||
      upcomingCount == 0 && (hasOtherSeeds || isLastChance) {
      refillQueueByAutoplay()
    }
  }

  private func refillQueueByAutoplay() {
    guard autoplayRefillTask == nil, let autoplayFiller, let song = currentlyPlaying?.asSong
    else { return }
    isAutoplayRefillTried = true
    autoplayFiller.startTimeout()
    autoplayRefillTask = Task { @MainActor [weak self] in
      let songs = await autoplayFiller.findSongs(currentSong: song) {
        guard let self else { return ([], []) }
        return (
          self.queueHandler.getAllPrevQueueItems(),
          [self.currentlyPlaying].compactMap { $0 } + self.queueHandler.getAllUserQueueItems() +
            self.queueHandler.getAllNextQueueItems()
        )
      }
      guard let self, !Task.isCancelled else { return }
      autoplayRefillTask = nil
      didFindAutoplaySongs(songs)
    }
  }

  private func didFindAutoplaySongs(_ songs: [Song]) {
    // settings and queue could have been changed since the refill has been started
    let upcomingCount = queueHandler.userQueueCount + queueHandler.nextQueueCount
    if !songs.isEmpty, settings.user.isAutoplayEnabled, !backendAudioPlayer.isOfflineMode,
       isAutoplayPossible, upcomingCount <= AutoplayRules.refillThreshold {
      queueHandler.appendAutoplaySongs(songs)
      autoplayFiller?.markAsSuggested(songs)
      autoplayQueuedIds.formUnion(songs.map { $0.objectID })
      suggestions?.update()
      notifyPlaylistUpdated()
    }
    guard autoplayWait == .nextSong else { return }
    userEnd = waitingUserEnd
    defer { userEnd = nil }
    autoplayWait = .no
    if let nextPlayerIndex {
      play(playerIndex: nextPlayerIndex)
    } else {
      stop()
      suggestions?.didStopAtEnd()
    }
  }

  /// The queue is refilled before it ends. So without this, switching autoplay off would only have
  /// an effect after the songs that have already been added.
  private func removeAutoplaySongsIfDisabled() {
    guard !settings.user.isAutoplayEnabled, !autoplayQueuedIds.isEmpty,
          playerStatus.playerMode == .music else { return }
    let upcomingSongs = queueHandler.getAllNextQueueItems()
    var isAnyRemoved = false
    // suggestions between these songs have no place anymore
    let firstIndex = upcomingSongs.firstIndex { autoplayQueuedIds.contains($0.objectID) }
    for (index, song) in upcomingSongs.enumerated().reversed()
      where autoplayQueuedIds.contains(song.objectID) ||
      index > firstIndex ?? .max && suggestions?.getMark(of: song) != nil {
      suggestions?.didDrop(song)
      queueHandler.removePlayable(at: PlayerIndex(queueType: .next, index: index))
      autoplayFiller?.unmarkAsSuggested(song)
      isAnyRemoved = true
    }
    autoplayQueuedIds.removeAll()
    isAutoplayRefillTried = false
    if isAnyRemoved { notifyPlaylistUpdated() }
  }

  /// Once the last song has ended, iOS would suspend the app in the background before the server
  /// has answered. The activity lasts as long as its block is running.
  private func updateAutoplayBackgroundActivity() {
    if autoplayWait == .nextSong {
      guard autoplayActivityEnd == nil else { return }
      let activityEnd = DispatchSemaphore(value: 0)
      autoplayActivityEnd = activityEnd
      ProcessInfo.processInfo.performExpiringActivity(withReason: "Autoplay") { isExpired in
        if isExpired {
          activityEnd.signal()
        } else {
          _ = activityEnd.wait(timeout: .now() + AutoplayRules.requestTimeout)
        }
      }
    } else {
      autoplayActivityEnd?.signal()
      autoplayActivityEnd = nil
    }
  }

  private var nextPlayerIndex: PlayerIndex? {
    if queueHandler.userQueueCount > 0 {
      return PlayerIndex(queueType: .user, index: 0)
    } else if queueHandler.nextQueueCount > 0 {
      return PlayerIndex(queueType: .next, index: 0)
    } else if playerStatus.repeatMode == .all, queueHandler.prevQueueCount > 0 {
      return PlayerIndex(queueType: .prev, index: 0)
    } else {
      return nil
    }
  }

  func pause() {
    if autoplayWait == .nextSong {
      autoplayWait = backendAudioPlayer.canBeContinued ? .no : .paused
    }
    if let currentlyPlaying = currentlyPlaying,
       currentlyPlaying.isRadio {
      stopButRemainIndex()
    } else {
      backendAudioPlayer.pause()
      updateReporter()
      notifyItemPaused()
    }
  }

  // BackendAudioPlayerNotifiable
  func stop() {
    endPlay()
    cancelAutoplay()
    backendAudioPlayer.stop()
    playerStatus.stop()
    notifyPlayerStopped()
  }

  func stopButRemainIndex() {
    endPlay()
    cancelAutoplay()
    backendAudioPlayer.stop()
    notifyPlayerStopped()
  }

  func togglePlayPause() {
    if backendAudioPlayer.isPlaying {
      pause()
    } else {
      play()
    }
  }

  private func seekToLastStoppedPlayTime() {
    // An error tears the player down and re-inserts the current playable, which
    // makes it start from the beginning. Resume from the position captured when
    // the error occurred instead. The persisted `playProgress` cannot be used
    // for this: `savePlayInformation` deliberately resets it to zero within
    // `progressTimeEndThreshold` of the end of the track, which is exactly where
    // a stream error is most likely to happen.
    if let resumePoint = errorResumePoint {
      errorResumePoint = nil
      if resumePoint.playable == currentlyPlaying {
        backendAudioPlayer.seek(toSecond: resumePoint.time)
        return
      }
    }

    // a set has a better memory of its own (`DJSetResumer`)
    if let playable = currentlyPlaying, !playable.isDJSet,
       playable.playProgress > 0,
       playable
       .isPodcastEpisode ||
       (playable.isSong && settings.user.isPlayerSongPlaybackResumeEnabled) {
      backendAudioPlayer.seek(toSecond: Double(playable.playProgress))
    }
  }

  // BackendAudioPlayerNotifiable
  func didElapsedTimeChange() {
    updateReporter()
    followListening()
    notifyElapsedTimeChanged()
    updateAutoplay()
    if let currentItem = currentlyPlaying {
      savePlayInformation(of: currentItem)
    }
  }

  // BackendAudioPlayerNotifiable
  func didLyricsTimeChange(time: CMTime) {
    notifyLyricsTimeChanged(time: time)
  }

  // BackendAudioPlayerNotifiable
  func didReadStreamMetadata(_ metadata: [String: String]) {
    guard let radio = currentlyPlaying?.asRadio else { return }
    updateRadioNowPlaying(from: metadata, radio: radio)
  }

  private func savePlayInformation(of playable: AbstractPlayable) {
    let playDuration = backendAudioPlayer.duration
    let playProgress = backendAudioPlayer.elapsedTime
    if playDuration != 0.0, playProgress != 0.0, playable == currentlyPlaying {
      playable.playDuration = Int(playDuration)
      if playProgress > Self.progressTimeStartThreshold,
         playProgress < (playDuration - Self.progressTimeEndThreshold) {
        playable.playProgress = Int(playProgress)
      } else {
        playable.playProgress = 0
      }
    }
  }

  var audioAnalyzer: AudioAnalyzer { backendAudioPlayer.audioAnalyzer }

  func addNotifier(notifier: MusicPlayable) {
    notifierList.append(WeakMusicPlayable(notifier))
  }

  private func notifyAll(_ notification: (MusicPlayable) -> ()) {
    notifierList = notifierList.filter { $0.value != nil }
    for notifier in notifierList {
      if let value = notifier.value {
        notification(value)
      }
    }
  }

  func notifyItemStartedPlayingFromBeginning() {
    notifyAll { $0.didStartPlayingFromBeginning() }
    seekToLastStoppedPlayTime()
  }

  func notifyItemStartedPlaying() {
    notifyAll { $0.didStartPlaying() }
  }

  // BackendAudioPlayerNotifiable
  func notifyErrorOccurred(error: Error) {
    reporter?.didFail()
    // Radios are live streams and can't be seeked, they just reconnect.
    let resumeTime = backendAudioPlayer.elapsedTimeBeforeErrorOccurred
    if let playable = currentlyPlaying, !playable.isRadio, resumeTime > 0 {
      errorResumePoint = (playable: playable, time: resumeTime)
    }
    notifyAll { $0.errorOccurred(error: error) }
  }

  func notifyItemPaused() {
    notifyAll { $0.didPause() }
  }

  func notifyPlayerStopped() {
    notifyAll { $0.didStopPlaying() }
  }

  func notifyArtworkChanged() {
    notifyAll { $0.didArtworkChange() }
  }

  func notifyElapsedTimeChanged() {
    notifyAll { $0.didElapsedTimeChange() }
  }

  func notifyLyricsTimeChanged(time: CMTime) {
    notifyAll { $0.didLyricsTimeChange(time: time) }
  }

  func notifyPlaylistUpdated() {
    notifyAll { $0.didPlaylistChange() }
  }

  func notifyNowPlayingInfoChanged() {
    notifyAll { $0.didNowPlayingInfoChange() }
  }

  func notifyShuffleUpdated() {
    notifyAll { $0.didShuffleChange() }
  }

  func notifyRepeatUpdated() {
    notifyAll { $0.didRepeatChange() }
  }

  func notifyPlaybackRateUpdated() {
    notifyAll { $0.didPlaybackRateChange() }
  }

  private func handleRadioStartIfNeeded() {
    guard (currentlyPlaying?.asRadio) != nil else {
      if currentRadioNowPlaying != nil {
        currentRadioNowPlaying = nil
        lastRadioStreamTitle = nil
        notifyNowPlayingInfoChanged()
      }
      return
    }

    currentRadioNowPlaying = nil
    lastRadioStreamTitle = nil
    notifyNowPlayingInfoChanged()
  }

  private func updateRadioNowPlaying(from metadata: [String: String], radio: Radio) {
    guard let currentRadio = currentlyPlaying?.asRadio,
          currentRadio.managedObject == radio.managedObject else { return }
    let streamTitleKey = metadata.keys.first { $0.lowercased() == "streamtitle" }
    guard let streamTitleKey,
          let rawStreamTitle = metadata[streamTitleKey]
    else { return }
    let streamTitle = rawStreamTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !streamTitle.isEmpty else { return }
    guard streamTitle != lastRadioStreamTitle else { return }

    let parsedInfo = parseStreamTitle(streamTitle)
    guard let parsedInfo, !parsedInfo.isEmpty else { return }

    lastRadioStreamTitle = streamTitle
    currentRadioNowPlaying = parsedInfo
    notifyNowPlayingInfoChanged()
  }

  private func parseStreamTitle(_ streamTitle: String) -> RadioNowPlayingInfo? {
    let cleaned = streamTitle.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    let parts = cleaned.components(separatedBy: " - ")
    if parts.count >= 2 {
      let artist = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let title = parts.dropFirst().joined(separator: " - ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return RadioNowPlayingInfo(title: title, artist: artist)
    }
    return RadioNowPlayingInfo(title: cleaned, artist: "")
  }
}
