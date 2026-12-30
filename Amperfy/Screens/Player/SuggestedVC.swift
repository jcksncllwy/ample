//
//  SuggestedVC.swift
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

// MARK: - SuggestedVC

/// What the service suggests, and what has left the suggestions lately
final class SuggestedVC: UITableViewController {
  private enum Segment: Int {
    case now
    case left
  }

  private let account: Account
  private var suggested = [(entry: PoolSong, song: Song?)]()
  private var left = [(entry: LeftSong, song: Song?)]()
  private let segmentedControl = UISegmentedControl(items: ["Now", "Left recently"])
  private let infoLabel = UILabel()

  private var segment: Segment { Segment(rawValue: segmentedControl.selectedSegmentIndex) ?? .now }

  init(account: Account) {
    self.account = account
    super.init(style: .plain)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var sceneTitle: String? { "Suggested" }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "Suggested"
    tableView.register(SuggestedCell.self, forCellReuseIdentifier: SuggestedCell.typeName)
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 68
    tableView.separatorInset = UIEdgeInsets(top: 0, left: 80, bottom: 0, right: 0)
    createHeader()
    NotificationCenter.default.addObserver(
      self, selector: #selector(reload), name: .suggestionsChanged, object: nil
    )
    // the favorites decide too whether a song is still suggested
    NotificationCenter.default.addObserver(
      self, selector: #selector(reload), name: .songFavoriteChanged, object: nil
    )
    reload()
  }

  override func viewIsAppearing(_ animated: Bool) {
    super.viewIsAppearing(animated)
    suggested = []
    appDelegate.player.suggestions?.refresh(for: account, isAppOpened: true)
    reload()
  }

  private func createHeader() {
    infoLabel.font = .preferredFont(forTextStyle: .subheadline)
    infoLabel.adjustsFontForContentSizeCategory = true
    infoLabel.textColor = .secondaryLabel
    infoLabel.numberOfLines = 0
    segmentedControl.selectedSegmentIndex = 0
    segmentedControl.addAction(
      UIAction { [weak self] _ in self?.reload() }, for: .valueChanged
    )
    let stackView = UIStackView(arrangedSubviews: [infoLabel, segmentedControl])
    stackView.axis = .vertical
    stackView.spacing = 10
    stackView.isLayoutMarginsRelativeArrangement = true
    stackView.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: 0, leading: 20, bottom: 10, trailing: 20
    )
    segmentedControl.heightAnchor.constraint(equalToConstant: 44).isActive = true
    tableView.tableHeaderView = stackView
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard let header = tableView.tableHeaderView else { return }
    let height = header.systemLayoutSizeFitting(
      CGSize(width: tableView.bounds.width, height: 0),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
    guard abs(header.frame.height - height) > 0.5 || header.frame.width != tableView.bounds.width
    else { return }
    header.frame.size = CGSize(width: tableView.bounds.width, height: height)
    tableView.tableHeaderView = header
  }

  @objc
  private func reload() {
    let suggestions = appDelegate.player.suggestions
    // The service sorts them anew after every event. Rows must not move under the finger: the ones
    // that are already here stay in their order until the screen is opened again.
    let places = Dictionary(
      suggested.enumerated().map { ($1.entry.key, $0) }, uniquingKeysWith: { first, _ in first }
    )
    suggested = (suggestions?.getPoolSongs(for: account) ?? []).enumerated()
      .sorted {
        (places[$0.element.entry.key] ?? .max, $0.offset) <
          (places[$1.element.entry.key] ?? .max, $1.offset)
      }
      .map { $0.element }
    left = suggestions?.getLeftSongs(for: account) ?? []
    let count = suggested.count
    infoLabel.text = segment == .left ? "Listed here for 30 days." :
      "\(count) song\(count == 1 ? "" : "s"). Like one to keep it."
    refreshEmptyState(
      isChosen: suggestions?.isPoolChosen(for: account) ?? false,
      isAnswered: suggestions?.isPoolAvailable(for: account) ?? false
    )
    tableView.reloadData()
    view.setNeedsLayout()
  }

  private func refreshEmptyState(isChosen: Bool, isAnswered: Bool) {
    guard segment == .now ? suggested.isEmpty : left.isEmpty else {
      tableView.backgroundView = nil
      return
    }
    var config = UIContentUnavailableConfiguration.empty()
    config.image = .suggestions
    config.text = "Nothing here"
    config.secondaryText = !isChosen ?
      "Enter the address of your service in the settings under Player & Stream." :
      !isAnswered ? "The service has not answered yet." :
      segment == .left ? "Songs that leave Suggested wait here for 30 days." :
      "New suggestions show up here by themselves."
    tableView.backgroundView = UIContentUnavailableView(configuration: config)
  }

  // MARK: Table

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    segment == .now ? suggested.count : left.count
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
    -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(
      withIdentifier: SuggestedCell.typeName, for: indexPath
    ) as! SuggestedCell
    switch segment {
    case .now:
      let (entry, song) = suggested[indexPath.row]
      cell.display(entry: entry, song: song) { [weak self] in
        self?.appDelegate.showSuggestionReason(entry: entry, song: song)
      }
    case .left:
      let (entry, song) = left[indexPath.row]
      cell.display(entry: entry, song: song) { [weak self] in
        guard let song else { return }
        self?.appDelegate.bringBackSuggestion(song)
      }
    }
    return cell
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath)
    -> Bool { segment == .now }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard segment == .now else { return }
    let (entry, song) = suggested[indexPath.row]
    appDelegate.showSuggestionReason(entry: entry, song: song)
  }
}

// MARK: - SuggestedCell

final class SuggestedCell: UITableViewCell {
  private let artwork = LibraryEntityImage(frame: .zero)
  private let titleLabel = UILabel()
  private let artistLabel = UILabel()
  private let reasonLabel = UILabel()
  private let button = UIButton(type: .system)
  private var onButton: (() -> ())?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    for (label, textStyle, color) in [
      (titleLabel, UIFont.TextStyle.body, UIColor.label),
      (artistLabel, .subheadline, .secondaryLabel),
      (reasonLabel, .footnote, .secondaryLabel),
    ] {
      label.font = .preferredFont(forTextStyle: textStyle)
      label.adjustsFontForContentSizeCategory = true
      label.textColor = color
    }
    button.addAction(UIAction { [weak self] _ in self?.onButton?() }, for: .touchUpInside)
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    let labels = UIStackView(arrangedSubviews: [titleLabel, artistLabel, reasonLabel])
    labels.axis = .vertical
    labels.isUserInteractionEnabled = false
    let row = UIStackView(arrangedSubviews: [artwork, labels, button])
    row.spacing = 10
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      artwork.widthAnchor.constraint(equalToConstant: 50),
      artwork.heightAnchor.constraint(equalToConstant: 50),
      button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 7),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func display(title: String, artist: String, song: Song?) {
    titleLabel.text = title
    artistLabel.text = artist
    if let song {
      artwork.displayAndUpdate(entity: song)
    } else {
      artwork.display(artworkType: .song)
    }
    button.isUserInteractionEnabled = true
    isAccessibilityElement = true
  }

  func display(entry: PoolSong, song: Song?, onButton: @escaping () -> ()) {
    display(title: entry.title, artist: entry.artist, song: song)
    self.onButton = onButton
    let reason = entry.reason ?? "Suggested"
    reasonLabel.attributedText = SuggestionMark.createText(reason, for: reasonLabel)
    var config = UIButton.Configuration.plain()
    config.image = .ellipsis
    config.baseForegroundColor = .label
    button.configuration = config
    accessibilityLabel = [entry.title, entry.artist, reason].joined(separator: ", ")
    accessibilityTraits = .button
    accessibilityHint = "Shows why this song is suggested"
    accessibilityCustomActions = nil
  }

  func display(entry: LeftSong, song: Song?, onButton: @escaping () -> ()) {
    display(title: entry.title, artist: entry.artist, song: song)
    self.onButton = onButton
    reasonLabel.attributedText = nil
    reasonLabel.text = entry.why
    var config = UIButton.Configuration.plain()
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 8)
    let canBringBack = entry.canBringBack && song != nil
    config.title = entry.isKept ? "Kept" : entry.canBringBack ? "Bring Back" : nil
    config.baseForegroundColor = canBringBack ? .systemBlue : .secondaryLabel
    button.configuration = config
    button.isUserInteractionEnabled = canBringBack
    accessibilityLabel = [entry.title, entry.artist, entry.why, entry.isKept ? "Kept" : nil]
      .compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = .staticText
    accessibilityHint = nil
    accessibilityCustomActions = canBringBack ? [
      UIAccessibilityCustomAction(name: "Bring Back") { [weak self] _ in
        self?.onButton?()
        return true
      },
    ] : nil
  }
}
