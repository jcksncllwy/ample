//
//  SuggestionReasonVC.swift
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

extension AppDelegate {
  /// Nothing to show if the song is no suggestion of the service (anymore)
  func showSuggestionReason(of song: Song) {
    guard let entry = player.suggestions?.getPoolSong(of: song) else { return }
    showSuggestionReason(entry: entry, song: song)
  }

  func showSuggestionReason(entry: PoolSong, song: Song?) {
    var host = Self.visiblePopupPlayer ?? Self.topViewController()
    while let next = host?.presentedViewController { host = next }
    host?.present(SuggestionReasonVC(entry: entry, song: song), animated: true)
  }

  /// The library shows "Suggested" as soon as there is a service
  func addSuggestedToLibrary(_ info: AccountInfo) {
    let account = storage.main.library.getAccount(info: info)
    guard player.suggestions?.isPoolChosen(for: account) ?? false,
          !storage.settings.accounts.getSetting(info).read.isSuggestedAddedToLibrary
    else { return }
    storage.settings.accounts.updateSetting(info) {
      $0.isSuggestedAddedToLibrary = true
      $0.libraryDisplaySettings = $0.libraryDisplaySettings.adding(.suggested)
    }
    NotificationCenter.default.post(name: .LibraryItemsChanged, object: nil, userInfo: nil)
  }
}

// MARK: - SuggestionReasonButton

/// The reason in the player. Opens the details if there are any.
final class SuggestionReasonButton: UIButton {
  private let chevron = UIImageView(image: UIImage(
    systemName: "chevron.right",
    withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
  )?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal))

  override init(frame: CGRect) {
    super.init(frame: frame)
    chevron.translatesAutoresizingMaskIntoConstraints = false
    addSubview(chevron)
    NSLayoutConstraint.activate([
      chevron.trailingAnchor.constraint(equalTo: trailingAnchor),
      chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func show(_ text: String, hasDetails: Bool) {
    var config = UIButton.Configuration.plain()
    config.contentInsets = .zero
    config.baseForegroundColor = .label
    config.titleLineBreakMode = .byTruncatingTail
    config.imagePadding = 6
    let symbols = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
    config.attributedTitle = AttributedString(text, attributes: AttributeContainer([
      .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
    ]))
    config.image = UIImage.suggestions.withConfiguration(symbols)
    // a long reason is cut off, but not the chevron
    config.contentInsets.trailing = hasDetails ? 14 : 0
    chevron.isHidden = !hasDetails
    configuration = config
    isUserInteractionEnabled = hasDetails
    accessibilityLabel = text
    accessibilityHint = hasDetails ? "Shows why this song is suggested" : nil
    accessibilityTraits = hasDetails ? .button : .staticText
  }

  /// There is little space for the button, but a finger needs some
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let missing = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -8, dy: -missing).contains(point)
  }
}

// MARK: - SuggestionReasonVC

/// Why a song is suggested, how far it has come, and what can be done with it
final class SuggestionReasonVC: UIViewController {
  private let entry: PoolSong
  private let song: Song?
  private let stackView = UIStackView()

  init(entry: PoolSong, song: Song?) {
    self.entry = entry
    self.song = song
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    stackView.axis = .vertical
    stackView.spacing = 14
    stackView.translatesAutoresizingMaskIntoConstraints = false
    // with very large text it doesn't fit on the screen
    let scrollView = UIScrollView()
    scrollView.alwaysBounceVertical = false
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scrollView)
    scrollView.addSubview(stackView)
    let margin: CGFloat = 24
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stackView.topAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 30
      ),
      stackView.bottomAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16
      ),
      stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
      stackView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margin),
    ])

    stackView.addArrangedSubview(createHeader())
    stackView.addArrangedSubview(createReason())
    if entry.listensToKeep > 0 {
      stackView.addArrangedSubview(createMeter(
        text: entry.listensToKeep == 1 ? "Kept after one full listen" :
          "Full listens. Kept after \(entry.listensToKeep)",
        count: entry.listens, total: entry.listensToKeep, color: .systemBlue
      ))
    }
    if entry.skipDaysToReject > 0 {
      let days = entry.skipDaysToReject
      stackView.addArrangedSubview(createMeter(
        text: "Skips. Leaves after \(days) day\(days == 1 ? "" : "s") with one",
        count: entry.skipDays, total: days, color: .systemRed
      ))
    }
    stackView.addArrangedSubview(createButtons())

    sheetPresentationController?.prefersGrabberVisible = true
    sheetPresentationController?.detents = [.custom { [weak self] context in
      guard let self else { return nil }
      let width = view.bounds.width - 2 * margin
      let height = stackView.systemLayoutSizeFitting(
        CGSize(width: width, height: 0),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
      return min(height + 46, context.maximumDetentValue)
    }]
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // the width is only known now
    sheetPresentationController?.invalidateDetents()
  }

  private func createLabel(_ text: String, style: UIFont.TextStyle, color: UIColor = .label)
    -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = .preferredFont(forTextStyle: style)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = color
    label.numberOfLines = 0
    return label
  }

  private func createHeader() -> UIView {
    let artwork = LibraryEntityImage(frame: .zero)
    if let song {
      artwork.displayAndUpdate(entity: song)
    } else {
      artwork.display(artworkType: .song)
    }
    let title = createLabel(entry.title, style: .headline)
    title.numberOfLines = 2
    title.accessibilityTraits.insert(.header)
    let artist = createLabel(entry.artist, style: .subheadline, color: .secondaryLabel)
    artist.numberOfLines = 1
    let labels = UIStackView(arrangedSubviews: [title, artist])
    labels.axis = .vertical
    let header = UIStackView(arrangedSubviews: [artwork, labels])
    header.spacing = 12
    header.alignment = .center
    NSLayoutConstraint.activate([
      artwork.widthAnchor.constraint(equalToConstant: 56),
      artwork.heightAnchor.constraint(equalToConstant: 56),
    ])
    return header
  }

  private func createReason() -> UIView {
    let reason = entry.reason.map { "Suggested \($0.prefix(1).lowercased())\($0.dropFirst())." }
      ?? "Suggested."
    var text = reason
    if let added = entry.added {
      let calendar = Calendar.current
      let days = calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: added), to: calendar.startOfDay(for: Date())
      ).day ?? 0
      text += days > 0 ? " Here for \(days) day\(days == 1 ? "" : "s")." : " New today."
    }
    if song == nil { text += " The library doesn’t have it yet." }
    let label = createLabel(text, style: .subheadline)
    let attributed = NSMutableAttributedString(string: text)
    let descriptor = label.font.fontDescriptor.withSymbolicTraits(.traitBold)
    for artist in entry.behind {
      let range = (reason as NSString).range(of: artist)
      guard range.location != NSNotFound, let descriptor else { continue }
      attributed.addAttribute(
        .font, value: UIFont(descriptor: descriptor, size: 0), range: range
      )
    }
    label.attributedText = attributed
    return label
  }

  private func createMeter(text: String, count: Int, total: Int, color: UIColor) -> UIView {
    let row = UIStackView(arrangedSubviews: [createLabel(text, style: .subheadline)])
    row.spacing = 8
    row.alignment = .center
    for index in 0 ..< min(total, 8) {
      let mark = UIView()
      mark.backgroundColor = index < count ? color : .systemGray4
      mark.layer.cornerRadius = 3.5
      NSLayoutConstraint.activate([
        mark.widthAnchor.constraint(equalToConstant: 20),
        mark.heightAnchor.constraint(equalToConstant: 7),
      ])
      row.addArrangedSubview(mark)
    }
    row.isAccessibilityElement = true
    row.accessibilityLabel = text
    row.accessibilityValue = "\(count) of \(total)"

    let line = UIView()
    line.backgroundColor = .separator
    line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
    let result = UIStackView(arrangedSubviews: [line, row])
    result.axis = .vertical
    result.spacing = 12
    return result
  }

  private func createButtons() -> UIView {
    func create(
      _ title: String,
      config: UIButton.Configuration,
      action: @escaping (AppDelegate, Song) -> ()
    )
      -> UIButton {
      var config = config
      config.title = title
      config.cornerStyle = .capsule
      config.buttonSize = .large
      let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
        guard let self, let song else { return }
        let appDelegate = appDelegate
        // the message needs a place that stays
        dismiss(animated: true) { action(appDelegate, song) }
      })
      button.isEnabled = song != nil
      return button
    }
    var primary = UIButton.Configuration.filled()
    primary.baseBackgroundColor = .systemBlue
    primary.baseForegroundColor = .white
    let buttons = UIStackView(arrangedSubviews: [
      create("Not for Me", config: .gray()) { $0.rejectSuggestion($1) },
      create("Keep", config: primary) { $0.keepSuggestion($1) },
    ])
    buttons.spacing = 10
    buttons.distribution = .fillEqually
    return buttons
  }
}
