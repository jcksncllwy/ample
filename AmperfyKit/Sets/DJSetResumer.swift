//
//  DJSetResumer.swift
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

// MARK: - DJSetResumer

/// Lets every set go on where the user has left it, and remembers that place
@MainActor
public final class DJSetResumer {
  /// What it needs of the player
  struct Player {
    var getCurrent: () -> AbstractPlayable?
    var getElapsedTime: () -> Double
    var seek: (Double) -> ()
  }

  static let saveInterval: TimeInterval = 15
  /// More often than that, a playing set is no news for the server
  static let sendInterval: TimeInterval = 60
  /// How near the player has to come to the place it was sent to
  private static let arrivalTolerance = 5.0
  /// After so many seconds of sound somewhere else, the jump has failed for good
  private static let maxWait = 60.0
  /// A jump from further in than that to the beginning may have been an accident: "previous"
  /// restarts what is playing
  private static let minLostPlace = 60.0
  /// Whoever listens that far from the beginning wanted to
  private static let maxReturn = 120.0

  private struct Current {
    let song: Song
    let id: String
    let account: AccountInfo
    let duration: Double
    var position: Double?
    /// The player is on its way there. Until it arrives, its position says nothing.
    var target: Double?
    var start: Double?
    /// Where the user was before the set began again
    var lostPlace: Double?
  }

  private let store: DJSetPlaceStore
  private let player: Player
  private let uptime: () -> TimeInterval
  private let sendCB: (AccountInfo) -> ()
  private var current: Current?
  /// Where the user wants to start, whatever is saved
  private var requested: (song: Song, position: Double)?
  private var lastSave = -TimeInterval.infinity
  private var lastSend = -TimeInterval.infinity

  init(
    store: DJSetPlaceStore,
    player: Player,
    uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    sendCB: @escaping (AccountInfo) -> ()
  ) {
    self.store = store
    self.player = player
    self.uptime = uptime
    self.sendCB = sendCB
  }

  /// The set starts from the beginning the next time, or at once if it is playing
  public func startOver(_ song: Song) {
    guard let account = song.account?.info else { return }
    store.forget(id: song.id, for: account)
    if current?.song == song {
      current?.target = nil
      current?.position = nil
      current?.lostPlace = nil
      player.seek(0)
    }
    send(account)
  }

  /// Nil: where the user has left it
  func setStart(_ position: Double?, of song: Song) {
    requested = position.map { (song, $0) }
  }

  /// Only then a jump of the player counts. After a restart of the app, the set is there, but
  /// hasn't been started.
  func isFollowing(_ song: Song) -> Bool { current?.song == song }

  /// The user has jumped there: that is where the set is now
  func didSeek(to position: Double) {
    guard current != nil else { return }
    // the player can take a while to get there
    current?.target = position
    current?.start = nil
    current?.lostPlace = nil
    current?.position = position
    save()
  }

  /// The set has begun again, and this is where the user was. Nil after a while.
  public var lostPlace: Double? { current?.lostPlace }

  public func returnToLostPlace() {
    guard let position = lostPlace else { return }
    player.seek(position)
    didSeek(to: position)
  }

  /// The app may end at any time from now on
  public func save() {
    guard let current, let position = current.lostPlace ?? current.position else { return }
    lastSave = uptime()
    store.setPlace(
      id: current.id, position: position, duration: current.duration, for: current.account
    )
  }

  private func send(_ account: AccountInfo) {
    lastSend = uptime()
    sendCB(account)
  }

  private func leave() {
    guard let account = current?.account else { return }
    save()
    current = nil
    send(account)
  }

  private func follow() {
    guard var new = current, player.getCurrent() == new.song else { return }
    let position = player.getElapsedTime()
    guard position.isFinite, position > 0 else { return }
    if let target = new.target {
      let start = new.start ?? position
      new.start = start
      let isThere = abs(position - target) < Self.arrivalTolerance
      guard isThere || position - start > Self.maxWait else {
        current = new
        return
      }
      new.target = nil
    }
    if let old = new.position, old >= Self.minLostPlace, position < DJSetPlace.minPosition {
      new.lostPlace = old
    } else if let lost = new.lostPlace,
              position > min(Self.maxReturn, lost - Self.arrivalTolerance) {
      new.lostPlace = nil
    }
    new.position = position
    let isLostPlaceChanged = new.lostPlace != current?.lostPlace
    current = new
    if isLostPlaceChanged {
      NotificationCenter.default.post(name: .djSetPlacesChanged, object: nil)
    }
    if uptime() - lastSave >= Self.saveInterval { save() }
    if uptime() - lastSend >= Self.sendInterval { send(new.account) }
  }
}

// MARK: MusicPlayable

extension DJSetResumer: MusicPlayable {
  public func didStartPlayingFromBeginning() {
    let playable = player.getCurrent()
    // the same set again, after an error: it was left where it broke off
    leave()
    let request = requested
    requested = nil
    guard let song = playable?.asSong, song.isDJSet, let account = song.account?.info
    else { return }
    let target: Double? = if let request, request.song == song {
      request.position > 0 ? request.position : nil
    } else {
      store.getPlace(of: song).flatMap { $0.isStarted ? $0.position : nil }
    }
    current = Current(
      song: song,
      id: song.id,
      account: account,
      duration: Double(song.duration),
      target: target
    )
    lastSave = uptime()
    if let target = current?.target { player.seek(target) }
  }

  public func didStartPlaying() {}

  public func didPause() {
    guard let account = current?.account else { return }
    follow()
    save()
    send(account)
  }

  public func didStopPlaying() { leave() }
  public func didElapsedTimeChange() { follow() }
  public func didPlaylistChange() {}
  public func didArtworkChange() {}
  public func didShuffleChange() {}
  public func didRepeatChange() {}
  public func didPlaybackRateChange() {}
}
