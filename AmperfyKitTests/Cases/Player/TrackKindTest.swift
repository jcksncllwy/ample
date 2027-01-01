//
//  TrackKindTest.swift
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

@MainActor
final class TrackKindTest: DJSetTestCase {
  private var folder: URL!
  private var store: NotSongStore!

  override func setUp() async throws {
    try await super.setUp()
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    store = NotSongStore(folder: folder)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
    if let account { NotSongStore.shared.delete(account.info) }
  }

  func testKind() {
    NotSongStore.shared.setIds(["skit", "set"], for: account.info)
    XCTAssertEqual(song("a", "House").trackKind, .song)
    XCTAssertEqual(song("skit", "House").trackKind, .other)
    XCTAssertEqual(song("set", "DJ Set").trackKind, .djSet, "a set, whatever else it is")
  }

  func testKnownAfterARestart_AndGoneWithTheAccount() {
    store.setIds(["a", "b"], for: account.info)
    XCTAssertEqual(NotSongStore(folder: folder).getIds(for: account.info), ["a", "b"])
    XCTAssertEqual(store.getIds(for: TestAccountInfo.create2()), [], "of this account only")
    store.delete(account.info)
    XCTAssertEqual(store.getIds(for: account.info), [])
    XCTAssertEqual(NotSongStore(folder: folder).getIds(for: account.info), [])
  }

  func testOnlySongsAreLeft_InTheirOrder() {
    store.setIds(["skit", "gone"], for: account.info)
    let all = [song("b"), song("skit", "House"), song("set", "DJ Set"), song("a", "House")]
    all[1].isFavorite = true
    XCTAssertEqual(withoutNonSongs(all, notSongs: store).map { $0.id }, ["b", "a"])
    library.saveContext()
    XCTAssertEqual(withoutNonSongs(all, notSongs: store).map { $0.id }, ["b", "a"])
  }

  func testPredicate() throws {
    for id in ["a", "skit"] { song(id, "House") }
    song("noGenre")
    song("set", "DJ Set")
    library.saveContext()
    func fetch() throws -> [String] {
      let request: NSFetchRequest<SongMO> = SongMO.fetchRequest()
      request.predicate = library.getOnlySongsPredicate(for: account, notSongs: store)
      return try library.context.fetch(request).map { $0.id }.sorted()
    }
    XCTAssertEqual(try fetch(), ["a", "noGenre", "skit"])
    store.setIds(["skit"], for: account.info)
    XCTAssertEqual(try fetch(), ["a", "noGenre"])
  }
}
