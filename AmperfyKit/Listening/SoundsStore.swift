//
//  SoundsStore.swift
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

// MARK: - SoundsStore

/// Downloads the sounds from the service that also gets the listening reports, and keeps them for
/// the time without a connection. The request says nothing about what the user hears.
@MainActor
final class SoundsStore {
  /// What is on the disk. One file, so that the tag always belongs to the answer.
  private struct SavedAnswer: Codable {
    let tag: String?
    /// As the service has sent it
    let answer: Data
  }

  private struct Saved: Sendable {
    let sounds: SongSounds
    let tag: String?
  }

  private struct Entry {
    var saved: Saved?
    var isLoaded = false
    var loadTask: Task<Saved?, Never>?
    var refreshTask: Task<(), Never>?
    /// When the service was asked last, and how long that is good for
    var lastAsked: (date: Date, interval: TimeInterval)?
  }

  /// The sounds change about once a day
  static let refreshInterval: TimeInterval = 4 * 60 * 60
  /// While the service is out of reach or has no sounds yet
  static let retryInterval: TimeInterval = 60

  private let folder: URL
  private let clock: ListeningClock
  private let getReportsCB: (AccountInfo) -> ListeningReports
  private let isOnlineCB: () -> Bool
  /// There are other sounds than before, or none anymore
  var onChanged: ((AccountInfo) -> ())?

  private var entries = [String: Entry]()
  /// Rises when everything of an account is forgotten: what was under way then doesn't count
  private var resetNumbers = [String: Int]()

  init(
    folder: URL,
    clock: ListeningClock = ListeningClock(),
    getReportsCB: @escaping (AccountInfo) -> ListeningReports,
    isOnlineCB: @escaping () -> Bool
  ) {
    self.folder = folder
    self.clock = clock
    self.getReportsCB = getReportsCB
    self.isOnlineCB = isOnlineCB
  }

  private func getFile(_ info: AccountInfo) -> URL {
    folder.appendingPathComponent(info.ident, isDirectory: true)
      .appendingPathComponent("sounds.plist")
  }

  // MARK: Saved sounds

  /// Without an address, nothing is asked and nothing written down
  func isOn(for info: AccountInfo) -> Bool { getReportsCB(info).isOn }

  /// Nil without an address, without saved sounds, or if they are not loaded yet
  func getSounds(for info: AccountInfo) -> SongSounds? {
    guard getReportsCB(info).isOn else { return nil }
    return entries[info.ident]?.saved?.sounds
  }

  /// Reads the saved answer in the background
  func load(for info: AccountInfo) async {
    guard getReportsCB(info).isOn, !(entries[info.ident]?.isLoaded ?? false) else { return }
    let resetNumber = resetNumbers[info.ident]
    let file = getFile(info)
    let task = entries[info.ident]?.loadTask ?? Task.detached(priority: .userInitiated) {
      Self.read(file)
    }
    entries[info.ident, default: Entry()].loadTask = task
    let saved = await task.value
    // another caller can have been faster
    guard resetNumbers[info.ident] == resetNumber, var entry = entries[info.ident],
          !entry.isLoaded else { return }
    entry.isLoaded = true
    entry.loadTask = nil
    entry.saved = saved
    entries[info.ident] = entry
    if saved != nil { onChanged?(info) }
  }

  private nonisolated static func read(_ file: URL) -> Saved? {
    guard let data = try? Data(contentsOf: file),
          let saved = try? PropertyListDecoder().decode(SavedAnswer.self, from: data),
          let sounds = try? SongSounds(answer: saved.answer) else { return nil }
    return Saved(sounds: sounds, tag: saved.tag)
  }

  /// Another address, or the account is gone: nothing of the old service may stay
  func reset(_ info: AccountInfo) {
    resetNumbers[info.ident, default: 0] += 1
    let hadSounds = entries[info.ident]?.saved != nil
    entries[info.ident]?.refreshTask?.cancel()
    entries[info.ident] = nil
    try? FileManager.default.removeItem(at: getFile(info))
    if hadSounds { onChanged?(info) }
  }

  // MARK: Download

  /// Call when the app is opened. Asks the service at most once every few hours.
  func refresh(for info: AccountInfo) async {
    if let task = entries[info.ident]?.refreshTask { return await task.value }
    guard getReportsCB(info).isOn else { return }
    let resetNumber = resetNumbers[info.ident]
    let task = Task { await self.refreshNow(for: info, resetNumber: resetNumber) }
    entries[info.ident, default: Entry()].refreshTask = task
    await task.value
    if resetNumbers[info.ident] == resetNumber { entries[info.ident]?.refreshTask = nil }
  }

  private func refreshNow(for info: AccountInfo, resetNumber: Int?) async {
    await load(for: info)
    guard resetNumbers[info.ident] == resetNumber, isOnlineCB(), isDue(info),
          let service = getReportsCB(info).service else { return }
    let tag = entries[info.ident]?.saved?.tag
    let result = await Self.download(from: service, tag: tag)
    // The address can have been changed or the account removed in the meantime
    guard resetNumbers[info.ident] == resetNumber, getReportsCB(info).isOn,
          getReportsCB(info).service?.baseURL == service.baseURL else {
      if case let .new(_, file) = result { try? FileManager.default.removeItem(at: file) }
      return
    }
    switch result {
    case let .new(saved, newFile):
      let file = getFile(info)
      try? FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      // If this fails, the old answer stays with its old tag
      if rename(newFile.path, file.path) != 0 {
        try? FileManager.default.removeItem(at: newFile)
      }
      entries[info.ident]?.saved = saved
      didAsk(info)
      onChanged?(info)
    case .unchanged, .useless:
      didAsk(info)
    case .none:
      entries[info.ident]?.lastAsked = (clock.now(), Self.retryInterval)
    }
  }

  /// The date of the file says when the service was asked last, also after a restart of the app
  private func isDue(_ info: AccountInfo) -> Bool {
    var last = entries[info.ident]?.lastAsked
    if last == nil, entries[info.ident]?.saved != nil,
       let attributes = try? FileManager.default.attributesOfItem(atPath: getFile(info).path),
       let date = attributes[.modificationDate] as? Date {
      last = (date, Self.refreshInterval)
    }
    guard let last else { return true }
    let age = clock.now().timeIntervalSince(last.date)
    // the clock can have been set back
    return age < 0 || age >= last.interval
  }

  private func didAsk(_ info: AccountInfo) {
    let now = clock.now()
    entries[info.ident]?.lastAsked = (now, Self.refreshInterval)
    try? FileManager.default.setAttributes(
      [.modificationDate: now], ofItemAtPath: getFile(info).path
    )
  }

  private enum Result: Sendable {
    /// Already on the disk, but not in its place yet
    case new(Saved, file: URL)
    case unchanged
    /// Ample can't use the answer. Asking again soon would only load it again.
    case useless
    /// No answer, or no sounds yet
    case none
  }

  private nonisolated static func download(from service: ListeningService, tag: String?) async
    -> Result {
    var request = URLRequest(url: service.baseURL.appendingPathComponent("api/sounds"))
    request.timeoutInterval = 30
    // otherwise URLSession answers a 304 from its own cache
    request.cachePolicy = .reloadIgnoringLocalCacheData
    if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
    guard let (data, response) = try? await service.load(request),
          let response = response as? HTTPURLResponse else { return .none }
    if response.statusCode == 304, tag != nil { return .unchanged }
    guard response.statusCode == 200 else { return .none }
    return await Task.detached(priority: .utility) {
      let sounds: SongSounds
      do {
        sounds = try SongSounds(answer: data)
      } catch SongSounds.Problem.notTheService {
        return .none
      } catch {
        return .useless
      }
      let newTag = response.value(forHTTPHeaderField: "ETag")
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("sounds-\(UUID().uuidString)")
      // What can't be saved is still good until the app is closed
      try? encoder.encode(SavedAnswer(tag: newTag, answer: data)).write(to: file)
      return .new(Saved(sounds: sounds, tag: newTag), file: file)
    }.value
  }
}
