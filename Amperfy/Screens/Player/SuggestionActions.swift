//
//  SuggestionActions.swift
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
import UIKit

// MARK: - Actions of suggested songs

extension AppDelegate {
  /// "Not for Me": one star and out of the queue
  func rejectSuggestion(_ song: Song, isNotifying: Bool = true) {
    guard let removal = player.suggestions?.reject(song, isNotifying: isNotifying) else { return }
    didTakeOut(song, removal: removal)
  }

  /// Out of the queue this time
  func removeSuggestion(_ song: Song, isNotifying: Bool = true) {
    guard let removal = player.suggestions?.remove(song, isNotifying: isNotifying) else { return }
    didTakeOut(song, removal: removal)
  }

  private func didTakeOut(_ song: Song, removal: SuggestionRemoval) {
    Haptics.success.vibrate(isHapticsEnabled: storage.settings.user.isHapticsEnabled)
    showMessage(
      "“\(song.title)” removed from the queue",
      actionTitle: removal.isUndoPossible ? "Undo" : nil,
      onAction: removal.isUndoPossible ? { [weak self] in
        // the list stays where the user has scrolled it to
        let tableView = Self.visiblePopupPlayer?.tableView
        let offset = tableView?.contentOffset
        self?.player.suggestions?.undo(removal)
        tableView?.layoutIfNeeded()
        if let offset { tableView?.contentOffset = offset }
      } : nil
    )
  }

  func toggleSuggestions() {
    guard let suggestions = player.suggestions else { return }
    suggestions.setOn(!suggestions.isOn)
    if !suggestions.isOn {
      showMessage("Suggestions taken out of the queue")
    } else if suggestions.hasUpcomingSuggestions {
      showMessage("Suggestions on, about 1 in 4 songs")
    } else {
      showMessage("Suggestions on, but there are none for now")
    }
  }

  static var visiblePopupPlayer: PopupPlayerVC? {
    var vc = rootViewController()
    while let next = vc?.presentedViewController, !(vc is PopupPlayerVC) { vc = next }
    return vc as? PopupPlayerVC
  }

  /// Placed so that it covers no controls
  private func showMessage(
    _ text: String,
    actionTitle: String? = nil,
    onAction: (() -> ())? = nil
  ) {
    if let popupPlayer = Self.visiblePopupPlayer, let view = popupPlayer.view {
      let placement: MessageBar.Placement
      if storage.settings.user.playerDisplayStyle == .large {
        // below the grabber
        placement = .below(view.safeAreaInsets.top + 28)
      } else {
        let controls = popupPlayer.controlPlaceholderView!
        placement = .above(controls.convert(controls.bounds, to: view).minY - 8)
      }
      MessageBar.show(
        text, actionTitle: actionTitle, in: view, placement: placement, onAction: onAction
      )
    } else if let window = Self.window, let topView = Self.topViewController() {
      let placement = Self.toastPlacement(in: window, host: topView)
      MessageBar.show(
        text,
        actionTitle: actionTitle,
        in: window,
        placement: .above(placement.bottomEdge - 12),
        onAction: onAction
      )
    }
  }
}

// MARK: - Mark

@MainActor
extension SuggestionMark {
  /// The sparkle in front of a text. The text takes the look of the label.
  static func createText(_ text: String, for label: UILabel) -> NSAttributedString {
    let font = label.font ?? .preferredFont(forTextStyle: .subheadline)
    let sparkle = NSTextAttachment(
      image: UIImage.suggestions.withConfiguration(
        UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.85, weight: .semibold)
      )
    )
    let result = NSMutableAttributedString(attachment: sparkle)
    result.append(NSAttributedString(string: " \(text)"))
    result.addAttributes(
      [.font: font, .foregroundColor: label.textColor ?? .label],
      range: NSRange(location: 0, length: result.length)
    )
    return result
  }
}
