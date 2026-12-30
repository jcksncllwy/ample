//
//  ListeningReports.swift
//  AmperfyKit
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

import Foundation

// MARK: - ListeningServiceError

enum ListeningServiceError: Error {
  /// The service answered with another status than 200
  case refused(status: Int)
  /// Something answered that is not the service, for example the login page of a WiFi
  case notTheService
}

// MARK: - ListeningService

/// The one address that listening data goes to
struct ListeningService {
  typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  /// Follows no redirects: they would take the data to another address
  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest
    ) async
      -> URLRequest? { nil }
  }

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 60
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
  }()

  static let load: Load = { try await session.data(for: $0) }

  let baseURL: URL
  let load: Load

  /// Nil if the text can't be an address
  static func getURL(from address: String) -> URL? {
    var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "http://" + text }
    while text.hasSuffix("/") { text.removeLast() }
    guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
          let host = url.host(), !host.isEmpty, url.query == nil, url.fragment == nil
    else { return nil }
    return url
  }

  /// Every answer that counts is a JSON object
  func request(_ path: String, body: Data? = nil) async throws -> Data {
    var request = URLRequest(url: baseURL.appendingPathComponent(path))
    request.timeoutInterval = 30
    if let body {
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue("1", forHTTPHeaderField: "X-Wishlist")
    }
    let (data, response) = try await load(request)
    guard let status = (response as? HTTPURLResponse)?.statusCode
    else { throw ListeningServiceError.notTheService }
    guard status == 200 else { throw ListeningServiceError.refused(status: status) }
    guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    else { throw ListeningServiceError.notTheService }
    return data
  }
}

// MARK: - ListeningReports

/// Records the events of one account and hands them over to the service
@MainActor
public final class ListeningReports {
  /// What stands in the way
  public enum Problem: String, Codable, Sendable {
    /// Out of reach or broken
    case unreachable
    /// It answers, but not to this address, or it is something else
    case addressNotAccepted
    /// The service can't read what Ample sends
    case notUnderstood
  }

  public struct Status: Codable, Equatable, Sendable {
    /// The last good answer, also of a mere check of the address
    public fileprivate(set) var lastSuccess: Date?
    /// The last time events arrived
    public fileprivate(set) var lastArrival: Date?
    public fileprivate(set) var problem: Problem?
    /// Events the service will never take
    public fileprivate(set) var refusedCount = 0
    public fileprivate(set) var lastRefusal: String?
    fileprivate var notBefore: Date?
  }

  private struct Answer: Decodable {
    struct Refusal: Decodable {
      let why: String?
    }

    let stored: Int
    let repeated: Int
    let refused: [Refusal]
  }

  static let maxCount = 500
  static let maxBytes = 900_000
  static let retryDelays: [TimeInterval] = [60, 5 * 60, 30 * 60, 60 * 60]
  static let notUnderstoodDelay: TimeInterval = 24 * 60 * 60
  /// A like and the end of its song often come together
  static let collectDelay: TimeInterval = 3

  private let store: ListeningEventStore
  private let statusFile: URL
  private let install: String
  private let appVersion: String
  private let clock: ListeningClock
  private let getAddressCB: () -> String
  private let isOnlineCB: () -> Bool
  private let load: ListeningService.Load
  /// After events were accepted
  var onAccepted: (() -> ())?
  var onAddressChanged: (() -> ())?

  public private(set) var status = Status() {
    didSet {
      guard status != oldValue else { return }
      try? FileManager.default.createDirectory(
        at: statusFile.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      try? JSONEncoder().encode(status).write(to: statusFile, options: .atomic)
      notifyChange()
    }
  }

  private var failureCount = 0
  private var batchLimit = ListeningReports.maxCount
  private var waitTask: Task<(), Never>?
  private var sendTask: Task<(), Never>?
  private var isDeleted = false

  init(
    folder: URL,
    install: String,
    appVersion: String,
    clock: ListeningClock,
    getAddressCB: @escaping () -> String,
    isOnlineCB: @escaping () -> Bool,
    load: @escaping ListeningService.Load
  ) {
    self.store = ListeningEventStore(folder: folder)
    self.statusFile = folder.appendingPathComponent("status.json")
    self.install = install
    self.appVersion = appVersion
    self.clock = clock
    self.getAddressCB = getAddressCB
    self.isOnlineCB = isOnlineCB
    self.load = load
    if let data = try? Data(contentsOf: statusFile),
       let status = try? JSONDecoder().decode(Status.self, from: data) {
      self.status = status
    }
  }

  // MARK: Recording

  /// Without an address, nothing is saved
  public var isOn: Bool { !isDeleted && service != nil }
  public var waitingCount: Int { store.count }

  var service: ListeningService? {
    ListeningService.getURL(from: getAddressCB()).map { ListeningService(baseURL: $0, load: load) }
  }

  func record(_ event: ListeningEvent) {
    guard isOn else { return }
    store.append(event)
    notifyChange()
    sendSoon()
  }

  func save(_ drafts: ListeningEventStore.Drafts) {
    guard isOn || drafts == ListeningEventStore.Drafts() else { return }
    store.save(drafts)
  }

  func delete() {
    isDeleted = true
    waitTask?.cancel()
    store.deleteAll()
  }

  // MARK: Sending

  private func sendSoon() {
    guard waitTask == nil, sendTask == nil else { return }
    wait(Self.collectDelay)
  }

  private func wait(_ delay: TimeInterval) {
    waitTask?.cancel()
    waitTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard let self, !Task.isCancelled else { return }
      waitTask = nil
      send()
    }
  }

  /// At once, whatever failed before: the app was opened or the network is back
  func sendNow() {
    waitTask?.cancel()
    waitTask = nil
    failureCount = 0
    send()
  }

  public func didAddressChange() {
    status = Status()
    batchLimit = Self.maxCount
    onAddressChanged?()
    sendNow()
    check()
  }

  func waitUntilSent() async {
    await sendTask?.value
  }

  private func send() {
    guard sendTask == nil, isOn, isOnlineCB(), !store.isEmpty,
          status.notBefore ?? .distantPast <= clock.now() else { return }
    sendTask = Task { [weak self] in
      await self?.sendAll()
      guard let self else { return }
      sendTask = nil
      // recorded in the last moment
      if !store.isEmpty, waitTask == nil { sendSoon() }
    }
  }

  /// One request at a time, the oldest events first
  private func sendAll() async {
    var isAnyAccepted = false
    while isOn, isOnlineCB(), let service {
      let batch = store.getOldest(maxCount: batchLimit, maxBytes: Self.maxBytes)
      guard !batch.isEmpty else { break }
      do {
        let data = try await service.request("api/events", body: createBody(batch.map { $0.json }))
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data)
        else { throw ListeningServiceError.notTheService }
        guard !isDeleted else { return }
        store.remove(ids: Set(batch.map { $0.id }))
        isAnyAccepted = true
        failureCount = 0
        var newStatus = status
        newStatus.lastSuccess = clock.now()
        newStatus.lastArrival = newStatus.lastSuccess
        newStatus.problem = nil
        newStatus.notBefore = nil
        newStatus.refusedCount += answer.refused.count
        newStatus.lastRefusal = answer.refused.last?.why ?? status.lastRefusal
        status = newStatus
        notifyChange()
      } catch {
        if case ListeningServiceError.refused(status: 413) = error, batch.count > 1 {
          batchLimit = batch.count / 2
          continue
        }
        didFail(error)
        break
      }
    }
    if isAnyAccepted { onAccepted?() }
  }

  private func didFail(_ error: Error) {
    var newStatus = status
    newStatus.problem = Self.getProblem(error)
    if newStatus.problem == .notUnderstood {
      newStatus.notBefore = clock.now().addingTimeInterval(Self.notUnderstoodDelay)
      status = newStatus
      wait(Self.notUnderstoodDelay)
      return
    }
    status = newStatus
    wait(Self.retryDelays[min(failureCount, Self.retryDelays.count - 1)])
    failureCount += 1
  }

  private static func getProblem(_ error: Error) -> Problem {
    switch error {
    case let ListeningServiceError.refused(status: status):
      switch status {
      case 403, 404: .addressNotAccepted
      case 400, 413: .notUnderstood
      default: .unreachable
      }
    case ListeningServiceError.notTheService: .addressNotAccepted
    default: .unreachable
    }
  }

  private func createBody(_ events: [Data]) -> Data {
    // The recorded lines go in as they are. Neither of the two texts needs escaping.
    var body = Data("{\"install\":\"\(install)\",\"app\":\"\(appVersion)\",\"events\":[".utf8)
    for (index, event) in events.enumerated() {
      if index > 0 { body.append(UInt8(ascii: ",")) }
      body.append(event)
    }
    body.append(Data("]}".utf8))
    return body
  }

  /// Without waiting events, only this tells whether the address is right
  public func check() {
    guard isOn, isOnlineCB(), store.isEmpty, let service else { return }
    let address = service.baseURL
    Task { [weak self] in
      let result: Problem?
      do {
        let answer = try JSONSerialization.jsonObject(with: await service.request("api/pool"))
        result = (answer as? [String: Any])?["songs"] == nil ? .addressNotAccepted : nil
      } catch {
        result = Self.getProblem(error)
      }
      guard let self, !isDeleted, self.service?.baseURL == address else { return }
      var newStatus = status
      newStatus.problem = result
      if result == nil { newStatus.lastSuccess = clock.now() }
      status = newStatus
    }
  }

  private func notifyChange() {
    NotificationCenter.default.post(name: .listeningReportsChanged, object: nil)
  }
}
