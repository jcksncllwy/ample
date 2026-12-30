//
//  MessageBar.swift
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

/// Short dark message with an optional button, for example to take back what has just been done.
/// A new message replaces the one before.
class MessageBar: UIView {
  enum Placement {
    /// Floats above this y coordinate
    case above(CGFloat)
    /// Hangs below this y coordinate
    case below(CGFloat)
  }

  private static let displayDuration: TimeInterval = 6
  private static let maxWidth: CGFloat = 480
  private static let sideSpacing: CGFloat = 16
  private static weak var current: MessageBar?

  private var onAction: (() -> ())?
  private let key: UUID?
  private let label = UILabel()
  private var hideItem: DispatchWorkItem?

  static func show(
    _ text: String,
    actionTitle: String? = nil,
    key: UUID? = nil,
    in container: UIView,
    placement: Placement,
    onAction: (() -> ())? = nil
  ) {
    let old = current
    if let old, let key, old.key == key, old.superview === container,
       old.isUserInteractionEnabled {
      old.onAction = onAction
      old.label.text = text
      old.announce(text)
      old.hideLater()
      return
    }
    let bar = MessageBar(text: text, actionTitle: actionTitle, key: key, onAction: onAction)
    current = bar
    old?.hide()
    container.addSubview(bar)
    let fill = bar.widthAnchor.constraint(
      equalTo: container.widthAnchor, constant: -2 * sideSpacing
    )
    fill.priority = .required - 1
    NSLayoutConstraint.activate([
      fill,
      bar.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
      bar.centerXAnchor.constraint(equalTo: container.centerXAnchor),
    ])
    switch placement {
    case let .above(y):
      bar.bottomAnchor.constraint(equalTo: container.topAnchor, constant: y).isActive = true
    case let .below(y):
      bar.topAnchor.constraint(equalTo: container.topAnchor, constant: y).isActive = true
    }
    bar.alpha = 0
    UIView.animate(withDuration: 0.2) { bar.alpha = 1 }

    // the message is outside of the focus order: read it out
    bar.announce(
      [text, actionTitle.map { "\($0) available" }].compactMap { $0 }.joined(separator: ". ")
    )
    bar.hideLater()
  }

  private func announce(_ text: String) {
    UIAccessibility.post(notification: .announcement, argument: text)
  }

  private func hideLater() {
    // more time to reach the button with VoiceOver or Switch Control
    let isAssisted = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    let duration = isAssisted && onAction != nil ? Self.displayDuration * 4 : Self.displayDuration
    hideItem?.cancel()
    let item = DispatchWorkItem { [weak self] in self?.hide() }
    hideItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
  }

  private init(text: String, actionTitle: String?, key: UUID?, onAction: (() -> ())?) {
    self.onAction = onAction
    self.key = key
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = UIColor { traits in
      traits.userInterfaceStyle == .dark ?
        UIColor(red: 0.282, green: 0.282, blue: 0.29, alpha: 1) :
        UIColor(red: 0.173, green: 0.173, blue: 0.18, alpha: 1)
    }
    layer.cornerRadius = 24
    layer.shadowOpacity = 0.25
    layer.shadowRadius = 8
    layer.shadowOffset = CGSize(width: 0, height: 2)

    label.text = text
    label.textColor = .white
    label.font = .preferredFont(forTextStyle: .subheadline)
    label.adjustsFontForContentSizeCategory = true
    label.maximumContentSizeCategory = .accessibilityMedium
    label.numberOfLines = 2
    let stack = UIStackView(arrangedSubviews: [label])
    stack.alignment = .center
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    if let actionTitle {
      var config = UIButton.Configuration.plain()
      config.attributedTitle = AttributedString(
        actionTitle,
        attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)])
      )
      // readable on the dark bar in both appearances
      config.baseForegroundColor = UIColor(red: 0.39, green: 0.71, blue: 1, alpha: 1)
      config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)
      let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
        self?.act()
      })
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      button.setContentHuggingPriority(.required, for: .horizontal)
      NSLayoutConstraint.activate([
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
      stack.addArrangedSubview(button)
    }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: actionTitle == nil ? -18 : -4
      ),
    ])
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func act() {
    // a second tap while the bar disappears
    guard isUserInteractionEnabled else { return }
    hide()
    onAction?()
  }

  private func hide() {
    isUserInteractionEnabled = false
    UIView.animate(withDuration: 0.2) { self.alpha = 0 } completion: { _ in
      self.removeFromSuperview()
    }
  }
}
