//
//  DJSets.swift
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
import UIKit

// MARK: - DJSets

/// Everything about sets that lives as long as the app: where the user is in them, and what the
/// server knows about them
@MainActor
public final class DJSets {
  public let places: DJSetPlaceStore
  private let library: LibraryStorage
  private let syncer: DJSetSyncer
  private let getAccountsCB: () -> [AccountInfo]
  private var player: PlayerFacade?
  private var resumer: DJSetResumer?
  private var observers = [NSObjectProtocol]()

  init(
    library: LibraryStorage,
    folder: URL,
    getServerCB: @escaping (AccountInfo) -> DJSetServer?,
    isOnlineCB: @escaping () -> Bool,
    getAccountsCB: @escaping () -> [AccountInfo]
  ) {
    self.library = library
    self.getAccountsCB = getAccountsCB
    self.places = DJSetPlaceStore(folder: folder)
    self.syncer = DJSetSyncer(
      library: library, store: places, notSongs: .shared, getServerCB: getServerCB,
      isOnlineCB: isOnlineCB
    )
  }

  /// - Parameter seekCB: a jump of the player that isn't one of the user
  func connect(to player: PlayerFacade, seekCB: @escaping (Double) -> ()) {
    self.player = player
    let resumer = DJSetResumer(
      store: places,
      player: .init(
        getCurrent: { player.currentlyPlaying },
        getElapsedTime: { player.elapsedTime },
        seek: seekCB
      ),
      sendCB: { [weak self] info in
        Task { await self?.syncer.send(for: info) }
      }
    )
    self.resumer = resumer
    player.addNotifier(notifier: resumer)
    observe(UIApplication.didEnterBackgroundNotification) { resumer.save() }
    observe(UIApplication.willTerminateNotification) { resumer.save() }
    observe(.offlineModeChanged) { [weak self] in self?.sendAll() }
    observe(.networkStatusChanged) { [weak self] in self?.sendAll() }
  }

  /// The user has jumped to another place in what is playing
  func didSeek(to position: Double) { resumer?.didSeek(to: position) }

  /// The account is gone
  public func logout(_ info: AccountInfo) {
    places.delete(info)
    NotSongStore.shared.delete(info)
  }

  private func observe(_ name: Notification.Name, _ action: @escaping @MainActor () -> ()) {
    observers.append(
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { action() }
      }
    )
  }

  private func sendAll() {
    for info in getAccountsCB() where !places.getUnsent(for: info).isEmpty {
      Task { await syncer.send(for: info) }
    }
  }

  /// Call when the app is opened. At most every few minutes, unless the user asks for it.
  public func refresh(for info: AccountInfo) async {
    await syncer.refreshIfNeeded(for: info)
    NotificationCenter.default.post(name: .djSetsChanged, object: nil)
  }

  public func refreshNow(for info: AccountInfo) async throws {
    defer { NotificationCenter.default.post(name: .djSetsChanged, object: nil) }
    try await syncer.refresh(for: info)
  }

  // MARK: The lists

  /// What the user is in the middle of comes first, the last one on top. Then all others, the
  /// newest first.
  public func getSets(for account: Account, onlyCached: Bool)
    -> (started: [Song], others: [Song]) {
    let sets = library.getDJSets(for: account).filter { !onlyCached || $0.isCached }
    let started = sets.compactMap { song in
      places.getPlace(of: song).flatMap { $0.isStarted ? (song, $0.changedAt) : nil }
    }.sorted { $0.1 > $1.1 }.map { $0.0 }
    let startedIds = Set(started.map { $0.id })
    return (started, sets.filter { !startedIds.contains($0.id) })
  }

  // MARK: What the user does

  /// Goes on where the user has left it. Nothing else follows by itself.
  public func play(_ song: Song) {
    resumer?.setStart(nil, of: song)
    start(song)
  }

  private func start(_ song: Song) {
    guard let player else { return }
    if player.currentlyPlaying == song {
      if !player.isPlaying { player.play() }
    } else {
      player.play(context: PlayContext(containable: song))
    }
  }

  /// The set has begun again, maybe by accident: this is where the user was
  public var lostPlace: Double? { resumer?.lostPlace }

  public func returnToLostPlace() { resumer?.returnToLostPlace() }

  public func startOver(_ song: Song) {
    resumer?.startOver(song)
    play(song)
  }

  /// A tap on a track. It starts there, also near the beginning or the end, where no place is saved.
  public func play(_ song: Song, from position: Double) {
    guard let player, let resumer else { return }
    if player.currentlyPlaying == song, resumer.isFollowing(song) {
      resumer.setStart(nil, of: song)
      player.seek(toSecond: position)
    } else {
      resumer.setStart(position, of: song)
    }
    start(song)
  }
}

extension Notification.Name {
  /// There can be other sets than before
  public static let djSetsChanged = Notification.Name("djSetsChanged")
}
