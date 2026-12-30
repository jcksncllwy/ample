//
//  ContextQueueSectionHeader.swift
//  Amperfy
//
//  Created by Maximilian Bauer on 07.02.24.
//  Copyright (c) 2024 Maximilian Bauer. All rights reserved.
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
import MarqueeLabel
import UIKit

// MARK: - ContextQueueNextSectionHeader

class ContextQueueNextSectionHeader: UIView {
  static let frameHeight: CGFloat = 40.0 + margin.top + margin.bottom
  static let margin = UIEdgeInsets(
    top: 8,
    left: UIView.defaultMarginX,
    bottom: 8,
    right: UIView.defaultMarginX
  )

  private var player: PlayerFacade!
  private var rootView: PopupPlayerVC?
  private var playerHandler: PlayerUIHandler?

  @IBOutlet
  weak var queueNameLabel: UILabel!
  @IBOutlet
  weak var contextNameLabel: MarqueeLabel!

  @IBOutlet
  weak var repeatButton: UIButton!
  @IBOutlet
  weak var autoplayButton: UIButton!

  @IBOutlet
  weak var buttonsTrailingConstraint: NSLayoutConstraint!

  required init?(coder aDecoder: NSCoder) {
    super.init(coder: aDecoder)
    self.layoutMargins = Self.margin
    self.player = appDelegate.player
    player.addNotifier(notifier: self)
    self.playerHandler = PlayerUIHandler(player: player, style: .popupPlayer)
    refreshRepeatVisibility()
  }

  /// The queue inspector (no popup player as root view, macOS only) is displayed next to the
  /// player bar, which already offers repeat. The popup player needs its own button.
  private var isInQueueInspector: Bool {
    rootView == nil
  }

  private func refreshRepeatVisibility() {
    playerHandler?.isRepeatHidden = isInQueueInspector
  }

  func prepare(toWorkOnRootView: PopupPlayerVC?) {
    rootView = toWorkOnRootView
    refreshRepeatVisibility()
    contextNameLabel.applyAmperfyStyle()
    refresh()
  }

  func refresh() {
    contextNameLabel.text = "\(player.contextName)"
    refreshCurrentlyPlayingInfo()
    configureButtonPosition()
    refreshButtons()
  }

  private func refreshButtons() {
    playerHandler?.refreshRepeatButton(repeatButton: repeatButton)
    playerHandler?.refreshAutoplayButton(autoplayButton: autoplayButton)
    if player.playerMode == .podcast {
      repeatButton.isHidden = true
    }
    configureButtonLook()
  }

  /// The touch area of a button is larger than what is visible of it
  private static let buttonInset: CGFloat = 4

  private func configureButtonPosition() {
    // the visible part ends at the margin, or close to the edge in the narrow queue inspector
    buttonsTrailingConstraint.constant = -Self.buttonInset -
      (isInQueueInspector ? Self.margin.right - 8 : 0)
  }

  private func configureButtonLook() {
    for button in [autoplayButton, repeatButton] {
      button?.configuration?.background.backgroundInsets = NSDirectionalEdgeInsets(
        top: Self.buttonInset,
        leading: Self.buttonInset,
        bottom: Self.buttonInset,
        trailing: Self.buttonInset
      )
      button?.configuration?.contentInsets = .zero
      button?.configuration?.cornerStyle = .capsule
    }
  }

  func refreshCurrentlyPlayingInfo() {
    switch player.playerMode {
    case .music:
      repeatButton.isHidden = false
      autoplayButton.isHidden = false
    case .podcast:
      repeatButton.isHidden = true
      autoplayButton.isHidden = true
    }
  }

  @IBAction
  func pressedRepeat(_ sender: Any) {
    playerHandler?.repeatButtonPushed()
    refreshButtons()
  }

  @IBAction
  func pressedAutoplay(_ sender: Any) {
    playerHandler?.autoplayButtonPushed()
    refreshButtons()
  }
}

// MARK: MusicPlayable

extension ContextQueueNextSectionHeader: MusicPlayable {
  func didStartPlayingFromBeginning() {}

  func didStartPlaying() {}

  func didPause() {}

  func didStopPlaying() {
    refreshCurrentlyPlayingInfo()
  }

  func didElapsedTimeChange() {}

  func didPlaylistChange() {
    refresh()
  }

  func didArtworkChange() {}

  func didShuffleChange() {}

  func didRepeatChange() {
    refreshButtons()
  }

  func didPlaybackRateChange() {}
}
