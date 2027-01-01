//
//  DJSetTracksVC.swift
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

// MARK: - DJSetTracksVC

/// The track list of a set. With times, a tap plays the set from there.
final class DJSetTracksVC: UITableViewController {
  private let song: Song
  private var tracks = [DJSetTrack]()
  private var timer: Timer?
  private var currentRow: Int?

  private var sets: DJSets { AmperKit.shared.djSets }

  init(song: Song) {
    self.song = song
    super.init(style: .plain)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  static func present(_ song: Song, on rootView: UIViewController) {
    let navigation = UINavigationController(rootViewController: DJSetTracksVC(song: song))
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    rootView.present(navigation, animated: true)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "Tracks"
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close,
      primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
    )
    tableView.register(DJSetTrackCell.self, forCellReuseIdentifier: DJSetTrackCell.typeName)
    Task { await load() }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.follow() }
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    timer?.invalidate()
  }

  private func load() async {
    guard let info = song.account?.info, let file = song.lyricsRelFilePath,
          let lyrics = try? await appDelegate.getMeta(info).librarySyncer
          .parseLyrics(relFilePath: file)
    else { return }
    tracks = DJSetTrack.getTracks(of: lyrics)
    currentRow = getCurrentRow()
    tableView.reloadData()
    if let currentRow {
      tableView.scrollToRow(
        at: IndexPath(row: currentRow, section: 0),
        at: .middle,
        animated: false
      )
    }
  }

  private func getCurrentRow() -> Int? {
    guard appDelegate.player.currentlyPlaying == song else { return nil }
    return DJSetTrack.getIndex(at: appDelegate.player.elapsedTime, in: tracks)
  }

  private func follow() {
    let row = getCurrentRow()
    guard row != currentRow else { return }
    let changed = [currentRow, row].compactMap { $0 }.map { IndexPath(row: $0, section: 0) }
    currentRow = row
    tableView.reconfigureRows(at: changed)
  }

  // MARK: Table

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    tracks.count
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
    -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(
      withIdentifier: DJSetTrackCell.typeName, for: indexPath
    ) as! DJSetTrackCell
    cell.display(
      tracks[indexPath.row],
      isCurrent: indexPath.row == currentRow,
      latestStart: tracks.last { $0.start != nil }?.start,
      tint: appDelegate.storage.settings.accounts.getSetting(song.account?.info).read
        .themePreference.asColor
    )
    return cell
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath)
    -> Bool { tracks[indexPath.row].start != nil }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard let start = tracks[indexPath.row].start else { return }
    sets.play(song, from: start)
  }
}

// MARK: - DJSetTrackCell

final class DJSetTrackCell: UITableViewCell {
  private let timeLabel = UILabel()
  private let titleLabel = UILabel()
  private lazy var timeWidth = timeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    let size = UIFont.preferredFont(
      forTextStyle: .subheadline,
      compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
    ).pointSize
    timeLabel.font = UIFontMetrics(forTextStyle: .subheadline)
      .scaledFont(for: .monospacedDigitSystemFont(ofSize: size, weight: .regular))
    titleLabel.font = .preferredFont(forTextStyle: .body)
    titleLabel.numberOfLines = 0
    for label in [timeLabel, titleLabel] { label.adjustsFontForContentSizeCategory = true }
    timeLabel.textAlignment = .right
    timeLabel.setContentHuggingPriority(.required, for: .horizontal)
    timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [timeLabel, titleLabel])
    row.spacing = 12
    row.alignment = .firstBaseline
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      timeWidth,
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
    ])
    isAccessibilityElement = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// - Parameter latestStart: has the widest text. All titles begin at the same place.
  func display(_ track: DJSetTrack, isCurrent: Bool, latestStart: Double?, tint: UIColor) {
    timeLabel.isHidden = track.start == nil
    let widest = latestStart.map { Int($0).asColonDurationString } ?? ""
    timeWidth
      .constant = ceil((widest as NSString).size(withAttributes: [.font: timeLabel.font!]).width)
    timeLabel.text = track.start.map { Int($0).asColonDurationString }
    timeLabel.textColor = isCurrent ? tint : .secondaryLabel
    titleLabel.text = track.title
    titleLabel.textColor = isCurrent ? tint : .label
    accessibilityLabel = [track.title, timeLabel.text].compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = track.start == nil ? .staticText : .button
    if isCurrent { accessibilityTraits.insert(.selected) }
  }
}
