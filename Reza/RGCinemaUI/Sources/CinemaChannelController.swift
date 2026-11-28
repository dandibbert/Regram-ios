import Foundation
import UIKit
import SwiftUI
import Display
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import RGCinemaCore

public final class CinemaChannelController: ViewController {
    public let viewModel: CinemaChannelViewModel
    private let safeAreaModel = CinemaSafeAreaModel()
    private var hostingController: UIHostingController<CinemaLibraryRootView>?

    public init(
        context: AccountContext,
        peerId: PeerId,
        parentNavigationController: @escaping () -> NavigationController?,
        onPopBack: @escaping () -> Void,
        onSwitchToChat: @escaping () -> Void,
        onLocateMessage: @escaping (MessageId) -> Void,
        onDisableCinemaMode: @escaping () -> Void,
        onPlayVideoMessage: @escaping (
            _ message: Message,
            _ resumeTimecode: Double?,
            _ onProgressUpdate: @escaping (Double?) -> Void,
            _ onPlaybackCompleted: @escaping (_ dismissCurrentPlayer: @escaping () -> Void) -> Void,
            _ onDismissed: @escaping () -> Void
        ) -> Void
    ) {
        let vm = CinemaChannelViewModel(context: context, peerId: peerId)
        self.viewModel = vm

        super.init(navigationBarPresentationData: nil)
        self.displayNavigationBar = false
        self.statusBar.statusBarStyle = vm.isDarkTheme ? .White : .Black

        vm.onPopBack = onPopBack
        vm.onSwitchToChat = onSwitchToChat
        vm.onLocateMessage = onLocateMessage
        vm.onDisableCinemaMode = onDisableCinemaMode
        vm.onPlayVideoMessage = onPlayVideoMessage
        vm.onOpenSeriesDetail = { [weak self] series in
            guard let self, let nav = parentNavigationController() else { return }
            let detail = CinemaDetailController(viewModel: vm, initialSeries: series)
            nav.pushViewController(detail)
        }
    }

    @available(*, unavailable)
    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func loadDisplayNode() {
        super.loadDisplayNode()
        self.displayNode.backgroundColor = .clear
        self.displayNode.view.clipsToBounds = true

        let rootView = CinemaLibraryRootView(viewModel: self.viewModel, safeArea: self.safeAreaModel)
        let hc = UIHostingController(rootView: rootView)
        hc.view.backgroundColor = .clear
        hc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.addChild(hc)
        hc.view.frame = self.displayNode.bounds
        self.displayNode.view.addSubview(hc.view)
        hc.didMove(toParent: self)
        self.hostingController = hc
    }

    override public func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateSafeAreaModel(layout: self.currentlyAppliedLayout)
    }

    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.hostingController?.view.frame = CGRect(origin: .zero, size: layout.size)
        updateSafeAreaModel(layout: layout)
    }

    override public func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if self.presentedViewController != nil {
            super.dismiss(animated: flag, completion: completion)
            return
        }
        if let hosted = self.hostingController, hosted.presentedViewController != nil {
            hosted.dismiss(animated: flag, completion: completion)
            return
        }
        if let root = self.view.window?.rootViewController, root.presentedViewController != nil {
            root.dismiss(animated: flag, completion: completion)
            return
        }
        completion?()
    }

    public func refreshOnAppear() {
        self.viewModel.refreshOnAppear()
    }

    public func updateTheme(_ theme: PresentationTheme) {
        self.viewModel.updateTheme(theme)
        self.statusBar.statusBarStyle = theme.overallDarkAppearance ? .White : .Black
    }

    private func updateSafeAreaModel(layout: ContainerViewLayout?) {
        let viewInsets = self.isViewLoaded ? self.view.safeAreaInsets : .zero
        let top = max(layout?.safeInsets.top ?? 0, viewInsets.top)
        let bottom = max(layout?.safeInsets.bottom ?? 0, viewInsets.bottom)
        let left = max(layout?.safeInsets.left ?? 0, viewInsets.left)
        let right = max(layout?.safeInsets.right ?? 0, viewInsets.right)
        self.safeAreaModel.update(top: top, bottom: bottom, left: left, right: right)
    }
}

public final class CinemaDetailController: ViewController {
    private let viewModel: CinemaChannelViewModel
    private let initialSeries: CinemaSeries
    private let safeAreaModel = CinemaSafeAreaModel()
    private var hostingController: UIHostingController<CinemaSeriesDetailScreen>?

    public init(viewModel: CinemaChannelViewModel, initialSeries: CinemaSeries) {
        self.viewModel = viewModel
        self.initialSeries = initialSeries
        super.init(navigationBarPresentationData: nil)
        self.displayNavigationBar = false
        self.statusBar.statusBarStyle = .White
    }

    @available(*, unavailable)
    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public var interactiveNavivationGestureEdgeWidth: InteractiveTransitionGestureRecognizerEdgeWidth? {
        return .widthMultiplier(factor: 0.35, min: 16.0, max: 200.0)
    }

    override public func loadDisplayNode() {
        super.loadDisplayNode()
        self.displayNode.backgroundColor = .black

        let rootView = CinemaSeriesDetailScreen(
            viewModel: self.viewModel,
            initialSeries: self.initialSeries,
            safeArea: self.safeAreaModel,
            onBack: { [weak self] in
                (self?.navigationController as? NavigationController)?.popViewController(animated: true)
            },
            onLocateAndPop: { [weak self] messageId in
                guard let self else { return }
                (self.navigationController as? NavigationController)?.popViewController(animated: false)
                self.viewModel.onLocateMessage?(messageId)
            }
        )
        let hc = UIHostingController(rootView: rootView)
        hc.view.backgroundColor = .clear
        hc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.addChild(hc)
        hc.view.frame = self.displayNode.bounds
        self.displayNode.view.addSubview(hc.view)
        hc.didMove(toParent: self)
        self.hostingController = hc
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.viewModel.refreshOnAppear()
    }

    override public func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateSafeAreaModel(layout: self.currentlyAppliedLayout)
    }

    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.hostingController?.view.frame = CGRect(origin: .zero, size: layout.size)
        updateSafeAreaModel(layout: layout)
    }

    override public func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if self.presentedViewController != nil {
            super.dismiss(animated: flag, completion: completion)
            return
        }
        if let hosted = self.hostingController, hosted.presentedViewController != nil {
            hosted.dismiss(animated: flag, completion: completion)
            return
        }
        if let root = self.view.window?.rootViewController, root.presentedViewController != nil {
            root.dismiss(animated: flag, completion: completion)
            return
        }
        super.dismiss(animated: flag, completion: completion)
    }

    private func updateSafeAreaModel(layout: ContainerViewLayout?) {
        let viewInsets = self.isViewLoaded ? self.view.safeAreaInsets : .zero
        let top = max(layout?.safeInsets.top ?? 0, viewInsets.top)
        let bottom = max(layout?.safeInsets.bottom ?? 0, viewInsets.bottom)
        let left = max(layout?.safeInsets.left ?? 0, viewInsets.left)
        let right = max(layout?.safeInsets.right ?? 0, viewInsets.right)
        self.safeAreaModel.update(top: top, bottom: bottom, left: left, right: right)
    }
}
