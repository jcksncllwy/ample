//
//  DJSetsVC.swift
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

// MARK: - DJSetsVC

/// All DJ sets and long mixes. Whatever the user is in the middle of comes first.
final class DJSetsVC: UITableViewController {
  private let account: Account
  private var started = [Song]()
  private var others = [Song]()

  private var sets: DJSets { AmperKit.shared.djSets }
  private var lists: [(title: String?, songs: [Song])] {
    [("Continue Listening", started), (started.isEmpty ? nil : "Recently Added", others)]
      .filter { !$0.1.isEmpty }
  }

  init(account: Account) {
    self.account = account
    super.init(style: .plain)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var sceneTitle: String? { "Sets" }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "Sets"
    tableView.register(DJSetTableCell.self, forCellReuseIdentifier: DJSetTableCell.typeName)
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 92
    tableView.sectionHeaderTopPadding = 8
    tableView.separatorInset = UIEdgeInsets(
      top: 0, left: DJSetTableCell.textInset, bottom: 0, right: 0
    )
    let refreshControl = UIRefreshControl()
    refreshControl.addAction(
      UIAction { [weak self] _ in self?.refreshFromServer() }, for: .valueChanged
    )
    self.refreshControl = refreshControl
    for name in [Notification.Name.djSetsChanged, .offlineModeChanged] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(reload), name: name, object: nil
      )
    }
    reload()
  }

  override func viewIsAppearing(_ animated: Bool) {
    super.viewIsAppearing(animated)
    extendSafeAreaToAccountForMiniPlayer()
    // what has been played since goes to the top now, not under the finger
    started = []
    others = []
    reload()
    Task { await sets.refresh(for: account.info) }
  }

  private func refreshFromServer() {
    Task {
      do {
        try await sets.refreshNow(for: account.info)
      } catch {
        appDelegate.eventLogger.report(topic: "Sets Sync", error: error)
      }
      refreshControl?.endRefreshing()
    }
  }

  /// Rows stay where they are while the user looks at them. New ones come in at their place.
  @objc
  private func reload() {
    let (started, others) = sets.getSets(
      for: account, onlyCached: appDelegate.storage.settings.user.isOfflineMode
    )
    let knownStarted = Set(self.started.map { $0.id })
    let knownOthers = Set(self.others.map { $0.id })
    if knownStarted.isEmpty, knownOthers.isEmpty {
      self.started = started
      self.others = others
    } else {
      let all = Dictionary((started + others).map { ($0.id, $0) }) { first, _ in first }
      self.started = self.started.compactMap { all[$0.id] } +
        started.filter { !knownStarted.contains($0.id) && !knownOthers.contains($0.id) }
      let startedIds = Set(self.started.map { $0.id })
      self.others = (started + others)
        .filter { !startedIds.contains($0.id) }
        .sorted { $0.addedDateForSorting > $1.addedDateForSorting }
    }
    refreshEmptyState()
    tableView.reloadData()
  }

  private func refreshEmptyState() {
    guard lists.isEmpty else {
      tableView.backgroundView = nil
      return
    }
    var config = UIContentUnavailableConfiguration.empty()
    config.image = .djSets
    config.text = "No Sets"
    config.secondaryText = appDelegate.storage.settings.user.isOfflineMode ?
      "Downloaded sets show up here." :
      "DJ sets and long mixes with the genre “\(DJSet.genreName)” show up here."
    tableView.backgroundView = UIContentUnavailableView(configuration: config)
  }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { lists.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    lists[section].songs.count
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
    -> String? { lists[section].title }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
    -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(
      withIdentifier: DJSetTableCell.typeName, for: indexPath
    ) as! DJSetTableCell
    cell.display(lists[indexPath.section].songs[indexPath.row], on: self)
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    sets.play(lists[indexPath.section].songs[indexPath.row])
  }

  override func tableView(
    _ tableView: UITableView,
    contextMenuConfigurationForRowAt indexPath: IndexPath,
    point: CGPoint
  )
    -> UIContextMenuConfiguration? {
    let song = lists[indexPath.section].songs[indexPath.row]
    return createEntityPreviewContextMenuConfiguration(
      for: song, at: indexPath, account: account,
      playContextCb: { PlayContext(containable: song) }
    )
  }
}

extension Song {
  fileprivate var addedDateForSorting: Date { addedDate ?? .distantPast }
}

extension AppDelegate {
  /// The library shows "Sets" as soon as there is one. Whoever hides it doesn't want it back.
  func refreshDJSets(_ info: AccountInfo) {
    Task {
      await AmperKit.shared.djSets.refresh(for: info)
      guard !storage.settings.accounts.getSetting(info).read.isDJSetsAddedToLibrary else { return }
      let account = storage.main.library.getAccount(info: info)
      guard !storage.main.library.getDJSets(for: account).isEmpty else { return }
      storage.settings.accounts.updateSetting(info) {
        $0.isDJSetsAddedToLibrary = true
        $0.libraryDisplaySettings = $0.libraryDisplaySettings.adding(.djSets)
      }
      NotificationCenter.default.post(name: .LibraryItemsChanged, object: nil, userInfo: nil)
    }
  }
}
