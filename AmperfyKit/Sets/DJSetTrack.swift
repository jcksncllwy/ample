//
//  DJSetTrack.swift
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

/// One line of the track list of a set. The server sends the list as lyrics.
public struct DJSetTrack: Equatable, Sendable {
  public let title: String
  /// Seconds. Nil if the list has no times.
  public let start: Double?

  public static func getTracks(of lyrics: LyricsList) -> [DJSetTrack] {
    guard let list = lyrics.getFirstSyncedLyricsOrUnsyncedAsDefault() else { return [] }
    return list.line.compactMap { line in
      let title = line.value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !title.isEmpty else { return nil }
      // a positive offset means sooner
      let start = list.synced ? line.start
        .map { max(Double($0 - list.offset) / 1000, 0) } : nil
      return DJSetTrack(title: title, start: start)
    }
  }

  /// The last one that has begun
  public static func getIndex(at position: Double, in tracks: [DJSetTrack]) -> Int? {
    tracks.lastIndex { $0.start.map { $0 <= position } ?? false }
  }
}
