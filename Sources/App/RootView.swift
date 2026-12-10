import SwiftUI
import UIKit
import MediaPlayer

/// 根容器控制器：
/// Layer 0: 隐藏的 MPVolumeView（接管系统音量，保持 SystemPlaybackVolume 不变量）
/// Layer 1: RootNavigationController（原生侧滑返回 + RootTabBarController）
/// Layer 2: VideoStageViewController（全屏视频舞台 + 迷你胶囊，未激活区域穿透点击）
/// Layer 3: 全局 GlassToastView + 分享面板层
@MainActor
final class RootContainerViewController: UIViewController {
    let navigationHost = RootNavigationController()
    let tabHost = RootTabBarController()
    let stageController = VideoStageViewController()

    private let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 30))
    private let toastView = GlassToastView()
    private var shareOverlayHost: UIHostingController<AnyView>?
    private var toastObserver: ObservationToken?
    private var shareObserver: ObservationToken?
    private var stageObserver: ObservationToken?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground

        // Layer 0: 系统音量宿主
        volumeView.showsVolumeSlider = true
        volumeView.isUserInteractionEnabled = false
        volumeView.accessibilityElementsHidden = true
        volumeView.alpha = 0.01
        view.addSubview(volumeView)
        SystemPlaybackVolume.shared.attach(volumeView)

        // Layer 1: 根导航栈 + 原生 UITabBarController
        navigationHost.setViewControllers([tabHost], animated: false)
        addChild(navigationHost)
        view.addSubview(navigationHost.view)
        navigationHost.didMove(toParent: self)

        AppRouter.shared.rootContainer = self
        AppRouter.shared.navigationController = navigationHost
        AppRouter.shared.tabBarController = tabHost

        // Layer 2: 120Hz UIKit 视频舞台
        addChild(stageController)
        view.addSubview(stageController.view)
        stageController.didMove(toParent: self)
        VideoStage.shared.attach(stageController)

        // Layer 3: 全局 Toast
        view.addSubview(toastView)

        // 观察全局 Toast 与分享面板
        toastObserver = ObservationToken {
            _ = ToastCenter.shared.message
        } apply: { [weak self] in
            self?.toastView.show(ToastCenter.shared.message)
        }

        shareObserver = ObservationToken {
            _ = ShareCenter.shared.payload
        } apply: { [weak self] in
            self?.syncSharePanel()
        }

        stageObserver = ObservationToken {
            _ = VideoStage.shared.coversApp
            _ = VideoStage.shared.showsMini
        } apply: { [weak self] in
            guard let self else { return }
            self.navigationHost.view.accessibilityElementsHidden = VideoStage.shared.coversApp
            self.stageController.updateCapsuleLift(isAtRoot: self.navigationHost.viewControllers.count <= 1)
            self.view.setNeedsLayout()
        }
    }

    deinit {
        let v = volumeView
        Task { @MainActor in SystemPlaybackVolume.shared.detach(v) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        navigationHost.view.frame = view.bounds
        stageController.view.frame = view.bounds
        shareOverlayHost?.view.frame = view.bounds

        let toastSize = toastView.intrinsicContentSize
        let bottomPad: CGFloat = VideoStage.shared.showsMini ? 176 : 110
        toastView.frame = CGRect(
            x: (view.bounds.width - toastSize.width) / 2,
            y: view.bounds.height - view.safeAreaInsets.bottom - bottomPad - toastSize.height,
            width: toastSize.width,
            height: toastSize.height
        )
    }

    private func syncSharePanel() {
        if ShareCenter.shared.payload != nil {
            if shareOverlayHost == nil {
                let host = UIHostingController(rootView: AnyView(
                    SharePanelLayer()
                        .environment(\.accent, Theme.currentAccent)
                ))
                host.view.backgroundColor = .clear
                host.view.frame = view.bounds
                addChild(host)
                view.addSubview(host.view)
                host.didMove(toParent: self)
                shareOverlayHost = host
            }
        } else if let host = shareOverlayHost {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            shareOverlayHost = nil
        }
    }
}

/// 根导航控制器：隐藏默认导航栏，直连 BackGesture（彻底取代 BackGestureEnabler）
@MainActor
final class RootNavigationController: UINavigationController, UINavigationControllerDelegate {
    override func viewDidLoad() {
        super.viewDidLoad()
        isNavigationBarHidden = true
        delegate = self
        BackGesture.shared.attach(to: self)
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        let atRoot = viewControllers.count <= 1
        VideoStage.shared.updateCapsuleLift(isAtRoot: atRoot)
    }
}

/// iOS 26 原生 UITabBarController：
/// - 使用原生 `UITab` / `UISearchTab` 呈现 Liquid Glass 底栏
/// - 点击搜索 Tab 保留当前栏目并直接推入 SearchViewController
/// - 动态重选或带红点切入时触发刷新
@MainActor
final class RootTabBarController: UITabBarController, UITabBarControllerDelegate {
    private let homeVC = HomeViewController()
    private let dynamicVC = DynamicViewController()
    private lazy var mineVC = NewBiHostingController(rootView: MineView(), showsNavigationBar: false)
    private let searchPlaceholderVC = UIViewController()

    private var homeTab: UITab!
    private var dynamicTab: UITab!
    private var mineTab: UITab!
    private var searchTab: UISearchTab!
    private var currentAppTab: AppTab = .home
    private var badgeObserver: ObservationToken?

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.backgroundColor = Theme.uiBackground

        homeTab = UITab(title: "首页", image: UIImage(systemName: "house"), identifier: AppTab.home.rawValue) { [weak self] _ in
            self?.homeVC ?? UIViewController()
        }
        dynamicTab = UITab(title: "动态", image: UIImage(systemName: "safari"), identifier: AppTab.dynamic.rawValue) { [weak self] _ in
            self?.dynamicVC ?? UIViewController()
        }
        mineTab = UITab(title: "我的", image: UIImage(systemName: "person"), identifier: AppTab.mine.rawValue) { [weak self] _ in
            self?.mineVC ?? UIViewController()
        }
        searchTab = UISearchTab(title: "搜索", image: UIImage(systemName: "magnifyingglass"), identifier: AppTab.search.rawValue) { [weak self] _ in
            self?.searchPlaceholderVC ?? UIViewController()
        }

        tabs = [homeTab, dynamicTab, mineTab, searchTab]
        selectedTab = homeTab
        tabBarMinimizeBehavior = .never

        badgeObserver = ObservationToken {
            _ = DynamicBadge.shared.hasNew
        } apply: { [weak self] in
            self?.updateDynamicBadge()
        }
        updateDynamicBadge()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        applyCompactBadgeStyle()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyCompactBadgeStyle()
    }

    func selectAppTab(_ tab: AppTab) {
        switch tab {
        case .home:
            currentAppTab = .home
            selectedTab = homeTab
        case .dynamic:
            let shouldRefresh = currentAppTab == .dynamic || DynamicBadge.shared.hasNew
            currentAppTab = .dynamic
            selectedTab = dynamicTab
            if shouldRefresh { dynamicVC.triggerRefresh() }
        case .mine:
            currentAppTab = .mine
            selectedTab = mineTab
        case .search:
            AppRouter.shared.push(.search)
        }
        updateDynamicBadge()
    }

    private func updateDynamicBadge() {
        dynamicTab?.badgeValue = (DynamicBadge.shared.hasNew && currentAppTab != .dynamic) ? "●" : nil
        applyCompactBadgeStyle()
    }

    private func applyCompactBadgeStyle() {
        guard let items = tabBar.items, items.count > 1 else { return }
        let item = items[1]
        item.badgeColor = .clear
        for state: UIControl.State in [.normal, .selected] {
            item.setBadgeTextAttributes([
                .font: UIFont.systemFont(ofSize: 10),
                .foregroundColor: UIColor.systemRed,
            ], for: state)
        }
    }

    // MARK: UITabBarControllerDelegate

    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        if tab.identifier == AppTab.search.rawValue {
            if AppRouter.shared.isAtRoot {
                AppRouter.shared.push(.search)
            }
            return false
        }
        if tab.identifier == AppTab.dynamic.rawValue {
            if currentAppTab == .dynamic || DynamicBadge.shared.hasNew {
                dynamicVC.triggerRefresh()
            }
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?) {
        if let appTab = AppTab(rawValue: selectedTab.identifier) {
            currentAppTab = appTab
        }
        updateDynamicBadge()
    }
}
