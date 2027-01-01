//
//  TrackKind.swift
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

// MARK: - TrackKind

/// Only songs are ever picked by chance. Everything else plays when the user picks it, or in its
/// place when an album or a playlist plays in order.
public enum TrackKind: Equatable, Sendable {
  case song
  /// A DJ set or a long mix
  case djSet
  /// A skit, an interview, a language course: on an album like a song, but not one
  case other

  /// For a track that is none of the songs, the server has this genre behind the real one
  public static let otherGenreName = "Not a Song"
}

extension AbstractPlayable {
  public var trackKind: TrackKind {
    guard let song = asSong else { return .song }
    if song.isDJSet { return .djSet }
    guard let info = song.account?.info else { return .song }
    return NotSongStore.shared.getIds(for: info).contains(song.id) ? .other : .song
  }
}

// MARK: - NotSongStore

/// Which tracks are neither songs nor sets. The database keeps one genre for each song, and another
/// field would mean that an older version of the app could not open it anymore. So the IDs are in
/// a small file of their own, and known without the server too.
final class NotSongStore: @unchecked Sendable {
  static let shared = NotSongStore(
    folder: URL.applicationSupportDirectory.appendingPathComponent("Sets", isDirectory: true)
  )

  private let folder: URL
  private let lock = NSLock()
  private var ids = [String: Set<String>]()

  init(folder: URL) { self.folder = folder }

  private func getFile(_ info: AccountInfo) -> URL {
    folder.appendingPathComponent(info.ident, isDirectory: true)
      .appendingPathComponent("not-songs.json")
  }

  private func getKnown(_ info: AccountInfo) -> Set<String> {
    if let known = ids[info.ident] { return known }
    let saved = (try? Data(contentsOf: getFile(info)))
      .flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
    ids[info.ident] = saved
    return saved
  }

  func getIds(for info: AccountInfo) -> Set<String> {
    lock.withLock { getKnown(info) }
  }

  func setIds(_ new: Set<String>, for info: AccountInfo) {
    lock.withLock {
      guard new != getKnown(info) else { return }
      ids[info.ident] = new
      let file = getFile(info)
      try? FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      try? JSONEncoder().encode(new.sorted()).write(
        to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
      )
    }
  }

  /// The account is gone
  func delete(_ info: AccountInfo) {
    lock.withLock {
      ids[info.ident] = nil
      try? FileManager.default.removeItem(at: getFile(info))
    }
  }
}

// MARK: - LibraryStorage + TrackKind

extension LibraryStorage {
  /// For the songs of one account: leaves out sets and everything else that isn't a song
  func getOnlySongsPredicate(
    for account: Account,
    notSongs: NotSongStore = .shared
  )
    -> NSPredicate {
    let ids = notSongs.getIds(for: account.info)
    guard !ids.isEmpty else { return DJSet.exclusionPredicate }
    return NSCompoundPredicate(andPredicateWithSubpredicates: [
      DJSet.exclusionPredicate,
      NSPredicate(format: "NOT (%K IN %@)", #keyPath(SongMO.id), ids),
    ])
  }

  /// Of all accounts. To filter many songs, this is faster than the genre of every one.
  func getNonSongObjectIDs(notSongs: NotSongStore = .shared) -> Set<NSManagedObjectID> {
    var predicates = [DJSet.predicate]
    for account in getAllAccounts() {
      let ids = notSongs.getIds(for: account.info)
      guard !ids.isEmpty else { continue }
      predicates.append(NSCompoundPredicate(andPredicateWithSubpredicates: [
        getFetchPredicate(forAccount: account),
        NSPredicate(format: "%K IN %@", #keyPath(SongMO.id), ids),
      ]))
    }
    let fetchRequest: NSFetchRequest<SongMO> = SongMO.fetchRequest()
    fetchRequest.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
    // whole objects: what has been changed and not saved yet counts
    return Set(((try? context.fetch(fetchRequest)) ?? []).map { $0.objectID })
  }
}
