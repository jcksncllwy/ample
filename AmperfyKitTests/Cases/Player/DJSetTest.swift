//
//  DJSetTest.swift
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

// MARK: - DJSetTestCase

@MainActor
class DJSetTestCase: XCTestCase {
  var library: LibraryStorage!
  var account: Account!
  private var cdHelper: CoreDataHelper!
  var genres = [String: Genre]()

  override func setUp() async throws {
    cdHelper = CoreDataHelper()
    library = LibraryStorage(context: cdHelper.createInMemoryManagedObjectContext())
    cdHelper.clearContext(context: library.context)
    account = library.getAccount(info: TestAccountInfo.create1())
  }

  func genre(_ name: String) -> Genre {
    if let known = genres[name] { return known }
    let genre = library.createGenre(account: account)
    genre.name = name
    genres[name] = genre
    return genre
  }

  @discardableResult
  func song(
    _ id: String, _ genreName: String? = nil, album: Album? = nil, minutes: Int = 4, added: Int = 0
  )
    -> Song {
    let song = library.createSong(account: account)
    song.id = id
    song.title = "Title \(id)"
    song.remoteDuration = minutes * 60
    song.size = 1000
    song.genre = genreName.map { genre($0) }
    song.album = album
    song.addedDate = Date(timeIntervalSince1970: Double(added) * 1000)
    return song
  }

  func withoutNonSongs(_ songs: [Song], notSongs: NotSongStore = .shared) -> [Song] {
    let ids = library.getNonSongObjectIDs(notSongs: notSongs)
    return songs.filter { !ids.contains($0.objectID) }
  }

  func album(_ id: String, _ genreName: String?, songCount: Int) -> Album {
    let album = library.createAlbum(account: account)
    album.id = id
    album.name = "Album \(id)"
    album.genre = genreName.map { genre($0) }
    album.remoteSongCount = songCount
    return album
  }
}

// MARK: - DJSetTest

@MainActor
final class DJSetTest: DJSetTestCase {
  func testOnlyTheGenreMakesASet() {
    XCTAssertTrue(song("a", "DJ Set").isDJSet)
    XCTAssertFalse(song("b", "House", minutes: 120).isDJSet)
    XCTAssertFalse(song("c", "dj set").isDJSet)
    XCTAssertFalse(song("d").isDJSet)
    let album = album("x", "DJ Set", songCount: 2)
    XCTAssertFalse(song("e", "House", album: album).isDJSet)
  }

  func testSets_NewestFirst() {
    song("old", "DJ Set", added: 1)
    song("no")
    song("new", "DJ Set", added: 3)
    song("middle", "DJ Set", added: 2)
    XCTAssertEqual(library.getDJSets(for: account).map { $0.id }, ["new", "middle", "old"])
  }

  func testWithoutSets_KeepsOrderAndSongsWithoutAGenre() {
    let songs = [
      song("a"), song("b", "DJ Set"), song("c", "House"), song("d", "DJ Set"), song("a2"),
    ]
    songs[1].isFavorite = true
    XCTAssertEqual(withoutNonSongs(songs).map { $0.id }, ["a", "c", "a2"], "not saved yet")
    library.saveContext()
    XCTAssertEqual(withoutNonSongs(songs).map { $0.id }, ["a", "c", "a2"])
    songs[1].genre = nil
    XCTAssertEqual(withoutNonSongs(songs).map { $0.id }, ["a", "b", "c", "a2"])
  }

  private func fetchSongs(_ predicate: NSPredicate) throws -> [String] {
    let request: NSFetchRequest<SongMO> = SongMO.fetchRequest()
    request.predicate = predicate
    return try library.context.fetch(request).map { $0.id }.sorted()
  }

  func testSongPredicates() throws {
    song("a")
    song("b", "DJ Set")
    song("c", "House")
    library.saveContext()
    XCTAssertEqual(try fetchSongs(DJSet.predicate), ["b"])
    XCTAssertEqual(try fetchSongs(DJSet.exclusionPredicate), ["a", "c"])
  }

  /// In memory and in a real database: they don't treat missing values the same way
  func testAlbumsWithNothingButSets_AreLeftOut() throws {
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: file) }
    let container = NSPersistentContainer(
      name: "Amperfy", managedObjectModel: CoreDataPersistentManager.managedObjectModel
    )
    let description = NSPersistentStoreDescription(url: file.appendingPathComponent("test.sqlite"))
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { XCTAssertNil($1) }
    for library in [library!, LibraryStorage(context: container.viewContext)] {
      self.library = library
      genres = [:]
      account = library.getAccount(info: TestAccountInfo.create1())
      song("s1", "DJ Set", album: album("onlySet", "DJ Set", songCount: 1))
      let two = album("twoSets", "DJ Set", songCount: 2)
      song("s2", "DJ Set", album: two)
      song("s3", "DJ Set", album: two)
      // the server calls the whole album a set
      let mixed = album("mixed", "DJ Set", songCount: 3)
      song("s4", "DJ Set", album: mixed)
      song("s5", nil, album: mixed)
      song("s6", "House", album: mixed)
      let half = album("halfKnown", "DJ Set", songCount: 9)
      song("s7", "DJ Set", album: half)
      song("s8", "House", album: album("house", "House", songCount: 1))
      song("s9", nil, album: album("noGenre", nil, songCount: 1))
      _ = album("newSet", "DJ Set", songCount: 1)
      library.saveContext()
      let request: NSFetchRequest<AlbumMO> = AlbumMO.fetchRequest()
      request.predicate = DJSet.albumExclusionPredicate
      XCTAssertEqual(
        try library.context.fetch(request).map { $0.id }.sorted(),
        ["halfKnown", "house", "mixed", "noGenre"]
      )
      XCTAssertEqual(
        library.getAlbums(for: account).filter { $0.hasOnlyDJSets }.map { $0.id }.sorted(),
        ["halfKnown", "onlySet", "twoSets"]
      )
    }
    for store in container.persistentStoreCoordinator.persistentStores {
      try container.persistentStoreCoordinator.remove(store)
    }
  }

  // MARK: Random picks and albums

  func testRandomPicks_AreNeverSets() {
    for index in 0 ..< 20 { song("set\(index)", "DJ Set").isFavorite = true }
    song("a").isFavorite = true
    for song in library.getSongs(for: account) {
      song.size = 1
      song.album = album("album \(song.id)", song.genre?.name, songCount: 1)
    }
    library.saveContext()
    XCTAssertEqual(
      library.getRandomSongs(for: account, count: 10, onlyCached: false).map { $0.id }, ["a"]
    )
    XCTAssertEqual(
      library.getRandomSongs(for: account, count: 10, onlyFavorites: true).map { $0.id }, ["a"]
    )
    XCTAssertEqual(
      library.getRandomAlbums(for: account, count: 10, onlyCached: false).map { $0.id }, ["album a"]
    )
  }

  // MARK: Track list

  private func lyrics(_ lines: [(Int?, String)], synced: Bool, offset: Int = 0) -> LyricsList {
    var list = StructuredLyrics()
    list.synced = synced
    list.offset = offset
    list.line = lines.map {
      var line = LyricsLine()
      line.start = $0
      line.value = $1
      return line
    }
    var result = LyricsList()
    result.lyrics = [list]
    return result
  }

  func testTracksWithTimes() {
    let tracks = DJSetTrack.getTracks(
      of: lyrics([(0, "One"), (90500, " Two "), (100_000, ""), (3_700_000, "Three")], synced: true)
    )
    XCTAssertEqual(tracks.map { $0.title }, ["One", "Two", "Three"])
    XCTAssertEqual(tracks.map { $0.start }, [0, 90.5, 3700])
    XCTAssertEqual(DJSetTrack.getIndex(at: 90, in: tracks), 0)
    XCTAssertEqual(DJSetTrack.getIndex(at: 3600, in: tracks), 1)
    XCTAssertEqual(DJSetTrack.getIndex(at: 9000, in: tracks), 2)
  }

  func testTracksWithoutTimes() {
    let tracks = DJSetTrack.getTracks(of: lyrics([(nil, "One"), (nil, "Two")], synced: false))
    XCTAssertEqual(tracks.map { $0.start }, [nil, nil])
    XCTAssertNil(DJSetTrack.getIndex(at: 90, in: tracks))
    XCTAssertEqual(DJSetTrack.getTracks(of: LyricsList()), [])
  }

  // MARK: Settings

  /// Other versions of the app fail to read a section of Home they don't know
  func testHome_NeverStoresTheSectionOfSets() throws {
    var settings = AccountSetting()
    XCTAssertEqual(settings.homeSections.first, .djSets)
    settings.homeSectionOrder = [.radios, .djSets, .podcasts]
    settings.homeSections = [.radios, .djSets]
    let data = try JSONEncoder().encode(settings)
    let text = String(decoding: data, as: UTF8.self)
    for list in text.matches(of: #/"_homeSection(s|Order)":\[([0-9,]*)\]/#) {
      XCTAssertFalse(list.2.split(separator: ",").contains("10"), String(list.0))
    }
    XCTAssertTrue(text.contains("_homeSections"))
    settings = try JSONDecoder().decode(AccountSetting.self, from: data)
    XCTAssertEqual(settings.homeSections, [.radios, .djSets])
    XCTAssertEqual(Array(settings.homeSectionOrder.prefix(3)), [.radios, .djSets, .podcasts])
    settings.homeSections = [.radios]
    XCTAssertEqual(settings.homeSections, [.radios])
  }
}
