//
//  ListeningEvent.swift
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

// MARK: - ListeningClock

/// `uptime` measures how long something took: the time of day can be corrected in between
struct ListeningClock {
  var now: () -> Date = { Date() }
  var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
}

// MARK: - ListeningEnd

/// Why a song stopped being the current song. Only `next` can count against a song, so if in
/// doubt it is `other`.
enum ListeningEnd: String, Codable {
  case finished
  case next
  case previous
  case picked
  case disliked
  case stopped
  case error
  case other
}

// MARK: - ListeningControl

/// Where a button was pressed. Headphones and lock screen can't be told apart: it is nil for them.
public enum ListeningControl: String, Codable, Sendable {
  case app
  case car
  case siri
}

// MARK: - ListeningSong

struct ListeningSong: Codable, Equatable {
  let id: String
  let title: String
  let artist: String
  let album: String
  let durationS: Int?
  /// Not part of the song, but of everything that is said about it (see `ListeningEvent.kind`)
  private(set) var kind: TrackKind = .song

  enum CodingKeys: String, CodingKey {
    case id
    case title
    case artist
    case album
    case durationS = "duration_s"
  }

  @MainActor
  init(_ song: Song) {
    // The service refuses events over 8 KB, and one character can take 12 bytes there
    func shorten(_ text: String) -> String {
      String(String.UnicodeScalarView(text.unicodeScalars.prefix(200)))
    }
    self.id = song.id
    self.title = shorten(song.title)
    self.artist = shorten(song.creatorName)
    self.album = shorten(song.album?.name ?? "")
    self.durationS = song.duration > 0 ? song.duration : nil
    self.kind = song.trackKind
  }
}

// MARK: - ListeningEvent

/// Something that happened, as the service expects it. It never changes once it is recorded.
struct ListeningEvent: Codable, Equatable {
  enum Kind: String, Codable {
    case play
    case like
    case dislike
    case notForMe = "not_for_me"
    case keep
    case bringBack = "bring_back"
    case unlike
    case undo
  }

  /// More taps than this become a new event, because of the size limit
  static let maxTaps = 300

  var id = UUID().uuidString
  let type: Kind
  let at: String
  var song: ListeningSong?
  /// Nil for songs. Nothing else counts for the suggestions.
  var kind: String?
  /// The play during which it happened
  var play: String?

  // only of a play
  var endedAt: String?
  var heardS: Double?
  var positionS: Double?
  var ended: ListeningEnd?
  var suggested: Bool?
  var suggestionsOn: Bool?
  var shuffleOn: Bool?
  var untouchedS: Int?
  var control: ListeningControl?

  /// Only of likes and dislikes: seconds after `at`
  var taps: [Double]?
  /// Only of an undo: the event that is taken back
  var of: String?

  enum CodingKeys: String, CodingKey {
    case id
    case type
    case at
    case song
    case kind
    case play
    case endedAt = "ended_at"
    case heardS = "heard_s"
    case positionS = "position_s"
    case ended
    case suggested
    case suggestionsOn = "suggestions_on"
    case shuffleOn = "shuffle_on"
    case untouchedS = "untouched_s"
    case control
    case taps
    case of
  }

  init(_ type: Kind, at date: Date, song: ListeningSong? = nil, play: String? = nil) {
    self.type = type
    self.at = Self.format(date)
    self.song = song
    self.kind = switch song?.kind {
    case nil, .song: nil
    case .djSet: "set"
    case .other: "other"
    }
    self.play = play
  }

  /// Local time with its UTC offset: "on two different days" means the user's days
  static func format(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = timeZone
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date).replacingOccurrences(of: "Z", with: "+00:00")
  }

  static func round(_ seconds: Double, digits: Int = 1) -> Double {
    guard seconds.isFinite else { return 0 }
    let factor = pow(10, Double(digits))
    return (max(seconds, 0) * factor).rounded() / factor
  }
}
