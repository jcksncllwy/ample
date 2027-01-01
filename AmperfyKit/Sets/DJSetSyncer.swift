//
//  DJSetSyncer.swift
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

// MARK: - DJSetServer

/// What sets need of a server. One without bookmarks keeps the places on the phone only.
public protocol DJSetServer: Sendable {
  /// Learns which songs are sets, and which ones aren't anymore
  @MainActor
  func syncDJSets() async throws
  /// The IDs of all tracks that are neither songs nor sets, or nil if the server can't tell
  @MainActor
  func requestNotSongIds() async throws -> Set<String>?
  @MainActor
  func requestBookmarks() async throws -> [DJSetBookmark]
  /// `position` in seconds
  @MainActor
  func setBookmark(songId: String, position: Double) async throws
  @MainActor
  func deleteBookmark(songId: String) async throws
}

extension DJSetServer {
  @MainActor
  public func syncDJSets() async throws {}
  @MainActor
  public func requestNotSongIds() async throws -> Set<String>? { nil }
  @MainActor
  public func requestBookmarks() async throws -> [DJSetBookmark] { [] }
  @MainActor
  public func setBookmark(songId: String, position: Double) async throws {}
  @MainActor
  public func deleteBookmark(songId: String) async throws {}
}

// MARK: - DJSetSyncer

/// Keeps the sets and the places in them the same on the phone and on the server
@MainActor
public final class DJSetSyncer {
  /// Which songs are sets changes rarely
  static let refreshInterval: TimeInterval = 10 * 60

  private let library: LibraryStorage
  private let store: DJSetPlaceStore
  private let notSongs: NotSongStore
  private let getServerCB: (AccountInfo) -> DJSetServer?
  private let isOnlineCB: () -> Bool
  private let uptime: () -> TimeInterval
  private let log = OSLog(subsystem: "Amperfy", category: "Sets")

  private var lastRefresh = [String: TimeInterval]()
  private var refreshTasks = [String: Task<(), Error>]()
  private var sendTasks = [String: Task<(), Never>]()
  private var isSendNeeded = Set<String>()

  init(
    library: LibraryStorage,
    store: DJSetPlaceStore,
    notSongs: NotSongStore,
    getServerCB: @escaping (AccountInfo) -> DJSetServer?,
    isOnlineCB: @escaping () -> Bool,
    uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.library = library
    self.store = store
    self.notSongs = notSongs
    self.getServerCB = getServerCB
    self.isOnlineCB = isOnlineCB
    self.uptime = uptime
  }

  /// Call when the app is opened or can use the network again
  public func refreshIfNeeded(for info: AccountInfo) async {
    if let last = lastRefresh[info.ident], uptime() - last < Self.refreshInterval { return }
    do {
      try await refresh(for: info)
    } catch {
      // without the server, the sets known so far stay
      os_log("Refresh failed: %s", log: log, type: .error, error.localizedDescription)
    }
  }

  public func refresh(for info: AccountInfo) async throws {
    if let task = refreshTasks[info.ident] { return try await task.value }
    guard isOnlineCB(), let server = getServerCB(info) else { return }
    let task = Task {
      // what the phone knows better has to be there before the places are compared
      await send(for: info)
      try await server.syncDJSets()
      if let ids = try await server.requestNotSongIds() { notSongs.setIds(ids, for: info) }
      let bookmarks = try await server.requestBookmarks()
      let sets = library.getDJSets(for: library.getAccount(info: info))
      store.merge(
        bookmarks,
        durations: Dictionary(sets.map { ($0.id, $0.duration) }) { first, _ in first },
        for: info
      )
    }
    refreshTasks[info.ident] = task
    defer { refreshTasks[info.ident] = nil }
    try await task.value
    lastRefresh[info.ident] = uptime()
  }

  /// Sends all places the server doesn't know. What can't be sent now goes with the next one.
  public func send(for info: AccountInfo) async {
    isSendNeeded.insert(info.ident)
    if let task = sendTasks[info.ident] { return await task.value }
    let task = Task {
      while isSendNeeded.remove(info.ident) != nil {
        guard isOnlineCB(), let server = getServerCB(info) else { return }
        for (id, place) in store.getUnsent(for: info) {
          do {
            if place.isStarted {
              try await server.setBookmark(songId: id, position: place.position)
            } else {
              try await server.deleteBookmark(songId: id)
            }
            store.didSend(place, id: id, for: info)
          } catch let error as ResponseError
            where error.statusCode == SubsonicServerApi.SubsonicError.requestedDataNotFound
            .rawValue {
            // the set is gone there
            store.didSend(place, id: id, for: info)
          } catch {
            os_log("Place not sent: %s", log: log, type: .error, error.localizedDescription)
            return
          }
        }
      }
    }
    sendTasks[info.ident] = task
    await task.value
    sendTasks[info.ident] = nil
  }
}
