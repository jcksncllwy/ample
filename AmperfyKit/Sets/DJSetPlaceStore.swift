//
//  DJSetPlaceStore.swift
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

// MARK: - DJSetPlace

/// Where the user is in a set
public struct DJSetPlace: Codable, Equatable, Sendable {
  /// Seconds. 0: nothing to go on with.
  public internal(set) var position: Double
  /// Seconds, 0 if unknown
  public internal(set) var duration: Double
  public internal(set) var changedAt: Date
  public internal(set) var isFinished = false
  /// The server doesn't know it yet
  var isUnsent = true

  /// Shorter than that, it was only looked into
  static let minPosition = 10.0
  /// The applause at the end is not worth coming back for
  static func getTail(ofDuration duration: Double) -> Double { min(120, duration * 0.05) }

  init(position: Double, duration: Double, changedAt: Date) {
    self.duration = duration.isFinite ? max(duration, 0) : 0
    self.changedAt = changedAt
    let position = position.isFinite ? position : 0
    let end = self.duration - Self.getTail(ofDuration: self.duration)
    self.isFinished = self.duration > 0 && position >= end
    self.position = isFinished || position < Self.minPosition ? 0 : position
  }

  public var isStarted: Bool { position > 0 }

  /// From 0 to 1
  public var progress: Double {
    isFinished ? 1 : duration > 0 ? min(position / duration, 1) : 0
  }

  public var remaining: Int { Int(max(duration - position, 0)) }
}

// MARK: - DJSetPlaceStore

/// The places in all sets of an account, in a file of its own. It is written at once, so that no
/// more is lost than since the last change, however the app ends.
@MainActor
public final class DJSetPlaceStore {
  private let folder: URL
  private let now: () -> Date
  private var places = [String: [String: DJSetPlace]]()

  init(folder: URL, now: @escaping () -> Date = { Date() }) {
    self.folder = folder
    self.now = now
  }

  private func getFile(_ info: AccountInfo) -> URL {
    folder.appendingPathComponent(info.ident, isDirectory: true)
      .appendingPathComponent("set-places.json")
  }

  private func getAll(_ info: AccountInfo) -> [String: DJSetPlace] {
    if let known = places[info.ident] { return known }
    let saved = (try? Data(contentsOf: getFile(info)))
      .flatMap { try? JSONDecoder().decode([String: DJSetPlace].self, from: $0) } ?? [:]
    places[info.ident] = saved
    return saved
  }

  private func save(_ new: [String: DJSetPlace], for info: AccountInfo) {
    guard new != getAll(info) else { return }
    places[info.ident] = new
    let file = getFile(info)
    try? FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    // readable while the phone is locked: that is when most sets are played
    try? JSONEncoder().encode(new).write(
      to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    )
    NotificationCenter.default.post(name: .djSetPlacesChanged, object: nil)
  }

  public func getPlace(of song: Song) -> DJSetPlace? {
    song.account.flatMap { getPlace(id: song.id, for: $0.info) }
  }

  func getPlace(id: String, for info: AccountInfo) -> DJSetPlace? { getAll(info)[id] }

  func setPlace(id: String, position: Double, duration: Double, for info: AccountInfo) {
    var all = getAll(info)
    let new = DJSetPlace(position: position, duration: duration, changedAt: now())
    // the same place again is no news for the server
    if let old = all[id], old.position == new.position, old.isFinished == new.isFinished { return }
    // never listened to, and still not
    if all[id] == nil, !new.isStarted, !new.isFinished { return }
    all[id] = new
    save(all, for: info)
  }

  /// "Start Over"
  func forget(id: String, for info: AccountInfo) {
    setPlace(id: id, position: 0, duration: 0, for: info)
  }

  /// The account is gone
  func delete(_ info: AccountInfo) {
    places[info.ident] = nil
    try? FileManager.default.removeItem(at: getFile(info))
  }

  // MARK: The server

  func getUnsent(for info: AccountInfo) -> [String: DJSetPlace] {
    getAll(info).filter { $0.value.isUnsent }
  }

  /// The place can have changed while it was sent
  func didSend(_ place: DJSetPlace, id: String, for info: AccountInfo) {
    var all = getAll(info)
    guard all[id] == place else { return }
    all[id]?.isUnsent = false
    save(all, for: info)
  }

  /// What the server knows: the newer place wins. One that is missing there stays, because the
  /// phone has the better memory.
  func merge(_ bookmarks: [DJSetBookmark], durations: [String: Int], for info: AccountInfo) {
    var all = getAll(info)
    for bookmark in bookmarks {
      guard let duration = durations[bookmark.songId] else { continue }
      let changedAt = bookmark.changedAt ?? .distantPast
      if let old = all[bookmark.songId], old.changedAt >= changedAt { continue }
      // the phone's own place comes back with the time of the server
      if let old = all[bookmark.songId], !old.isUnsent, !old.isFinished,
         abs(old.position - bookmark.position) < 1 { continue }
      var new = DJSetPlace(
        position: bookmark.position, duration: Double(duration), changedAt: changedAt
      )
      new.isUnsent = false
      all[bookmark.songId] = new
    }
    save(all, for: info)
  }
}

// MARK: - DJSetBookmark

/// A place as the server knows it
public struct DJSetBookmark: Equatable, Sendable {
  public let songId: String
  /// Seconds
  public let position: Double
  public let changedAt: Date?
}

extension Notification.Name {
  /// The user is at another place in a set, also every few seconds while one is playing
  public static let djSetPlacesChanged = Notification.Name("djSetPlacesChanged")
}
