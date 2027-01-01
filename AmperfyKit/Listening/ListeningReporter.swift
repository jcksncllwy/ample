//
//  ListeningReporter.swift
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

// MARK: - ListeningReporter

/// Follows what is played and hands every event to the reports of its account
@MainActor
public final class ListeningReporter {
  /// One round of a song as the current song
  struct Play {
    /// Also the ID of its event. Likes refer to it before the event exists.
    let id = UUID().uuidString
    let song: Song
    let account: AccountInfo
    let info: ListeningSong
    let kind: TrackKind
    let startedAt: Date
    let startUptime: TimeInterval
    let isSuggested: Bool
    fileprivate(set) var heard = 0.0
    fileprivate(set) var position = 0.0
    fileprivate(set) var isFailed = false
    fileprivate(set) var isAsleep = false
  }

  /// What the player looks like when a song ends
  struct Situation {
    var isSuggestionsOn = false
    var isShuffleOn = false
    var playbackRate = 1.0
  }

  private struct Sample {
    let uptime: TimeInterval
    let position: Double
    let duration: Double
    let isPlaying: Bool
  }

  private static let saveInterval: TimeInterval = 15
  /// How far a position may be off before it counts as a jump
  private static let jumpTolerance = 1.0
  private static let endTolerance = 3.0

  private let folder: URL
  private let install: String
  private let appVersion: String
  let clock: ListeningClock
  private let getAddressCB: (AccountInfo) -> String
  private let isOnlineCB: () -> Bool
  private let load: ListeningService.Load
  var getSituationCB: (() -> Situation)?
  var isSuggestedCB: ((Song) -> Bool)?
  /// A song has stopped being the current one
  var onPlayEnded: (() -> ())?
  /// The same two moments for the vibe of the queue
  var onStarted: ((Play) -> ())?
  var onEnded: ((Play, ListeningEnd) -> ())?
  /// After events of this account were accepted
  var onAccepted: ((AccountInfo) -> ())?
  /// The account is gone, or its address is another one
  var onReset: ((AccountInfo) -> ())?

  private var allReports = [String: ListeningReports]()
  private(set) var current: Play?
  private(set) var previous: Play?
  private var lastSample: Sample?
  /// When the position jumped from the end to the start: the player is at the next song already,
  /// but has not reported the end of this one yet
  private var wrapUptime: TimeInterval?
  private var lastSave: TimeInterval = 0
  private var lastTouch: TimeInterval?
  /// Bursts of taps that are not over yet
  private var bursts = [String: (account: AccountInfo, event: ListeningEvent)]()

  init(
    folder: URL,
    install: String,
    appVersion: String,
    clock: ListeningClock = ListeningClock(),
    getAddressCB: @escaping (AccountInfo) -> String,
    isOnlineCB: @escaping () -> Bool,
    load: @escaping ListeningService.Load = ListeningService.load
  ) {
    self.folder = folder
    self.install = install
    self.appVersion = appVersion
    self.clock = clock
    self.getAddressCB = getAddressCB
    self.isOnlineCB = isOnlineCB
    self.load = load
  }

  /// Made when the app is first opened after an install
  static func getInstall(defaults: UserDefaults = .standard) -> String {
    let key = "listening.install"
    if let install = defaults.string(forKey: key) { return install }
    let install = UUID().uuidString
    defaults.set(install, forKey: key)
    return install
  }

  // MARK: Reports

  /// Created on first use. What an earlier run of the app left unfinished becomes events then.
  public func getReports(for account: AccountInfo) -> ListeningReports {
    if let reports = allReports[account.ident] { return reports }
    let reports = ListeningReports(
      folder: folder.appendingPathComponent(account.ident, isDirectory: true),
      install: install,
      appVersion: appVersion,
      clock: clock,
      getAddressCB: { [getAddressCB] in getAddressCB(account) },
      isOnlineCB: isOnlineCB,
      load: load
    )
    reports.onAddressChanged = { [weak self] in self?.onReset?(account) }
    reports.onAccepted = { [weak self] in self?.onAccepted?(account) }
    allReports[account.ident] = reports
    return reports
  }

  /// The app was opened or can use the network again
  public func sendNow(for accounts: [AccountInfo]) {
    accounts.forEach { getReports(for: $0).sendNow() }
  }

  /// The account's listening data must not stay behind
  public func logout(_ account: AccountInfo) {
    onReset?(account)
    getReports(for: account).delete()
    allReports[account.ident] = nil
    bursts = bursts.filter { $0.value.account != account }
    if current?.account == account { current = nil }
    if previous?.account == account { previous = nil }
  }

  func record(_ event: ListeningEvent, for account: AccountInfo) {
    getReports(for: account).record(event)
  }

  /// On the disk after every tap. Called again with every tap of the burst.
  func save(burst: ListeningEvent, for account: AccountInfo) {
    bursts[burst.id] = (account, burst)
    saveDrafts(for: account)
  }

  func hasBursts(for account: AccountInfo) -> Bool {
    bursts.values.contains { $0.account == account }
  }

  func finish(burst id: String) {
    guard let (account, event) = bursts[id] else { return }
    record(event, for: account)
    bursts[id] = nil
    saveDrafts(for: account)
  }

  private func saveDrafts(for account: AccountInfo) {
    var drafts = ListeningEventStore.Drafts()
    if let current, current.account == account {
      drafts.play = createEvent(of: current, end: .stopped, control: nil)
    }
    drafts.bursts = bursts.values.filter { $0.account == account }.map { $0.event }
      .sorted { $0.at < $1.at }
    getReports(for: account).save(drafts)
  }

  // MARK: Following the player

  /// The user has touched the phone
  public func didTouch() {
    lastTouch = clock.uptime()
  }

  /// `end`: why the song before ends, nil if the user did nothing.
  /// Without it, the same song again is the same play: resumed after an error, for example.
  func willStart(_ playable: AbstractPlayable, end: ListeningEnd?, control: ListeningControl?) {
    if let current {
      if end == nil, current.song == playable {
        lastSample = nil
        wrapUptime = nil
        return
      }
      endPlay(end ?? .other, control: control)
    }
    lastSample = nil
    wrapUptime = nil
    guard let song = playable.asSong, let account = song.account?.info else { return }
    current = Play(
      song: song,
      account: account,
      info: ListeningSong(song),
      kind: song.trackKind,
      startedAt: clock.now(),
      startUptime: clock.uptime(),
      isSuggested: isSuggestedCB?(song) ?? false
    )
    save()
    if let current { onStarted?(current) }
  }

  /// Called about once per second, and whenever playback starts, pauses or jumps
  func didReach(position: Double, duration: Double, isPlaying: Bool) {
    guard var play = current, position.isFinite else { return }
    let uptime = clock.uptime()
    let songDuration = duration.isFinite && duration > 0 ? duration :
      Double(play.info.durationS ?? 0)
    if let lastSample {
      if lastSample.isPlaying, position < Self.endTolerance, position < lastSample.position,
         isAtEnd(lastSample, at: uptime) {
        wrapUptime = uptime
        self.lastSample = nil
        play.heard += max(lastSample.duration - lastSample.position, 0)
        play.position = lastSample.duration
        current = play
        return
      }
      if lastSample.isPlaying {
        let sound = getSound(from: lastSample, to: position, at: uptime)
        play.heard += sound
        if sound > 0.5 { play.isFailed = false }
      }
    } else if play.heard == 0, isPlaying,
              position <= uptime - play.startUptime + Self.jumpTolerance {
      // the song was already playing when it was looked at for the first time
      play.heard = max(position, 0)
    }
    if isPlaying { play.isAsleep = false }
    play.position = position
    let isPaused = lastSample?.isPlaying ?? false && !isPlaying
    lastSample = Sample(
      uptime: uptime, position: position, duration: songDuration, isPlaying: isPlaying
    )
    current = play
    if isPaused || uptime - lastSave >= Self.saveInterval { save() }
  }

  /// Seconds of sound since the last sample. Parts that were jumped over make no sound.
  private func getSound(from sample: Sample, to position: Double, at uptime: TimeInterval)
    -> Double {
    let time = (uptime - sample.uptime) * (getSituationCB?().playbackRate ?? 1)
    let distance = position - sample.position
    if distance >= 0, distance <= time + Self.jumpTolerance { return distance }
    return min(max(time, 0), 1.5)
  }

  /// The song has ended without the user's doing
  func didFinish() {
    guard var play = current else { return }
    let uptime = clock.uptime()
    var end = ListeningEnd.other
    if let wrapUptime, uptime - wrapUptime < Self.endTolerance {
      end = .finished
    } else if let lastSample {
      // a stream that breaks off also ends "by itself"
      if isAtEnd(lastSample, at: uptime) { end = .finished }
      let rest = max(lastSample.duration - lastSample.position, 0)
      let time = getTime(since: lastSample, at: uptime)
      // nobody knows how long a stream that broke off was silent
      let sound = min(rest, end == .finished ? time : min(time, 1.5))
      play.heard += sound
      play.position = end == .finished ? max(lastSample.duration, lastSample.position) :
        lastSample.position + sound
    }
    play.isFailed = false
    play.isAsleep = false
    current = play
    endPlay(end, control: nil)
  }

  /// How far playback can have come since the sample
  private func getTime(since sample: Sample, at uptime: TimeInterval) -> Double {
    guard sample.isPlaying else { return 0 }
    return max(uptime - sample.uptime, 0) * (getSituationCB?().playbackRate ?? 1)
  }

  private func isAtEnd(_ sample: Sample, at uptime: TimeInterval) -> Bool {
    sample.duration <= 0 ||
      sample.duration - sample.position <= getTime(since: sample, at: uptime) + Self.endTolerance
  }

  func didFail() {
    current?.isFailed = true
  }

  /// The sleep timer has paused the song. Whatever the user presses in the morning is no opinion.
  func didFallAsleep() {
    current?.isAsleep = true
    save()
  }

  /// What the user presses at a failed song or in the morning is no opinion
  func getEnd(of play: Play, _ end: ListeningEnd) -> ListeningEnd {
    play.isFailed ? .error : play.isAsleep ? .stopped : end
  }

  func endPlay(_ end: ListeningEnd, control: ListeningControl?) {
    guard let play = current else { return }
    let end = getEnd(of: play, end)
    let event = createEvent(
      of: play, end: end, control: end == .finished || end == .error ? nil : control
    )
    // Without a length the service would refuse it
    if event.song?.durationS != nil { record(event, for: play.account) }
    previous = play
    current = nil
    lastSample = nil
    wrapUptime = nil
    saveDrafts(for: play.account)
    onEnded?(play, end)
    onPlayEnded?()
  }

  private func save() {
    guard let current else { return }
    lastSave = clock.uptime()
    saveDrafts(for: current.account)
  }

  private func createEvent(of play: Play, end: ListeningEnd, control: ListeningControl?)
    -> ListeningEvent {
    let situation = getSituationCB?() ?? Situation()
    var event = ListeningEvent(.play, at: play.startedAt, song: play.info)
    event.id = play.id
    event.endedAt = ListeningEvent.format(max(clock.now(), play.startedAt))
    event.heardS = ListeningEvent.round(play.heard)
    event.positionS = ListeningEvent.round(play.position)
    event.ended = end
    event.suggested = play.isSuggested
    event.suggestionsOn = situation.isSuggestionsOn
    event.shuffleOn = situation.isShuffleOn
    event.untouchedS = lastTouch.map { Int(max(clock.uptime() - $0, 0)) }
    event.control = control
    return event
  }
}
