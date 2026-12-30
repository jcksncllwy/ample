//
//  PlayerSettingsView.swift
//  Amperfy
//
//  Created by Maximilian Bauer on 15.09.22.
//  Copyright (c) 2022 Maximilian Bauer. All rights reserved.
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

import AmperfyKit
import SwiftUI

// MARK: - PlayerSettingsView

struct PlayerSettingsView: View {
  @EnvironmentObject
  private var settings: Settings

  private func updateBitrate(
    wifi: StreamingMaxBitratePreference? = nil,
    cellular: StreamingMaxBitratePreference? = nil
  ) {
    if let wifi = wifi {
      settings.streamingMaxBitrateWifiPreference = wifi
    }
    if let cellular = cellular {
      settings.streamingMaxBitrateCellularPreference = cellular
    }
    appDelegate.player.setStreamingMaxBitrates(
      to: StreamingMaxBitrates(
        wifi: settings.streamingMaxBitrateWifiPreference,
        cellular: settings.streamingMaxBitrateCellularPreference
      )
    )
  }

  private func updateFormatCell(_ format: StreamingFormatPreference) {
    settings.streamingFormatCellularPreference = format

    appDelegate.player.setStreamingTranscodings(to: StreamingTranscodings(
      wifi: settings.streamingFormatWifiPreference,
      cellular: settings.streamingFormatCellularPreference
    ))
  }

  private func updateFormatWifi(_ format: StreamingFormatPreference) {
    settings.streamingFormatWifiPreference = format

    appDelegate.player.setStreamingTranscodings(to: StreamingTranscodings(
      wifi: settings.streamingFormatWifiPreference,
      cellular: settings.streamingFormatCellularPreference
    ))
  }

  private struct PlaylistItem {
    let id: String
    let name: String
  }

  @State
  private var playlists = [PlaylistItem]()
  @State
  private var suggestionPlaylistName = "None"

  private var account: Account? {
    settings.activeAccountInfo.map { appDelegate.storage.main.library.getAccount(info: $0) }
  }

  private func refreshSuggestions() {
    guard let account else { return }
    playlists = appDelegate.storage.main.library.getPlaylists(for: account)
      .filter { !$0.id.isEmpty }
      .map { PlaylistItem(id: $0.id, name: $0.name) }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    let id = appDelegate.player.suggestions?.getPlaylistId(for: account)
    let chosenId = appDelegate.storage.settings.accounts.getSetting(account.info).read
      .suggestionPlaylistId ?? ""
    suggestionPlaylistName = playlists.first { $0.id == id }?.name ??
      (chosenId.isEmpty ? "None" : "Not available")
  }

  private func chooseSuggestions(playlistId: String) {
    guard let account else { return }
    appDelegate.storage.settings.accounts.updateSetting(account.info) {
      $0.suggestionPlaylistId = playlistId
    }
    appDelegate.player.suggestions?.didSourceChange()
    appDelegate.player.suggestions?.refresh(for: account, isForced: true)
    refreshSuggestions()
  }

  private func updateCacheFormat(_ format: CacheTranscodingFormatPreference) {
    settings.cacheTranscodingFormatPreference = format
  }

  var body: some View {
    ZStack {
      SettingsList {
        // ReplayGain Settings
        SettingsSection(
          content: {
            SettingsCheckBoxRow(
              title: "Enable ReplayGain",
              isOn: Binding(
                get: { settings.isReplayGainEnabled },
                set: { isEnabled in
                  settings.isReplayGainEnabled = isEnabled
                }
              )
            )
          },
          footer: "Automatically normalize track volume based on replay gain information for consistent loudness."
        )

        // General Settings
        SettingsSection(
          content: {
            SettingsCheckBoxRow(
              title: "Auto-cache played tracks and download upcoming ones",
              isOn: $settings.isPlayerAutoCachePlayedItems
            )
          },
          footer: "Played tracks (songs and podcast episodes) are cached automatically. The next \(PlayerDownloadPreparationHandler.preDownloadCount) tracks are downloaded in advance."
        )

        SettingsSection(
          content: {
            SettingsCheckBoxRow(
              title: "Song Playback Resume",
              isOn: $settings.isPlayerSongPlaybackResumeEnabled
            )
          },
          footer: "Keeps track of song progress so playback continues from the previously saved position."
        )

        SettingsSection(content: {
          SettingsCheckBoxRow(title: "Manual Playback", isOn: $settings.isPlaybackStartOnlyOnPlay)
        }, footer: "Enable to start playback only when the Play button is pressed.")

        SettingsSection(
          content: {
            SettingsCheckBoxRow(
              title: "Autoplay After End",
              isOn: $settings.isAutoplayEnabled
            )
          },
          footer: "When the queue ends, automatically continue playback using Instant Mix to find similar songs."
        )

        SettingsSection(
          content: {
            SettingsRow(title: "Suggestions") {
              Menu(suggestionPlaylistName) {
                Button("None") { chooseSuggestions(playlistId: "") }
                ForEach(playlists, id: \.id) { playlist in
                  Button(playlist.name) { chooseSuggestions(playlistId: playlist.id) }
                }
              }
            }
          },
          footer: "Shuffle can mix in the songs of this playlist. They are marked with a sparkle and stay out of all other shuffles unless they are favorites. A playlist named “Suggested” is used automatically."
        )

        // Streaming Format Settings
        SettingsSection(
          content: {
            SettingsRow(title: "Cellular Streaming\nFormat (Transcoding)") {
              Menu(settings.streamingFormatCellularPreference.description) {
                ForEach(StreamingFormatPreference.allCases, id: \.self) { format in
                  Button(format.description) {
                    updateFormatCell(format)
                  }
                }
              }
            }
          },
          footer: "Select a transcoding format for streaming while using Cellular. Transcoding is recommended for better compatibility."
        )

        SettingsSection(
          content: {
            SettingsRow(title: "Cellular Streaming\nBitrate Limit") {
              Menu(settings.streamingMaxBitrateCellularPreference.description) {
                ForEach(StreamingMaxBitratePreference.allCases, id: \.self) { bitrate in
                  Button(bitrate.description) {
                    updateBitrate(cellular: bitrate)
                  }
                }
              }
            }
          },
          footer: "Set the maximum streaming bitrate for Cellular."
        )

        SettingsSection(
          content: {
            SettingsRow(title: "WiFi Streaming\nFormat (Transcoding)") {
              Menu(settings.streamingFormatWifiPreference.description) {
                ForEach(StreamingFormatPreference.allCases, id: \.self) { format in
                  Button(format.description) {
                    updateFormatWifi(format)
                  }
                }
              }
            }
          },
          footer: "Select a transcoding format for streaming while on WiFi. Transcoding is recommended for better compatibility."
        )
        // Streaming Bitrate Settings
        SettingsSection(
          content: {
            SettingsRow(title: "WiFi Streaming\nBitrate Limit") {
              Menu(settings.streamingMaxBitrateWifiPreference.description) {
                ForEach(StreamingMaxBitratePreference.allCases, id: \.self) { bitrate in
                  Button(bitrate.description) {
                    updateBitrate(wifi: bitrate)
                  }
                }
              }
            }
          },
          footer: "Set the maximum streaming bitrate for WiFi."
        )

        // Cache Format Settings
        SettingsSection(content: {
          SettingsRow(title: "Cache\nFormat (Transcoding)") {
            Menu(settings.cacheTranscodingFormatPreference.description) {
              ForEach(CacheTranscodingFormatPreference.allCases, id: \.self) { format in
                Button(format.description) {
                  updateCacheFormat(format)
                }
              }
            }
          }
        }, footer: """
        Select a transcoding format for cached songs. Changes will not apply to already downloaded songs; clear cache and redownload if needed.
        \(
          appDelegate.storage.settings.accounts.getSetting(settings.activeAccountInfo).read
            .loginCredentials?.backendApi
            .asServerApiType == .ampache ? "" :
            """
            For 'raw', Amperfy uses the Subsonic API's 'download' action, which skips transcoding. Other formats use the 'stream' action, which requires proper server configuration for transcoding.
            """
        )
        """)
      }
    }
    .navigationTitle("Player & Stream")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      appDelegate.userStatistics.visited(.settingsPlayer)
      refreshSuggestions()
      appDelegate.player.suggestions?.refresh(for: account)
    }
    .onReceive(NotificationCenter.default.publisher(for: .suggestionsChanged)) { _ in
      refreshSuggestions()
    }
  }
}

// MARK: - PlayerSettingsView_Previews

struct PlayerSettingsView_Previews: PreviewProvider {
  @State
  static var settings = Settings()

  static var previews: some View {
    PlayerSettingsView().environmentObject(settings)
  }
}
