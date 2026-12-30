//
//  SuggestionPool.swift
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

// MARK: - SuggestionPool

/// The answer of the service: what it suggests, and what has left the suggestions recently
struct SuggestionPool: Decodable {
  let songs: [PoolSong]
  let left: [LeftSong]
  /// IDs of songs that belong in no plain shuffle
  let keepOut: Set<String>
  /// Taps on the heart by song ID
  let likes: [String: Int]

  private enum CodingKeys: String, CodingKey {
    case songs
    case left
    case keepOut = "keep_out"
    case likes
  }

  /// A song that can't be read is left out. The others still count.
  private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
      self.value = try? Value(from: decoder)
    }
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.songs = try container.decode([Lossy<PoolSong>].self, forKey: .songs)
      .compactMap { $0.value }
    self.left = try container.decodeIfPresent([Lossy<LeftSong>].self, forKey: .left)?
      .compactMap { $0.value } ?? []
    self.keepOut = try Set(container.decodeIfPresent([String].self, forKey: .keepOut) ?? [])
    self.likes = try container.decodeIfPresent([String: Int].self, forKey: .likes) ?? [:]
  }

  static func parseDate(_ text: String?) -> Date? {
    guard let text else { return nil }
    let formatter = ISO8601DateFormatter()
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions.insert(.withFractionalSeconds)
    return formatter.date(from: text)
  }
}

// MARK: - PoolSong

/// A suggested song, and how far it has come
public struct PoolSong: Decodable, Equatable, Sendable {
  public let key: String
  /// Nil as long as the service doesn't know it yet
  public let id: String?
  public let title: String
  public let artist: String
  public let album: String
  /// Ready to show
  public let reason: String?
  /// The favorite artists that led to it
  public let behind: [String]
  public let added: Date?
  let lastPlayed: Date?
  public let listens: Int
  public let listensToKeep: Int
  public let skipDays: Int
  public let skipDaysToReject: Int

  private enum CodingKeys: String, CodingKey {
    case key
    case id
    case title
    case artist
    case album
    case reason
    case behind
    case added
    case lastPlayed = "last_played"
    case listens
    case listensToKeep = "listens_to_keep"
    case skipDays = "skip_days"
    case skipDaysToReject = "skip_days_to_reject"
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.key = try container.decode(String.self, forKey: .key)
    self.id = try container.decodeIfPresent(String.self, forKey: .id)
    self.title = try container.decode(String.self, forKey: .title)
    self.artist = try container.decode(String.self, forKey: .artist)
    self.album = try container.decodeIfPresent(String.self, forKey: .album) ?? ""
    self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
    self.behind = try container.decodeIfPresent([String].self, forKey: .behind) ?? []
    self.added = try SuggestionPool
      .parseDate(container.decodeIfPresent(String.self, forKey: .added))
    self.lastPlayed = try SuggestionPool
      .parseDate(container.decodeIfPresent(String.self, forKey: .lastPlayed))
    self.listens = try container.decodeIfPresent(Int.self, forKey: .listens) ?? 0
    self.listensToKeep = try container.decodeIfPresent(Int.self, forKey: .listensToKeep) ?? 0
    self.skipDays = try container.decodeIfPresent(Int.self, forKey: .skipDays) ?? 0
    self.skipDaysToReject = try container
      .decodeIfPresent(Int.self, forKey: .skipDaysToReject) ?? 0
  }
}

// MARK: - LeftSong

/// A song that is no suggestion anymore
public struct LeftSong: Decodable, Equatable, Sendable {
  public let key: String
  let id: String?
  public let title: String
  public let artist: String
  let album: String
  let how: String
  /// Ready to show
  public let why: String
  public let canBringBack: Bool

  public var isKept: Bool { how == "kept" }

  private enum CodingKeys: String, CodingKey {
    case key
    case id
    case title
    case artist
    case album
    case how
    case why
    case canBringBack = "can_bring_back"
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.key = try container.decode(String.self, forKey: .key)
    self.id = try container.decodeIfPresent(String.self, forKey: .id)
    self.title = try container.decode(String.self, forKey: .title)
    self.artist = try container.decode(String.self, forKey: .artist)
    self.album = try container.decodeIfPresent(String.self, forKey: .album) ?? ""
    self.how = try container.decode(String.self, forKey: .how)
    self.why = try container.decodeIfPresent(String.self, forKey: .why) ?? ""
    self.canBringBack = try container.decodeIfPresent(Bool.self, forKey: .canBringBack) ?? false
  }

  /// Has just left by the user's doing. The service doesn't know it yet.
  init(_ song: PoolSong, decision: SuggestionDecision) {
    self.key = song.key
    self.id = song.id
    self.title = song.title
    self.artist = song.artist
    self.album = song.album
    let isKept = decision == .liked || decision == .kept
    self.how = isKept ? "kept" : "rejected"
    self.why = switch decision {
    case .liked: "You liked it"
    case .kept: "You kept it"
    case .disliked: "Thumbs down"
    case .broughtBack, .notForMe: "Not for Me"
    }
    self.canBringBack = !isKept
  }
}

// MARK: - SuggestionDecision

/// What the user has said about a song that the saved answer of the service doesn't know yet
enum SuggestionDecision: String, Codable {
  case liked
  case kept
  case disliked
  case notForMe
  case broughtBack
}

// MARK: - ArtistNames

/// Compares artists without case and accents
enum ArtistNames {
  private static let separators = [
    ", ", " & ", " + ", " / ", "; ", " • ", " feat. ", " ft. ", " featuring ", " x ", " with ",
    " and ",
  ]

  static func normalize(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// "A, B & C" can be three artists, or one with that name: all of them are in the result
  static func split(_ text: String) -> Set<String> {
    let whole = normalize(text)
    var parts = [whole]
    for separator in separators {
      parts = parts.flatMap { $0.components(separatedBy: separator) }
    }
    return Set(parts.map { $0.trimmingCharacters(in: .whitespaces) } + [whole])
      .subtracting([""])
  }
}
