//
//  SuggestionSource.swift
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

// MARK: - Suggestion

/// A song that is suggested to the user
struct Suggestion {
  let song: Song
  /// Why the song is suggested, nil if the source doesn't know
  var reason: String?
  /// Favorite artists that led to it. It only fits a list that has one of them. Empty: fits all.
  var behind = [String]()
  /// As far as the source knows. The song can also have been played elsewhere.
  var lastPlayed: Date?
}

// MARK: - SuggestionSource

/// Where suggestions come from
@MainActor
protocol SuggestionSource: AnyObject {
  /// False hides everything about suggestions
  func isAvailable(for account: Account) -> Bool
  /// The suggestions known on this device, the best one first
  func getSuggestions(for account: Account) -> [Suggestion]
  /// The playlist the suggestions are from, if they are from one
  func getPlaylistId(for account: Account) -> String?
  /// Asks the server for changes. Throws if it could not be asked.
  func refresh(for account: Account) async throws
  /// Songs that belong in no plain shuffle
  func getKeptOutIds(for account: Account) -> Set<String>
  /// Whether the suggestions are already in the order to play them
  func isInOrder(for account: Account) -> Bool
  /// How old the last answer may get
  func getRefreshInterval(for account: Account, isAppOpened: Bool) -> TimeInterval
}

extension SuggestionSource {
  func getKeptOutIds(for account: Account) -> Set<String> {
    Set(getSuggestions(for: account).map { $0.song.id })
  }

  func isInOrder(for account: Account) -> Bool { false }

  func getRefreshInterval(for account: Account, isAppOpened: Bool) -> TimeInterval {
    SuggestionRules.refreshInterval
  }
}

// MARK: - PlaylistSuggestionSource

/// Every song of one playlist on the server is a suggestion
@MainActor
final class PlaylistSuggestionSource: SuggestionSource {
  private let library: LibraryStorage
  private let getChosenPlaylistIdCB: (AccountInfo) -> String?
  private let getLibrarySyncerCB: (AccountInfo) -> LibrarySyncer?

  /// `getChosenPlaylistIdCB`: nil if the user has not chosen yet, empty for no playlist
  init(
    library: LibraryStorage,
    getChosenPlaylistIdCB: @escaping (AccountInfo) -> String?,
    getLibrarySyncerCB: @escaping (AccountInfo) -> LibrarySyncer?
  ) {
    self.library = library
    self.getChosenPlaylistIdCB = getChosenPlaylistIdCB
    self.getLibrarySyncerCB = getLibrarySyncerCB
  }

  private func getPlaylist(for account: Account) -> Playlist? {
    guard let id = getChosenPlaylistIdCB(account.info) else {
      return library.getPlaylist(for: account, name: SuggestionRules.defaultPlaylistName)
    }
    return id.isEmpty ? nil : library.getPlaylist(for: account, id: id)
  }

  func isAvailable(for account: Account) -> Bool {
    getPlaylist(for: account) != nil
  }

  func getPlaylistId(for account: Account) -> String? {
    getPlaylist(for: account)?.id
  }

  func getSuggestions(for account: Account) -> [Suggestion] {
    var ids = Set<String>()
    return (getPlaylist(for: account)?.playables ?? []).compactMap { playable in
      guard let song = playable.asSong, ids.insert(song.id).inserted else { return nil }
      return Suggestion(song: song)
    }
  }

  func refresh(for account: Account) async throws {
    guard getChosenPlaylistIdCB(account.info) != "",
          let librarySyncer = getLibrarySyncerCB(account.info) else { return }
    // the list of playlists tells whether the playlist has been added or deleted
    try await librarySyncer.syncDownPlaylistsWithoutSongs()
    guard let playlist = getPlaylist(for: account) else { return }
    try await librarySyncer.syncDown(playlist: playlist)
  }
}
