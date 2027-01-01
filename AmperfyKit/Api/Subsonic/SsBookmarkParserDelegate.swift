//
//  SsBookmarkParserDelegate.swift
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

/// The places in songs the server keeps for the user
class SsBookmarkParserDelegate: SsXmlParser {
  private(set) var bookmarks = [DJSetBookmark]()
  private var current: (position: Double, changedAt: Date?)?

  override func parser(
    _ parser: XMLParser,
    didStartElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?,
    attributes attributeDict: [String: String]
  ) {
    super.parser(
      parser,
      didStartElement: elementName,
      namespaceURI: namespaceURI,
      qualifiedName: qName,
      attributes: attributeDict
    )
    if elementName == "bookmark" {
      current = attributeDict["position"].flatMap { Double($0) }.map {
        ($0 / 1000, attributeDict["changed"].flatMap { Self.parseDate($0) })
      }
    } else if elementName == "entry", let current, let id = attributeDict["id"] {
      bookmarks.append(DJSetBookmark(
        songId: id, position: current.position, changedAt: current.changedAt
      ))
      self.current = nil
    }
  }

  /// With any number of digits after the second, or none
  static func parseDate(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(
      from: text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
    )
  }
}
