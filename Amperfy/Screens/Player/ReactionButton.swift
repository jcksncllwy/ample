//
//  ReactionButton.swift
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

// MARK: - ReactionButton

/// The heart and thumbs down. Every tap counts, however fast, also with several fingers, and
/// belongs to the song that was playing when the finger was put down.
class ReactionButton: UIButton {
  private static let minTouchSize: CGFloat = 44
  /// Like in other buttons, a finger may slide a little
  private static let slideTolerance: CGFloat = 30
  /// Fingers that are on any of these buttons. Meanwhile the player must not reload its queue:
  /// that would take the button away from under the finger, and the tap would be lost.
  private static var touchCount = 0 {
    didSet {
      guard touchCount == 0, oldValue > 0 else { return }
      let actions = waitingActions
      waitingActions.removeAll()
      // after the tap itself
      DispatchQueue.main.async { actions.values.forEach { $0() } }
    }
  }

  private static var waitingActions = [ObjectIdentifier: () -> ()]()

  /// Runs the action once no finger is on a button. Returns false if there is none right now.
  static func waitForFingers(_ owner: AnyObject, _ action: @escaping () -> ()) -> Bool {
    guard touchCount > 0 else { return false }
    waitingActions[ObjectIdentifier(owner)] = action
    return true
  }

  var getTarget: (() -> ReactionTarget?)?
  var onTap: ((ReactionButton, ReactionTarget?) -> ())?
  private var targets = [UITouch: ReactionTarget?]()

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    setUp()
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    setUp()
  }

  private func setUp() {
    isMultipleTouchEnabled = true
    addTarget(self, action: #selector(didActivate(_:event:)), for: .touchUpInside)
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let missing = CGSize(
      width: max(Self.minTouchSize - bounds.width, 0),
      height: max(Self.minTouchSize - bounds.height, 0)
    )
    return bounds.insetBy(dx: -missing.width / 2, dy: -missing.height / 2).contains(point)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesBegan(touches, with: event)
    guard isEnabled else { return }
    for touch in touches { targets[touch] = .some(getTarget?()) }
    Self.touchCount += touches.count
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesEnded(touches, with: event)
    let area = bounds.insetBy(dx: -Self.slideTolerance, dy: -Self.slideTolerance)
    let ended = touches.sorted { $0.timestamp < $1.timestamp }
    for touch in ended {
      guard let target = targets.removeValue(forKey: touch) else { continue }
      if area.contains(touch.location(in: self)) { onTap?(self, target) }
      Self.touchCount -= 1
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesCancelled(touches, with: event)
    for touch in touches where targets.removeValue(forKey: touch) != nil { Self.touchCount -= 1 }
  }

  /// VoiceOver and keyboards press the button without touching it
  @objc
  private func didActivate(_ sender: Any, event: UIEvent?) {
    guard event?.type != .touches else { return }
    onTap?(self, getTarget?())
  }
}

// MARK: - HeartFeedback

/// What the heart shows and lets feel while it is being hammered
@MainActor
class HeartFeedback {
  private static let visibleDuration: TimeInterval = 1.5
  private static let maxHearts = 40

  private let light = UIImpactFeedbackGenerator(style: .light)
  private let firm = UIImpactFeedbackGenerator(style: .medium)
  private var badge: UILabel?
  private weak var button: ReactionButton?
  private var heartCount = 0
  private var fade: DispatchWorkItem?
  /// The heart gets its usual look back
  var onEnd: (() -> ())?

  var isActive: Bool { badge != nil }

  func show(count: Int, at button: ReactionButton, in container: UIView, isHapticsEnabled: Bool) {
    if isHapticsEnabled {
      let generator = [1, 5, 10].contains(count) ? firm : light
      generator.impactOccurred()
      generator.prepare()
    }
    if self.button !== button { end() }
    self.button = button
    Self.fill(button)
    let isStill = UIAccessibility.isReduceMotionEnabled
    let scale = 1 + CGFloat(min(count, 16)) * 0.022
    if isStill {
      button.transform = CGAffineTransform(scaleX: scale, y: scale)
    } else {
      button.transform = CGAffineTransform(scaleX: scale + 0.2, y: scale + 0.2)
      UIView.animate(
        withDuration: 0.16,
        delay: 0,
        options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]
      ) {
        button.transform = CGAffineTransform(scaleX: scale, y: scale)
      }
    }
    let center = button.superview?.convert(button.center, to: container) ?? .zero
    showBadge(count: count, above: center, height: button.bounds.height * scale, in: container)
    if !isStill {
      for _ in 0 ..< (count > 9 ? 2 : 1) { flyHeart(from: center, in: container) }
    }

    fade?.cancel()
    let fade = DispatchWorkItem { [weak self] in self?.end() }
    self.fade = fade
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleDuration, execute: fade)
  }

  func end() {
    fade?.cancel()
    fade = nil
    let oldBadge = badge
    let oldButton = button
    badge = nil
    button = nil
    UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) {
      oldBadge?.alpha = 0
      oldButton?.transform = .identity
    } completion: { _ in
      oldBadge?.removeFromSuperview()
    }
    if oldButton != nil { onEnd?() }
  }

  static func fill(_ button: UIButton) {
    var config = UIButton.Configuration.playerRound()
    config.image = .heartFill
    config.baseForegroundColor = .white
    config.background.backgroundColor = .redHeart
    button.configuration = config
  }

  private func showBadge(count: Int, above center: CGPoint, height: CGFloat, in container: UIView) {
    let label = badge ?? UILabel()
    if badge == nil {
      label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .bold)
      label.textColor = .white
      label.backgroundColor = UIColor(red: 0.8, green: 0, blue: 0.07, alpha: 1)
      label.textAlignment = .center
      label.layer.cornerRadius = 14
      label.layer.masksToBounds = true
      // the button itself tells VoiceOver
      label.isAccessibilityElement = false
      container.addSubview(label)
      badge = label
    }
    label.text = "+\(count)"
    let width = max(label.intrinsicContentSize.width + 16, 36)
    label.bounds = CGRect(x: 0, y: 0, width: width, height: 28)
    label.center = CGPoint(
      x: min(center.x, container.bounds.width - width / 2 - 8),
      y: center.y - height / 2 - 18
    )
  }

  private func flyHeart(from center: CGPoint, in container: UIView) {
    guard heartCount < Self.maxHearts else { return }
    heartCount += 1
    let heart = UIImageView(image: .heartFill)
    heart.tintColor = .redHeart
    heart.contentMode = .scaleAspectFit
    heart.frame = CGRect(x: center.x - 9, y: center.y - 10, width: 18, height: 18)
    heart.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
    container.addSubview(heart)
    let distance = CGFloat.random(in: -55 ... 55)
    let scale = CGFloat.random(in: 0.7 ... 1.4)
    UIView.animate(
      withDuration: .random(in: 0.9 ... 1.3), delay: 0, options: [.curveEaseOut]
    ) {
      heart.transform = CGAffineTransform(
        translationX: distance, y: -.random(in: 110 ... 230)
      )
      .rotated(by: distance / 3 * .pi / 180)
      .scaledBy(x: scale, y: scale)
      heart.alpha = 0
    } completion: { [weak self] _ in
      heart.removeFromSuperview()
      self?.heartCount -= 1
    }
  }
}
