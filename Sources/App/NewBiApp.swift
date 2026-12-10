import UIKit
import AVFoundation
import CryptoKit

/// 纯 UIKit 应用入口（保留测试宿主隔离、后台下载事件与屏幕方向控制）
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    /// 测试宿主不启动真实首页和账号刷新，避免干扰可控网络响应。
    static var isUnitTestHost: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["NEWBI_UNIT_TESTS"] == "1"
        #else
        false
        #endif
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        guard !Self.isUnitTestHost else { return true }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        _ = NetworkStatus.shared
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Orientation.allowed
    }

    /// 离线缓存在后台下完后系统唤醒 App：交给下载管理器处理完事件再回调
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        DownloadManager.shared.backgroundCompletion = completionHandler
    }
}

/// 纯 UIKit Scene 生命周期：完整迁移冷启动深链、运行中深链、剪贴板抢占、登录态恢复与外观主题同步
@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var clipboardTask: Task<Void, Never>?
    private var externalLinkTask: Task<Void, Never>?
    private var clipboardChangeCount: Int?
    private var networkObserver: ObservationToken?
    private var sessionObserver: ObservationToken?
    nonisolated(unsafe) private var defaultsObserver: (any NSObjectProtocol)?
    private var lastClipboardAutoOpen: Bool = UserDefaults.standard.bool(forKey: "clipboardVideoAutoOpen")

    private var clipboardVideoAutoOpen: Bool {
        UserDefaults.standard.bool(forKey: "clipboardVideoAutoOpen")
    }

    private var clipboardVideoLastDigest: String {
        get { UserDefaults.standard.string(forKey: "clipboardVideoLastDigest") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardVideoLastDigest") }
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: windowScene)
        self.window = win

        if AppDelegate.isUnitTestHost {
            let empty = UIViewController()
            empty.view.backgroundColor = .clear
            win.rootViewController = empty
            win.makeKeyAndVisible()
            return
        }

        let root = RootContainerViewController()
        win.rootViewController = root
        applyAppearance()
        win.makeKeyAndVisible()

        // 启动账号与网络恢复观察
        let store = AppRouter.shared.session
        Task { await store.bootstrap() }

        networkObserver = ObservationToken {
            _ = NetworkStatus.shared.isOnline
        } apply: {
            if NetworkStatus.shared.isOnline, store.needsRetry {
                Task { await store.refresh() }
            }
        }

        sessionObserver = ObservationToken {
            _ = store.mid
            _ = store.isLoggedIn
        } apply: {
            Task {
                await DynamicBadge.shared.check(mid: store.mid)
                await MessageBadge.shared.check(loggedIn: store.isLoggedIn)
            }
        }

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                AppearancePalette.shared.syncFromDefaults()
                self.applyAppearance()
                let enabled = self.clipboardVideoAutoOpen
                if enabled != self.lastClipboardAutoOpen {
                    self.lastClipboardAutoOpen = enabled
                    self.clipboardTask?.cancel()
                    if enabled {
                        self.clipboardChangeCount = nil
                        self.checkClipboardVideo()
                    }
                }
            }
        }

        // 冷启动深链：抢占剪贴板任务
        if let url = connectionOptions.urlContexts.first?.url {
            handleIncomingExternalURL(url)
        } else {
            checkClipboardVideo()
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard !AppDelegate.isUnitTestHost, let url = URLContexts.first?.url else { return }
        handleIncomingExternalURL(url)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard !AppDelegate.isUnitTestHost else { return }
        Credentials.retryPendingSave()
        SystemPlaybackVolume.shared.refresh()
        if let windowScene = scene as? UIWindowScene {
            Orientation.restore(in: windowScene)
        }
        checkClipboardVideo()

        let store = AppRouter.shared.session
        Task {
            await DynamicBadge.shared.check(mid: store.mid)
            await MessageBadge.shared.check(loggedIn: store.isLoggedIn)
            if store.needsRetry {
                await store.refresh()
            }
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        clipboardTask?.cancel()
        guard let model = VideoStage.shared.model else { return }
        model.flushProgress()
        let backgroundPlay = UserDefaults.standard.object(forKey: "backgroundPlay") as? Bool ?? true
        if !backgroundPlay, !model.player.isPictureInPictureActive {
            model.player.pause()
        }
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    private func applyAppearance() {
        AppearancePalette.shared.syncFromDefaults()
        window?.overrideUserInterfaceStyle = AppearancePalette.shared.interfaceStyle
        window?.tintColor = Theme.currentUIAccent
    }

    // MARK: 深链与剪贴板（保留抢占、分 P 校验与防重语义）

    private func handleIncomingExternalURL(_ url: URL) {
        clipboardTask?.cancel()
        clipboardChangeCount = UIPasteboard.general.changeCount
        externalLinkTask?.cancel()
        externalLinkTask = Task { @MainActor [weak self] in
            await self?.openExternal(url)
        }
    }

    private func checkClipboardVideo() {
        guard clipboardVideoAutoOpen, window?.windowScene?.activationState == .foregroundActive else { return }
        let pasteboard = UIPasteboard.general
        guard clipboardChangeCount != pasteboard.changeCount else { return }
        clipboardChangeCount = pasteboard.changeCount
        guard pasteboard.hasStrings || pasteboard.hasURLs else { return }
        guard let text = pasteboard.string ?? pasteboard.url?.absoluteString,
              let candidate = ClipboardVideoLink.candidate(in: text) else { return }
        let digest = SHA256.hash(data: Data(candidate.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        guard digest != clipboardVideoLastDigest else { return }
        clipboardTask?.cancel()
        clipboardTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let url = try await ClipboardVideoLink.resolve(candidate) else { return }
                guard !Task.isCancelled, self.clipboardVideoAutoOpen,
                      self.window?.windowScene?.activationState == .foregroundActive else { return }
                await self.openExternal(url) { self.clipboardVideoLastDigest = digest }
            } catch {
                guard !Task.isCancelled else { return }
                ToastCenter.shared.show("剪贴板视频链接解析失败，请重新复制后重试")
            }
        }
    }

    private func openExternal(_ url: URL, onVideoOpened: () -> Void = {}) async {
        guard !Task.isCancelled else { return }
        guard let target = ExternalAppLink.parse(url) else {
            ToastCenter.shared.show("NewBi 暂不支持此链接")
            return
        }
        switch target {
        case .home:
            AppRouter.shared.selectTab(.home)
        case .space(let mid):
            AppRouter.shared.push(.space(mid: mid))
        case .live(let roomID):
            AppRouter.shared.push(.live(roomID: roomID))
        case .search:
            AppRouter.shared.push(.search)
        case .video(let id, let requestedCid, let page):
            do {
                let endpoint: Endpoint = switch id {
                case .bv(let bvid): .view(bvid: bvid)
                case .av(let aid): .view(aid: aid)
                }
                let detail = try await BiliClient.shared.get(endpoint, as: VideoDetail.self)
                guard !Task.isCancelled else { return }
                var cid = requestedCid
                if let page {
                    let pages = detail.pages ?? []
                    guard let part = pages.first(where: { $0.page == page }),
                          requestedCid == nil || requestedCid == part.cid else {
                        ToastCenter.shared.show("链接指定的分 P 不存在或不匹配")
                        return
                    }
                    cid = part.cid
                }
                if let cid, cid != detail.cid && !(detail.pages ?? []).contains(where: { $0.cid == cid }) {
                    ToastCenter.shared.show("链接指定的分 P 不属于此视频")
                    return
                }
                let card = VideoCard(
                    id: detail.aid, bvid: detail.bvid, cid: cid ?? detail.cid,
                    title: detail.title, pic: detail.pic, duration: detail.duration,
                    owner: detail.owner, stat: detail.stat
                )
                VideoStage.shared.open(card, from: nil, pinsPart: cid != nil)
                onVideoOpened()
            } catch {
                guard !Task.isCancelled else { return }
                ToastCenter.shared.show("打开视频失败：\(error.localizedDescription)")
            }
        }
    }
}

/// 全局登录态
@MainActor
@Observable
final class SessionStore {
    private(set) var user: NavInfo?
    private(set) var stat: NavStat?
    var isLoggedIn: Bool { user?.isLogin == true }
    var mid: Int? { isLoggedIn ? user?.mid : nil }
    @ObservationIgnored private(set) var needsRetry = false
    @ObservationIgnored private var generation = 0

    func bootstrap() async {
        await BiliClient.shared.ensureBuvid()
        await refresh()
        if isLoggedIn, await CookieRefresher.shared.refreshIfNeeded() {
            await refresh()
        }
    }

    func refresh() async {
        let token = generation
        let nav: NavInfo
        do {
            nav = try await BiliClient.shared.nav()
        } catch {
            guard token == generation else { return }
            needsRetry = true
            return
        }
        guard token == generation else { return }
        needsRetry = false
        user = nav
        guard nav.isLogin else {
            stat = nil
            return
        }
        if let fresh = try? await BiliClient.shared.get(.navStat, as: NavStat.self), token == generation {
            stat = fresh
        }
    }

    func didLogin() async {
        generation += 1
        await refresh()
    }

    func logout() {
        generation += 1
        needsRetry = false
        Credentials.clear()
        user = nil
        stat = nil
    }
}
