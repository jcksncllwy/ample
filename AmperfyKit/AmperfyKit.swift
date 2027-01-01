//
//  AmperfyKit.swift
//  AmperfyKit
//
//  Created by Maximilian Bauer on 09.03.19.
//  Copyright (c) 2019 Maximilian Bauer. All rights reserved.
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

import AudioStreaming
import Foundation
import MediaPlayer
import os.log

@MainActor
public class AmperKit {
  static let name = "Amperfy"
  static var version: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
  }

  static var buildNumber: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
  }

  nonisolated public static let newestElementsFetchCount = 50
  public static let shared = AmperKit()

  public lazy var log = {
    OSLog(subsystem: "Amperfy", category: "AppDelegate")
  }()

  public lazy var networkMonitor: NetworkMonitorFacade = {
    let monitor = NetworkMonitor(notificationHandler: notificationHandler)
    monitor.start()
    return monitor
  }()

  private var metaManager = [AccountInfo: MetaManager]()
  public func getMeta(_ accountInfo: AccountInfo) -> MetaManager {
    if let manager = metaManager[accountInfo] {
      return manager
    } else {
      let account = storage.main.library.getAccount(info: accountInfo)
      let newManager = MetaManager(
        storage: storage,
        account: account,
        networkMonitor: networkMonitor,
        performanceMonitor: threadPerformanceMonitor,
        eventLogger: eventLogger,
        notificationHandler: notificationHandler,
        localNotificationManager: localNotificationManager
      )
      metaManager[accountInfo] = newManager
      return newManager
    }
  }

  public var allActiveMetas: [AccountInfo: MetaManager] {
    metaManager
  }

  public func resetMeta(_ accountInfo: AccountInfo) {
    metaManager[accountInfo] = nil
  }

  public lazy var threadPerformanceMonitor: ThreadPerformanceMonitor = {
    ThreadPerformanceObserver.shared
  }()

  public lazy var coreDataManager = {
    CoreDataPersistentManager()
  }()

  public lazy var storage = {
    PersistentStorage(coreDataManager: coreDataManager)
  }()

  public var settings: AmperfySettings {
    storage.settings
  }

  public var asyncStorage: AsyncCoreDataAccessWrapper {
    storage.async
  }

  @MainActor
  public lazy var eventLogger = {
    EventLogger(storage: storage)
  }()

  public lazy var notificationHandler: EventNotificationHandler = {
    EventNotificationHandler()
  }()

  @MainActor
  public lazy var player: PlayerFacade = {
    createPlayer()
  }()

  // internal player helper classes that interact only via player callbacks
  private var playerDownloadPreparationHandler: PlayerDownloadPreparationHandler?
  private var playerAudioSessionHandler: AudioSessionHandler?
  private var playerNowPlayingInfoCenterHandler: NowPlayingInfoCenterHandler?
  private var playerRemoteCommandCenterHandler: RemoteCommandCenterHandler?
  private var playerNotificationAdapter: PlayerNotificationAdapter?

  @MainActor
  private func createPlayer() -> PlayerFacade {
    playerAudioSessionHandler = AudioSessionHandler()
    let backendAudioPlayer = BackendAudioPlayer(
      createAudioStreamingPlayerCB: {
        AudioStreamingPlayer(clientCertificateProvider: { _ in
          ClientCertificateManager.shared.activeStreamingCredential()
        })
      },
      audioSessionHandler: playerAudioSessionHandler!,
      eventLogger: eventLogger,
      getBackendApiCB: { accountInfo in
        self.getMeta(accountInfo).backendApi
      },
      networkMonitor: networkMonitor,
      getPlayableDownloaderCB: { accountInfo in
        self.getMeta(accountInfo).playableDownloadManager
      },
      cacheProxy: storage.main.library,
      userStatistics: userStatistics
    )

    backendAudioPlayer.setStreamingMaxBitrates(to: StreamingMaxBitrates(
      wifi: storage.settings.user.streamingMaxBitrateWifiPreference,
      cellular: storage.settings.user.streamingMaxBitrateCellularPreference
    ))
    backendAudioPlayer.setStreamingTranscodings(to: StreamingTranscodings(
      wifi: storage.settings.user.streamingFormatWifiPreference,
      cellular: storage.settings.user.streamingFormatCellularPreference
    ))

    let playerData = storage.main.library.getPlayerData()
    let queueHandler = PlayQueueHandler(playerData: playerData)
    let curPlayer = AudioPlayer(
      coreData: playerData,
      queueHandler: queueHandler,
      backendAudioPlayer: backendAudioPlayer,
      settings: storage.settings,
      userStatistics: userStatistics
    )
    playerAudioSessionHandler!.musicPlayer = curPlayer
    playerAudioSessionHandler!.eventLogger = eventLogger
    playerAudioSessionHandler!.configureObserverForAudioSessionInterruption()
    backendAudioPlayer.triggerReinsertPlayableCB = curPlayer.play
    let networkMonitor = networkMonitor
    let songSource = LibraryAutoplaySongSource(
      library: storage.main.library,
      networkMonitor: networkMonitor,
      getLibrarySyncerCB: { [weak self] accountInfo in
        self?.getMeta(accountInfo).librarySyncer
      },
      isTranscodingActiveCB: { [weak backendAudioPlayer] in
        backendAudioPlayer?.streamingTranscodings
          .isTranscodingActive(networkMonitor: networkMonitor) ?? false
      }
    )
    let settings = storage.settings
    let isOnlineCB = { networkMonitor.isConnectedToNetwork && settings.user.isOnlineMode }
    let listeningFolder = URL.applicationSupportDirectory
      .appendingPathComponent("Listening", isDirectory: true)
    let reporter = ListeningReporter(
      folder: listeningFolder,
      install: ListeningReporter.getInstall(),
      appVersion: "Ample \(Self.version) (\(Self.buildNumber))",
      getAddressCB: { settings.accounts.getSetting($0).read.listeningServiceAddress },
      isOnlineCB: isOnlineCB
    )
    let playlistSource = PlaylistSuggestionSource(
      library: storage.main.library,
      getChosenPlaylistIdCB: { settings.accounts.getSetting($0).read.suggestionPlaylistId },
      getLibrarySyncerCB: { [weak self] in self?.getMeta($0).librarySyncer }
    )
    let poolSource = PoolSuggestionSource(
      library: storage.main.library,
      folder: listeningFolder,
      getReportsCB: { reporter.getReports(for: $0) },
      hasOpenBurstsCB: { reporter.hasBursts(for: $0) },
      searchCB: { [weak self] info, text in
        try await self?.getMeta(info).librarySyncer.searchSongs(searchText: text)
      }
    )
    let isSongPlayableCB = { (song: Song) in
      songSource.isPlayable(song: song) && (song.isCached || isOnlineCB())
    }
    let suggestions = QueueSuggestions(
      library: storage.main.library,
      playerStatus: playerData,
      queueHandler: queueHandler,
      source: SelectedSuggestionSource(pool: poolSource, playlist: playlistSource),
      isOnlineCB: isOnlineCB,
      isPlayableCB: isSongPlayableCB,
      sendRatingCB: { [weak self] song, rating in
        guard let self, let account = song.account else { throw BackendError.noCredentials }
        try await getMeta(account.info).librarySyncer.setRating(song: song, rating: rating)
      }
    )
    let sounds = SoundsStore(
      folder: listeningFolder,
      getReportsCB: { reporter.getReports(for: $0) },
      isOnlineCB: isOnlineCB
    )
    sounds.onChanged = { _ in
      NotificationCenter.default.post(name: .listeningReportsChanged, object: nil)
    }
    self.sounds = sounds
    let vibe = VibeQueue(
      playerStatus: playerData,
      queueHandler: queueHandler,
      sounds: sounds,
      store: VibeSessionStore(folder: listeningFolder),
      list: VibeList(folder: listeningFolder, loadCB: storage.loadVibeListSongs),
      isOnCB: { [weak suggestions] in suggestions?.isOn ?? false },
      isSuggestionCB: { [weak suggestions] in suggestions?.isSuggestion($0) ?? false },
      isFixedCB: { [weak suggestions] in suggestions?.isChosen($0) ?? false },
      isOnlineCB: isOnlineCB,
      isAllowedCB: { [weak suggestions] in
        isSongPlayableCB($0) && suggestions?.withoutSuggestions([$0]).isEmpty == false
      },
      getKeptOutIdsCB: { [weak suggestions] in suggestions?.getKeptOutIds(for: $0) ?? [] }
    )
    vibe.open(accounts: storage.settings.accounts.allAccounts)
    let favorites = FavoriteUploader(
      library: storage.main.library,
      defaults: .standard,
      isOnlineCB: isOnlineCB,
      sendCB: { [weak self] song, isFavorite in
        guard let self, let account = song.account else { throw BackendError.noCredentials }
        try await getMeta(account.info).librarySyncer
          .setFavorite(song: song, isFavorite: isFavorite)
      }
    )
    let library = storage.main.library
    reporter.onAccepted = { [weak suggestions] info in
      suggestions?.refresh(for: library.getAccount(info: info), isForced: true)
    }
    reporter.onReset = { [weak suggestions, weak vibe] in
      suggestions?.resetPool(for: $0)
      sounds.reset($0)
      vibe?.forget($0)
    }
    curPlayer.autoplayFiller = AutoplayQueueFiller(source: songSource) { [weak suggestions] in
      suggestions?.withoutSuggestions($0).compactMap { $0.asSong } ?? $0
    }
    backendAudioPlayer.updateEqualizerEnabled(isEnabled: storage.settings.user.isEqualizerEnabled)
    backendAudioPlayer
      .updateEqualizerSetting(eqSetting: storage.settings.user.activeEqualizerSetting)
    backendAudioPlayer.updateReplayGainEnabled(isEnabled: storage.settings.user.isReplayGainEnabled)
    backendAudioPlayer.volume = storage.settings.user.playerVolume

    playerDownloadPreparationHandler = PlayerDownloadPreparationHandler(
      playerStatus: playerData,
      queueHandler: queueHandler,
      getPlayableDownloaderCB: { accountInfo in
        self.getMeta(accountInfo).playableDownloadManager
      },
      isOnlineCB: isOnlineCB
    )
    playerDownloadPreparationHandler?.getUndecidedCB = { [weak curPlayer] in
      curPlayer?.getSongsToPrepare()
    }
    curPlayer.addNotifier(notifier: playerDownloadPreparationHandler!)

    let facadeImpl = PlayerFacadeImpl(
      playerStatus: playerData,
      queueHandler: queueHandler,
      musicPlayer: curPlayer,
      library: storage.main.library,
      backendAudioPlayer: backendAudioPlayer,
      userStatistics: userStatistics,
      suggestions: suggestions,
      reporter: reporter,
      favorites: favorites,
      vibe: vibe
    )
    startListeningReports()

    playerNowPlayingInfoCenterHandler = NowPlayingInfoCenterHandler(
      musicPlayer: curPlayer,
      backendAudioPlayer: backendAudioPlayer,
      nowPlayingInfoCenter: MPNowPlayingInfoCenter.default(),
      storage: storage, notificationHandler: notificationHandler,
      getArtworkDownloaderCB: { accountInfo in
        self.getMeta(accountInfo).artworkDownloadManager
      },
      getPlayableDownloaderCB: { accountInfo in
        self.getMeta(accountInfo).playableDownloadManager
      }
    )
    curPlayer.addNotifier(notifier: playerNowPlayingInfoCenterHandler!)
    playerRemoteCommandCenterHandler = RemoteCommandCenterHandler(
      musicPlayer: facadeImpl,
      backendAudioPlayer: backendAudioPlayer,
      remoteCommandCenter: MPRemoteCommandCenter.shared()
    )
    playerRemoteCommandCenterHandler?.configureRemoteCommands()
    curPlayer.addNotifier(notifier: playerRemoteCommandCenterHandler!)
    playerNotificationAdapter = PlayerNotificationAdapter(
      notificationHandler: notificationHandler,
      player: facadeImpl,
      settings: storage.settings
    )
    curPlayer.addNotifier(notifier: playerNotificationAdapter!)
    djSets.connect(to: facadeImpl) { [weak backendAudioPlayer] in
      backendAudioPlayer?.seek(toSecond: $0)
    }
    facadeImpl.onSeek = { [weak self] in self?.djSets.didSeek(to: $0) }

    return facadeImpl
  }

  /// DJ sets and long mixes
  @MainActor
  public lazy var djSets = {
    let networkMonitor = networkMonitor
    let settings = storage.settings
    return DJSets(
      library: storage.main.library,
      folder: URL.applicationSupportDirectory.appendingPathComponent("Sets", isDirectory: true),
      getServerCB: { [weak self] in self?.getMeta($0).librarySyncer },
      isOnlineCB: { networkMonitor.isConnectedToNetwork && settings.user.isOnlineMode },
      getAccountsCB: { settings.accounts.allAccounts }
    )
  }()

  @MainActor
  private func startListeningReports() {
    for name in [Notification.Name.offlineModeChanged, .networkStatusChanged] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { AmperKit.shared.sendListeningReports() }
      }
    }
    // not before the player is there
    Task { @MainActor in self.sendListeningReports() }
  }

  /// Sends at once what could not be sent before. Also when the app is opened.
  @MainActor
  public func sendListeningReports() {
    player.reporter?.sendNow(for: storage.settings.accounts.allAccounts)
    player.reactions?.sendFavorites()
    refreshSounds()
  }

  /// How the songs sound, for a Magic Shuffle that follows the vibe
  @MainActor
  private var sounds: SoundsStore?

  /// Asks the service at most once every few hours
  @MainActor
  public func refreshSounds() {
    guard let sounds else { return }
    for info in storage.settings.accounts.allAccounts {
      Task { await sounds.refresh(for: info) }
    }
  }

  /// Nil if there are none
  @MainActor
  public func getSoundCount(for info: AccountInfo) -> Int? {
    sounds?.getSounds(for: info)?.count
  }

  @MainActor
  public lazy var libraryUpdater = {
    LibraryUpdater(storage: storage)
  }()

  public lazy var userStatistics = {
    storage.main.library.getUserStatistics(appVersion: Self.version)
  }()

  @MainActor
  public lazy var localNotificationManager = {
    LocalNotificationManager(userStatistics: userStatistics, storage: storage)
  }()
}
