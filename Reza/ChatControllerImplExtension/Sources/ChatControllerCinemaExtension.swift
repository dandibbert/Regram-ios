import Foundation
import UIKit
import SwiftSignalKit
import Postbox
import Display
import AsyncDisplayKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import AccountContext
import ChatControllerInteraction
import AppBundle
import GalleryUI
import ContextUI
import MediaResources
import RGCinemaCore
import RGCinemaUI

private final class CinemaReturnPillButton: UIButton {
    private let blurView: UIVisualEffectView
    private let iconView: UIImageView
    private let labelView: UILabel

    init(isDark: Bool, accentColor: UIColor) {
        self.blurView = UIVisualEffectView(effect: UIBlurEffect(style: isDark ? .systemMaterialDark : .systemMaterialLight))
        self.iconView = UIImageView(image: UIImage(systemName: "film"))
        self.labelView = UILabel()
        super.init(frame: .zero)

        self.layer.cornerRadius = 18.0
        self.layer.shadowColor = UIColor.black.cgColor
        self.layer.shadowOpacity = 0.18
        self.layer.shadowRadius = 10.0
        self.layer.shadowOffset = CGSize(width: 0, height: 3)

        self.blurView.isUserInteractionEnabled = false
        self.blurView.clipsToBounds = true
        self.blurView.layer.cornerRadius = 18.0
        self.blurView.layer.borderWidth = 0.5
        self.blurView.layer.borderColor = (isDark ? UIColor.white : UIColor.black).withAlphaComponent(0.14).cgColor
        self.addSubview(self.blurView)

        self.iconView.contentMode = .scaleAspectFit
        self.iconView.tintColor = accentColor
        self.iconView.isUserInteractionEnabled = false
        self.addSubview(self.iconView)

        self.labelView.text = "返回影院模式"
        self.labelView.font = UIFont.systemFont(ofSize: 13.0, weight: .semibold)
        self.labelView.textColor = isDark ? .white : UIColor(white: 0.1, alpha: 1.0)
        self.labelView.isUserInteractionEnabled = false
        self.addSubview(self.labelView)

        self.sizeToFitContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateTheme(isDark: Bool, accentColor: UIColor) {
        self.blurView.effect = UIBlurEffect(style: isDark ? .systemMaterialDark : .systemMaterialLight)
        self.blurView.layer.borderColor = (isDark ? UIColor.white : UIColor.black).withAlphaComponent(0.14).cgColor
        self.iconView.tintColor = accentColor
        self.labelView.textColor = isDark ? .white : UIColor(white: 0.1, alpha: 1.0)
    }

    func sizeToFitContent() {
        let labelSize = self.labelView.sizeThatFits(CGSize(width: 240, height: 36))
        let iconSize: CGFloat = 15.0
        let horizontalPad: CGFloat = 14.0
        let spacing: CGFloat = 6.0
        let width = horizontalPad * 2 + iconSize + spacing + labelSize.width
        let height: CGFloat = 36.0
        self.bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        self.blurView.frame = self.bounds
        self.iconView.frame = CGRect(x: horizontalPad, y: (height - iconSize) / 2.0, width: iconSize, height: iconSize)
        self.labelView.frame = CGRect(
            x: self.iconView.frame.maxX + spacing,
            y: (height - labelSize.height) / 2.0,
            width: labelSize.width,
            height: labelSize.height
        )
    }
}

extension ChatControllerImpl {
    var isCurrentCinemaChannel: Bool {
        guard case .standard(.default) = self.mode,
              case let .peer(peerId) = self.chatLocation,
              peerId.namespace == Namespaces.Peer.CloudChannel else {
            return false
        }
        return CinemaPreferencesStore.shared.isCinemaChannel(
            accountId: self.context.account.peerId.toInt64(),
            peerId: peerId.toInt64()
        )
    }

    var isCinemaOverlayActive: Bool {
        guard let overlay = self.cinemaOverlayController else { return false }
        return !overlay.view.isHidden && overlay.view.superview != nil
    }

    func setupCinemaObserverIfNeeded() {
        if self.cinemaPreferencesObserver == nil {
            self.cinemaLastObservedEnabled = self.isCurrentCinemaChannel
            self.cinemaPreferencesObserver = NotificationCenter.default.addObserver(
                forName: CinemaPreferencesStore.didChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                let enabled = self.isCurrentCinemaChannel
                if enabled && !self.cinemaLastObservedEnabled {
                    self.cinemaOverlayManuallyHidden = false
                }
                self.cinemaLastObservedEnabled = enabled
                self.syncCinemaOverlayVisibility()
            }
        }
        if self.subject != nil && self.isCurrentCinemaChannel {
            self.cinemaOverlayManuallyHidden = true
        }
        self.syncCinemaOverlayVisibility()
    }

    func cleanupCinemaResources() {
        if let observer = self.cinemaPreferencesObserver {
            NotificationCenter.default.removeObserver(observer)
            self.cinemaPreferencesObserver = nil
        }
        if let overlay = self.cinemaOverlayController {
            overlay.willMove(toParent: nil)
            overlay.view.removeFromSuperview()
            overlay.removeFromParent()
            self.cinemaOverlayController = nil
        }
        self.cinemaReturnBannerView?.removeFromSuperview()
        self.cinemaReturnBannerView = nil
    }

    func updateCinemaThemeIfNeeded() {
        self.cinemaOverlayController?.updateTheme(self.presentationData.theme)
        if let pill = self.cinemaReturnBannerView as? CinemaReturnPillButton {
            pill.updateTheme(
                isDark: self.presentationData.theme.overallDarkAppearance,
                accentColor: self.presentationData.theme.list.itemAccentColor
            )
        }
    }

    func syncCinemaOverlayVisibility() {
        guard case .standard(.default) = self.mode,
              case let .peer(peerId) = self.chatLocation,
              peerId.namespace == Namespaces.Peer.CloudChannel else {
            teardownCinemaOverlayAndBanner()
            self.setDisplayNavigationBar(true, transition: .immediate)
            return
        }

        let enabled = self.isCurrentCinemaChannel
        if !enabled {
            teardownCinemaOverlayAndBanner()
            self.setDisplayNavigationBar(true, transition: .immediate)
            self.updateStatusBarPresentation(animated: false)
            return
        }

        if !self.cinemaOverlayManuallyHidden {
            if self.cinemaOverlayController == nil {
                let controller = CinemaChannelController(
                    context: self.context,
                    peerId: peerId,
                    parentNavigationController: { [weak self] in
                        self?.effectiveNavigationController
                    },
                    onPopBack: { [weak self] in
                        let _ = (self?.navigationController as? NavigationController)?.popViewController(animated: true)
                    },
                    onSwitchToChat: { [weak self] in
                        guard let self else { return }
                        self.cinemaOverlayManuallyHidden = true
                        self.syncCinemaOverlayVisibility()
                    },
                    onLocateMessage: { [weak self] messageId in
                        guard let self else { return }
                        self.cinemaOverlayManuallyHidden = true
                        self.syncCinemaOverlayVisibility()
                        self.navigateToMessage(
                            messageLocation: .id(messageId, NavigateToMessageParams(timestamp: nil, quote: nil)),
                            animated: true,
                            forceInCurrentChat: true
                        )
                    },
                    onDisableCinemaMode: { [weak self] in
                        guard let self else { return }
                        CinemaPreferencesStore.shared.setCinemaChannel(
                            false,
                            accountId: self.context.account.peerId.toInt64(),
                            peerId: peerId.toInt64()
                        )
                    },
                    onPlayVideoMessage: { [weak self] message, resumeTimecode, onProgressUpdate, onPlaybackCompleted, onDismissed in
                        self?.presentCinemaVideoMessage(
                            message,
                            resumeTimecode: resumeTimecode,
                            onProgressUpdate: onProgressUpdate,
                            onPlaybackCompleted: onPlaybackCompleted,
                            onDismissed: onDismissed
                        )
                    }
                )
                self.cinemaOverlayController = controller
            }

            if let overlay = self.cinemaOverlayController {
                if overlay.parent !== self {
                    self.addChild(overlay)
                    overlay.didMove(toParent: self)
                }
                if overlay.view.superview !== self.view {
                    overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    overlay.view.frame = self.view.bounds
                    self.view.addSubview(overlay.view)
                }
                overlay.view.isHidden = false
                self.view.bringSubviewToFront(overlay.view)
                if let validLayout = self.validLayout {
                    overlay.containerLayoutUpdated(validLayout, transition: .immediate)
                }
            }

            self.cinemaReturnBannerView?.isHidden = true
            self.chatDisplayNode.dismissInput()
            self.setDisplayNavigationBar(false, transition: .immediate)
            self.updateStatusBarPresentation(animated: false)
        } else {
            self.cinemaOverlayController?.view.isHidden = true
            self.setDisplayNavigationBar(true, transition: .immediate)
            self.ensureCinemaReturnBannerVisible()
            self.updateStatusBarPresentation(animated: false)
        }
    }

    func layoutCinemaOverlayIfNeeded(_ layout: ContainerViewLayout, navigationBarHeight: CGFloat, transition: ContainedViewLayoutTransition) {
        if let overlay = self.cinemaOverlayController, !overlay.view.isHidden {
            overlay.view.frame = CGRect(origin: .zero, size: layout.size)
            overlay.containerLayoutUpdated(layout, transition: transition)
            if overlay.view.superview === self.view {
                self.view.bringSubviewToFront(overlay.view)
            }
        }
        if let banner = self.cinemaReturnBannerView, !banner.isHidden {
            let bannerSize = banner.bounds.size
            let topBase = max(navigationBarHeight, layout.safeInsets.top + 44.0)
            banner.frame = CGRect(
                x: floor((layout.size.width - bannerSize.width) / 2.0),
                y: topBase + 10.0,
                width: bannerSize.width,
                height: bannerSize.height
            )
            self.view.bringSubviewToFront(banner)
        }
    }

    func cinemaContextMenuItems() -> [ContextMenuItem] {
        guard case .standard(.default) = self.mode,
              case let .peer(peerId) = self.chatLocation,
              peerId.namespace == Namespaces.Peer.CloudChannel,
              let channel = self.presentationInterfaceState.renderedPeer?.chatMainPeer as? TelegramChannel,
              !channel.isMonoForum,
              !channel.flags.contains(.hasGeo) else {
            return []
        }

        let accountId = self.context.account.peerId.toInt64()
        let channelPeerId = peerId.toInt64()
        let isCinema = CinemaPreferencesStore.shared.isCinemaChannel(accountId: accountId, peerId: channelPeerId)
        var result: [ContextMenuItem] = []

        if isCinema {
            if self.cinemaOverlayManuallyHidden {
                result.append(.action(ContextMenuActionItem(
                    text: "返回影院模式",
                    icon: { theme in
                        generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Play"), color: theme.contextMenu.primaryColor)
                    },
                    action: { [weak self] _, f in
                        f(.default)
                        self?.cinemaOverlayManuallyHidden = false
                        self?.syncCinemaOverlayVisibility()
                    }
                )))
            }
            result.append(.action(ContextMenuActionItem(
                text: "取消影院频道",
                icon: { theme in
                    generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Pause"), color: theme.contextMenu.primaryColor)
                },
                action: { _, f in
                    f(.default)
                    CinemaPreferencesStore.shared.setCinemaChannel(false, accountId: accountId, peerId: channelPeerId)
                }
            )))
        } else {
            result.append(.action(ContextMenuActionItem(
                text: "设为影院频道",
                icon: { theme in
                    generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Play"), color: theme.contextMenu.primaryColor)
                },
                action: { [weak self] _, f in
                    f(.default)
                    self?.cinemaOverlayManuallyHidden = false
                    CinemaPreferencesStore.shared.setCinemaChannel(true, accountId: accountId, peerId: channelPeerId)
                    self?.syncCinemaOverlayVisibility()
                }
            )))
        }
        return result
    }

    private func teardownCinemaOverlayAndBanner() {
        if let overlay = self.cinemaOverlayController {
            if let presented = self.presentedViewController, !presented.isBeingDismissed {
                self.dismiss(animated: true, completion: nil)
            }
            overlay.view.isHidden = true
            overlay.willMove(toParent: nil)
            overlay.view.removeFromSuperview()
            overlay.removeFromParent()
            self.cinemaOverlayController = nil
        }
        self.cinemaReturnBannerView?.isHidden = true
        self.cinemaReturnBannerView?.removeFromSuperview()
        self.cinemaReturnBannerView = nil
    }

    private func ensureCinemaReturnBannerVisible() {
        let banner: CinemaReturnPillButton
        if let existing = self.cinemaReturnBannerView as? CinemaReturnPillButton {
            banner = existing
        } else {
            banner = CinemaReturnPillButton(
                isDark: self.presentationData.theme.overallDarkAppearance,
                accentColor: self.presentationData.theme.list.itemAccentColor
            )
            banner.addTarget(self, action: #selector(self.cinemaReturnBannerTapped), for: .touchUpInside)
            self.cinemaReturnBannerView = banner
        }
        banner.updateTheme(
            isDark: self.presentationData.theme.overallDarkAppearance,
            accentColor: self.presentationData.theme.list.itemAccentColor
        )
        if banner.superview !== self.view {
            self.view.addSubview(banner)
        }
        banner.isHidden = false
        if let layout = self.validLayout {
            let navHeight = self.navigationLayout(layout: layout).navigationFrame.maxY
            let topBase = max(navHeight, layout.safeInsets.top + 44.0)
            let bannerSize = banner.bounds.size
            banner.frame = CGRect(
                x: floor((layout.size.width - bannerSize.width) / 2.0),
                y: topBase + 10.0,
                width: bannerSize.width,
                height: bannerSize.height
            )
        }
        self.view.bringSubviewToFront(banner)
    }

    @objc private func cinemaReturnBannerTapped() {
        self.cinemaOverlayManuallyHidden = false
        self.syncCinemaOverlayVisibility()
    }

    private func presentCinemaVideoMessage(
        _ message: Message,
        resumeTimecode: Double?,
        onProgressUpdate: @escaping (Double?) -> Void,
        onPlaybackCompleted: @escaping (_ dismissCurrentPlayer: @escaping () -> Void) -> Void,
        onDismissed: @escaping () -> Void
    ) {
        if let active = self.activeCinemaGalleryController {
            active.dismissFromCinema()
            self.activeCinemaGalleryController = nil
        }

        let navController = self.effectiveNavigationController
        let actionInteraction = GalleryControllerActionInteraction(
            openUrl: { [weak self] url, concealed, forceExternal in
                self?.openUrl(url, concealed: concealed, forceExternal: forceExternal, message: nil)
            },
            openUrlIn: { [weak self] url in
                self?.openUrlIn(url)
            },
            openPeerMention: { [weak self] mention in
                self?.controllerInteraction?.openPeerMention(mention, nil)
            },
            openPeer: { [weak self] peer in
                self?.controllerInteraction?.openPeer(peer, .default, nil, .default)
            },
            openHashtag: { [weak self] peerName, hashtag in
                self?.controllerInteraction?.openHashtag(peerName, hashtag)
            },
            openBotCommand: { [weak self] command in
                self?.controllerInteraction?.sendBotCommand(nil, command)
            },
            openAd: { [weak self] messageId in
                self?.controllerInteraction?.activateAdAction(messageId, nil, true, true)
            },
            addContact: { [weak self] phoneNumber in
                self?.controllerInteraction?.addContact(phoneNumber)
            },
            storeMediaPlaybackState: { [weak self] msgId, timestamp, playbackRate in
                if let self {
                    var storedState: MediaPlaybackStoredState?
                    if let timestamp {
                        storedState = MediaPlaybackStoredState(timestamp: timestamp, playbackRate: AudioPlaybackRate(playbackRate))
                    }
                    let _ = updateMediaPlaybackStoredStateInteractively(engine: self.context.engine, messageId: msgId, state: storedState).startStandalone()
                }
                if msgId == message.id {
                    onProgressUpdate(timestamp)
                }
            },
            editMedia: { _, _, _ in },
            updateCanReadHistory: { _ in },
            sendSticker: nil
        )

        let galleryController = GalleryController(
            context: self.context,
            source: .standaloneMessage(message, nil),
            streamSingleVideo: true,
            timecode: resumeTimecode,
            replaceRootController: { [weak navController] controller, ready in
                navController?.replaceTopController(controller, animated: false, ready: ready)
            },
            baseNavigationController: navController,
            actionInteraction: actionInteraction
        )
        galleryController.temporaryDoNotWaitForReady = true

        galleryController.onVideoPlaybackCompleted = { [weak galleryController] completedMessageId in
            guard completedMessageId == message.id else { return }
            onPlaybackCompleted {
                galleryController?.dismissFromCinema()
            }
        }
        galleryController.onDismissed = { [weak self] in
            if self?.activeCinemaGalleryController === galleryController {
                self?.activeCinemaGalleryController = nil
            }
            onDismissed()
        }

        self.activeCinemaGalleryController = galleryController
        let presenter = (navController?.topViewController as? ViewController) ?? self
        presenter.present(galleryController, in: .window(.root), blockInteraction: true)
    }
}
