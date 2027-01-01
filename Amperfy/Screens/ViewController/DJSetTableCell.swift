//
//  DJSetTableCell.swift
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

// MARK: - DJSetProgressView

/// How far along a set is. Follows it while it plays.
final class DJSetProgressView: UIStackView {
  private let bar = UIProgressView(progressViewStyle: .default)
  private let label = UILabel()
  private var song: Song?
  /// The label or its row reads it out
  private(set) var text = ""
  var onChanged: (() -> ())?

  init(textStyle: UIFont.TextStyle) {
    super.init(frame: .zero)
    axis = .horizontal
    alignment = .center
    spacing = 8
    label.font = .preferredFont(forTextStyle: textStyle)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.setContentCompressionResistancePriority(.required, for: .horizontal)
    addArrangedSubview(bar)
    addArrangedSubview(label)
    let width = bar.widthAnchor.constraint(equalToConstant: 72)
    width.priority = .defaultHigh
    width.isActive = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(refresh), name: .djSetPlacesChanged, object: nil
    )
  }

  @available(*, unavailable)
  required init(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func display(_ song: Song, tint: UIColor) {
    self.song = song
    bar.progressTintColor = tint
    refresh()
  }

  @objc
  private func refresh() {
    guard let song else { return }
    let place = AmperKit.shared.djSets.places.getPlace(of: song)
    if let place, place.isStarted {
      bar.isHidden = false
      bar.progress = Float(place.progress)
      text = "\(Self.getText(ofSeconds: place.remaining)) left"
    } else {
      bar.isHidden = true
      let length = Self.getText(ofSeconds: song.duration)
      text = place?.isFinished ?? false ? "\(length) \(CommonString.oneMiddleDot) Played" : length
    }
    label.text = text
    onChanged?()
  }

  static func getText(ofSeconds seconds: Int) -> String {
    seconds < 60 ? "1m" : seconds.asDurationShortString
  }
}

// MARK: - DJSetDownloadButton

/// Shows whether a set is on the phone, and loads it. The place for it is always the same.
final class DJSetDownloadButton: UIButton {
  private var song: Song?
  /// Looks now and then whether the download is over
  private var watch: Task<(), Never>?
  /// The download exists some moments after the tap
  private var tapTime: Date?
  var onChanged: (() -> ())?

  private var currentState: DJSetDownloadState {
    guard let song else { return .none }
    let state = song.downloadState
    if state == .none, let tapTime, tapTime.timeIntervalSinceNow > -5 { return .loading }
    return state
  }

  /// For VoiceOver
  var text: String? {
    switch currentState {
    case .none: nil
    case .loading: "Downloading"
    case .failed: "Download failed"
    case .stored: "Downloaded"
    }
  }

  var isDownloadPossible: Bool { isEnabled }

  init() {
    super.init(frame: .zero)
    addAction(UIAction { [weak self] _ in self?.download() }, for: .touchUpInside)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refresh), name: .downloadFinishedSuccess, object: nil
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func display(_ song: Song) {
    if self.song != song { tapTime = nil }
    self.song = song
    refresh()
  }

  func download() {
    guard isEnabled, let song, let info = song.account?.info else { return }
    let limit = appDelegate.storage.settings.user.cacheLimit
    guard limit == 0 || CacheFileManager.shared.completePlayableCacheSize <= limit else {
      // without that, the tap would do nothing at all
      appDelegate.showMessage("The cache is full. Its size is in the settings.")
      return
    }
    tapTime = Date()
    appDelegate.getMeta(info).playableDownloadManager.download(object: song)
    refresh()
  }

  @objc
  private func refresh() {
    let state = currentState
    var config = UIButton.Configuration.plain()
    config.contentInsets = .zero
    config.preferredSymbolConfigurationForImage = .init(textStyle: .title3)
    config.showsActivityIndicator = state == .loading
    config.baseForegroundColor = state == .stored ? .secondaryLabel : .tintColor
    config.image = switch state {
    case .loading, .none: .download
    case .failed: UIImage(systemName: "exclamationmark.arrow.circlepath")
    case .stored: UIImage(systemName: "checkmark.circle.fill")
    }
    configuration = config
    isEnabled = (state == .none || state == .failed) && appDelegate.storage.settings.user
      .isOnlineMode
    // a failure is not announced
    if state == .loading, watch == nil {
      watch = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          guard let self, !Task.isCancelled else { return }
          if currentState != .loading { refresh() }
          if window == nil { break }
        }
        self?.watch = nil
      }
    } else if state != .loading {
      watch?.cancel()
      watch = nil
    }
    onChanged?()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil { refresh() }
  }
}

// MARK: - DJSetTableCell

final class DJSetTableCell: UITableViewCell {
  private static let artworkSize: CGFloat = 72
  static let textInset: CGFloat = 20 + artworkSize + 12

  private let artwork = LibraryEntityImage(frame: .zero)
  private let titleLabel = UILabel()
  private let artistLabel = UILabel()
  private let progress = DJSetProgressView(textStyle: .footnote)
  private let heart = UIImageView(image: .heartFill)
  private let download = DJSetDownloadButton()
  private let button = UIButton(type: .system)
  private var song: Song?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    titleLabel.font = .preferredFont(forTextStyle: .body)
    titleLabel.numberOfLines = 2
    artistLabel.font = .preferredFont(forTextStyle: .subheadline)
    artistLabel.textColor = .secondaryLabel
    for label in [titleLabel, artistLabel] { label.adjustsFontForContentSizeCategory = true }
    heart.tintColor = .systemRed
    heart.contentMode = .scaleAspectFit
    heart.preferredSymbolConfiguration = .init(textStyle: .caption1)
    heart.setContentHuggingPriority(.required, for: .horizontal)
    var config = UIButton.Configuration.plain()
    config.image = .ellipsis
    config.baseForegroundColor = .label
    button.configuration = config
    button.showsMenuAsPrimaryAction = true
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)

    let info = UIStackView(arrangedSubviews: [progress, heart, UIView()])
    info.spacing = 8
    info.alignment = .center
    let labels = UIStackView(arrangedSubviews: [titleLabel, artistLabel, info])
    labels.axis = .vertical
    labels.spacing = 2
    labels.setCustomSpacing(5, after: artistLabel)
    let row = UIStackView(arrangedSubviews: [artwork, labels, download, button])
    row.spacing = 12
    row.setCustomSpacing(0, after: labels)
    row.setCustomSpacing(0, after: download)
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      artwork.widthAnchor.constraint(equalToConstant: Self.artworkSize),
      artwork.heightAnchor.constraint(equalToConstant: Self.artworkSize),
      heart.widthAnchor.constraint(equalToConstant: 14),
      heart.heightAnchor.constraint(equalToConstant: 14),
      download.widthAnchor.constraint(equalToConstant: 44),
      download.heightAnchor.constraint(equalToConstant: 44),
      button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
    ])
    progress.onChanged = { [weak self] in self?.refreshAccessibility() }
    isAccessibilityElement = true
    accessibilityTraits = .button
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshIcons), name: .songFavoriteChanged, object: nil
    )
    download.onChanged = { [weak self] in self?.refreshAccessibility() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func display(_ song: Song, on rootView: UIViewController) {
    self.song = song
    titleLabel.text = song.title
    artistLabel.text = Self.getSubtitle(of: song)
    artwork.displayAndUpdate(entity: song)
    progress.display(
      song,
      tint: appDelegate.storage.settings.accounts.getSetting(song.account?.info).read
        .themePreference.asColor
    )
    button.menu = UIMenu.lazyMenu {
      EntityPreviewActionBuilder(
        container: song, on: rootView, playContextCb: { PlayContext(containable: song) }
      ).createMenuActions()
    }
    refreshIcons()
  }

  /// The event is the album. A set without one is an album of its own.
  static func getSubtitle(of song: Song) -> String {
    let event = song.album?.name ?? ""
    return [song.creatorName, event == song.title || event == song.creatorName ? "" : event]
      .filter { !$0.isEmpty }.joined(separator: " \(CommonString.oneMiddleDot) ")
  }

  @objc
  private func refreshIcons() {
    guard let song else { return }
    heart.isHidden = !song.isFavorite
    download.display(song)
    refreshAccessibility()
  }

  private func refreshAccessibility() {
    accessibilityLabel = [
      titleLabel.text, artistLabel.text, progress.text,
      heart.isHidden ? nil : "Favorite", download.text,
    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    accessibilityCustomActions = download.isDownloadPossible ? [
      UIAccessibilityCustomAction(name: "Download") { [weak self] _ in
        self?.download.download()
        return true
      },
    ] : nil
  }
}
