//
//  FavoriteUploader.swift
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

/// Sets favorites on the phone at once and on the server as soon as possible. A like without a
/// connection would otherwise be lost with the next sync.
@MainActor
final class FavoriteUploader {
  private static let key = "favorites.unsent"

  private let library: LibraryStorage
  private let defaults: UserDefaults
  private let isOnlineCB: () -> Bool
  private let sendCB: @MainActor (Song, Bool) async throws -> ()
  private let log = OSLog(subsystem: "Amperfy", category: "Favorites")
  private var isSending = false

  private(set) var unsent: [String: Bool] {
    didSet { defaults.set(unsent, forKey: Self.key) }
  }

  init(
    library: LibraryStorage,
    defaults: UserDefaults,
    isOnlineCB: @escaping () -> Bool,
    sendCB: @escaping @MainActor (Song, Bool) async throws -> ()
  ) {
    self.library = library
    self.defaults = defaults
    self.isOnlineCB = isOnlineCB
    self.sendCB = sendCB
    self.unsent = defaults.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
  }

  func set(_ isFavorite: Bool, for song: Song) {
    guard let key = getKey(song) else { return }
    guard song.isFavorite != isFavorite || unsent[key] == !isFavorite else { return }
    unsent[key] = isFavorite
    song.isFavorite = isFavorite
    library.saveContext()
    NotificationCenter.default.post(name: .songFavoriteChanged, object: nil)
    Task { await send() }
  }

  /// One after the other, so that an Undo can't overtake its like
  func send() async {
    guard !isSending else { return }
    isSending = true
    defer { isSending = false }
    while isOnlineCB(), let (key, isFavorite) = unsent.first {
      if let song = findSong(key: key) {
        do {
          try await sendCB(song, isFavorite)
          // the server's old state can have arrived in the meantime
          if unsent[key] == isFavorite, song.managedObject.managedObjectContext != nil,
             song.isFavorite != isFavorite {
            song.isFavorite = isFavorite
            library.saveContext()
          }
        } catch let error as ResponseError where error.type != .xml {
          os_log("Favorite refused: %s", log: log, type: .error, error.localizedDescription)
        } catch {
          os_log("Favorite failed: %s", log: log, type: .error, error.localizedDescription)
          return
        }
      }
      if unsent[key] == isFavorite { unsent[key] = nil }
    }
  }

  private func getKey(_ song: Song) -> String? {
    song.account.map { "\($0.info.ident)|\(song.id)" }
  }

  private func findSong(key: String) -> Song? {
    let parts = key.split(separator: "|", maxSplits: 1).map { String($0) }
    guard parts.count == 2,
          let account = library.getAllAccounts().first(where: { $0.info.ident == parts[0] })
    else { return nil }
    return library.getSong(for: account, id: parts[1])
  }
}
