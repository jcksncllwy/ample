//
//  AlbumCollectionCell.swift
//  Amperfy
//
//  Created by Maximilian Bauer on 21.01.22.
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
import UIKit

class AlbumCollectionCell: BasicCollectionCell {
  @IBOutlet
  weak var titleLabel: UILabel!
  @IBOutlet
  weak var subtitleLabel: UILabel!
  @IBOutlet
  weak var entityImage: EntityImageView!
  @IBOutlet
  weak var artworkImageWidthConstraint: NSLayoutConstraint!
  @IBOutlet
  weak var textStackView: UIStackView!

  private var textStackHeightConstraint: NSLayoutConstraint?

  static let maxWidth: CGFloat = 250.0
  /// The short labels below the artwork stop growing beyond this text size
  static let maxContentSizeCategory: UIContentSizeCategory = .extraExtraExtraLarge

  private static let textSpacing: CGFloat = 1.0

  /// Height below the artwork that a layout reserves for the labels
  /// - Parameter padding: room above and below the artwork
  static func labelAreaHeight(for traits: UITraitCollection, padding: CGFloat = 9.0) -> CGFloat {
    textHeight(for: traits) + padding
  }

  /// Height of the title and subtitle
  private static func textHeight(for traits: UITraitCollection) -> CGFloat {
    #if targetEnvironment(macCatalyst)
      TextScaling.scaledValue(38.0, compatibleWith: traits, maximum: maxContentSizeCategory)
    #else
      // the styles of the xib
      let styles: [UIFont.TextStyle] = traits.horizontalSizeClass == .regular
        ? [.body, .subheadline] : [.callout, .footnote]
      return textHeight(of: styles, spacing: textSpacing, for: traits)
    #endif
  }

  /// Height of one line each. The fonts are asked, because a line can be much higher than the text
  /// size, depending on the version of iOS and the languages of the user.
  static func textHeight(
    of styles: [UIFont.TextStyle],
    spacing: CGFloat,
    for traits: UITraitCollection
  )
    -> CGFloat {
    let wanted = traits.preferredContentSizeCategory
    let size = wanted > maxContentSizeCategory ? maxContentSizeCategory : wanted
    let sizeTraits = UITraitCollection(preferredContentSizeCategory: size)
    return styles.reduce(spacing * CGFloat(styles.count - 1)) {
      $0 + UIFont.preferredFont(forTextStyle: $1, compatibleWith: sizeTraits).lineHeight
        .rounded(.up)
    }
  }

  override func awakeFromNib() {
    super.awakeFromNib()
    // This must be called in Main thread
    MainActor.assumeIsolated {
      maximumContentSizeCategory = Self.maxContentSizeCategory
      #if !targetEnvironment(macCatalyst)
        textStackView.spacing = Self.textSpacing
      #endif
      let heightConstraint = textStackView.heightAnchor
        .constraint(equalToConstant: Self.textHeight(for: traitCollection))
      heightConstraint.isActive = true
      textStackHeightConstraint = heightConstraint
    }
  }

  private var container: PlayableContainable?
  private var rootView: UICollectionViewController?
  private var rootFlowLayout: UICollectionViewDelegateFlowLayout?
  private var itemWidth: CGFloat?

  func display(
    container: PlayableContainable,
    rootView: UICollectionViewController,
    itemWidth: CGFloat,
    initialIndexPath: IndexPath
  ) {
    self.itemWidth = itemWidth
    rootFlowLayout = nil
    apply(
      container: container,
      rootView: rootView,
      initialIndexPath: initialIndexPath
    )
  }

  func display(
    container: PlayableContainable,
    rootView: UICollectionViewController,
    rootFlowLayout: UICollectionViewDelegateFlowLayout,
    initialIndexPath: IndexPath
  ) {
    self.rootFlowLayout = rootFlowLayout
    itemWidth = nil
    apply(
      container: container,
      rootView: rootView,
      initialIndexPath: initialIndexPath
    )
  }

  private func apply(
    container: PlayableContainable,
    rootView: UICollectionViewController,
    initialIndexPath: IndexPath
  ) {
    self.container = container
    self.rootView = rootView
    titleLabel.text = container.name
    subtitleLabel.text = container.subtitle
    entityImage.display(
      theme: appDelegate.storage.settings.accounts.getSetting(container.account?.info).read
        .themePreference,
      container: container,
      cornerRadius: .big
    )
    updateArtworkImageConstraint(indexPath: initialIndexPath)
    layoutIfNeeded()
  }

  override func layoutSubviews() {
    if let indexPath = rootView?.collectionView.indexPath(for: self) {
      updateArtworkImageConstraint(indexPath: indexPath)
    }
    textStackHeightConstraint?.constant = Self.textHeight(for: traitCollection)
    super.layoutSubviews()
  }

  func updateArtworkImageConstraint(indexPath: IndexPath) {
    guard let rootView else { return }
    if let rootFlowLayout = rootFlowLayout,
       let itemSize = rootFlowLayout.collectionView?(
         rootView.collectionView,
         layout: rootView.collectionView.collectionViewLayout,
         sizeForItemAt: indexPath
       ) {
      let newImageWidth = min(itemSize.width, itemSize.height)
      artworkImageWidthConstraint.constant = newImageWidth
    } else if let itemWidth {
      artworkImageWidthConstraint.constant = itemWidth
    }
  }
}
