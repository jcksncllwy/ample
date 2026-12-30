//
//  LibraryElementDetailTableHeaderView.swift
//  Amperfy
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

import AmperfyKit
import UIKit

typealias GetInfoCallback = () -> String

// MARK: - PlayShuffleInfoConfiguration

struct PlayShuffleInfoConfiguration {
  var infoCB: GetInfoCallback?
  var playContextCb: GetPlayContextCallback?
  var player: PlayerFacade
  let isInfoAlwaysHidden: Bool
  var customPlayName: String?
  var isShuffleHidden = false
  var isShuffleOnContextNeccessary: Bool = true
  var shuffleContextCb: GetPlayContextCallback?
  var isEmbeddedInOtherView: Bool = false
  /// Adds a row with "Shuffle with suggestions" while this returns true
  var isSuggestionsAvailableCb: (() -> Bool)?
}

// MARK: - LibraryElementDetailTableHeaderView

class LibraryElementDetailTableHeaderView: UIView {
  @IBOutlet
  weak var playAllButton: UIButton!
  @IBOutlet
  weak var playShuffledButton: UIButton!
  @IBOutlet
  weak var infoContainerView: UIView!
  @IBOutlet
  weak var infoLabel: UILabel!

  static let frameHeight: CGFloat = 40.0 + margin.top + margin.bottom
  static let margin = UIView.defaultMarginMiddleElement

  private var config: PlayShuffleInfoConfiguration?

  private static let suggestionsRowHeight: CGFloat = 44
  private static let suggestionsRowSpacing: CGFloat = 10
  private var suggestionsButton: UIButton?
  private var isSuggestionsButtonShown: Bool {
    config?.isSuggestionsAvailableCb?() ?? false
  }

  required init?(coder aDecoder: NSCoder) {
    super.init(coder: aDecoder)
    self.layoutMargins = UIEdgeInsets(
      top: 0.0,
      left: UIView.defaultMarginX,
      bottom: 0.0,
      right: UIView.defaultMarginX
    )

    registerForTraitChanges(
      [UITraitUserInterfaceStyle.self, UITraitHorizontalSizeClass.self],
      handler: { (self: Self, previousTraitCollection: UITraitCollection) in
        self.refresh()
      }
    )
  }

  public static func createTableHeader(
    rootView: BasicTableViewController,
    configuration: PlayShuffleInfoConfiguration
  )
    -> LibraryElementDetailTableHeaderView? {
    rootView.tableView.tableHeaderView = UIView(frame: CGRect(
      x: 0,
      y: 0,
      width: rootView.view.bounds.size.width,
      height: Self.frameHeight
    ))
    let genericDetailTableHeaderView = ViewCreator<LibraryElementDetailTableHeaderView>
      .createFromNib(withinFixedFrame: CGRect(
        x: 0,
        y: 0,
        width: rootView.view.bounds.size.width,
        height: Self.frameHeight
      ))!
    genericDetailTableHeaderView.prepare(configuration: configuration)
    rootView.tableView.tableHeaderView?.addSubview(genericDetailTableHeaderView)
    return genericDetailTableHeaderView
  }

  func refresh() {
    guard let config = config else { return }
    if config.isEmbeddedInOtherView {
      layoutMargins = UIEdgeInsets(top: 0.0, left: 0.0, bottom: 0.0, right: 0.0)
    } else {
      if traitCollection.horizontalSizeClass == .compact {
        layoutMargins = UIEdgeInsets(
          top: 0.0,
          left: UIView.defaultMarginCellX,
          bottom: 0.0,
          right: UIView.defaultMarginCellX
        )
      } else {
        layoutMargins = UIEdgeInsets(
          top: 0.0,
          left: UIView.defaultMarginX,
          bottom: 0.0,
          right: UIView.defaultMarginX
        )
      }
    }
    infoContainerView.isHidden = config
      .isInfoAlwaysHidden || (traitCollection.horizontalSizeClass == .compact)
    infoLabel.text = config.infoCB?() ?? ""
    refreshSuggestionsButton()
  }

  /// The row appears and disappears with the suggestions
  private func refreshSuggestionsButton() {
    let isShown = isSuggestionsButtonShown
    if isShown, suggestionsButton == nil { createSuggestionsButton() }
    suggestionsButton?.isHidden = !isShown
    suggestionsButton?.isEnabled = playShuffledButton.isEnabled
    guard let tableView = superview?.superview as? UITableView,
          let header = tableView.tableHeaderView, header === superview
    else { return }
    let height = Self.frameHeight +
      (isShown ? Self.suggestionsRowHeight + Self.suggestionsRowSpacing : 0)
    guard header.frame.height != height else { return }
    header.frame.size.height = height
    frame.size.height = height
    // the table view only takes over a new height with the assignment
    tableView.tableHeaderView = header
  }

  private func createSuggestionsButton() {
    guard let buttonRow = infoContainerView.superview?.superview else { return }
    var config = UIButton.Configuration.plain()
    config.image = .suggestions
    config.imagePadding = 8
    config.title = "Shuffle with suggestions"
    config.titleLineBreakMode = .byTruncatingTail
    config.background.backgroundColor = .secondarySystemFill
    config.background.cornerRadius = 10
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = .systemFont(ofSize: 17)
      return outgoing
    }
    let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
      self?.shuffleWithSuggestions()
    })
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.topAnchor.constraint(
        equalTo: buttonRow.bottomAnchor, constant: Self.suggestionsRowSpacing
      ),
      button.leadingAnchor.constraint(equalTo: buttonRow.leadingAnchor),
      button.trailingAnchor.constraint(equalTo: buttonRow.trailingAnchor),
      button.heightAnchor.constraint(equalToConstant: Self.suggestionsRowHeight),
    ])
    suggestionsButton = button
  }

  private func shuffleWithSuggestions() {
    guard let config, let context = config.shuffleContextCb?() ?? config.playContextCb?()
    else { return }
    Haptics.success.vibrate(isHapticsEnabled: appDelegate.storage.settings.user.isHapticsEnabled)
    config.player.playShuffledWithSuggestions(context: context)
  }

  @IBAction
  func playAllButtonPressed(_ sender: Any) {
    Haptics.success.vibrate(isHapticsEnabled: appDelegate.storage.settings.user.isHapticsEnabled)
    play(isShuffled: false)
  }

  @IBAction
  func addAllShuffledButtonPressed(_ sender: Any) {
    Haptics.success.vibrate(isHapticsEnabled: appDelegate.storage.settings.user.isHapticsEnabled)
    shuffle()
  }

  private func play(isShuffled: Bool) {
    guard let playContext = config?.playContextCb?(), let player = config?.player else { return }
    isShuffled ? player.playShuffled(context: playContext) : player.play(context: playContext)
  }

  private func shuffle() {
    guard let player = config?.player else { return }
    if let shuffleContext = config?.shuffleContextCb?() {
      if config?.isShuffleOnContextNeccessary ?? true {
        player.playShuffled(context: shuffleContext)
      } else {
        player.play(context: shuffleContext)
      }
    } else {
      play(isShuffled: true)
    }
  }

  /// isShuffleOnContextNeccessary: In AlbumsVC the albums are shuffled, keep the order when shuffle button is pressed
  func prepare(configuration: PlayShuffleInfoConfiguration) {
    config = configuration
    playAllButton.setTitle(config?.customPlayName ?? "Play", for: .normal)
    playAllButton.layer.cornerRadius = 10.0
    playShuffledButton.setTitle(
      configuration.isShuffleOnContextNeccessary ? "Shuffle" : "Random",
      for: .normal
    )
    playShuffledButton.layer.cornerRadius = 10.0
    playShuffledButton.isHidden = configuration.isShuffleHidden
    activate()
    registerForTraitChanges(
      [UITraitUserInterfaceStyle.self, UITraitHorizontalSizeClass.self],
      handler: { (self: Self, previousTraitCollection: UITraitCollection) in
        self.refresh()
      }
    )
  }

  func activate() {
    playAllButton.isEnabled = true
    playShuffledButton.isEnabled = !(config?.isShuffleOnContextNeccessary ?? true) || appDelegate
      .storage.settings.user.isPlayerShuffleButtonEnabled
    suggestionsButton?.isEnabled = playShuffledButton.isEnabled
  }

  func deactivate() {
    playAllButton.isEnabled = false
    playShuffledButton.isEnabled = false
    suggestionsButton?.isEnabled = false
  }
}
