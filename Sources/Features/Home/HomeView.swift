import SwiftUI
import UIKit

enum Channel: String, CaseIterable, Identifiable {
    case recommend = "推荐", hot = "热门"
    var id: Self { self }
}

@MainActor
@Observable
final class FeedModel {
    let channel: Channel
    private(set) var items: [VideoCard] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private var page = 1
    private var reachedEnd = false
    private var account: Int?
    private var initialized = false
    private var generation = 0

    init(channel: Channel) {
        self.channel = channel
    }

    func open(account: Int?) async {
        if initialized, self.account == account, !items.isEmpty { return }
        generation += 1
        let version = generation
        self.account = account
        initialized = true
        items = []; page = 1; reachedEnd = false; error = nil; isLoading = true
        let key = "\(account ?? 0)-\(channel == .recommend ? "recommend" : "hot")"
        let automatic = UserDefaults.standard.object(forKey: "homeAutoRefresh") as? Bool ?? true
        let saved = automatic ? nil : await HomeFeedCache.shared.read(key)
        guard generation == version else { return }
        isLoading = false
        if let saved, !saved.items.isEmpty {
            items = Self.deduplicate(saved.items)
            page = saved.nextPage
            reachedEnd = saved.reachedEnd
        } else {
            await refresh()
        }
    }

    func refresh() async {
        guard !isLoading else { return }
        await load(reset: true)
    }

    func loadMoreIfNeeded(after card: VideoCard) async {
        guard card.id == items.last?.id else { return }
        await load(reset: false)
    }

    /// 显式提前分页入口：距离底部剩余条目 <= threshold 时无缝续页
    func loadMoreIfNeeded(remainingCount: Int, threshold: Int = 4) async {
        guard remainingCount <= threshold, !items.isEmpty else { return }
        await load(reset: false)
    }

    private func load(reset: Bool) async {
        guard !isLoading, reset || !reachedEnd else { return }
        isLoading = true
        let version = generation
        let requestedPage = reset ? 1 : page
        let key = "\(account ?? 0)-\(channel == .recommend ? "recommend" : "hot")"
        defer { if generation == version { isLoading = false } }
        do {
            let next: [VideoCard]
            var noMore = false
            switch channel {
            case .recommend:
                next = try await BiliClient.shared.get(.recommend(page: requestedPage), as: RecommendFeed.self).item
                    .filter { !$0.bvid.isEmpty }
            case .hot:
                let feed = try await BiliClient.shared.get(.popular(page: requestedPage), as: PopularFeed.self)
                noMore = feed.noMore
                next = feed.list
            }
            guard generation == version, !Task.isCancelled else { return }
            // 本页内 + 跨页双重去重，保证 DiffableDataSource Snapshot ID 100% 唯一
            var known = reset ? Set<Int>() : Set(items.map(\.id))
            var fresh: [VideoCard] = []
            fresh.reserveCapacity(next.count)
            for card in next where known.insert(card.id).inserted {
                fresh.append(card)
            }
            items = reset ? fresh : items + fresh
            page = requestedPage + 1
            reachedEnd = noMore
            error = nil
            await HomeFeedCache.shared.write(.init(items: items, nextPage: page, reachedEnd: reachedEnd), key: key)
        } catch {
            guard generation == version, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private static func deduplicate(_ list: [VideoCard]) -> [VideoCard] {
        var seen = Set<Int>()
        return list.filter { seen.insert($0.id).inserted }
    }
}

// MARK: - 纯 UIKit 首页控制器

@MainActor
final class HomeViewController: UIViewController, UIScrollViewDelegate {
    private let pageScrollView = UIScrollView()
    private let feedControllers: [FeedCollectionViewController]

    private let headerContainer = UIView()
    private let avatarButton = GlassAvatarUIButton(diameter: 40)
    private let segmentedControl = UISegmentedControl(items: Channel.allCases.map(\.rawValue))
    private let messageButton = GlassCircleUIButton(systemImage: "envelope", accessibilityLabel: "消息", diameter: 40)
    private let unreadBadge = UnreadBadgeView()

    private var headerObserver: ObservationToken?

    init() {
        self.feedControllers = Channel.allCases.map { FeedCollectionViewController(model: FeedModel(channel: $0)) }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground

        pageScrollView.isPagingEnabled = true
        pageScrollView.showsHorizontalScrollIndicator = false
        pageScrollView.bounces = true
        pageScrollView.contentInsetAdjustmentBehavior = .never
        pageScrollView.delegate = self
        view.addSubview(pageScrollView)

        for vc in feedControllers {
            addChild(vc)
            pageScrollView.addSubview(vc.view)
            vc.didMove(toParent: self)
        }

        // 顶部悬浮玻璃条（头像 + 频道分段 + 消息未读）
        view.addSubview(headerContainer)

        avatarButton.onTap = { AppRouter.shared.selectTab(.mine) }
        headerContainer.addSubview(avatarButton)

        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.addTarget(self, action: #selector(channelChanged), for: .valueChanged)
        headerContainer.addSubview(segmentedControl)

        messageButton.onTap = { AppRouter.shared.push(.messages) }
        headerContainer.addSubview(messageButton)
        headerContainer.addSubview(unreadBadge)

        headerObserver = ObservationToken {
            _ = AppRouter.shared.session.user?.face
            _ = AppRouter.shared.session.isLoggedIn
            _ = MessageBadge.shared.total
        } apply: { [weak self] in
            self?.refreshHeader()
        }
        refreshHeader()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        let safeTop = view.safeAreaInsets.top

        pageScrollView.frame = b
        pageScrollView.contentSize = CGSize(width: b.width * CGFloat(feedControllers.count), height: b.height)
        for (idx, vc) in feedControllers.enumerated() {
            vc.view.frame = CGRect(x: b.width * CGFloat(idx), y: 0, width: b.width, height: b.height)
        }

        let headerH: CGFloat = 44
        headerContainer.frame = CGRect(x: 16, y: safeTop + 4, width: b.width - 32, height: headerH)
        avatarButton.frame = CGRect(x: 0, y: 2, width: 40, height: 40)
        messageButton.frame = CGRect(x: headerContainer.bounds.width - 40, y: 2, width: 40, height: 40)

        let badgeSize = unreadBadge.intrinsicContentSize
        unreadBadge.frame = CGRect(
            x: messageButton.frame.maxX - badgeSize.width + 4,
            y: messageButton.frame.minY - 2,
            width: badgeSize.width,
            height: badgeSize.height
        )

        let segX = avatarButton.frame.maxX + 10
        let segW = max(80, messageButton.frame.minX - segX - 10)
        segmentedControl.frame = CGRect(x: segX, y: 2, width: segW, height: 40)
        updateSegmentColors()
    }

    private func refreshHeader() {
        let session = AppRouter.shared.session
        avatarButton.configure(avatarURL: session.isLoggedIn ? session.user?.face : nil)
        let unread = MessageBadge.shared.total
        unreadBadge.setCount(unread)
        messageButton.accessibilityValue = unread > 0 ? "\(unread) 条未读" : nil
        view.setNeedsLayout()
    }

    private func updateSegmentColors() {
        let accent = Theme.currentUIAccent
        let textColor = accent.accentText(for: traitCollection.userInterfaceStyle)
        segmentedControl.selectedSegmentTintColor = accent.withAlphaComponent(0.22)
        segmentedControl.tintColor = accent
        segmentedControl.setTitleTextAttributes([.foregroundColor: textColor], for: .selected)
        segmentedControl.setTitleTextAttributes([.foregroundColor: UIColor.secondaryLabel], for: .normal)
    }

    @objc private func channelChanged() {
        let idx = segmentedControl.selectedSegmentIndex
        guard feedControllers.indices.contains(idx) else { return }
        let targetX = CGFloat(idx) * pageScrollView.bounds.width
        pageScrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: true)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pageScrollView, scrollView.bounds.width > 0 else { return }
        let idx = Int(round(scrollView.contentOffset.x / scrollView.bounds.width))
        if segmentedControl.selectedSegmentIndex != idx, feedControllers.indices.contains(idx) {
            segmentedControl.selectedSegmentIndex = idx
        }
    }
}

// MARK: - 单频道 Feed UICollectionView（120Hz 复用 + PrefetchOwnerID + 独立 Footer）

@MainActor
final class FeedCollectionViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private enum Section: Int, CaseIterable {
        case banner, grid
    }

    private enum Item: Hashable {
        case banner(Int)
        case card(Int)
    }

    let model: FeedModel
    private let prefetchOwner = PrefetchOwnerID()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let refreshControl = UIRefreshControl()
    private var cardsByID: [Int: VideoCard] = [:]
    private var modelObserver: ObservationToken?
    private var sessionObserver: ObservationToken?
    private var miniObserver: ObservationToken?
    private var lastAccount: Int? = Int.min

    init(model: FeedModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let owner = prefetchOwner
        Task { await ImagePipeline.shared.cancelAllPrefetches(owner: owner) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: makeLayout())
        collectionView.backgroundColor = Theme.uiBackground
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.alwaysBounceVertical = true
        collectionView.register(FeaturedBannerCell.self, forCellWithReuseIdentifier: FeaturedBannerCell.reuseID)
        collectionView.register(VideoCardCell.self, forCellWithReuseIdentifier: VideoCardCell.reuseID)
        collectionView.register(
            FeedFooterReusableView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
            withReuseIdentifier: FeedFooterReusableView.reuseID
        )

        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.refreshControl = refreshControl
        view.addSubview(collectionView)

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self else { return UICollectionViewCell() }
            switch item {
            case .banner(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: FeaturedBannerCell.reuseID, for: indexPath) as! FeaturedBannerCell
                if let card = self.cardsByID[id] { cell.configure(card: card) }
                return cell
            case .card(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: VideoCardCell.reuseID, for: indexPath) as! VideoCardCell
                if let card = self.cardsByID[id] {
                    cell.configure(card: card, showsOwner: true, showsPublication: true)
                }
                return cell
            }
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionFooter,
                  let self,
                  let footer = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: FeedFooterReusableView.reuseID, for: indexPath) as? FeedFooterReusableView else {
                return UICollectionReusableView()
            }
            self.configureFooter(footer)
            return footer
        }

        modelObserver = ObservationToken { [model] in
            _ = model.items.count
            _ = model.isLoading
            _ = model.error
        } apply: { [weak self] in
            self?.syncSnapshot()
        }

        sessionObserver = ObservationToken {
            _ = AppRouter.shared.session.mid
        } apply: { [weak self] in
            self?.openForCurrentAccountIfNeeded()
        }

        miniObserver = ObservationToken {
            _ = VideoStage.shared.showsMini
        } apply: { [weak self] in
            self?.updateInsets()
        }

        openForCurrentAccountIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collectionView.frame = view.bounds
        updateInsets()
    }

    private func updateInsets() {
        let extraBottom: CGFloat = VideoStage.shared.showsMini ? 84 : 16
        collectionView.contentInset = UIEdgeInsets(top: 56, left: 0, bottom: extraBottom, right: 0)
        collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(top: 56, left: 0, bottom: extraBottom, right: 0)
    }

    private func openForCurrentAccountIfNeeded() {
        let mid = AppRouter.shared.session.mid
        guard mid != lastAccount else { return }
        lastAccount = mid
        Task { await model.open(account: mid) }
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh()
            refreshControl.endRefreshing()
        }
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIdx, env in
            guard let section = self?.dataSource?.sectionIdentifier(for: sectionIdx) else { return nil }
            let width = env.container.effectiveContentSize.width
            switch section {
            case .banner:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(FeaturedBannerCell.bannerHeight)))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(FeaturedBannerCell.bannerHeight)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16)
                return sec
            case .grid:
                let spacing: CGFloat = 10
                let colW = floor((width - 32 - spacing) / 2)
                let cellH = VideoCardCell.height(forWidth: colW, showsOwner: true)
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(0.5), heightDimension: .absolute(cellH)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(cellH)), repeatingSubitem: item, count: 2)
                group.interItemSpacing = .fixed(spacing)
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 12
                sec.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16)
                let footer = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(64)),
                    elementKind: UICollectionView.elementKindSectionFooter,
                    alignment: .bottom
                )
                sec.boundarySupplementaryItems = [footer]
                return sec
            }
        }
    }

    private func syncSnapshot() {
        var map: [Int: VideoCard] = [:]
        map.reserveCapacity(model.items.count)
        for item in model.items { map[item.id] = item }
        cardsByID = map

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        if let first = model.items.first {
            snapshot.appendSections([.banner, .grid])
            snapshot.appendItems([.banner(first.id)], toSection: .banner)
            snapshot.appendItems(model.items.dropFirst().map { .card($0.id) }, toSection: .grid)
        } else {
            snapshot.appendSections([.grid])
        }
        dataSource.apply(snapshot, animatingDifferences: false)

        // 独立更新 Footer，避免与正文条目耦合
        if let footer = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionFooter,
            at: IndexPath(item: 0, section: snapshot.indexOfSection(.grid) ?? 0)
        ) as? FeedFooterReusableView {
            configureFooter(footer)
        }
    }

    private func configureFooter(_ footer: FeedFooterReusableView) {
        if model.isLoading {
            footer.configure(.loading)
        } else if let error = model.error, model.items.isEmpty {
            footer.configure(.error(error)) { [weak self] in
                Task { await self?.model.refresh() }
            }
        } else {
            footer.configure(.hidden)
        }
    }

    // MARK: UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        let cardID: Int = switch item {
        case .banner(let id), .card(let id): id
        }
        guard let card = cardsByID[cardID] else { return }
        let cornerRadius: CGFloat = (indexPath.section == 0) ? 18 : 12
        let descriptor = TransitionSourceDescriptor(bvid: card.bvid, cornerRadius: cornerRadius) { [weak collectionView] in
            guard let cv = collectionView else { return nil }
            // 按 bvid 实时在可见 Cell 中匹配，防止复用成别的视频
            for cell in cv.visibleCells {
                if let coverCell = cell as? VideoCoverCellProtocol, coverCell.displayedBvid == card.bvid {
                    return coverCell.transitionCoverView
                }
            }
            return nil
        }
        VideoStage.shared.open(card, from: descriptor)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let section = dataSource.sectionIdentifier(for: indexPath.section), section == .grid else { return }
        let total = dataSource.snapshot().numberOfItems(inSection: .grid)
        let remaining = max(0, total - 1 - indexPath.item)
        if remaining <= 4 {
            Task { await model.loadMoreIfNeeded(remainingCount: remaining) }
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let cardID: Int = switch item {
        case .banner(let id), .card(let id): id
        }
        guard let card = cardsByID[cardID] else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            VideoContextMenuBuilder.menu(for: card)
        }
    }

    // MARK: UICollectionViewDataSourcePrefetching

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { ip -> String? in
            guard case .card(let id) = dataSource.itemIdentifier(for: ip) else { return nil }
            return cardsByID[id]?.pic
        }
        RemoteImage.prefetch(urls, size: VideoCardCell.coverPixelSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { ip -> String? in
            guard case .card(let id) = dataSource.itemIdentifier(for: ip) else { return nil }
            return cardsByID[id]?.pic
        }
        RemoteImage.cancelPrefetch(urls, size: VideoCardCell.coverPixelSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
    }
}

// MARK: - SwiftUI 兼容组件（供仍在 SwiftUI 托管的常规页与旧预览复用）

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

struct VideoCardView: View {
    let card: VideoCard
    var showsOwner = true
    var showsPublication = false
    static let coverSize = CGSize(width: 194, height: 118)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            RemoteImage(url: card.pic, size: Self.coverSize)
                .aspectRatio(174.0 / 106.0, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 30)
                }
                .overlay(alignment: .bottom) {
                    HStack(spacing: 8) {
                        if let view = card.stat?.view {
                            Label(view.biliCount, systemImage: "play.rectangle")
                        }
                        if let danmaku = card.stat?.danmaku {
                            Label(danmaku.biliCount, systemImage: "text.bubble")
                        }
                        Spacer(minLength: 0)
                        Text(card.duration.durationText)
                    }
                    .labelStyle(CompactLabelStyle())
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 5)
                }
                .clipShape(.rect(cornerRadius: 12))
                .videoCover(cornerRadius: 12)

            Text(card.title)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.primary)

            if showsOwner, let owner = card.owner {
                HStack(spacing: 4) {
                    Label(owner.name, systemImage: "person")
                        .lineLimit(1)
                    if showsPublication, let date = VideoPublication.text(card.pubdate) {
                        Text("· " + date)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .labelStyle(CompactLabelStyle())
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
            }
        }
    }
}
