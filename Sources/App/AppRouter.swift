import SwiftUI
import UIKit

enum Route: Hashable {
    case settings
    /// 设置 → 清理存储空间
    case storage
    case search
    /// UP 主空间
    case space(mid: Int)
    /// 空间页直接打开「动态」（我的页 → 动态数）
    case spaceDynamics(mid: Int)
    /// 关注 / 粉丝列表
    case relations(mid: Int, kind: RelationKind)
    case history
    case watchLater
    case downloads
    case favorites
    case favoriteFolder(id: Int, title: String)
    /// UP 主的合集（season）或系列（series）
    case season(mid: Int, id: Int, title: String, isSeries: Bool)
    /// 消息中心
    case messages
    /// 回复我的 / @ 我的 / 收到的赞 / 系统通知
    case notices(NoticeKind)
    /// 私信会话
    case chat(ChatPeer)
    /// 直播间（可以是短号）
    case live(roomID: Int)
}

enum AppTab: String, Hashable {
    case home, dynamic, mine, search
}

/// 全局 UIKit 路由器：统一管理主导航栈、Tab 切换、深链与 SwiftUI 常规页托管
@MainActor
final class AppRouter {
    static let shared = AppRouter()

    let session = SessionStore()
    weak var navigationController: RootNavigationController?
    weak var tabBarController: RootTabBarController?
    weak var rootContainer: RootContainerViewController?

    var isAtRoot: Bool {
        (navigationController?.viewControllers.count ?? 1) <= 1
    }

    func selectTab(_ tab: AppTab) {
        VideoStage.shared.makeRoom()
        navigationController?.popToRootViewController(animated: true)
        tabBarController?.selectAppTab(tab)
    }

    func push(_ route: Route, animated: Bool = true) {
        VideoStage.shared.makeRoom()
        guard let nav = navigationController else { return }
        let vc = makeViewController(for: route)
        nav.pushViewController(vc, animated: animated)
    }

    func popToRoot(animated: Bool = true) {
        navigationController?.popToRootViewController(animated: animated)
    }

    func present(_ viewController: UIViewController, animated: Bool = true) {
        guard let presenter = topViewController() else { return }
        presenter.present(viewController, animated: animated)
    }

    func topViewController() -> UIViewController? {
        var current: UIViewController? = rootContainer
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    /// 统一处理正文里的 `newbi://` 链接与外部网址
    func handleAppLink(_ url: URL) {
        switch AppLink.parse(url) {
        case .space(let mid):
            push(.space(mid: mid))
        case .video(let bvid):
            let card = VideoCard(id: 0, bvid: bvid, cid: nil, title: "", pic: "", duration: 0, owner: nil, stat: nil)
            VideoStage.shared.open(card, from: nil)
        case .seek(let seconds):
            VideoStage.shared.model?.player.seek(seconds: Double(seconds))
        case .external(let externalURL):
            UIApplication.shared.open(externalURL)
        }
    }

    /// 路由工厂：高频列表页使用纯 UIKit 控制器，常规低频页使用 NewBiHostingController 托管 SwiftUI
    func makeViewController(for route: Route) -> UIViewController {
        switch route {
        case .settings:
            return NewBiHostingController(rootView: SettingsView(), showsNavigationBar: true, title: "设置")
        case .storage:
            return NewBiHostingController(rootView: StorageView(), showsNavigationBar: true, title: "清理存储空间")
        case .search:
            return SearchViewController()
        case .space(let mid):
            return SpaceViewController(mid: mid, initialTab: .videos)
        case .spaceDynamics(let mid):
            return SpaceViewController(mid: mid, initialTab: .dynamic)
        case .relations(let mid, let kind):
            return RelationListViewController(mid: mid, kind: kind)
        case .history:
            return HistoryViewController()
        case .watchLater:
            return WatchLaterViewController()
        case .downloads:
            return DownloadsViewController()
        case .favorites:
            return FavoritesViewController()
        case .favoriteFolder(let id, let title):
            return FolderViewController(id: id, folderTitle: title)
        case .season(let mid, let id, let title, let isSeries):
            return NewBiHostingController(rootView: SeasonView(mid: mid, id: id, title: title, isSeries: isSeries), showsNavigationBar: true, title: title)
        case .messages:
            return MessageCenterViewController()
        case .notices(let kind):
            return NoticeListViewController(kind: kind)
        case .chat(let peer):
            return ChatViewController(peer: peer)
        case .live(let roomID):
            return NewBiHostingController(rootView: LiveRoomView(roomID: roomID), showsNavigationBar: false)
        }
    }
}

/// 统一的 SwiftUI 常规页托管容器：
/// 自动注入 SessionStore、主题色、AppRouter 路由回调、OpenURL 拦截与迷你播放器底部安全区避让
@MainActor
final class NewBiHostingController<Content: View>: UIHostingController<AnyView> {
    private let showsNavigationBar: Bool
    private var miniObserver: ObservationToken?

    init(rootView: Content, showsNavigationBar: Bool = false, title: String? = nil) {
        self.showsNavigationBar = showsNavigationBar
        let wrapped = AnyView(NewBiHostedEnvironment(content: rootView))
        super.init(rootView: wrapped)
        if let title { self.title = title }
    }

    @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        updateMiniInset()
        miniObserver = ObservationToken {
            _ = VideoStage.shared.showsMini
        } apply: { [weak self] in
            self?.updateMiniInset()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(!showsNavigationBar, animated: animated)
    }

    private func updateMiniInset() {
        additionalSafeAreaInsets.bottom = VideoStage.shared.showsMini ? 68 : 0
    }
}

/// 包装常规 SwiftUI 视图的环境依赖（主题色、会话、路由、newbi:// 链接拦截）
private struct NewBiHostedEnvironment<Content: View>: View {
    let content: Content
    @AppStorage("accentIndex") private var accentIndex = 0
    @AppStorage("customAccentRGB") private var customAccentRGB = 0xFB7299

    var body: some View {
        let accent = Theme.accent(index: accentIndex, custom: customAccentRGB)
        content
            .environment(AppRouter.shared.session)
            .environment(\.accent, accent)
            .tint(accent)
            .environment(\.pushRoute, { route in AppRouter.shared.push(route) })
            .environment(\.openRoute, { route in AppRouter.shared.push(route) })
            .environment(\.openURL, OpenURLAction { url in
                switch AppLink.parse(url) {
                case .space(let mid):
                    AppRouter.shared.push(.space(mid: mid))
                    return .handled
                case .video(let bvid):
                    let card = VideoCard(id: 0, bvid: bvid, cid: nil, title: "", pic: "", duration: 0, owner: nil, stat: nil)
                    VideoStage.shared.open(card, from: nil)
                    return .handled
                case .seek:
                    return .discarded
                case .external:
                    return .systemAction
                }
            })
            .appPageBackground()
    }
}
