//
//  MagicShuffle.swift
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

// MARK: - Start and switch

/// Magic Shuffle is shuffle with suggestions
extension AppDelegate {
  static let magicShuffleName = "Magic Shuffle"

  private var isMagicShuffleAllowed: Bool { storage.settings.user.isPlayerShuffleButtonEnabled }

  /// Whether the favorite songs of the account can be shuffled with suggestions
  func isMagicShuffleOffered(for account: Account) -> Bool {
    isMagicShuffleAllowed && player.suggestions?.isAvailable(for: account) ?? false
  }

  func startMagicShuffle(context: PlayContext) {
    guard !context.isEmpty else {
      showMessage("No songs to shuffle")
      return
    }
    Haptics.success.vibrate(isHapticsEnabled: storage.settings.user.isHapticsEnabled)
    player.playShuffledWithSuggestions(context: context)
    let state = player.suggestions?.magicShuffleState ?? .off
    // the music tells that it works
    if state != .mixing { showMagicShuffleMessage(state) }
  }

  func startMagicShuffleOfFavorites(of account: Account) {
    let isOffline = storage.settings.user.isOfflineMode
    let songs = storage.main.library.getFavoriteSongs(for: account)
      .filterCached(dependigOn: isOffline)
    guard !songs.isEmpty else {
      showMessage(isOffline ? "No favorite songs on this device" : "No favorite songs yet")
      return
    }
    startMagicShuffle(context: PlayContext(
      name: "Favorite Songs",
      songs: songs.compactMap { $0.managedObject as? SongMO },
      maxCount: player.maxSongsToAddOnce
    ))
  }

  /// In the player: the queue keeps its order, and the current song plays on
  func toggleMagicShuffle() {
    guard let suggestions = player.suggestions else { return }
    suggestions.setOn(!suggestions.isOn)
    showMagicShuffleMessage(suggestions.magicShuffleState)
  }

  private func showMagicShuffleMessage(_ state: MagicShuffleState) {
    let name = Self.magicShuffleName
    switch state {
    case .off: showMessage("\(name) off, still shuffled")
    case .mixing: showMessage("\(name) on, about 1 in 4 songs is a suggestion")
    case .nothingFits: showMessage("\(name) on, but no suggestion fits this list")
    case .nothingForNow: showMessage("\(name) on, but no suggestions left today")
    }
  }
}

// MARK: - PlayerToggleButton

/// Switches something of the player on and off. On is a filled shape, so that it doesn't depend
/// on the color.
final class PlayerToggleButton: UIButton {
  static let size: CGFloat = 48

  private struct Look: Equatable {
    let name: String
    let isOn: Bool
    let isSearching: Bool
    let isEnabled: Bool
    let isVisible: Bool
  }

  private var look: Look?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: Self.size),
      heightAnchor.constraint(equalToConstant: Self.size),
    ])
    // the symbol doesn't grow with the text size
    showsLargeContentViewer = true
    addInteraction(UILargeContentViewerInteraction())
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Not set once: that would keep the button from being announced as dimmed
  override var accessibilityTraits: UIAccessibilityTraits {
    get { super.accessibilityTraits.union(.toggleButton) }
    set { super.accessibilityTraits = newValue }
  }

  /// Invisible, it keeps its place: the other buttons stay where they are
  /// - Parameter isSearching: on, but still looking for the vibe: only the outline of the shape
  func display(
    name: String, image: UIImage, isOn: Bool, isSearching: Bool = false, isEnabled: Bool,
    isVisible: Bool
  ) {
    let newLook = Look(
      name: name, isOn: isOn, isSearching: isSearching, isEnabled: isEnabled, isVisible: isVisible
    )
    // the player refreshes often, and a tap must not lose its button
    guard newLook != look else { return }
    look = newLook
    let isFilled = isOn && !isSearching
    var config = UIButton.Configuration.player(isSelected: isFilled)
    config.image = image
    config.preferredSymbolConfigurationForImage =
      UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
    config.contentInsets = .zero
    #if !targetEnvironment(macCatalyst)
      // otherwise the shape is half transparent, and faintly there on a disabled button
      config.background.backgroundColor = isFilled ? .label : .clear
    #endif
    config.background.backgroundInsets = NSDirectionalEdgeInsets(
      top: 3, leading: 3, bottom: 3, trailing: 3
    )
    config.cornerStyle = .capsule
    if isOn, isSearching {
      config.background.strokeColor = .label
      config.background.strokeWidth = 2
    }
    configuration = config
    self.isEnabled = isEnabled
    alpha = !isVisible ? 0 : isEnabled ? 1 : 0.35
    isAccessibilityElement = isVisible
    accessibilityLabel = name
    accessibilityValue = !isOn ? "Off" : isSearching ? "On, looking for the vibe" : "On"
    largeContentTitle = name
    largeContentImage = image
  }
}

// MARK: - MagicShuffleButton

/// Starts a Magic Shuffle. The most prominent button wherever it is.
final class MagicShuffleButton: UIButton {
  init(subtitle: String? = nil, onTap: @escaping () -> ()) {
    super.init(frame: .zero)
    addAction(UIAction { _ in onTap() }, for: .primaryActionTriggered)
    var config = UIButton.Configuration.filled()
    config.image = .suggestions
    config.preferredSymbolConfigurationForImage =
      UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
    config.imagePadding = 10
    config.title = AppDelegate.magicShuffleName
    config.titleTextAttributesTransformer = Self.createFont(.headline, maxSize: 24)
    config.subtitle = subtitle
    config.subtitleTextAttributesTransformer = Self.createFont(.subheadline, maxSize: 20)
    config.titlePadding = 1
    config.background.cornerRadius = 10
    config.cornerStyle = .fixed
    configuration = config
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Grows with the text size as far as the name fits on one line
  private static func createFont(_ style: UIFont.TextStyle, maxSize: CGFloat)
    -> UIConfigurationTextAttributesTransformer {
    let traits = UITraitCollection(preferredContentSizeCategory: .large)
    let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
    return UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = UIFontMetrics(forTextStyle: style)
        .scaledFont(for: font, maximumPointSize: maxSize)
      return outgoing
    }
  }

  override func updateConfiguration() {
    super.updateConfiguration()
    let color = tintColor.resolvedColor(with: traitCollection)
    configuration?.baseForegroundColor = color.isWhiteReadable ? .white : .black
  }

  override func tintColorDidChange() {
    super.tintColorDidChange()
    setNeedsUpdateConfiguration()
  }
}

extension UIColor {
  /// White text on a light theme color such as yellow would be hard to read
  fileprivate var isWhiteReadable: Bool {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
    guard getRed(&red, green: &green, blue: &blue, alpha: nil) else { return true }
    let parts = [red, green, blue].map {
      $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    return 1.05 / (luminance + 0.05) >= 3
  }
}
