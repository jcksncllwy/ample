//
//  SongSounds.swift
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

// MARK: - SongSounds

/// How every song sounds: one small vector per song. Similar songs have similar vectors.
struct SongSounds: Sendable {
  enum Problem: Error {
    /// Something else has answered, for example the login page of a WiFi
    case notTheService
    /// Made for another version of Ample
    case otherVersion
    /// From the service, but it makes no sense
    case broken
  }

  private struct Version: Decodable {
    let version: Int
  }

  private struct Answer: Decodable {
    let set: String
    let at: String?
    let model: String?
    let dims: Int
    let limits: VibeLimits
    let ids: [String]
    let vectors: Data
  }

  static let version = 1

  /// Vectors of different sets can't be compared
  let set: String
  /// When the service made them. Only for display, like the model.
  let date: Date?
  let model: String?
  let limits: VibeLimits
  private let dims: Int
  private let bytes: Data
  private let positions: [String: Int]

  /// Songs with a vector, also those that are not in the library anymore
  var count: Int { positions.count }

  /// Takes some time: not on the main thread
  init(answer data: Data) throws {
    let decoder = JSONDecoder()
    guard let version = try? decoder.decode(Version.self, from: data).version
    else { throw Problem.notTheService }
    guard version == Self.version else { throw Problem.otherVersion }
    guard let answer = try? decoder.decode(Answer.self, from: data), answer.dims > 0,
          !answer.ids.isEmpty else { throw Problem.broken }
    let (length, isOverflow) = answer.ids.count.multipliedReportingOverflow(by: answer.dims)
    guard !isOverflow, answer.vectors.count == length else { throw Problem.broken }
    var positions = [String: Int](minimumCapacity: answer.ids.count)
    for (position, id) in answer.ids.enumerated() { positions[id] = position }
    // each ID once, or it is not clear which vector belongs to it
    guard positions.count == answer.ids.count else { throw Problem.broken }
    self.set = answer.set
    self.date = SuggestionPool.parseDate(answer.at)
    self.model = answer.model
    self.limits = answer.limits
    self.dims = answer.dims
    self.bytes = answer.vectors
    self.positions = positions
  }

  func contains(_ id: String) -> Bool { positions[id] != nil }

  /// Divided by its length, so that the dot product of two vectors is their similarity.
  /// Nil if nobody has listened to the song yet.
  func getVector(of id: String) -> [Double]? {
    guard let position = positions[id] else { return nil }
    let start = bytes.startIndex + position * dims
    let vector = bytes[start ..< start + dims].map { Double(Int8(bitPattern: $0)) }
    let length = VibeSteering.dot(vector, vector).squareRoot()
    return length > 0 ? vector.map { $0 / length } : nil
  }
}
