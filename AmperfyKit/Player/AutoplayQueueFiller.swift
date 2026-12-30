//
//  AutoplayQueueFiller.swift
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
import os.log

// MARK: - AutoplaySongSource

/// Where autoplay gets its songs from
@MainActor
protocol AutoplaySongSource: AnyObject {
  /// Throws if there is no answer, an empty answer means that the server knows no similar songs
  func requestSimilarSongs(to song: Song, count: Int) async throws -> [Song]
  // Random samples: the number of songs is limited
  func getSongs(ofArtistOf song: Song) -> [Song]
  func getFavoriteSongs(for account: Account) -> [Song]
  func getRandomSongs(for account: Account) -> [Song]
  /// The most recent ones, the number of songs is limited
  func getSongs(for account: Account, playedSince date: Date) -> [Song]
  /// Reads many songs and their artists at once instead of one by one on first use
  func load(_ songs: [Song])
  func isPlayable(song: Song) -> Bool
}

// MARK: - AutoplayQueueFiller

/// Remembers what has been listened to and finds the next batch of songs for it
@MainActor
final class AutoplayQueueFiller {
  private struct SimilarSongs {
    let songs: [Song]
    let date: Date
  }

  private static let maxListenedSongs = 20

  private let source: AutoplaySongSource
  private let log = OSLog(subsystem: "Amperfy", category: "Autoplay")
  /// The last one is the most recent
  private var listenedSongs = [Song]()
  private var skippedIds = Set<NSManagedObjectID>()
  /// Every song autoplay has queued since the app started. Songs the user has removed from the
  /// queue don't come back this way.
  private var suggestedSongs = [NSManagedObjectID: Song]()
  private var similarSongs = [NSManagedObjectID: SimilarSongs]()
  /// Only kept while songs are being chosen
  private var infoCache = [NSManagedObjectID: AutoplaySong]()
  private var runningRequests = Set<NSManagedObjectID>()
  private var deadline = Date.distantFuture

  /// Suggested songs are added by the player, and only while suggestions are on
  private let withoutSuggestionsCB: ([Song]) -> [Song]

  init(
    source: AutoplaySongSource,
    withoutSuggestionsCB: @escaping ([Song]) -> [Song] = { $0 }
  ) {
    self.source = source
    self.withoutSuggestionsCB = withoutSuggestionsCB
  }

  func markAsListened(_ song: Song) {
    listenedSongs.removeAll { $0 == song }
    listenedSongs.append(song)
    if listenedSongs.count > Self.maxListenedSongs { listenedSongs.removeFirst() }
    skippedIds.remove(song.objectID)
  }

  func markAsSkipped(_ song: Song) {
    skippedIds.insert(song.objectID)
  }

  func hasListenedSongs(of account: Account) -> Bool {
    listenedSongs.contains { isUsable($0, for: account) }
  }

  func markAsSuggested(_ songs: [Song]) {
    songs.forEach { suggestedSongs[$0.objectID] = $0 }
  }

  func unmarkAsSuggested(_ playable: AbstractPlayable) {
    suggestedSongs[playable.objectID] = nil
  }

  /// Call before `findSongs`
  func startTimeout() {
    deadline = Date().addingTimeInterval(AutoplayRules.requestTimeout)
  }

  /// The user is waiting, don't take longer than necessary
  func hurry() {
    deadline = min(
      deadline,
      Date().addingTimeInterval(AutoplayRules.requestTimeoutWhileWaiting)
    )
  }

  /// Finds the songs to play after `currentSong`, which is part of the upcoming ones. `getQueue` is evaluated again after each request
  /// because the queue can change in the meantime.
  func findSongs(
    currentSong: Song,
    getQueue: () -> (previous: [AbstractPlayable], upcoming: [AbstractPlayable])
  ) async
    -> [Song] {
    guard let account = currentSong.account else { return [] }
    infoCache = [:]
    defer { infoCache = [:] }
    let seeds = getSeeds(currentSong: currentSong, previousSongs: getQueue().previous)
    let mainSeeds = Array(seeds.prefix(AutoplayRules.seedCount))
    let earlierSeeds = seeds.dropFirst(AutoplayRules.seedCount)

    var pools = [[Song]]()
    for seed in mainSeeds {
      pools.append(await getSimilarSongs(to: seed))
    }
    for seed in earlierSeeds {
      guard isRefillNeeded(queue: getQueue()) else { return [] }
      let batch = createPicker(
        pools: pools, seeds: seeds, currentSong: currentSong, account: account, queue: getQueue()
      )
      guard !batch.picker.isEnough else { break }
      pools.append(await getSimilarSongs(to: seed))
    }
    guard !Task.isCancelled, isUsable(currentSong, for: account) else { return [] }

    // no more waiting from here on, so the queue can't change anymore
    let queue = getQueue()
    guard isRefillNeeded(queue: queue) else { return [] }
    var (picker, songs) = createPicker(
      pools: pools, seeds: seeds, currentSong: currentSong, account: account, queue: queue
    )
    let fallbacks: [(name: String, getPools: () -> [[Song]])] = [
      ("same artists", { mainSeeds.filter { self.isUsable($0, for: account) }
          .map { self.source.getSongs(ofArtistOf: $0) }
      }),
      ("favorites", { [self.source.getFavoriteSongs(for: account)] }),
      ("random", { [self.source.getRandomSongs(for: account)] }),
    ]
    for fallback in fallbacks where !picker.isEnough {
      os_log(
        "%d similar songs, adding: %s", log: log, type: .info,
        picker.picked.count, fallback.name
      )
      picker.pick(
        from: fallback.getPools().map { convert($0, account: account, songs: &songs) },
        upTo: AutoplayRules.minBatchSize
      )
    }
    picker.relax()

    let lastSong = queue.upcoming.last?.asSong ?? currentSong
    let result = picker.arranged(after: AutoplaySong(song: lastSong)).compactMap { songs[$0.id] }
    os_log("%d seeds -> %d songs", log: log, type: .info, mainSeeds.count, result.count)
    return result
  }

  /// The user can have queued any number of songs in the meantime
  private func isRefillNeeded(
    queue: (previous: [AbstractPlayable], upcoming: [AbstractPlayable])
  )
    -> Bool {
    // the current song is one of the upcoming ones
    queue.upcoming.count <= AutoplayRules.refillThreshold + 1
  }

  /// The most recent first: what has been listened to, then what was played in this queue before
  /// the app was started. Songs in front of the one the user has tapped have never been played.
  private func getSeeds(currentSong: Song, previousSongs: [AbstractPlayable]) -> [Song] {
    guard let account = currentSong.account else { return [] }
    let playedSince = Date().addingTimeInterval(-AutoplayRules.recentlyPlayedInterval)
    let previousSongs = previousSongs.suffix(Self.maxListenedSongs).compactMap { $0.asSong }
    source.load(previousSongs)
    let previous = previousSongs.reversed()
      .filter {
        !skippedIds.contains($0.objectID) && ($0.lastTimePlayed ?? .distantPast) > playedSince
      }
    let listened = listenedSongs.reversed().filter { isUsable($0, for: account) }
    // without anything better, even a song that is about to be skipped has to do
    let candidates = (listened.isEmpty ? [currentSong] : listened) + previous
      .filter { isUsable($0, for: account) }
    var known = AutoplayRecordings()
    var seeds = [Song]()
    for song in candidates {
      let info = getInfo(song)
      guard !known.contains(info) else { continue }
      known.insert(info)
      seeds.append(song)
    }
    return Array(seeds.prefix(AutoplayRules.seedCount + AutoplayRules.earlierSeedCount))
  }

  private func createPicker(
    pools: [[Song]],
    seeds: [Song],
    currentSong: Song,
    account: Account,
    queue: (previous: [AbstractPlayable], upcoming: [AbstractPlayable])
  )
    -> (picker: AutoplaySongPicker, songs: [String: Song]) {
    func infos(_ playables: [AbstractPlayable]) -> [AutoplaySong] {
      var known = Set<NSManagedObjectID>()
      let songs = playables.compactMap { $0.asSong }
        .filter { isExisting($0) && known.insert($0.objectID).inserted }
      source.load(songs.filter { infoCache[$0.objectID] == nil })
      return songs.map { getInfo($0) }
    }
    let playedSince = Date().addingTimeInterval(-AutoplayRules.recentlyPlayedInterval)
    var picker = AutoplaySongPicker(
      blocked: infos(seeds + [currentSong] + queue.upcoming),
      recent: infos(
        source.getSongs(for: account, playedSince: playedSince) +
          queue.previous.suffix(AutoplayRules.maxRecentSongs) +
          Array(suggestedSongs.values)
      )
    )
    var songs = [String: Song]()
    picker.pick(from: pools.map { convert($0, account: account, songs: &songs) })
    return (picker, songs)
  }

  private func convert(
    _ pool: [Song],
    account: Account,
    songs: inout [String: Song]
  )
    -> [AutoplaySong] {
    source.load(pool.filter { isExisting($0) && infoCache[$0.objectID] == nil })
    let existing = pool.filter { isExisting($0) }
    return withoutSuggestionsCB(existing).compactMap { song in
      guard isUsable(song, for: account), source.isPlayable(song: song) else { return nil }
      let info = getInfo(song)
      songs[info.id] = song
      return info
    }
  }

  private func getInfo(_ song: Song) -> AutoplaySong {
    if let info = infoCache[song.objectID] { return info }
    let info = AutoplaySong(song: song)
    infoCache[song.objectID] = info
    return info
  }

  private func isExisting(_ song: Song) -> Bool {
    song.managedObject.managedObjectContext != nil && !song.managedObject.isDeleted
  }

  private func isUsable(_ song: Song, for account: Account) -> Bool {
    isExisting(song) && song.account == account
  }

  /// Waits for the answer until the deadline. A late answer is kept for the next batch.
  private func getSimilarSongs(to seed: Song) async -> [Song] {
    guard isExisting(seed) else { return [] }
    let seedId = seed.objectID
    if let known = similarSongs[seedId],
       -known.date.timeIntervalSinceNow < AutoplayRules.similarSongsLifetime {
      return known.songs
    }
    guard !Task.isCancelled, Date() < deadline else { return [] }
    similarSongs[seedId] = nil
    if runningRequests.insert(seedId).inserted {
      Task { @MainActor in
        defer { runningRequests.remove(seedId) }
        do {
          let songs = try await source.requestSimilarSongs(
            to: seed,
            count: AutoplayRules.similarSongsPerSeed
          )
          similarSongs[seedId] = SimilarSongs(songs: songs, date: Date())
        } catch {
          os_log("Request failed: %s", log: log, type: .error, error.localizedDescription)
        }
      }
    }
    while runningRequests.contains(seedId), !Task.isCancelled, Date() < deadline {
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return similarSongs[seedId]?.songs ?? []
  }
}

// MARK: - AutoplaySong + Song

extension AutoplaySong {
  init(song: Song) {
    self.init(
      id: song.objectID.uriRepresentation().absoluteString,
      title: song.title,
      artist: song.artist?.name ?? "",
      duration: song.duration,
      isFamiliar: song.playCount > 0 || song.isFavorite,
      lastPlayed: song.lastTimePlayed
    )
  }
}

// MARK: - LibraryAutoplaySongSource

/// Similar songs from the server, everything else from the local library
@MainActor
final class LibraryAutoplaySongSource: AutoplaySongSource {
  private let library: LibraryStorage
  private let networkMonitor: NetworkMonitorFacade
  private let getLibrarySyncerCB: (AccountInfo) -> LibrarySyncer?
  private let isTranscodingActiveCB: () -> Bool

  init(
    library: LibraryStorage,
    networkMonitor: NetworkMonitorFacade,
    getLibrarySyncerCB: @escaping (AccountInfo) -> LibrarySyncer?,
    isTranscodingActiveCB: @escaping () -> Bool
  ) {
    self.library = library
    self.networkMonitor = networkMonitor
    self.getLibrarySyncerCB = getLibrarySyncerCB
    self.isTranscodingActiveCB = isTranscodingActiveCB
  }

  func requestSimilarSongs(to song: Song, count: Int) async throws -> [Song] {
    // the syncer answers without network with an empty list
    guard networkMonitor.isConnectedToNetwork else { throw URLError(.notConnectedToInternet) }
    guard let accountInfo = song.account?.info, let librarySyncer = getLibrarySyncerCB(accountInfo)
    else { throw BackendError.noCredentials }
    return try await librarySyncer.requestSimilarSongs(song: song, count: count)
  }

  func getSongs(ofArtistOf song: Song) -> [Song] {
    guard let account = song.account, let artist = song.artist else { return [] }
    return library.getRandomSongs(for: account, count: AutoplayRules.fallbackSampleSize, by: artist)
  }

  func getFavoriteSongs(for account: Account) -> [Song] {
    library.getRandomSongs(
      for: account,
      count: AutoplayRules.fallbackSampleSize,
      onlyFavorites: true
    )
  }

  func getRandomSongs(for account: Account) -> [Song] {
    library.getRandomSongs(for: account, count: AutoplayRules.fallbackSampleSize, by: nil)
  }

  func getSongs(for account: Account, playedSince date: Date) -> [Song] {
    library.getSongs(for: account, playedSince: date, limit: AutoplayRules.maxRecentSongs)
  }

  func load(_ songs: [Song]) {
    library.loadSongsWithArtists(songs)
  }

  func isPlayable(song: Song) -> Bool {
    guard song.isAvailableToUser(), song.isCached || networkMonitor.isConnectedToNetwork
    else { return false }
    return song.isPlayableOniOS || (!song.isCached && isTranscodingActiveCB())
  }
}
