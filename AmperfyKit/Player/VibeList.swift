//
//  VibeList.swift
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

import CoreData
import Foundation

// MARK: - VibeListSong

/// What has to be known of a song before it is in the queue
struct VibeListSong: @unchecked Sendable {
  let objectID: NSManagedObjectID
  let id: String
  let artists: Set<String>
  let title: String
  let isFavorite: Bool
  var isCached: Bool
}

// MARK: - VibeListRequest

enum VibeListRequest: @unchecked Sendable {
  case objects([NSManagedObjectID])
  case ids([String])
}

// MARK: - VibeList

/// The whole list behind a queue that has room for a part of it only. The songs are read in the
/// background. Until they are there, the queue has to do with its own.
@MainActor
final class VibeList {
  private struct SavedList: Codable, Sendable {
    let account: String
    /// In the order of the list
    let ids: [String]
    let turns: [Int]
    let excluded: [Int]
  }

  /// The members with everything that is looked up often
  private struct Members {
    let account: AccountInfo
    var songs: [VibeListSong]
    var turns: [Int]
    /// The user has taken them out, or they are kept out of shuffles
    var excluded: Set<Int>
    let indices: [String: Int]
  }

  /// One after the other: a restart must not read what is still being written
  private static let fileQueue = DispatchQueue(label: "VibeList", qos: .utility)

  private let file: URL
  private let loadCB: (AccountInfo, VibeListRequest) async -> [VibeListSong]
  private var members: Members? {
    didSet { revision += 1 }
  }

  /// Another one after every change
  private(set) var revision = 0
  /// Each queue has another one
  private var number = 0
  private(set) var loading: Task<(), Never>?

  var isLoaded: Bool { members != nil }
  var count: Int { members?.songs.count ?? 0 }

  init(
    folder: URL,
    loadCB: @escaping (AccountInfo, VibeListRequest) async -> [VibeListSong]
  ) {
    self.file = folder.appendingPathComponent("vibe-list.json")
    self.loadCB = loadCB
  }

  // MARK: Start and end

  /// - Parameters:
  ///   - getTurnCB: the turns of the songs that are in the queue. All others come after them.
  ///   - getKeptOutIdsCB: songs that shuffles leave out, unless they are favorites
  func start(
    _ objectIDs: [NSManagedObjectID], account: AccountInfo,
    getTurnCB: @escaping (String) -> Int?,
    getKeptOutIdsCB: @escaping () -> Set<String>,
    onLoaded: @escaping () -> ()
  ) {
    clear()
    let number = number
    loading = Task {
      let songs = await loadCB(account, .objects(objectIDs))
      guard number == self.number, !songs.isEmpty else { return }
      var byID = [NSManagedObjectID: VibeListSong](minimumCapacity: songs.count)
      songs.forEach { byID[$0.objectID] = $0 }
      setMembers(objectIDs.compactMap { byID.removeValue(forKey: $0) }, account: account)
      guard let members else { return }
      let known = members.songs.map { getTurnCB(VibeSession.getKey(account: account, id: $0.id)) }
      let others = known.indices.filter { known[$0] == nil }.shuffled()
      let next = (known.compactMap { $0 }.max() ?? -1) + 1
      var turns = known.map { $0 ?? 0 }
      for index in others.indices { turns[others[index]] = next + index }
      self.members?.turns = turns
      let keptOutIds = getKeptOutIdsCB()
      self.members?.excluded = Set(members.songs.indices.filter {
        !members.songs[$0].isFavorite && keptOutIds.contains(members.songs[$0].id)
      })
      save()
      onLoaded()
    }
  }

  /// After a start of the app
  func open(accounts: [AccountInfo], onLoaded: @escaping () -> ()) {
    guard members == nil, loading == nil else { return }
    let number = number
    loading = Task {
      let file = file
      let saved: SavedList? = await withCheckedContinuation { continuation in
        Self.fileQueue.async {
          continuation.resume(
            returning: (try? Data(contentsOf: file))
              .flatMap { try? JSONDecoder().decode(SavedList.self, from: $0) }
          )
        }
      }
      guard number == self.number, let saved, saved.ids.count == saved.turns.count,
            let account = accounts.first(where: { $0.ident == saved.account }) else { return }
      let songs = await loadCB(account, .ids(saved.ids))
      guard number == self.number, !songs.isEmpty else { return }
      var byID = [String: VibeListSong](minimumCapacity: songs.count)
      songs.forEach { byID[$0.id] = $0 }
      // songs deleted from the library are gone here too
      var found = [VibeListSong]()
      var turns = [Int]()
      var excluded = Set<Int>()
      let savedExcluded = Set(saved.excluded)
      for (index, id) in saved.ids.enumerated() {
        guard let song = byID.removeValue(forKey: id) else { continue }
        if savedExcluded.contains(index) { excluded.insert(found.count) }
        found.append(song)
        turns.append(saved.turns[index])
      }
      setMembers(found, account: account)
      members?.turns = turns
      members?.excluded = excluded
      onLoaded()
    }
  }

  private func setMembers(_ songs: [VibeListSong], account: AccountInfo) {
    var indices = [String: Int](minimumCapacity: songs.count)
    for (index, song) in songs.enumerated() {
      indices[VibeSession.getKey(account: account, id: song.id)] = index
    }
    members = Members(
      account: account, songs: songs, turns: [Int](repeating: 0, count: songs.count),
      excluded: [], indices: indices
    )
  }

  func clear() {
    number += 1
    loading = nil
    members = nil
    let file = file
    Self.fileQueue.async { try? FileManager.default.removeItem(at: file) }
  }

  // MARK: Members

  func getIndex(of key: String) -> Int? { members?.indices[key] }

  func getTurn(of key: String) -> Int? {
    members.flatMap { members in members.indices[key].map { members.turns[$0] } }
  }

  func getSong(at index: Int) -> VibeListSong? { members?.songs[index] }
  func getTurn(at index: Int) -> Int { members?.turns[index] ?? .max }

  /// Everything that can come into the queue now
  func getRest(
    account: AccountInfo, queued: Set<NSManagedObjectID>, isOnline: Bool
  )
    -> [Int] {
    guard let members, members.account == account else { return [] }
    return members.songs.indices.filter {
      !queued.contains(members.songs[$0].objectID) && !members.excluded.contains($0) &&
        (isOnline || members.songs[$0].isCached)
    }
  }

  /// All songs have been shuffled. Those that are not in `keys` come after them.
  func setTurns(_ keys: [String], from start: Int) {
    guard var members else { return }
    var isSet = [Bool](repeating: false, count: members.songs.count)
    for (place, key) in keys.enumerated() {
      guard let index = members.indices[key] else { continue }
      members.turns[index] = start + place
      isSet[index] = true
    }
    let others = isSet.indices.filter { !isSet[$0] }.shuffled()
    for (place, index) in others.enumerated() {
      members.turns[index] = start + keys.count + place
    }
    self.members = members
    save()
  }

  func setExcluded(_ isExcluded: Bool, at index: Int) {
    guard members != nil else { return }
    if isExcluded {
      guard members?.excluded.insert(index).inserted ?? false else { return }
    } else {
      guard members?.excluded.remove(index) != nil else { return }
    }
    save()
  }

  func setNotCached(at index: Int) { members?.songs[index].isCached = false }

  /// Rarely: when a queue starts or a song is taken out, not with each song
  private func save() {
    guard let members else { return }
    let saved = SavedList(
      account: members.account.ident, ids: members.songs.map { $0.id }, turns: members.turns,
      excluded: members.excluded.sorted()
    )
    let file = file
    Self.fileQueue.async {
      try? FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }
  }
}
