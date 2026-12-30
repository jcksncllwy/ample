//
//  SettingsSearchTest.swift
//  AmperfyKitTests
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

@testable import Amperfy
import XCTest

// MARK: - SettingsSearchTest

@MainActor
class SettingsSearchTest: XCTestCase {
  private let allConditions: Set<SettingsSearchCondition> = [
    .account, .alternateIcons, .customTextSize, .equalizerEnabled, .lyricsScrolling,
  ]

  private func titles(_ query: String) -> [String] {
    SettingsSearchEntry.search(query, in: SettingsSearchEntry.available(in: allConditions))
      .map { $0.displayTitle }
  }

  // MARK: Matching

  func testFindsScrobbleSetting() {
    for query in [
      "scrobble", "SCROB", "scröbble", "play count", "count play", "streamed", "songs scrobble",
      "last.fm", "  scrobble  ", "account scrobble", "marks played",
    ] {
      XCTAssertTrue(titles(query).contains("Scrobble streamed Songs"), query)
    }
    XCTAssertEqual(titles("scrobble"), ["Scrobble streamed Songs"])
  }

  func testAllWordsHaveToMatchFromTheirBeginning() {
    XCTAssertEqual(titles("scrobble equalizer"), [])
    XCTAssertEqual(titles("crobble"), [])
    XCTAssertEqual(titles("crossfade"), [])
  }

  func testQueryWithoutWordsFindsNothing() {
    XCTAssertEqual(titles(""), [])
    XCTAssertEqual(titles(" -/ "), [])
  }

  func testApostrophesAndHyphens() {
    for query in ["won't sync", "won’t sync", "wont sync"] {
      XCTAssertEqual(titles(query), ["Offline Mode"], query)
    }
    for query in ["wifi bitrate", "wi-fi bitrate", "Wi‑Fi bit rate"] {
      XCTAssertEqual(titles(query), ["WiFi Streaming Bitrate Limit"], query)
    }
    XCTAssertTrue(titles("autocache").contains("Newest Songs"))
    XCTAssertTrue(titles("auto cache").contains("Newest Songs"))
  }

  func testTitleMatchesComeFirst() {
    XCTAssertEqual(titles("equalizer").first, "Equalizer")
    XCTAssertEqual(titles("shuffle").first, "Disable Player Shuffle Button")
    XCTAssertEqual(titles("offline").first, "Offline Mode")
  }

  func testPageNameAloneFindsThePageButNotAllItsSettings() {
    let results = titles("interaction")
    XCTAssertEqual(results.first, "Display & Interaction")
    XCTAssertFalse(results.contains("Song Duration"))
    XCTAssertTrue(titles("interaction duration").contains("Song Duration"))
  }

  func testHiddenSettingsAreLeftOut() {
    let available = SettingsSearchEntry.available(in: [])
    XCTAssertFalse(available.contains { $0.condition != nil })
    XCTAssertEqual(SettingsSearchEntry.search("scrobble", in: available), [])
    XCTAssertEqual(
      SettingsSearchEntry.search("text size", in: available).map { $0.title },
      ["Use System Text Size"]
    )
    XCTAssertEqual(
      SettingsSearchEntry.available(in: allConditions).count,
      SettingsSearchEntry.all.count
    )
  }

  // MARK: Completeness

  /// Files with the settings of a page
  private let pageFiles: [String: NavigationTarget] = [
    "AccountSettingsView": .account,
    "AppIconSettingsSection": .displayAndInteraction,
    "ArtworkSettingsView": .artwork,
    "DeveloperView": .developer,
    "DisplaySettingsView": .displayAndInteraction,
    "EqualizerSettingsView": .equalizer,
    "LibrarySettingsView": .library,
    "PlayerSettingsView": .player,
    "SettingsView": .general,
    "SupportSettingsView": .support,
    "SwipeSettingsView": .swipe,
    "TextSizeSettingsSection": .displayAndInteraction,
  ]

  /// Pages below a page: the search leads to the row that opens them
  private let subPageFiles: [String: String] = [
    "ArtworkDisplaySettings": "Artwork Display Settings",
    "ArtworkDownloadSettingsView": "Artwork Download Settings",
    "ClientCertificateSettingsView": "Client Certificate (mTLS)",
    "CustomHTTPHeadersView": "Custom HTTP Headers",
    "EventLogSettingsView": "Event Log",
    "ServerURLsSettingsView": "Manage Server URLs",
  ]

  /// Files without settings to search for: documents, dialogs, cells and helpers
  private let otherFiles: Set<String> = [
    "AddSwipeActionView", "AdvancedLoginOptionsView", "AlternativeURLAddDialogView",
    "AppIconCategory", "AppIconOption", "Constants", "EQPath", "EquilizerView",
    "EventLogCellView", "LicenseSettingsView", "NavigationTarget", "ObservableSettings",
    "SettingsSearchEntry", "SettingsSearchResultsView", "SettingsSearchTarget", "SettingsTabView",
    "SliderView", "SwipeCellView", "UpdatePasswordView", "XCallbackURLsSetttingsView",
  ]

  /// Rows that only show up while something is edited: found with the row to start with
  private let editorRows: [NavigationTarget: (rows: Set<String>, start: String)] = [
    .equalizer: (["Name", "Save", "Delete"], "Equalizer"),
  ]

  private func sources() throws -> [String: SettingsPageSource] {
    let directory = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Amperfy/SwiftUI/Settings")
    let files = try XCTUnwrap(
      FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
    )
    var sources = [String: SettingsPageSource]()
    for case let file as URL in files where file.pathExtension == "swift" {
      let name = file.deletingPathExtension().lastPathComponent
      sources[name] = try SettingsPageSource(String(contentsOf: file, encoding: .utf8))
    }
    return sources
  }

  private func entry(_ title: String, on page: NavigationTarget) -> SettingsSearchEntry? {
    SettingsSearchEntry.all.first { $0.page == page && $0.title == title }
  }

  private func missingWords(of text: String, in entry: SettingsSearchEntry) -> [String] {
    let entryWords = SettingsSearchEntry.words(
      of: [entry.title ?? "", entry.sectionText, entry.keywords].joined(separator: " ")
    )
    return SettingsSearchEntry.words(of: text).filter { !entryWords.contains($0) }
  }

  func testAllSettingsFilesAreKnown() throws {
    let known = Set(pageFiles.keys).union(subPageFiles.keys).union(otherFiles)
    XCTAssertEqual(
      Set(try sources().keys),
      known,
      "Add new files with settings to pageFiles or subPageFiles, all others to otherFiles"
    )
  }

  func testAllSettingsOfAllPagesCanBeFound() throws {
    let sources = try sources()
    for (file, page) in pageFiles {
      let source = try XCTUnwrap(sources[file], file)
      // the links to the pages: `testAllPagesCanBeFound`
      let problems = source.problems.filter { !$0.contains("NavigationLink(value: item)") }
      XCTAssertEqual(problems, [], file)
      XCTAssertFalse(source.rows.isEmpty, file)

      for row in source.rows {
        if let editor = editorRows[page], editor.rows.contains(row.title) {
          let start = try XCTUnwrap(entry(editor.start, on: page))
          XCTAssertEqual(missingWords(of: row.title, in: start), [], "\(file): \(row.title)")
          continue
        }
        guard let entry = entry(row.title, on: page) else {
          XCTFail("\(file): \"\(row.title)\" is missing in SettingsSearchEntry")
          continue
        }
        XCTAssertEqual(
          missingWords(of: row.sectionText, in: entry),
          [],
          "\(file): header or footer of \"\(row.title)\" differs in SettingsSearchEntry"
        )
        // the whole icon section is hidden by the page
        let isHidable = row.isInsideOfIf || file == "AppIconSettingsSection"
        XCTAssertEqual(
          entry.condition != nil,
          isHidable,
          "\(file): \"\(row.title)\" needs a condition if (and only if) the page can hide it"
        )
      }
    }
  }

  func testSubPagesCanBeFound() throws {
    let sources = try sources()
    for (file, title) in subPageFiles {
      let source = try XCTUnwrap(sources[file], file)
      let entry = try XCTUnwrap(SettingsSearchEntry.all.first { $0.title == title }, title)
      for row in source.rows {
        XCTAssertEqual(missingWords(of: row.title, in: entry), [], "\(file): \(row.title)")
      }
    }
  }

  func testAllEntriesExistOnTheirPage() throws {
    let sources = try sources()
    var titles = [NavigationTarget: [String]]()
    for (file, page) in pageFiles {
      titles[page, default: []] += try XCTUnwrap(sources[file], file).rows.map { $0.title }
    }
    for entry in SettingsSearchEntry.all {
      guard let title = entry.title else { continue }
      let count = titles[entry.page, default: []].filter { $0 == title }.count
      XCTAssertEqual(count, 1, "\"\(title)\" has to be on \(entry.page) exactly once")
    }
    XCTAssertEqual(Set(SettingsSearchEntry.all).count, SettingsSearchEntry.all.count)
  }

  func testAllPagesCanBeFound() {
    for page in NavigationTarget.allCases where page != .general {
      XCTAssertTrue(titles(page.displayName).contains(page.displayName), page.displayName)
    }
  }

  // MARK: Reading the pages

  func testSourceReader() {
    let source = SettingsPageSource("""
    // SettingsRow(title: "Comment") {}
    let name = "Named"
    SettingsSection(content: {
      SettingsRow(title: name) { Toggle(isOn: a) {} }
      if isVisible {
        SettingsCheckBoxRow(title: "A (\\"b\\")\\nc", isOn: $a)
      }
    }, footer: "Foot \\(count(")")) note", header: "Head")
    #if targetEnvironment(macCatalyst) // ok
      SettingsRow(title: "Mac") {}
    #else
      NavigationLink(value: x) {
        Text("Link")
      }
      .settingsSearchTarget("Link")
    #endif
    Toggle("Loose", isOn: $b)
    SettingsRow(title: unknown()) {}
    """)
    XCTAssertEqual(source.rows, [
      .init(title: "Named", sectionText: "Head Foot  note", isInsideOfIf: false),
      .init(title: "A (\"b\")\nc", sectionText: "Head Foot  note", isInsideOfIf: true),
      .init(title: "Link", sectionText: "", isInsideOfIf: false),
    ])
    XCTAssertEqual(source.problems.count, 2, "\(source.problems)")
  }
}

// MARK: - SettingsPageSource

/// Finds the settings in the source code of a settings page
private struct SettingsPageSource {
  struct Row: Equatable {
    let title: String
    let sectionText: String
    let isInsideOfIf: Bool
  }

  private(set) var rows = [Row]()
  /// Places where a setting may be invisible to this reader
  private(set) var problems = [String]()

  /// Code of the iOS debug build, with every string literal replaced by "index in `strings`"
  private var code = [Character]()
  private var strings = [String]()

  init(_ source: String) {
    readCode(Array(Self.iOSCode(source)))

    let sections = calls(of: "SettingsSection")
    let rowCalls = ["SettingsRow", "SettingsCheckBoxRow", "SettingsButtonRow"]
      .flatMap { calls(of: $0) }
    var found = [(offset: Int, title: String)]()
    for call in rowCalls {
      if let title = argument("title", in: call) {
        found.append((call.lowerBound, title))
      } else {
        problems.append("Row without a readable title: \(excerpt(call))")
      }
    }

    var coveredRanges = rowCalls + calls(of: ".alert")
    for target in calls(of: ".settingsSearchTarget") {
      let content = statement(endingAt: target.lowerBound)
      coveredRanges.append(content)
      guard let title = firstString(in: target) else {
        problems.append("Search target without a readable title: \(excerpt(target))")
        continue
      }
      // a row inside of a link has the same title
      if !found.contains(where: { content.contains($0.offset) && $0.title == title }) {
        found.append((content.lowerBound, title))
      }
    }

    for control in [
      "Button", "ColorPicker", "DatePicker", "LabeledContent", "NavigationLink", "Picker",
      "SecureField", "ShareLink", "Slider", "Stepper", "TextField", "Toggle",
    ] {
      for call in calls(of: control)
        where !coveredRanges.contains(where: { $0.contains(call.lowerBound) }) {
        problems.append("Needs .settingsSearchTarget(_:): \(excerpt(call))")
      }
    }

    self.rows = found.sorted { $0.offset < $1.offset }.map { row in
      let section = sections.first { $0.contains(row.offset) }
      let texts = section.map { section in
        ["header", "footer"].compactMap { argument($0, in: section) }
      }
      return Row(
        title: row.title,
        sectionText: (texts ?? []).joined(separator: " "),
        isInsideOfIf: isInsideOfIf(row.offset)
      )
    }
  }

  /// Without the lines that are not part of the iOS app
  private static func iOSCode(_ source: String) -> String {
    var isActive = [Bool]()
    var lines = [Substring]()
    for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
      let text = line.trimmingCharacters(in: .whitespaces)
      if text.hasPrefix("#if ") {
        isActive.append(!text.hasPrefix("#if targetEnvironment(macCatalyst)"))
      } else if text.hasPrefix("#else") {
        isActive.append(!(isActive.popLast() ?? true))
      } else if text.hasPrefix("#endif") {
        isActive.removeLast()
      } else if !isActive.contains(false) {
        lines.append(line)
      }
    }
    return lines.joined(separator: "\n")
  }

  // MARK: Strings and comments

  private mutating func readCode(_ source: [Character]) {
    var index = 0
    while index < source.count {
      if source[index] == "/", index + 1 < source.count, source[index + 1] == "/" {
        while index < source.count, source[index] != "\n" { index += 1 }
      } else if source[index] == "\"" {
        code += Array("\"\(strings.count)\"")
        strings.append(Self.readString(source, &index))
      } else {
        code.append(source[index])
        index += 1
      }
    }
  }

  /// Moves `index` behind the literal and returns its text without interpolations
  private static func readString(_ source: [Character], _ index: inout Int) -> String {
    let quote: [Character] = ["\"", "\"", "\""]
    let isMultiLine = source[index...].starts(with: quote)
    let quoteLength = isMultiLine ? 3 : 1
    index += quoteLength
    var text = ""
    while index < source.count {
      if source[index...].starts(with: quote.prefix(quoteLength)) {
        index += quoteLength
        break
      } else if source[index] == "\\", source[index + 1] == "(" {
        index += 1
        skipParentheses(source, &index)
      } else if source[index] == "\\" {
        text.append(source[index + 1] == "n" ? "\n" : source[index + 1])
        index += 2
      } else {
        text.append(source[index])
        index += 1
      }
    }
    return text
  }

  private static func skipParentheses(_ source: [Character], _ index: inout Int) {
    var depth = 0
    repeat {
      if source[index] == "\"" {
        _ = readString(source, &index)
        continue
      }
      if source[index] == "(" { depth += 1 }
      if source[index] == ")" { depth -= 1 }
      index += 1
    } while depth > 0 && index < source.count
  }

  // MARK: Calls

  /// Ranges of all calls of `name`, including the trailing closure
  private func calls(of name: String) -> [Range<Int>] {
    let name = Array(name)
    return code.indices.compactMap { start in
      guard code[start...].starts(with: name) else { return nil }
      if start > 0, name[0] != "." {
        let previous = code[start - 1]
        guard !previous.isLetter, !previous.isNumber, previous != ".", previous != "_"
        else { return nil }
      }
      var end = start + name.count
      var isCall = false
      if end < code.count, code[end] == "(" {
        end = closing(end) + 1
        isCall = true
      }
      let next = skipSpaces(end)
      if next < code.count, code[next] == "{" {
        end = closing(next) + 1
        isCall = true
      }
      return isCall ? start ..< end : nil
    }
  }

  private func skipSpaces(_ index: Int) -> Int {
    code[index...].firstIndex { !$0.isWhitespace } ?? code.count
  }

  /// Index of the bracket that closes the one at `index`
  private func closing(_ index: Int) -> Int {
    var depth = 0
    for position in index ..< code.count {
      if "([{".contains(code[position]) { depth += 1 }
      if ")]}".contains(code[position]) { depth -= 1 }
      if depth == 0 { return position }
    }
    return code.count - 1
  }

  /// Index of the bracket that opens the one at `index`
  private func opening(_ index: Int) -> Int {
    var depth = 0
    for position in stride(from: index, through: 0, by: -1) {
      if ")]}".contains(code[position]) { depth += 1 }
      if "([{".contains(code[position]) { depth -= 1 }
      if depth == 0 { return position }
    }
    return 0
  }

  /// The view that a modifier at `end` belongs to: `Name(…) {…}`
  private func statement(endingAt end: Int) -> Range<Int> {
    var start = end
    for bracket in ["}", ")"] {
      let last = code[..<start].lastIndex { !$0.isWhitespace } ?? 0
      if String(code[last]) == bracket { start = opening(last) }
    }
    while start > 0, code[start - 1] != "\n" { start -= 1 }
    return skipSpaces(start) ..< end
  }

  // MARK: Arguments

  private func string(at index: Int) -> String? {
    guard index < code.count, code[index] == "\"" else { return nil }
    return Int(String(code[(index + 1)...].prefix { $0 != "\"" })).map { strings[$0] }
  }

  private func firstString(in call: Range<Int>) -> String? {
    code[call].firstIndex(of: "(").flatMap { string(at: skipSpaces($0 + 1)) }
  }

  /// A string argument of the call itself: a literal or a constant of the same file
  private func argument(_ name: String, in call: Range<Int>) -> String? {
    let label = Array(name + ":")
    guard var index = code[call].firstIndex(where: { $0 == "(" || $0 == "{" }),
          code[index] == "(" else { return nil }
    let end = closing(index)
    index += 1
    while index < end {
      if "([{".contains(code[index]) {
        index = closing(index)
      } else if code[index...].starts(with: label) {
        let value = skipSpaces(index + label.count)
        if let literal = string(at: value) { return literal }
        let name = String(code[value...].prefix { $0.isLetter || $0.isNumber })
        return constant(name)
      }
      index += 1
    }
    return nil
  }

  private func constant(_ name: String) -> String? {
    let definition = Array("let \(name) = ")
    return code.indices
      .first { code[$0...].starts(with: definition) }
      .flatMap { string(at: $0 + definition.count) }
  }

  private func isInsideOfIf(_ offset: Int) -> Bool {
    var depth = 0
    for position in stride(from: offset - 1, through: 0, by: -1) {
      if code[position] == "}" { depth += 1 }
      guard code[position] == "{" else { continue }
      if depth > 0 {
        depth -= 1
        continue
      }
      let head = String(code[..<position].suffix(400))
        .components(separatedBy: CharacterSet(charactersIn: "{}")).last ?? ""
      if head.range(of: #"(^|\s)(if|else|switch)(\s|$)"#, options: .regularExpression) != nil {
        return true
      }
    }
    return false
  }

  private func excerpt(_ range: Range<Int>) -> String {
    String(code[range].prefix(80)).replacingOccurrences(of: "\n", with: " ")
  }
}
