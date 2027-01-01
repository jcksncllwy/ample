//
//  PlayerDownloadPreparationHandler.swift
//  AmperfyKit
//
//  Created by Maximilian Bauer on 25.11.21.
//  Copyright (c) 2021 Maximilian Bauer. All rights reserved.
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

import CoreData
import Foundation

// MARK: - PlayerDownloadPreparationHandler

@MainActor
public class PlayerDownloadPreparationHandler {
  static public let preDownloadCount = 3
  /// The second of the undecided songs doesn't wait longer for the first one
  private static let patience = 15.0

  private var playerStatus: PlayerStatusPersistent
  private var queueHandler: PlayQueueHandler
  private var getPlayableDownloaderCB: GetPlayableDownloadManagerCallback
  /// Nil if the next songs of the queue are the right ones
  var getUndecidedCB: (() -> [AbstractPlayable]?)?
  private let isOnlineCB: () -> Bool
  private let uptimeCB: () -> TimeInterval
  private var isUndecided = false
  private var isStarting = false
  private var startUptime = 0.0
  /// During this song. Asking again would start the download anew.
  private var requested = Set<NSManagedObjectID>()
  private var currentID: NSManagedObjectID?

  init(
    playerStatus: PlayerStatusPersistent,
    queueHandler: PlayQueueHandler,
    getPlayableDownloaderCB: @escaping GetPlayableDownloadManagerCallback,
    isOnlineCB: @escaping () -> Bool = { true },
    uptimeCB: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.playerStatus = playerStatus
    self.queueHandler = queueHandler
    self.getPlayableDownloaderCB = getPlayableDownloaderCB
    self.isOnlineCB = isOnlineCB
    self.uptimeCB = uptimeCB
  }

  private func prepare(isStart: Bool) {
    guard playerStatus.isAutoCachePlayedItems else { return }
    if let songs = getUndecidedCB?() {
      isUndecided = true
      prepareUndecided(songs)
    } else if isStart {
      isUndecided = false
      preDownloadNextItems(count: Self.preDownloadCount)
    } else if isUndecided {
      // now it is clear what comes next
      isUndecided = false
      preDownloadNextItems(count: 1)
    }
  }

  /// The first one can be needed at any second, so it gets the whole connection
  private func prepareUndecided(_ songs: [AbstractPlayable]) {
    guard isOnlineCB() else { return }
    for song in songs where !song.isCached {
      download(song)
      if uptimeCB() - startUptime < Self.patience { return }
    }
  }

  private func download(_ playable: AbstractPlayable) {
    // a set is as large as twenty songs: only if the user asks for it
    guard !playable.isCached, !playable.isRadio, !playable.isDJSet,
          let account = playable.account?.info,
          requested.insert(playable.objectID).inserted else { return }
    getPlayableDownloaderCB(account).download(object: playable)
  }

  private func preDownloadNextItems(count: Int) {
    let upcomingItemsCount = min(
      queueHandler.userQueueCount + queueHandler.nextQueueCount,
      count
    )
    guard upcomingItemsCount > 0 else { return }

    let userQueueRangeEnd = min(queueHandler.userQueueCount, count)
    if userQueueRangeEnd > 0 {
      for i in 0 ... userQueueRangeEnd - 1 {
        let playable = queueHandler.getUserQueueItem(at: i)!
        download(playable)
      }
    }
    let nextQueueRangeEnd = min(
      queueHandler.nextQueueCount,
      count - userQueueRangeEnd
    )
    if nextQueueRangeEnd > 0 {
      for i in 0 ... nextQueueRangeEnd - 1 {
        let playable = queueHandler.getNextQueueItem(at: i)!
        download(playable)
      }
    }
  }
}

// MARK: MusicPlayable

extension PlayerDownloadPreparationHandler: MusicPlayable {
  public func didStartPlayingFromBeginning() {
    // a restart is announced twice
    let currentID = queueHandler.currentlyPlaying?.objectID
    if currentID != self.currentID {
      self.currentID = currentID
      requested.removeAll()
      startUptime = uptimeCB()
    }
    guard !isStarting else { return }
    isStarting = true
    // the queue can still change because of the song that starts
    Task { @MainActor [weak self] in
      self?.isStarting = false
      self?.prepare(isStart: true)
    }
  }

  public func didStartPlaying() {}
  public func didPause() {}
  public func didStopPlaying() {}
  public func didElapsedTimeChange() {
    prepare(isStart: false)
  }

  public func didPlaylistChange() {}
  public func didArtworkChange() {}
  public func didPlaybackRateChange() {}
  public func didRepeatChange() {}
  public func didShuffleChange() {}
}
