//
//  ReactionActions.swift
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

// MARK: - Likes and dislikes with their messages

extension AppDelegate {
  static func formatLikes(_ count: Int) -> String { "\(count) like\(count == 1 ? "" : "s")" }

  func showLike(_ reaction: Reaction) {
    let likes = reaction.count > 1 ? " · \(Self.formatLikes(reaction.count))" : ""
    let text = reaction.wasSuggested ? "Kept, and added to favorites\(likes)" :
      !reaction.wasFavorite ? "Added to favorites\(likes)" :
      reaction.count > 1 ? "\(reaction.count) more likes" : "Liked again"
    showReactionMessage(text, reaction: reaction)
  }

  func showDislike(_ reaction: Reaction) {
    Haptics.success.vibrate(isHapticsEnabled: storage.settings.user.isHapticsEnabled)
    showReactionMessage(
      reaction.wasSuggested ? "“\(reaction.song.title)” won’t be suggested again" :
        "Disliked “\(reaction.song.title)”",
      reaction: reaction
    )
  }

  /// "Not for Me": one star and out of the queue
  func rejectSuggestion(_ song: Song, isNotifying: Bool = true) {
    guard let reaction = player.reactions?.rejectSuggestion(song, isNotifying: isNotifying)
    else { return }
    showDislike(reaction)
  }

  /// Stays in the library without being a favorite
  func keepSuggestion(_ song: Song) {
    guard let reaction = player.reactions?.keep(song) else { return }
    Haptics.success.vibrate(isHapticsEnabled: storage.settings.user.isHapticsEnabled)
    showReactionMessage("“\(song.title)” is in your library to stay", reaction: reaction)
  }

  func bringBackSuggestion(_ song: Song) {
    guard let reaction = player.reactions?.bringBack(song) else { return }
    showReactionMessage("“\(song.title)” is suggested again", reaction: reaction)
  }

  /// From a menu or a list
  func like(_ song: Song) {
    guard let reaction = player.reactions?.like(song) else { return }
    showLike(reaction)
  }

  func dislikeCurrentSong() {
    guard let target = player.reactions?.getTarget(),
          let reaction = player.reactions?.tapDislike(target) else { return }
    showDislike(reaction)
  }

  func takeBackLikes(of song: Song) {
    guard let count = player.reactions?.takeBackLikes(of: song), count > 0 else { return }
    showMessage(count == 1 ? "Like taken back" : "\(count) likes taken back")
  }

  func removeFavorite(_ song: Song) {
    guard let reaction = player.reactions?.removeFavorite(song) else { return }
    showReactionMessage("Removed from favorites", reaction: reaction)
  }

  func toggleFavorite(_ song: Song) {
    song.isFavorite ? removeFavorite(song) : like(song)
  }

  private func showReactionMessage(_ text: String, reaction: Reaction) {
    showMessage(text, actionTitle: "Undo", key: reaction.id) { [weak self] in
      self?.keepingScrollPosition { self?.player.reactions?.undo(reaction) }
    }
  }
}

// MARK: - Buttons in the player

extension PopupPlayerVC {
  func prepareReactionButtons(like: ReactionButton, dislike: ReactionButton) {
    let getTarget: () -> ReactionTarget? = { [weak self] in
      self?.player.playerMode == .music ? self?.player.reactions?.getTarget() : nil
    }
    like.getTarget = getTarget
    like.onTap = { [weak self] button, target in self?.didTapHeart(button, target: target) }
    dislike.getTarget = getTarget
    dislike.onTap = { [weak self] _, target in
      guard let self, let target, let reaction = player.reactions?.tapDislike(target)
      else { return }
      heartFeedback.end()
      appDelegate.showDislike(reaction)
    }
  }

  private func didTapHeart(_ button: ReactionButton, target: ReactionTarget?) {
    guard let song = target?.song ?? player.currentlyPlaying?.asSong,
          player.playerMode == .music else {
      // the button of a radio or a podcast episode
      favoritePressed()
      return
    }
    // a song that is loaded but was not started yet has no target
    let reaction = target.map { player.reactions?.tapLike($0) } ?? player.reactions?.like(song)
    guard let reaction else { return }
    heartFeedback.show(
      count: reaction.count,
      at: button,
      in: view,
      isHapticsEnabled: appDelegate.storage.settings.user.isHapticsEnabled
    )
    appDelegate.showLike(reaction)
    refreshLikeAccessibility(button: button)
  }

  func refreshLikeAccessibility(button: UIButton) {
    guard let song = player.currentlyPlaying?.asSong else {
      button.accessibilityValue = nil
      button.accessibilityCustomActions = nil
      return
    }
    let count = player.reactions?.getLikeCount(of: song) ?? 0
    button.accessibilityLabel = "Like"
    button.accessibilityValue = [
      song.isFavorite ? "Favorite" : nil, count > 0 ? AppDelegate.formatLikes(count) : nil,
    ].compactMap { $0 }.joined(separator: ", ")
    var actions = [UIAccessibilityCustomAction]()
    if count > 0 {
      actions.append(UIAccessibilityCustomAction(
        name: AppDelegate.getTakeBackTitle(count)
      ) { [weak self] _ in
        self?.appDelegate.takeBackLikes(of: song)
        return true
      })
    }
    if song.isFavorite {
      actions.append(UIAccessibilityCustomAction(name: "Remove from Favorites") { [weak self] _ in
        self?.appDelegate.removeFavorite(song)
        return true
      })
    }
    button.accessibilityCustomActions = actions
  }

  func refreshDislikeButton(button: UIButton) {
    let isSong = player.playerMode == .music && player.currentlyPlaying?.isSong ?? false &&
      player.currentlyPlaying?.trackKind == .song
    var config = UIButton.Configuration.playerRound()
    config.image = .suggestionReject
    config.baseForegroundColor = .label
    button.configuration = config
    button.accessibilityLabel = "Dislike and Skip"
    button.isHidden = !isSong
  }
}

extension AppDelegate {
  static func getTakeBackTitle(_ count: Int) -> String {
    count == 1 ? "Take Back Like" : "Take Back \(count) Likes"
  }
}
