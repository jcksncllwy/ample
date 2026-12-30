//
//  PopupPlayer+Animations.swift
//  Amperfy
//
//  Created by Maximilian Bauer on 12.02.24.
//  Copyright (c) 2024 Maximilian Bauer. All rights reserved.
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

extension PopupPlayerVC {
  static let displaStyleAnimationDuration = TimeInterval(0.2)

  func switchDisplayStyleOptionPersistent() {
    appDelegate.userStatistics.usedAction(.changePlayerDisplayStyle)
    var displayStyle = appDelegate.storage.settings.user.playerDisplayStyle
    displayStyle.switchToNextStyle()
    appDelegate.storage.settings.user.playerDisplayStyle = displayStyle
    changeDisplayStyleVisually(to: displayStyle, animated: true)
  }

  func changeDisplayStyleVisually(to displayStyle: PlayerDisplayStyle, animated: Bool = true) {
    var viewToDisapper: UIView?
    var artworkToDisapper: UIView?
    var containerToDisapper: UIView?
    var detailsContainerToDisapper: UIView?
    var favoriteToDisapper: UIView?
    var dislikeToDisapper: UIView?

    var viewToApper: UIView?
    var artworkToApper: UIView?
    var containerToApper: UIView?
    var detailsContainerToApper: UIView?
    var favoriteToApper: UIView?
    var dislikeToApper: UIView?

    switch displayStyle {
    case .compact:
      viewToDisapper = largePlayerPlaceholderView
      artworkToDisapper = largeCurrentlyPlayingView?.artworkImage
      containerToDisapper = largeCurrentlyPlayingView
      detailsContainerToDisapper = largeCurrentlyPlayingView?.detailsContainer
      favoriteToDisapper = largeCurrentlyPlayingView?.favoriteButton
      dislikeToDisapper = largeCurrentlyPlayingView?.dislikeButton
      viewToApper = tableView
      artworkToApper = currentlyPlayingTableCell?.artworkImage
      containerToApper = currentlyPlayingTableCell
      detailsContainerToApper = currentlyPlayingTableCell
      favoriteToApper = currentlyPlayingTableCell?.favoriteButton
      dislikeToApper = currentlyPlayingTableCell?.dislikeButton
      scrollToCurrentlyPlayingRow()
      currentlyPlayingTableCell?.refresh()
    case .large:
      viewToDisapper = tableView
      artworkToDisapper = currentlyPlayingTableCell?.artworkImage
      containerToDisapper = currentlyPlayingTableCell
      detailsContainerToDisapper = currentlyPlayingTableCell
      favoriteToDisapper = currentlyPlayingTableCell?.favoriteButton
      dislikeToDisapper = currentlyPlayingTableCell?.dislikeButton
      viewToApper = largePlayerPlaceholderView
      artworkToApper = largeCurrentlyPlayingView?.artworkImage
      containerToApper = largeCurrentlyPlayingView
      detailsContainerToApper = largeCurrentlyPlayingView?.detailsContainer
      favoriteToApper = largeCurrentlyPlayingView?.favoriteButton
      dislikeToApper = largeCurrentlyPlayingView?.dislikeButton
      largeCurrentlyPlayingView?.refresh()
    }

    guard let viewToDisapper = viewToDisapper,
          let viewToApper = viewToApper
    else { return }

    if animated {
      guard let artworkToDisapper = artworkToDisapper,
            let artworkToApper = artworkToApper,
            let detailsContainerToDisapper = detailsContainerToDisapper,
            let detailsContainerToApper = detailsContainerToApper,
            let favoriteToDisapper = favoriteToDisapper,
            let favoriteToApper = favoriteToApper,
            let dislikeToDisapper = dislikeToDisapper,
            let dislikeToApper = dislikeToApper
      else { return }

      // 1. Force autolayout to layout
      artworkToApper.layoutIfNeeded()
      // 2. Calculate source and target frames
      var artworkSourceFrame = view.convert(artworkToDisapper.frame, from: containerToDisapper)
      artworkSourceFrame = limitSizeToInsideThePlaceholder(
        targetFrame: artworkSourceFrame,
        placeholderFrame: largePlayerPlaceholderView.frame
      )
      var artworkTargetFrame = view.convert(artworkToApper.frame, from: containerToApper)
      artworkTargetFrame = limitSizeToInsideThePlaceholder(
        targetFrame: artworkTargetFrame,
        placeholderFrame: largePlayerPlaceholderView.frame
      )
      // 3. Create fake image and animate it
      animateArtwork(
        image: largeCurrentlyPlayingView?.artworkImage.image,
        sourceView: artworkToDisapper,
        targetView: artworkToApper,
        sourceFrame: artworkSourceFrame,
        targetFrame: artworkTargetFrame
      )

      favoriteToApper.layoutIfNeeded()
      var favoriteSourceFrame = view.convert(
        favoriteToDisapper.frame,
        from: detailsContainerToDisapper
      )
      favoriteSourceFrame = limitSizeToInsideThePlaceholder(
        targetFrame: favoriteSourceFrame,
        placeholderFrame: largePlayerPlaceholderView.frame
      )
      var favoriteTargetFrame = view.convert(favoriteToApper.frame, from: detailsContainerToApper)
      favoriteTargetFrame = limitSizeToInsideThePlaceholder(
        targetFrame: favoriteTargetFrame,
        placeholderFrame: largePlayerPlaceholderView.frame
      )
      animateFavorite(
        sourceView: favoriteToDisapper,
        targetView: favoriteToApper,
        sourceFrame: favoriteSourceFrame,
        targetFrame: favoriteTargetFrame
      )

      dislikeToApper.layoutIfNeeded()
      var dislikeSourceFrame = view.convert(
        dislikeToDisapper.frame,
        from: detailsContainerToDisapper
      )
      dislikeSourceFrame = limitSizeToInsideThePlaceholder(
        targetFrame: dislikeSourceFrame,
        placeholderFrame: largePlayerPlaceholderView.frame
      )
      var dislikeTargetFrame = view.convert(dislikeToApper.frame, from: detailsContainerToApper)
      dislikeTargetFrame = limitSizeToInsideThePlaceholder(
        targetFrame: dislikeTargetFrame,
        placeholderFrame: largePlayerPlaceholderView.frame
      )
      animateDislike(
        sourceView: dislikeToDisapper,
        targetView: dislikeToApper,
        sourceFrame: dislikeSourceFrame,
        targetFrame: dislikeTargetFrame
      )

      viewToDisapper.isHidden = false
      viewToApper.isHidden = false
      UIView.animate(
        withDuration: Self.displaStyleAnimationDuration * 2 / 3,
        delay: 0,
        animations: ({
          viewToDisapper.alpha = 0.0
        }),
        completion: nil
      )
      UIView.animate(
        withDuration: Self.displaStyleAnimationDuration * 2 / 3,
        delay: Self.displaStyleAnimationDuration / 3,
        animations: ({
          viewToApper.alpha = 1.0
        }),
        completion: nil
      )

    } else {
      viewToDisapper.alpha = 0.0
      viewToApper.alpha = 1.0
      viewToDisapper.isHidden = true
      viewToApper.isHidden = false
    }
  }

  private func limitSizeToInsideThePlaceholder(
    targetFrame: CGRect,
    placeholderFrame: CGRect
  )
    -> CGRect {
    if targetFrame.origin.y < placeholderFrame.origin.y - targetFrame.height {
      return CGRect(
        x: targetFrame.origin.x,
        y: placeholderFrame.origin.y - targetFrame.height,
        width: targetFrame.width,
        height: targetFrame.height
      )
    } else if targetFrame.origin.y > placeholderFrame.origin.y + placeholderFrame.height {
      return CGRect(
        x: targetFrame.origin.x,
        y: placeholderFrame.origin.y + placeholderFrame.height,
        width: targetFrame.width,
        height: targetFrame.height
      )
    } else {
      return targetFrame
    }
  }

  private func animateArtwork(
    image: UIImage?,
    sourceView: UIView,
    targetView: UIView,
    sourceFrame: CGRect,
    targetFrame: CGRect
  ) {
    // 3. Create a replica of the artwork
    let fakeImageView = RoundedImage(frame: sourceFrame)
    fakeImageView.backgroundColor = .clear
    fakeImageView.image = image
    fakeImageView.contentMode = .scaleAspectFill
    fakeImageView.clipsToBounds = true
    fakeImageView.alpha = sourceView.alpha

    // animate alpha for active lyrics view
    UIView.animate(withDuration: Self.displaStyleAnimationDuration, delay: 0, animations: {
      fakeImageView.alpha = targetView.alpha
    }, completion: { _ in
      fakeImageView.alpha = targetView.alpha
    })

    animatePlayStyleObject(
      object: fakeImageView,
      sourceView: sourceView,
      targetView: targetView,
      sourceFrame: sourceFrame,
      targetFrame: targetFrame
    )
  }

  private func animateFavorite(
    sourceView: UIView,
    targetView: UIView,
    sourceFrame: CGRect,
    targetFrame: CGRect
  ) {
    let fakeButton = UIButton(frame: sourceFrame)
    refreshFavoriteButton(button: fakeButton)
    animatePlayStyleObject(
      object: fakeButton,
      sourceView: sourceView,
      targetView: targetView,
      sourceFrame: sourceFrame,
      targetFrame: targetFrame
    )
  }

  private func animateDislike(
    sourceView: UIView,
    targetView: UIView,
    sourceFrame: CGRect,
    targetFrame: CGRect
  ) {
    let fakeButton = UIButton(frame: sourceFrame)
    refreshDislikeButton(button: fakeButton)
    animatePlayStyleObject(
      object: fakeButton,
      sourceView: sourceView,
      targetView: targetView,
      sourceFrame: sourceFrame,
      targetFrame: targetFrame
    )
  }

  private func animatePlayStyleObject(
    object: UIView,
    sourceView: UIView,
    targetView: UIView,
    sourceFrame: CGRect,
    targetFrame: CGRect
  ) {
    // the thumbs down of a podcast stays hidden
    let isHidden = sourceView.isHidden && targetView.isHidden
    sourceView.isHidden = true
    targetView.isHidden = true

    view.addSubview(object)

    UIView.animate(withDuration: Self.displaStyleAnimationDuration, delay: 0, animations: {
      object.frame = targetFrame
    }, completion: { _ in
      sourceView.isHidden = isHidden
      targetView.isHidden = isHidden
      object.removeFromSuperview()
    })
  }
}
