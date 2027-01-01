//
//  SettingsSearchEntry.swift
//  Amperfy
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
import Foundation

// MARK: - SettingsSearchCondition

/// Why a setting can be hidden on its page. The search leaves out settings that are hidden.
enum SettingsSearchCondition: Hashable {
  case account
  case alternateIcons
  case customTextSize
  case equalizerEnabled
  case lyricsScrolling
}

// MARK: - SettingsSearchEntry

/// One setting (or a whole page, if `title` is nil) that the settings search can find.
struct SettingsSearchEntry: Hashable, Identifiable {
  let page: NavigationTarget
  /// The title exactly as the row on the page shows it, see `settingsSearchTarget(_:)`.
  let title: String?
  /// Header and footer of the setting's section
  var sectionText = ""
  /// Other words people may type
  var keywords = ""
  var condition: SettingsSearchCondition?

  var id: Self { self }
}

@MainActor
extension SettingsSearchEntry {
  var displayTitle: String {
    title?.replacingOccurrences(of: "\n", with: " ") ?? page.displayName
  }

  /// Name of the screen that shows the setting
  var pageName: String {
    title == nil || page == .general ? "Settings" : page.displayName
  }

  static func available(
    in conditions: Set<SettingsSearchCondition>
  )
    -> [SettingsSearchEntry] {
    all.filter { entry in entry.condition.map { conditions.contains($0) } ?? true }
  }

  /// All entries that contain every word of `query` as the beginning of one of their words.
  /// The page name helps to narrow down a search, but does not match on its own: "display"
  /// should not list everything on that page. Matches in the title come first.
  static func search(
    _ query: String,
    in entries: [SettingsSearchEntry]
  )
    -> [SettingsSearchEntry] {
    let queryWords = words(of: query)
    guard !queryWords.isEmpty else { return [] }

    var titleMatches = [SettingsSearchEntry]()
    var otherMatches = [SettingsSearchEntry]()
    for entry in entries {
      let titleWords = words(of: entry.displayTitle)
      let ownWords = titleWords + words(of: entry.sectionText) + words(of: entry.keywords)
      let allWords = ownWords + words(of: entry.pageName)
      func isFound(_ word: String, in candidates: [String]) -> Bool {
        candidates.contains { $0.hasPrefix(word) }
      }

      if queryWords.allSatisfy({ isFound($0, in: titleWords) }) {
        titleMatches.append(entry)
      } else if queryWords.allSatisfy({ isFound($0, in: allWords) }),
                queryWords.contains(where: { isFound($0, in: ownWords) }) {
        otherMatches.append(entry)
      }
    }
    return titleMatches + otherMatches
  }

  /// Lower case words without accents. Apostrophes are dropped, so "won’t" is one word.
  nonisolated static func words(of text: String) -> [String] {
    text
      .folding(
        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
        locale: nil
      )
      .filter { $0 != "'" && $0 != "’" }
      .split { !$0.isLetter && !$0.isNumber }
      .map(String.init)
  }
}

// MARK: - All settings

/// The settings the search can find. A new setting on a page needs a line here:
/// `SettingsSearchTest` reads the pages and fails if one is missing.
@MainActor
extension SettingsSearchEntry {
  static let all: [SettingsSearchEntry] = pages + general + account + display + library + player +
    equalizer + swipe + artwork + support + developer

  private static let pages: [SettingsSearchEntry] = NavigationTarget.allCases
    .filter { $0 != .general }
    .map { SettingsSearchEntry(page: $0, title: nil, keywords: pageKeywords($0)) }

  private static func pageKeywords(_ page: NavigationTarget) -> String {
    switch page {
    case .account: "login server user"
    case .artwork: "cover art images pictures"
    case .displayAndInteraction: "appearance interface look"
    case .equalizer: "EQ sound bass treble"
    case .general: ""
    case .library: "storage cache downloads statistics"
    case .license: "licenses open source GPL legal copyright"
    case .player: "playback streaming audio"
    case .support: "help contact"
    case .swipe: "gestures actions"
    case .xcallback: "URL scheme Siri Shortcuts automation API"
    #if DEBUG
      case .developer: "debug"
    #endif
    }
  }

  private static let general: [SettingsSearchEntry] = [
    .init(page: .general, title: "Version", keywords: "app about release"),
    .init(page: .general, title: "Build Number", keywords: "app about version"),
    .init(
      page: .general,
      title: "Offline Mode",
      sectionText: "Songs, podcasts, and artworks won’t download offline. Searches are limited to the device, and playlists won’t sync with the server.",
      keywords: "online airplane network connection internet data"
    ),
    .init(
      page: .general,
      title: "Prevent Screen Lock",
      keywords: "keep awake on display sleep auto-lock never always charging"
    ),
  ]

  private static let account: [SettingsSearchEntry] = [
    .init(
      page: .account,
      title: "URL",
      keywords: "server address host",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Username",
      keywords: "user login name",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Theme Color",
      keywords: "colour accent tint blue green red yellow orange purple",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Newest Songs",
      sectionText: "Auto Cache",
      keywords: "automatic download autocache latest recent new music offline",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Newest Podcast Episodes",
      sectionText: "Auto Cache",
      keywords: "automatic download autocache latest recent new offline",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Scrobble streamed Songs",
      sectionText: "Enable to scrobble all streamed songs, even if the server already marks them as played.",
      keywords: "scrobbling play count counts plays history statistics last.fm lastfm ListenBrainz streaming",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Backend API",
      keywords: "server type Subsonic Ampache",
      condition: .account
    ),
    .init(page: .account, title: "Server API Version", condition: .account),
    .init(page: .account, title: "Client API Version", condition: .account),
    .init(
      page: .account,
      title: "Manage Server URLs",
      keywords: "add alternative address host switch local remote",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Custom HTTP Headers",
      keywords: "add header Cloudflare Access token proxy authentication",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Client Certificate (mTLS)",
      keywords: "TLS SSL security import installed replace remove subject expires p12",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Update Password",
      keywords: "change login credentials",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Resync Library",
      keywords: "reset refresh reload rescan synchronize",
      condition: .account
    ),
    .init(
      page: .account,
      title: "Logout",
      keywords: "log out sign out signout remove account",
      condition: .account
    ),
  ]

  private static let display: [SettingsSearchEntry] = [
    .init(
      page: .displayAndInteraction,
      title: "Appearance",
      keywords: "dark light mode system night theme"
    ),
    .init(
      page: .displayAndInteraction,
      title: "App Icon",
      keywords: "logo home screen icon family",
      condition: .alternateIcons
    ),
    .init(
      page: .displayAndInteraction,
      title: "Haptic Feedback",
      sectionText: "Certain interactions provide haptic feedback. Long pressing to display the details menu will always trigger haptic feedback.",
      keywords: "haptics vibration vibrate touch"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Use System Text Size",
      sectionText: "Amperfy uses the text size from the iOS settings.",
      keywords: "font larger smaller bigger"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Text Size",
      keywords: "font larger smaller bigger accessibility",
      condition: .customTextSize
    ),
    .init(
      page: .displayAndInteraction,
      title: "Skip Buttons for Short Songs",
      sectionText: "Show the buttons to jump 10 seconds back and forward for short songs too. Sets and everything from 5 minutes on always have them.",
      keywords: "seconds rewind seek"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Lyrics Smooth Scrolling",
      sectionText: "Lyrics are smoothly scrolled to next line. Deactivating will result in jumping from line to line.",
      keywords: "animation karaoke",
      condition: .lyricsScrolling
    ),
    .init(
      page: .displayAndInteraction,
      title: "Detailed Information",
      sectionText: "Display detailed information (bitrate, ID) and button \"Copy ID to Clipboard\".",
      keywords: "details info format"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Song Duration",
      sectionText: "Display song duration in table rows.",
      keywords: "length time show"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Album Duration",
      sectionText: "Display album duration in table rows.",
      keywords: "length time show"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Artist Duration",
      sectionText: "Display artist duration in table rows.",
      keywords: "length time show"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Show Star Rating",
      sectionText: "Display star rating in song cells and the currently playing view.",
      keywords: "stars favorite favourite"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Disable Player Shuffle Button",
      sectionText: "The player shuffle button is displayed but non-interactive.",
      keywords: "random order"
    ),
    .init(
      page: .displayAndInteraction,
      title: "Collapse Toolbar Player",
      sectionText: "Collapse the toolbar player into a compact view when scrolling",
      keywords: "mini player miniplayer minimize shrink"
    ),
  ]

  private static let library: [SettingsSearchEntry] = [
    .init(page: .library, title: "Playlists", keywords: "count number of statistics"),
    .init(page: .library, title: "Artists", keywords: "count number of statistics"),
    .init(page: .library, title: "Albums", keywords: "count number of statistics"),
    .init(page: .library, title: "Songs", keywords: "count number of tracks statistics"),
    .init(page: .library, title: "Podcasts", keywords: "count number of statistics"),
    .init(page: .library, title: "Podcast Episodes", keywords: "count number of statistics"),
    .init(page: .library, title: "Initial Sync", keywords: "synchronization status"),
    .init(
      page: .library,
      title: "Progress",
      sectionText: "Background song sync",
      keywords: "synchronization status"
    ),
    .init(
      page: .library,
      title: "Cached Songs",
      sectionText: "Cache",
      keywords: "downloaded offline count number of"
    ),
    .init(
      page: .library,
      title: "Cached Podcast Episodes",
      sectionText: "Cache",
      keywords: "downloaded offline count number of"
    ),
    .init(
      page: .library,
      title: "Complete Cache Size",
      sectionText: "Cache",
      keywords: "storage space used disk downloads"
    ),
    .init(
      page: .library,
      title: "Cache Size Limit",
      sectionText: "Cache",
      keywords: "storage space maximum disk downloads MB GB"
    ),
    .init(
      page: .library,
      title: "Download all songs in library",
      sectionText: "Cache",
      keywords: "offline everything music",
      condition: .account
    ),
    .init(
      page: .library,
      title: "Delete downloaded songs and podcast episodes",
      sectionText: "Cache",
      keywords: "clear remove downloads free storage space",
      condition: .account
    ),
  ]

  private static let player: [SettingsSearchEntry] = [
    .init(
      page: .player,
      title: "Enable ReplayGain",
      sectionText: "Automatically normalize track volume based on replay gain information for consistent loudness.",
      keywords: "normalization level loud quiet"
    ),
    .init(
      page: .player,
      title: "Auto-cache played tracks and download upcoming ones",
      sectionText: "Played tracks (songs and podcast episodes) are cached automatically. The next tracks are downloaded in advance.",
      keywords: "autocache offline preload prefetch buffer"
    ),
    .init(
      page: .player,
      title: "Song Playback Resume",
      sectionText: "Keeps track of song progress so playback continues from the previously saved position.",
      keywords: "remember bookmark continue"
    ),
    .init(
      page: .player,
      title: "Manual Playback",
      sectionText: "Enable to start playback only when the Play button is pressed.",
      keywords: "autoplay automatic tap"
    ),
    .init(
      page: .player,
      title: "Autoplay After End",
      sectionText: "When the queue ends, automatically continue playback using Instant Mix to find similar songs.",
      keywords: "auto-play radio endless recommendations suggestions"
    ),
    .init(
      page: .player,
      title: "Magic Shuffle",
      sectionText: "Magic Shuffle mixes the songs of this playlist into a shuffle. They are marked with a sparkle and stay out of all other shuffles unless they are favorites. A playlist named “Suggested” is used automatically.",
      keywords: "smart shuffle sparkle suggestions suggested suggest recommendations recommended discover new music random"
    ),
    .init(
      page: .player,
      title: "Listening Reports",
      sectionText: "Ample reports what you play, like and dislike to a service of your own at this address, and to nobody else. Without an address, nothing is recorded or sent.",
      keywords: "service address server url history events"
    ),
    .init(
      page: .player,
      title: "Report Status",
      sectionText: "Ample reports what you play, like and dislike to a service of your own at this address, and to nobody else. Without an address, nothing is recorded or sent.",
      keywords: "service connection arrived problem"
    ),
    .init(
      page: .player,
      title: "Waiting to Be Sent",
      sectionText: "Ample reports what you play, like and dislike to a service of your own at this address, and to nobody else. Without an address, nothing is recorded or sent.",
      keywords: "unsent events queue offline"
    ),
    .init(
      page: .player,
      title: "Cellular Streaming\nFormat (Transcoding)",
      sectionText: "Select a transcoding format for streaming while using Cellular. Transcoding is recommended for better compatibility.",
      keywords: "mobile data 4G 5G LTE codec quality mp3 raw original"
    ),
    .init(
      page: .player,
      title: "Cellular Streaming\nBitrate Limit",
      sectionText: "Set the maximum streaming bitrate for Cellular.",
      keywords: "mobile data 4G 5G LTE quality kbps bit rate"
    ),
    .init(
      page: .player,
      title: "WiFi Streaming\nFormat (Transcoding)",
      sectionText: "Select a transcoding format for streaming while on WiFi. Transcoding is recommended for better compatibility.",
      keywords: "Wi-Fi WLAN codec quality mp3 raw original"
    ),
    .init(
      page: .player,
      title: "WiFi Streaming\nBitrate Limit",
      sectionText: "Set the maximum streaming bitrate for WiFi.",
      keywords: "Wi-Fi WLAN quality kbps bit rate"
    ),
    .init(
      page: .player,
      title: "Cache\nFormat (Transcoding)",
      sectionText: """
      Select a transcoding format for cached songs. Changes will not apply to already downloaded songs; clear cache and redownload if needed.
      For 'raw', Amperfy uses the Subsonic API's 'download' action, which skips transcoding. Other formats use the 'stream' action, which requires proper server configuration for transcoding.
      """,
      keywords: "downloads offline codec quality mp3 original"
    ),
  ]

  private static let equalizer: [SettingsSearchEntry] = [
    .init(page: .equalizer, title: "Enable Equalizer", keywords: "EQ sound bass treble"),
    .init(
      page: .equalizer,
      title: "Active Equalizer",
      keywords: "EQ sound preset select",
      condition: .equalizerEnabled
    ),
    .init(
      page: .equalizer,
      title: "Equalizer",
      sectionText: "Equalizer Editor",
      keywords: "EQ create new edit save delete name preset bands frequencies gain"
    ),
  ]

  private static let swipe: [SettingsSearchEntry] = [
    .init(page: .swipe, title: "Leading", keywords: "swipe left right actions gestures add"),
    .init(page: .swipe, title: "Trailing", keywords: "swipe left right actions gestures add"),
  ]

  private static let artwork: [SettingsSearchEntry] = [
    .init(page: .artwork, title: "Artworks", keywords: "covers count number of"),
    .init(page: .artwork, title: "Not checked Artworks", keywords: "covers count number of"),
    .init(
      page: .artwork,
      title: "Cached Artworks",
      keywords: "covers downloaded offline count number of"
    ),
    .init(
      page: .artwork,
      title: "Artwork Cache Size",
      keywords: "covers storage space used disk"
    ),
    .init(
      page: .artwork,
      title: "Download all artworks in library",
      keywords: "covers images offline",
      condition: .account
    ),
    .init(
      page: .artwork,
      title: "Delete all downloaded artworks",
      keywords: "covers images clear remove cache free storage space",
      condition: .account
    ),
    .init(
      page: .artwork,
      title: "Artwork Download Settings",
      keywords: "covers images once per session change detection only never"
    ),
    .init(
      page: .artwork,
      title: "Artwork Display Settings",
      keywords: "covers images ID3 tag embedded prefer server"
    ),
  ]

  private static let support: [SettingsSearchEntry] = [
    .init(
      page: .support,
      title: "Report an issue on GitHub",
      keywords: "bug problem help"
    ),
    .init(
      page: .support,
      title: "Send issue or feedback to developer",
      keywords: "email mail contact bug problem help"
    ),
    .init(page: .support, title: "Export log", keywords: "logs share debug json"),
    .init(page: .support, title: "Event Log", keywords: "logs errors history"),
  ]

  #if DEBUG
    private static let developer: [SettingsSearchEntry] = [
      .init(page: .developer, title: "Generate Default Artworks"),
    ]
  #else
    private static let developer: [SettingsSearchEntry] = []
  #endif
}
