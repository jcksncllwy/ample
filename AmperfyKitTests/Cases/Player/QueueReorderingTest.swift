//
//  QueueReorderingTest.swift
//  AmperfyKitTests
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

@testable import AmperfyKit
import CoreData
import XCTest

// MARK: - QueueReorderingTest

/// On a database file: in memory, saving takes no time
@MainActor
final class QueueReorderingTest: XCTestCase {
  private var folder: URL!
  private var library: LibraryStorage!
  private var account: Account!
  private var playerData: PlayerData!
  private var queue: Playlist { playerData.activeQueue }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    open()
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func open() {
    let container = NSPersistentContainer(
      name: "Amperfy", managedObjectModel: CoreDataPersistentManager.managedObjectModel
    )
    let description = NSPersistentStoreDescription(
      url: folder.appendingPathComponent("test.sqlite")
    )
    description.shouldAddStoreAsynchronously = false
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in XCTAssertNil(error) }
    library = LibraryStorage(context: container.viewContext)
    account = library.getAccount(info: TestAccountInfo.create1())
    playerData = library.getPlayerData()
  }

  private func fill(_ count: Int, prefix: String = "f") -> [Song] {
    let songs = (0 ..< count).map { index in
      let song = library.createSong(account: account)
      song.id = "\(prefix)\(index)"
      song.title = "Title \(index)"
      song.remoteDuration = 200
      return song
    }
    playerData.appendContextQueue(playables: songs)
    XCTAssertEqual(queue.songCount, count)
    playerData.setShuffle(true)
    library.saveContext()
    return songs
  }

  private var ids: [String] { queue.playables.map { $0.id } }

  private func checkOrders(file: StaticString = #filePath, line: UInt = #line) {
    let orders = queue.items.map { $0.order }
    XCTAssertEqual(orders, orders.sorted(), file: file, line: line)
    XCTAssertEqual(Set(orders).count, orders.count, file: file, line: line)
  }

  func testReorder_IsStillThereAfterARestart() {
    _ = fill(10)
    let old = ids
    let inactive = playerData.inactiveQueue.playables.map { $0.id }
    XCTAssertTrue(queue.reorder(from: 4, order: [5, 0, 1, 4, 3, 2]))
    let new = Array(old[..<4]) + [9, 4, 5, 8, 7, 6].map { old[$0] }
    XCTAssertEqual(ids, new)
    checkOrders()
    open()
    XCTAssertEqual(ids, new)
    XCTAssertEqual(playerData.inactiveQueue.playables.map { $0.id }, inactive)
    checkOrders()
  }

  func testWrongOrders_ChangeNothing() {
    _ = fill(6)
    let old = ids
    for order in [[0, 1, 2], [0, 0, 1], [0, 1, 3], [-1, 0, 1], [1, 0], [3, 2, 1, 0]] {
      XCTAssertFalse(queue.reorder(from: 3, order: order), "\(order)")
    }
    XCTAssertFalse(queue.reorder(from: -1, order: [1, 0, 2, 3, 4, 5, 6]))
    XCTAssertFalse(queue.reorder(from: 6, order: []))
    XCTAssertEqual(ids, old)
  }

  /// The same song twice in a list are two entries
  func testSameSongTwice() {
    let songs = fill(4)
    queue.append(playables: [songs[0], songs[0]])
    let old = ids
    XCTAssertTrue(queue.reorder(from: 0, order: [5, 4, 3, 2, 1, 0]))
    XCTAssertEqual(ids, old.reversed())
    checkOrders()
  }

  // MARK: Time

  func testTime_500Songs() {
    let songs = fill(500)
    let others = (0 ..< 20).map { index in
      let song = library.createSong(account: account)
      song.id = "new\(index)"
      return song
    }
    library.saveContext()
    var times = [String: [Double]]()
    func measure(_ what: String, _ action: () -> ()) {
      let start = Date()
      action()
      times[what, default: []].append(Date().timeIntervalSince(start) * 1000)
    }
    for round in 0 ..< 10 {
      // what steering does: 20 songs from anywhere come to the front, the others move back
      let chosen = Array((0 ..< 499).shuffled().prefix(20))
      let order = chosen + (0 ..< 499).filter { !chosen.contains($0) }
      measure("reorder 499 and save") { queue.reorder(from: 1, order: order) }
      let playables = round % 2 == 0 ? others : Array(songs.prefix(20))
      measure("insert 20 in one queue") {
        queue.insert(oneByOne: playables.enumerated().map { ($1, $0 + 1) })
      }
      measure("remove 20 in one queue") { queue.remove(at: IndexSet(480 ..< 500)) }
      measure("read ids and artists of all") {
        _ = queue.playables.map { "\($0.id) \($0.creatorName) \($0.title)" }
      }
    }
    for (what, values) in times.sorted(by: { $0.key < $1.key }) {
      let sorted = values.sorted()
      print("VIBE \(what): median \(sorted[5]) ms, longest \(sorted[9]) ms")
    }
    XCTAssertEqual(queue.songCount, 500)
    checkOrders()
  }
}
