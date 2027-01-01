//
//  DJSetCollectionCell.swift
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

/// A set on Home: like an album, and how far along it is
final class DJSetCollectionCell: UICollectionViewCell {
  private let artwork = EntityImageView(frame: .zero)
  private let titleLabel = UILabel()
  private let artistLabel = UILabel()
  private let progress = DJSetProgressView(textStyle: .footnote)
  private static let textInset: CGFloat = 6.0
  private static let textSpacing: CGFloat = 1.0

  /// Height below the artwork
  static func labelAreaHeight(for traits: UITraitCollection) -> CGFloat {
    textInset + AlbumCollectionCell.textHeight(
      of: [.subheadline, .footnote, .footnote], spacing: textSpacing, for: traits
    )
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    maximumContentSizeCategory = AlbumCollectionCell.maxContentSizeCategory
    titleLabel.font = .preferredFont(forTextStyle: .subheadline)
    artistLabel.font = .preferredFont(forTextStyle: .footnote)
    artistLabel.textColor = .secondaryLabel
    for label in [titleLabel, artistLabel] { label.adjustsFontForContentSizeCategory = true }
    let labels = UIStackView(arrangedSubviews: [titleLabel, artistLabel, progress])
    labels.axis = .vertical
    labels.alignment = .leading
    labels.spacing = Self.textSpacing
    for view in [artwork, labels] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    NSLayoutConstraint.activate([
      artwork.topAnchor.constraint(equalTo: contentView.topAnchor),
      artwork.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      artwork.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      artwork.heightAnchor.constraint(equalTo: artwork.widthAnchor),
      labels.topAnchor.constraint(equalTo: artwork.bottomAnchor, constant: Self.textInset),
      labels.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      labels.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
    ])
    progress.onChanged = { [weak self] in
      guard let self else { return }
      accessibilityLabel = [titleLabel.text, artistLabel.text, progress.text]
        .compactMap { $0 }.joined(separator: ", ")
    }
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func display(_ song: Song) {
    titleLabel.text = song.title
    artistLabel.text = song.creatorName
    let theme = AmperKit.shared.settings.accounts.getSetting(song.account?.info).read
      .themePreference
    artwork.display(theme: theme, container: song, cornerRadius: .big)
    progress.display(song, tint: theme.asColor)
  }
}
