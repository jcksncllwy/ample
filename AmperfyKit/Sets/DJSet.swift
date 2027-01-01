//
//  DJSet.swift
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

// MARK: - DJSet

/// DJ sets and long mixes are songs for the server. Here they have a place of their own, and only
/// play when the user picks them. What makes a song a set is its genre: the server sends it with
/// every song, and it is saved with the library. Neither its length nor the genre of its album
/// counts.
public enum DJSet {
  public static let genreName = "DJ Set"

  /// For songs
  static var predicate: NSPredicate {
    NSPredicate(format: "%K == %@", #keyPath(SongMO.genre.name), genreName)
  }

  /// For songs. One without a genre would be lost in a plain `!=`.
  static var exclusionPredicate: NSPredicate {
    NSPredicate(
      format: "%K == nil OR %K != %@",
      #keyPath(SongMO.genre), #keyPath(SongMO.genre.name), genreName
    )
  }

  /// For albums: leaves out those that hold nothing but sets. The server calls an album a set
  /// already if one of its songs is one.
  static var albumExclusionPredicate: NSPredicate {
    NSPredicate(
      format: """
      %K == nil OR %K != %@ OR (songs.@count < remoteSongCount AND remoteSongCount > 1) OR \
      SUBQUERY(songs, $song, $song.genre == nil OR $song.genre.name != %@).@count > 0
      """,
      #keyPath(AlbumMO.genre), #keyPath(AlbumMO.genre.name), genreName, genreName
    )
  }
}

extension AbstractPlayable {
  public var isDJSet: Bool { asSong?.genre?.name == DJSet.genreName }
}

// MARK: - DJSetDownloadState

public enum DJSetDownloadState: Equatable, Sendable {
  case none
  /// Also if it still waits for its turn or for the network
  case loading
  case failed
  case stored
}

extension Song {
  public var downloadState: DJSetDownloadState {
    if isCached { return .stored }
    guard let download = playableManagedObject.download.map({ Download(managedObject: $0) })
    else { return .none }
    if download.error == .canceled { return .none }
    if download.error != nil { return .failed }
    // finished, but the file has been deleted since
    return download.finishDate == nil ? .loading : .none
  }
}

extension Album {
  /// Nothing in it is a song. Unknown until its songs are.
  public var hasOnlyDJSets: Bool {
    let songs = songs
    return !songs.isEmpty && songs.allSatisfy { $0.isDJSet }
  }
}

// MARK: - LibraryStorage + DJSet

extension LibraryStorage {
  /// The newest first
  public func getDJSets(for account: Account) -> [Song] {
    let fetchRequest: NSFetchRequest<SongMO> = SongMO.fetchRequest()
    fetchRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
      getFetchPredicate(forAccount: account),
      SongMO.excludeServerDeleteUncachedSongsFetchPredicate,
      DJSet.predicate,
    ])
    fetchRequest.sortDescriptors = [
      NSSortDescriptor(key: #keyPath(SongMO.addedDate), ascending: false),
      NSSortDescriptor(key: #keyPath(SongMO.title), ascending: true),
      NSSortDescriptor(key: #keyPath(SongMO.id), ascending: true),
    ]
    fetchRequest.relationshipKeyPathsForPrefetching = [
      #keyPath(SongMO.artist), #keyPath(SongMO.album), #keyPath(SongMO.artwork),
    ]
    return ((try? context.fetch(fetchRequest)) ?? []).map { Song(managedObject: $0) }
  }
}
