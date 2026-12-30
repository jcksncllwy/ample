//
//  PoolSuggestionSource.swift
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

// MARK: - PoolSuggestionSource

/// The suggestions of the service that also gets the listening reports
@MainActor
final class PoolSuggestionSource: SuggestionSource {
  /// What the user did since the saved answer
  private struct Changes: Codable, Equatable {
    var decisions = [String: SuggestionDecision]()
    /// Taps on the heart, negative if some were taken back
    var likes = [String: Int]()
    /// The favorite was removed, and with it all likes until then
    var unliked = Set<String>()
  }

  private struct Entry {
    var pool: SuggestionPool?
    var changes = Changes()
    /// Rises with every change: what was changed while a request was under way is kept
    var changeNumber = 0
    /// Songs of the library by the key of the service
    var songs = [String: Song]()
    /// Songs the library doesn't have, and when it was last asked for them
    var missing = [String: Date]()
  }

  private static let missingInterval: TimeInterval = 10 * 60
  private static let maxSearches = 20

  private let library: LibraryStorage
  private let folder: URL
  private let getReportsCB: (AccountInfo) -> ListeningReports
  private let hasOpenBurstsCB: (AccountInfo) -> Bool
  /// Looks for a song on the server and adds it to the library
  private let searchCB: @MainActor (AccountInfo, String) async throws -> ()
  private var entries = [String: Entry]()

  init(
    library: LibraryStorage,
    folder: URL,
    getReportsCB: @escaping (AccountInfo) -> ListeningReports,
    hasOpenBurstsCB: @escaping (AccountInfo) -> Bool,
    searchCB: @escaping @MainActor (AccountInfo, String) async throws -> ()
  ) {
    self.library = library
    self.folder = folder
    self.getReportsCB = getReportsCB
    self.hasOpenBurstsCB = hasOpenBurstsCB
    self.searchCB = searchCB
  }

  // MARK: Saved answer

  private func getFolder(_ info: AccountInfo) -> URL {
    folder.appendingPathComponent(info.ident, isDirectory: true)
  }

  private func getFile(_ info: AccountInfo) -> URL {
    getFolder(info).appendingPathComponent("pool.json")
  }

  private func getChangesFile(_ info: AccountInfo) -> URL {
    getFolder(info).appendingPathComponent("pool-changes.json")
  }

  private func getEntry(_ info: AccountInfo) -> Entry {
    if let entry = entries[info.ident] { return entry }
    var entry = Entry()
    let decoder = JSONDecoder()
    entry.pool = (try? Data(contentsOf: getFile(info)))
      .flatMap { try? decoder.decode(SuggestionPool.self, from: $0) }
    entry.changes = (try? Data(contentsOf: getChangesFile(info)))
      .flatMap { try? decoder.decode(Changes.self, from: $0) } ?? Changes()
    entries[info.ident] = entry
    return entry
  }

  private func save(_ changes: Changes, for info: AccountInfo) {
    try? FileManager.default.createDirectory(
      at: getFolder(info), withIntermediateDirectories: true
    )
    try? JSONEncoder().encode(changes).write(to: getChangesFile(info), options: .atomic)
  }

  func isOn(for info: AccountInfo) -> Bool { getReportsCB(info).isOn }

  /// Another address, or the account is gone: nothing of the old service may stay
  func reset(_ info: AccountInfo) {
    entries[info.ident] = nil
    try? FileManager.default.removeItem(at: getFile(info))
    try? FileManager.default.removeItem(at: getChangesFile(info))
  }

  // MARK: SuggestionSource

  func isAvailable(for account: Account) -> Bool {
    isOn(for: account.info) && getEntry(account.info).pool != nil
  }

  func getPlaylistId(for account: Account) -> String? { nil }

  func isInOrder(for account: Account) -> Bool { true }

  func getRefreshInterval(for account: Account, isAppOpened: Bool) -> TimeInterval {
    isAppOpened ? 30 : 60 * 60
  }

  func getSuggestions(for account: Account) -> [Suggestion] {
    getPoolSongs(for: account).compactMap { entry, song in
      song.map {
        Suggestion(
          song: $0,
          reason: entry.reason,
          behind: entry.behind,
          lastPlayed: entry.lastPlayed
        )
      }
    }
  }

  func getKeptOutIds(for account: Account) -> Set<String> {
    let entry = getEntry(account.info)
    guard let pool = entry.pool else { return [] }
    var ids = pool.keepOut
    ids.formUnion(getPoolSongs(for: account).compactMap { $0.song?.id })
    return ids.filter { ![.liked, .kept].contains(entry.changes.decisions[$0]) }
  }

  func refresh(for account: Account) async throws {
    let info = account.info
    let reports = getReportsCB(info)
    guard reports.isOn, let service = reports.service else { return }
    let isSettled = reports.waitingCount == 0 && !hasOpenBurstsCB(info)
    let changeNumber = getEntry(info).changeNumber
    let data = try await service.request("api/pool")
    let pool: SuggestionPool
    do {
      pool = try JSONDecoder().decode(SuggestionPool.self, from: data)
    } catch {
      throw ListeningServiceError.notTheService
    }
    // the address can have been changed or the account removed in the meantime
    guard reports.isOn, reports.service?.baseURL == service.baseURL else { return }
    var entry = getEntry(info)
    entry.pool = pool
    entry.songs.removeAll()
    try? FileManager.default.createDirectory(
      at: getFolder(info), withIntermediateDirectories: true
    )
    // First the answer: with the old one and no changes, a rejected song would be back
    let isSaved = (try? data.write(to: getFile(info), options: .atomic)) != nil
    if isSaved, isSettled, entry.changeNumber == changeNumber, reports.waitingCount == 0 {
      // the answer knows it all
      entry.changes = Changes()
      save(entry.changes, for: info)
    }
    entries[info.ident] = entry
    await searchMissing(for: account)
  }

  // MARK: Songs of the library

  /// All that are still suggestions, also those the library doesn't have yet
  func getPoolSongs(for account: Account) -> [(entry: PoolSong, song: Song?)] {
    let info = account.info
    guard isOn(for: info), let pool = getEntry(info).pool else { return [] }
    return pool.songs.compactMap { poolSong in
      let song = findSong(
        key: poolSong.key, id: poolSong.id, title: poolSong.title, artist: poolSong.artist,
        album: poolSong.album, account: account
      )
      guard !isDecided(id: poolSong.id ?? song?.id, info: info) else { return nil }
      return (poolSong, song)
    }
  }

  private func isDecided(id: String?, info: AccountInfo) -> Bool {
    guard let id, let decision = getEntry(info).changes.decisions[id] else { return false }
    return decision != .broughtBack
  }

  /// Newest first
  func getLeftSongs(for account: Account) -> [(entry: LeftSong, song: Song?)] {
    let info = account.info
    guard isOn(for: info), let pool = getEntry(info).pool else { return [] }
    let decisions = getEntry(info).changes.decisions
    var result = [(entry: LeftSong, song: Song?)]()
    for entry in pool.songs {
      let song = findSong(
        key: entry.key, id: entry.id, title: entry.title, artist: entry.artist,
        album: entry.album, account: account
      )
      guard let id = entry.id ?? song?.id, let decision = decisions[id], decision != .broughtBack
      else { continue }
      result.append((LeftSong(entry, decision: decision), song))
    }
    for entry in pool.left {
      let song = findSong(
        key: entry.key, id: entry.id, title: entry.title, artist: entry.artist,
        album: entry.album, account: account
      )
      if let id = entry.id ?? song?.id, decisions[id] == .broughtBack { continue }
      result.append((entry, song))
    }
    return result
  }

  private func findSong(
    key: String, id: String?, title: String, artist: String, album: String, account: Account
  )
    -> Song? {
    let info = account.info
    var entry = getEntry(info)
    if let song = entry.songs[key], song.managedObject.managedObjectContext != nil,
       !song.managedObject.isDeleted {
      return song
    }
    if let date = entry.missing[key], -date.timeIntervalSinceNow < 5 { return nil }
    let song: Song?
    if let id {
      song = library.getSong(for: account, id: id)
    } else {
      song = library.getSongs(for: account, title: title)
        .first { $0.creatorName == artist && ($0.album?.name ?? "") == album }
    }
    entry.songs[key] = song
    entry.missing[key] = song == nil ? Date() : nil
    entries[info.ident] = entry
    return song
  }

  /// New suggestions are new on the server too: the library may not have them yet
  private func searchMissing(for account: Account) async {
    let info = account.info
    guard let pool = getEntry(info).pool else { return }
    let wanted = pool.songs.map { ($0.key, $0.id, $0.title, $0.artist, $0.album) } +
      pool.left.filter { $0.canBringBack }.map { ($0.key, $0.id, $0.title, $0.artist, $0.album) }
    var count = 0
    for (key, id, title, artist, album) in wanted {
      guard count < Self.maxSearches else { return }
      if let date = searches[info.ident]?[key],
         -date.timeIntervalSinceNow < Self.missingInterval { continue }
      forgetMissing(key, info: info)
      guard findSong(
        key: key, id: id, title: title, artist: artist, album: album, account: account
      ) == nil else { continue }
      count += 1
      searches[info.ident, default: [:]][key] = Date()
      do {
        try await searchCB(info, title)
      } catch {
        return
      }
      guard account.managedObject.managedObjectContext != nil, isOn(for: info) else { return }
      forgetMissing(key, info: info)
    }
  }

  private var searches = [String: [String: Date]]()

  private func forgetMissing(_ key: String, info: AccountInfo) {
    guard var entry = entries[info.ident] else { return }
    entry.missing[key] = nil
    entries[info.ident] = entry
  }

  // MARK: Changes by the user

  private func change(_ info: AccountInfo, _ action: (inout Changes) -> ()) {
    guard isOn(for: info) else { return }
    var entry = getEntry(info)
    let old = entry.changes
    action(&entry.changes)
    guard entry.changes != old else { return }
    entry.changeNumber += 1
    entries[info.ident] = entry
    save(entry.changes, for: info)
  }

  func getDecision(for song: Song) -> SuggestionDecision? {
    song.account.flatMap { getEntry($0.info).changes.decisions[song.id] }
  }

  /// Nil takes the last one back
  func setDecision(_ decision: SuggestionDecision?, for song: Song) {
    guard let info = song.account?.info else { return }
    change(info) { $0.decisions[song.id] = decision }
  }

  func addLikes(_ count: Int, for song: Song) {
    guard let info = song.account?.info else { return }
    change(info) { $0.likes[song.id, default: 0] += count }
  }

  /// All likes are forgotten, or that is taken back
  func setUnliked(_ isUnliked: Bool, for song: Song, likes: Int = 0) {
    guard let info = song.account?.info else { return }
    change(info) {
      $0.likes[song.id] = likes == 0 ? nil : likes
      if isUnliked { $0.unliked.insert(song.id) } else { $0.unliked.remove(song.id) }
    }
  }

  func getUncountedLikes(of song: Song) -> Int {
    song.account.map { getEntry($0.info).changes.likes[song.id] ?? 0 } ?? 0
  }

  func getLikes(of song: Song) -> Int? {
    guard let account = song.account, isAvailable(for: account) else { return nil }
    let entry = getEntry(account.info)
    let counted = entry.changes.unliked.contains(song.id) ? 0 : entry.pool?.likes[song.id] ?? 0
    return max(counted + (entry.changes.likes[song.id] ?? 0), 0)
  }
}

// MARK: - SelectedSuggestionSource

/// The service if there is an address for it, otherwise the playlist
@MainActor
final class SelectedSuggestionSource: SuggestionSource {
  let pool: PoolSuggestionSource
  private let playlist: PlaylistSuggestionSource

  init(pool: PoolSuggestionSource, playlist: PlaylistSuggestionSource) {
    self.pool = pool
    self.playlist = playlist
  }

  private func getSource(_ account: Account) -> SuggestionSource {
    pool.isOn(for: account.info) ? pool : playlist
  }

  func isAvailable(for account: Account) -> Bool { getSource(account).isAvailable(for: account) }

  func getSuggestions(for account: Account) -> [Suggestion] {
    getSource(account).getSuggestions(for: account)
  }

  func getPlaylistId(for account: Account) -> String? {
    getSource(account).getPlaylistId(for: account)
  }

  func getKeptOutIds(for account: Account) -> Set<String> {
    getSource(account).getKeptOutIds(for: account)
  }

  func isInOrder(for account: Account) -> Bool { getSource(account).isInOrder(for: account) }

  func getRefreshInterval(for account: Account, isAppOpened: Bool) -> TimeInterval {
    getSource(account).getRefreshInterval(for: account, isAppOpened: isAppOpened)
  }

  func refresh(for account: Account) async throws {
    try await getSource(account).refresh(for: account)
  }
}
