//
//  ListeningEventStore.swift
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

// MARK: - ListeningEventStore

/// The events of one account that the service doesn't have yet, one per line in a file. An event
/// is on the disk when `append` returns.
///
/// Not in the library's database like the scrobbles: "Resync Library" empties that one, and the
/// events have to be sent again exactly as they were recorded.
@MainActor
final class ListeningEventStore {
  /// What is still going on. If the app is killed, it becomes events at the next start.
  struct Drafts: Codable, Equatable {
    /// As if the app had been closed right now
    var play: ListeningEvent?
    var bursts = [ListeningEvent]()
  }

  private struct Entry {
    let id: String
    let line: Data
  }

  private struct Identified: Decodable {
    let id: String
  }

  private static let newline = Data("\n".utf8)

  private let folder: URL
  private var file: URL { folder.appendingPathComponent("events.jsonl") }
  private var draftsFile: URL { folder.appendingPathComponent("drafts.json") }
  private var entries = [Entry]()
  /// The file could not be written, for example because the disk is full
  private(set) var isFileOutdated = false
  private(set) var drafts = Drafts()

  init(folder: URL) {
    self.folder = folder
    load()
  }

  var count: Int { entries.count }
  var isEmpty: Bool { entries.isEmpty }

  private func load() {
    let data = (try? Data(contentsOf: file)) ?? Data()
    var ids = Set<String>()
    var isDamaged = !data.isEmpty && data.last != Self.newline.first
    for line in data.split(separator: Self.newline[0]) {
      // the last line can be torn if the phone went off
      guard let id = try? JSONDecoder().decode(Identified.self, from: Data(line)).id,
            ids.insert(id).inserted
      else {
        isDamaged = true
        continue
      }
      entries.append(Entry(id: id, line: Data(line)))
    }
    if isDamaged { rewrite() }

    if let data = try? Data(contentsOf: draftsFile),
       let drafts = try? JSONDecoder().decode(Drafts.self, from: data) {
      append(drafts.bursts + [drafts.play].compactMap { $0 })
      save(Drafts())
    }
  }

  func append(_ event: ListeningEvent) {
    append([event])
  }

  private func append(_ events: [ListeningEvent]) {
    let known = Set(entries.map { $0.id })
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let new = events.filter { !known.contains($0.id) }.compactMap { event in
      (try? encoder.encode(event)).map { Entry(id: event.id, line: $0) }
    }
    guard !new.isEmpty else { return }
    entries.append(contentsOf: new)
    guard !isFileOutdated, FileManager.default.fileExists(atPath: file.path) else {
      rewrite()
      return
    }
    do {
      let handle = try FileHandle(forWritingTo: file)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: Self.lines(of: new))
      try handle.synchronize()
    } catch {
      // half a line can be there now
      isFileOutdated = true
    }
  }

  /// The oldest events, as they were recorded
  func getOldest(maxCount: Int, maxBytes: Int) -> [(id: String, json: Data)] {
    var bytes = 0
    var result = [(id: String, json: Data)]()
    for entry in entries.prefix(maxCount) {
      bytes += entry.line.count + 1
      guard bytes <= maxBytes || result.isEmpty else { break }
      result.append((entry.id, entry.line))
    }
    return result
  }

  func remove(ids: Set<String>) {
    entries.removeAll { ids.contains($0.id) }
    rewrite()
  }

  func save(_ drafts: Drafts) {
    guard drafts != self.drafts || drafts == Drafts() else { return }
    self.drafts = drafts
    guard drafts != Drafts() else {
      try? FileManager.default.removeItem(at: draftsFile)
      return
    }
    createFolder()
    try? JSONEncoder().encode(drafts).write(to: draftsFile, options: .atomic)
  }

  func deleteAll() {
    entries.removeAll()
    drafts = Drafts()
    isFileOutdated = false
    try? FileManager.default.removeItem(at: folder)
  }

  private func rewrite() {
    createFolder()
    do {
      try Self.lines(of: entries).write(to: file, options: .atomic)
      isFileOutdated = false
    } catch {
      isFileOutdated = true
    }
  }

  private func createFolder() {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private static func lines(of entries: [Entry]) -> Data {
    entries.reduce(into: Data()) { $0 += $1.line + newline }
  }
}
