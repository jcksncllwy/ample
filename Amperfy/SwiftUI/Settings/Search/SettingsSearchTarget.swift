//
//  SettingsSearchTarget.swift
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

import SwiftUI

extension EnvironmentValues {
  /// Title of the setting that a page opened from the settings search has to show
  @Entry
  var settingsSearchTarget: String?
  @Entry
  fileprivate var isSettingsSearchTargetHighlighted = false
}

extension View {
  /// Lets the settings search scroll to this row and highlight it. `SettingsRow`,
  /// `SettingsCheckBoxRow` and `SettingsButtonRow` do this on their own; other rows need it.
  func settingsSearchTarget(_ title: String?, isHeader: Bool = false) -> some View {
    modifier(SettingsSearchTargetModifier(title: title, isHeader: isHeader))
  }
}

// MARK: - SettingsSearchTargetModifier

private struct SettingsSearchTargetModifier: ViewModifier {
  let title: String?
  let isHeader: Bool

  @Environment(\.settingsSearchTarget)
  private var searchTarget
  @Environment(\.isSettingsSearchTargetHighlighted)
  private var isHighlighted
  @AccessibilityFocusState
  private var isAccessibilityFocused: Bool

  private var highlightColor: Color {
    Color.accentColor.opacity(isHighlighted ? 0.3 : 0)
  }

  func body(content: Content) -> some View {
    if let title, title == searchTarget {
      highlighted(content)
        .id(title)
        .accessibilityFocused($isAccessibilityFocused)
        .onChange(of: isHighlighted) {
          if isHighlighted { isAccessibilityFocused = true }
        }
        // a row inside of this row (e.g. in a link) must not be a second target
        .environment(\.settingsSearchTarget, nil)
    } else {
      content
    }
  }

  @ViewBuilder
  private func highlighted(_ content: Content) -> some View {
    if isHeader {
      content.background {
        RoundedRectangle(cornerRadius: 8).fill(highlightColor).padding(-6)
      }
    } else {
      content.listRowBackground(
        Color(uiColor: .secondarySystemGroupedBackground).overlay(highlightColor)
      )
    }
  }
}

// MARK: - SettingsSearchTargetScroller

/// Scrolls a settings list to the setting picked in the settings search and highlights it briefly
struct SettingsSearchTargetScroller<Content: View>: View {
  @ViewBuilder
  let content: Content

  @Environment(\.settingsSearchTarget)
  private var searchTarget
  @State
  private var isHighlighted = false
  @State
  private var isDone = false

  var body: some View {
    if let searchTarget {
      ScrollViewReader { proxy in
        content
          .environment(\.isSettingsSearchTargetHighlighted, isHighlighted)
          .task { await show(searchTarget, with: proxy) }
      }
    } else {
      content
    }
  }

  private func show(_ target: String, with proxy: ScrollViewProxy) async {
    // the task runs again when a pushed sub page is closed
    guard !isDone else { return }
    isDone = true
    proxy.scrollTo(target, anchor: .center)
    // the list may not have been laid out for the first call
    try? await Task.sleep(for: .milliseconds(400))
    proxy.scrollTo(target, anchor: .center)
    withAnimation(.easeIn(duration: 0.2)) { isHighlighted = true }
    try? await Task.sleep(for: .seconds(2))
    withAnimation(.easeOut(duration: 0.6)) { isHighlighted = false }
  }
}
