//
//  SettingsSearchResultsView.swift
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
import SwiftUI

/// The settings that match the text typed in the search field of the settings
struct SettingsSearchResultsView: View {
  let searchText: String
  /// Called for a setting that is on the main settings screen itself
  let showOnMainScreen: (SettingsSearchEntry) -> ()

  @EnvironmentObject
  private var settings: Settings

  private var conditions: Set<SettingsSearchCondition> {
    var conditions = Set<SettingsSearchCondition>()
    if let activeAccountInfo = settings.activeAccountInfo {
      conditions.insert(.account)
      let credentials = appDelegate.storage.settings.accounts.getSetting(activeAccountInfo).read
        .loginCredentials
      if let credentials, credentials.backendApi.asServerApiType != .ampache {
        conditions.insert(.lyricsScrolling)
      }
    }
    if UIApplication.shared.supportsAlternateIcons { conditions.insert(.alternateIcons) }
    if settings.textSize != nil { conditions.insert(.customTextSize) }
    if settings.isEqualizerEnabled { conditions.insert(.equalizerEnabled) }
    return conditions
  }

  var body: some View {
    let results = SettingsSearchEntry.search(
      searchText,
      in: SettingsSearchEntry.available(in: conditions)
    )
    if results.isEmpty {
      ContentUnavailableView.search(text: searchText)
    } else {
      List(results) { entry in
        if entry.page == .general {
          Button {
            showOnMainScreen(entry)
          } label: {
            label(for: entry)
          }
          .foregroundStyle(.primary)
        } else {
          NavigationLink(value: entry) {
            label(for: entry)
          }
        }
      }
    }
  }

  private func label(for entry: SettingsSearchEntry) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(entry.displayTitle)
      Text(entry.pageName)
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}
