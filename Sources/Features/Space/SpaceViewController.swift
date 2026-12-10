import UIKit
import SwiftUI

/// 纯 UIKit UP 主空间页：
/// - 顶部头图 + 资料卡 + 关注/私信按钮 + 5 个 Tab（主页 / 动态 / 投稿 / 合集 / 收藏）
/// - 投稿与动态支持空间内搜索、排序切换、提前翻页与预取取消
@MainActor
final class SpaceViewController: UIViewController {
    private let model: SpaceModel
    private var currentTab: SpaceModel.Tab
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    // MARK: - Collection

    private enum Section: Int, Hashable {
        case header
        case tabs
        case topVideo
        case masterpieces
        case videos
        case dynamics
        case seasons
        case favorites
    }

    private enum Item: Hashable {
        case header
        case tabBar
        case topVideo(String)        // bvid
        case masterpiece(String)     // bvid
        case video(Int)              // aid
        case dynamic(String)         // dynamic id
        case season(String)          // season id
        case favorite(Int)           // folder id
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let refreshControl = UIRefreshControl()

    private var videoCardMap: [String: VideoCard] = [:]
    private var spaceVideoMap: [Int: SpaceVideo] = [:]
    private var dynamicMap: [String: DynamicItem] = [:]
    private var seasonMap: [String: SpaceSeason] = [:]
    private var favMap: [Int: FavFolder] = [:]

    init(mid: Int, initialTab: SpaceModel.Tab = .home) {
        self.model = SpaceModel(mid: mid)
        self.currentTab = initialTab
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        let owner = prefetchOwner
        Task {
            await ImagePipeline.shared.cancelAllPrefetches(owner: owner)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        setupNavButtons()
        setupCollectionView()
        setupDataSource()
        bindObservation()

        Task {
            await model.load()
            await model.loadLocation()
            loadCurrentTabIfNeeded()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func setupNavButtons() {
        let searchBtn = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), style: .plain, target: self, action: #selector(promptSpaceSearch))
        let shareBtn = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: self, action: #selector(shareSpace))
        navigationItem.rightBarButtonItems = [shareBtn, searchBtn]
    }

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, _ in
            guard let self,
                  let section = self.dataSource.sectionIdentifier(for: sectionIndex) else {
                return Self.singleRowSection(height: 80)
            }
            switch section {
            case .header:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240)), subitems: [item])
                return NSCollectionLayoutSection(group: group)
            case .tabs:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16)
                return sec
            case .topVideo, .masterpieces, .videos:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(96)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(96)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 12
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 16, trailing: 16)
                if section == .videos {
                    sec.boundarySupplementaryItems = [Self.footerItem()]
                }
                return sec
            case .dynamics:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(180)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(180)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 10
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16)
                sec.boundarySupplementaryItems = [Self.footerItem()]
                return sec
            case .seasons:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(84)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(84)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 10
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16)
                sec.boundarySupplementaryItems = [Self.footerItem()]
                return sec
            case .favorites:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(0.5), heightDimension: .estimated(170)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(170)), repeatingSubitem: item, count: 2)
                group.interItemSpacing = .fixed(12)
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 14
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16)
                sec.boundarySupplementaryItems = [Self.footerItem()]
                return sec
            }
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)

        collectionView.register(SpaceHeaderCell.self, forCellWithReuseIdentifier: SpaceHeaderCell.reuseID)
        collectionView.register(SpaceTabBarCell.self, forCellWithReuseIdentifier: SpaceTabBarCell.reuseID)
        collectionView.register(CompactVideoRowCell.self, forCellWithReuseIdentifier: CompactVideoRowCell.reuseID)
        collectionView.register(SpaceDynamicCell.self, forCellWithReuseIdentifier: SpaceDynamicCell.reuseID)
        collectionView.register(SpaceSeasonCell.self, forCellWithReuseIdentifier: SpaceSeasonCell.reuseID)
        collectionView.register(FavFolderGridCell.self, forCellWithReuseIdentifier: FavFolderGridCell.reuseID)
        collectionView.register(FeedFooterReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: FeedFooterReusableView.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private static func singleRowSection(height: CGFloat) -> NSCollectionLayoutSection {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(height)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(height)), subitems: [item])
        return NSCollectionLayoutSection(group: group)
    }

    private static func footerItem() -> NSCollectionLayoutBoundarySupplementaryItem {
        NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(60)),
            elementKind: UICollectionView.elementKindSectionFooter,
            alignment: .bottom
        )
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self else { return nil }
            switch item {
            case .header:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SpaceHeaderCell.reuseID, for: indexPath) as! SpaceHeaderCell
                cell.configure(
                    profile: self.model.profile,
                    location: self.model.location,
                    followerCount: self.model.followerCount,
                    isFollowing: self.model.relation.isFollowing,
                    isSelf: self.model.mid == AppRouter.shared.session.mid,
                    onFollow: { [weak self] in self?.toggleFollow() },
                    onMessage: { [weak self] in self?.openChat() },
                    onFollowers: { [weak self] in
                        guard let self else { return }
                        AppRouter.shared.push(.relations(mid: self.model.mid, kind: .followers))
                    },
                    onFollowings: { [weak self] in
                        guard let self else { return }
                        AppRouter.shared.push(.relations(mid: self.model.mid, kind: .followings))
                    }
                )
                return cell
            case .tabBar:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SpaceTabBarCell.reuseID, for: indexPath) as! SpaceTabBarCell
                cell.configure(selected: self.currentTab) { [weak self] tab in
                    guard let self else { return }
                    self.currentTab = tab
                    self.loadCurrentTabIfNeeded()
                    self.render()
                }
                return cell
            case .topVideo(let bvid), .masterpiece(let bvid):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: CompactVideoRowCell.reuseID, for: indexPath) as! CompactVideoRowCell
                if let card = self.videoCardMap[bvid] {
                    let prefix = (item == .topVideo(bvid)) ? "置顶 · " : "代表作 · "
                    cell.configure(card: card, subtitle: "\(prefix)\((card.stat?.view ?? 0).biliCount)播放")
                }
                return cell
            case .video(let aid):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: CompactVideoRowCell.reuseID, for: indexPath) as! CompactVideoRowCell
                if let v = self.spaceVideoMap[aid] {
                    cell.configure(card: v.card, subtitle: v.subtitle)
                }
                return cell
            case .dynamic(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SpaceDynamicCell.reuseID, for: indexPath) as! SpaceDynamicCell
                if let d = self.dynamicMap[id] {
                    cell.configure(
                        item: d,
                        liked: self.model.dynamics.isLiked(d),
                        likeCount: self.model.dynamics.likeCount(d),
                        onLike: { [weak self] in
                            Task {
                                do { _ = try await self?.model.dynamics.toggleLike(d) }
                                catch { ToastCenter.shared.show(error.localizedDescription) }
                            }
                        },
                        onVideoTap: { card, srcView in
                            let desc = TransitionSourceDescriptor(bvid: card.bvid, cornerRadius: 10) { [weak srcView] in
                                srcView
                            }
                            VideoStage.shared.open(card, from: desc)
                        }
                    )
                }
                return cell
            case .season(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SpaceSeasonCell.reuseID, for: indexPath) as! SpaceSeasonCell
                if let s = self.seasonMap[id] {
                    cell.configure(season: s)
                }
                return cell
            case .favorite(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: FavFolderGridCell.reuseID, for: indexPath) as! FavFolderGridCell
                if let f = self.favMap[id] {
                    cell.configure(folder: f)
                }
                return cell
            }
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionFooter, let self else { return nil }
            let footer = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: FeedFooterReusableView.reuseID, for: indexPath) as! FeedFooterReusableView
            switch self.currentTab {
            case .home, .videos:
                if self.model.isLoadingVideos { footer.configure(.loading) }
                else if let err = self.model.videosError {
                    footer.configure(.error(err)) { [weak self] in self?.model.loadVideos(reset: true) }
                } else if self.model.videos.isEmpty { footer.configure(.end("暂无投稿")) }
                else if !self.model.hasMoreVideos { footer.configure(.end("没有更多了")) }
                else { footer.configure(.hidden) }
            case .dynamic:
                if self.model.dynamics.isLoading { footer.configure(.loading) }
                else if let err = self.model.dynamics.error {
                    footer.configure(.error(err)) { [weak self] in Task { await self?.model.dynamics.refresh() } }
                } else if self.model.dynamics.items.isEmpty { footer.configure(.end("暂无动态")) }
                else if !self.model.dynamics.hasMore { footer.configure(.end("没有更多了")) }
                else { footer.configure(.hidden) }
            case .seasons:
                if self.model.isLoadingSeasons { footer.configure(.loading) }
                else if let err = self.model.seasonsError {
                    footer.configure(.error(err)) { [weak self] in Task { await self?.model.loadSeasons(force: true) } }
                } else if (self.model.seasons ?? []).isEmpty { footer.configure(.end("暂无合集")) }
                else if !self.model.hasMoreSeasons { footer.configure(.end("没有更多了")) }
                else { footer.configure(.hidden) }
            case .favorites:
                if self.model.isLoadingFavorites { footer.configure(.loading) }
                else if let err = self.model.favoritesError {
                    footer.configure(.error(err)) { [weak self] in Task { await self?.model.loadFavorites(force: true) } }
                } else if (self.model.favorites ?? []).isEmpty { footer.configure(.end("暂无公开收藏夹")) }
                else if !self.model.hasMoreFavorites { footer.configure(.end("没有更多了")) }
                else { footer.configure(.hidden) }
            }
            return footer
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.profile
            _ = self.model.location
            _ = self.model.relation.isFollowing
            _ = self.model.topVideo
            _ = self.model.masterpieces
            _ = self.model.recent
            _ = self.model.videos
            _ = self.model.isLoadingVideos
            _ = self.model.videosError
            _ = self.model.dynamics.items
            _ = self.model.dynamics.isLoading
            _ = self.model.dynamics.likeOverrides
            _ = self.model.seasons
            _ = self.model.isLoadingSeasons
            _ = self.model.favorites
            _ = self.model.isLoadingFavorites
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        title = model.profile?.card.name ?? "空间"
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.header, .tabs])
        snapshot.appendItems([.header], toSection: .header)
        snapshot.appendItems([.tabBar], toSection: .tabs)

        switch currentTab {
        case .home:
            videoCardMap.removeAll(keepingCapacity: true)
            if let top = model.topVideo {
                videoCardMap[top.bvid] = top
                snapshot.appendSections([.topVideo])
                snapshot.appendItems([.topVideo(top.bvid)], toSection: .topVideo)
            }
            if !model.masterpieces.isEmpty {
                var seen = Set<String>()
                var items: [Item] = []
                for m in model.masterpieces where seen.insert(m.bvid).inserted {
                    videoCardMap[m.bvid] = m
                    items.append(.masterpiece(m.bvid))
                }
                snapshot.appendSections([.masterpieces])
                snapshot.appendItems(items, toSection: .masterpieces)
            }
            spaceVideoMap.removeAll(keepingCapacity: true)
            var seen = Set<Int>()
            var recItems: [Item] = []
            for v in model.recent where seen.insert(v.id).inserted {
                spaceVideoMap[v.id] = v
                recItems.append(.video(v.id))
            }
            snapshot.appendSections([.videos])
            snapshot.appendItems(recItems, toSection: .videos)

        case .videos:
            spaceVideoMap.removeAll(keepingCapacity: true)
            var seen = Set<Int>()
            var vItems: [Item] = []
            for v in model.videos where seen.insert(v.id).inserted {
                spaceVideoMap[v.id] = v
                vItems.append(.video(v.id))
            }
            snapshot.appendSections([.videos])
            snapshot.appendItems(vItems, toSection: .videos)

        case .dynamic:
            dynamicMap.removeAll(keepingCapacity: true)
            var seen = Set<String>()
            var dItems: [Item] = []
            for d in model.dynamics.items where seen.insert(d.id).inserted {
                dynamicMap[d.id] = d
                dItems.append(.dynamic(d.id))
            }
            snapshot.appendSections([.dynamics])
            snapshot.appendItems(dItems, toSection: .dynamics)

        case .seasons:
            seasonMap.removeAll(keepingCapacity: true)
            var seen = Set<String>()
            var sItems: [Item] = []
            for s in (model.seasons ?? []) where seen.insert(s.id).inserted {
                seasonMap[s.id] = s
                sItems.append(.season(s.id))
            }
            snapshot.appendSections([.seasons])
            snapshot.appendItems(sItems, toSection: .seasons)

        case .favorites:
            favMap.removeAll(keepingCapacity: true)
            var seen = Set<Int>()
            var fItems: [Item] = []
            for f in (model.favorites ?? []) where seen.insert(f.id).inserted {
                favMap[f.id] = f
                fItems.append(.favorite(f.id))
            }
            snapshot.appendSections([.favorites])
            snapshot.appendItems(fItems, toSection: .favorites)
        }

        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func loadCurrentTabIfNeeded() {
        switch currentTab {
        case .home, .videos:
            break
        case .dynamic:
            model.dynamics.loadIfNeeded()
        case .seasons:
            Task { await model.loadSeasons() }
        case .favorites:
            Task { await model.loadFavorites() }
        }
    }

    // MARK: - Actions

    private func toggleFollow() {
        Task {
            do { try await model.relation.toggle() }
            catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }

    private func openChat() {
        guard let card = model.profile?.card else { return }
        let peer = ChatPeer(id: model.mid, name: card.name, face: card.face)
        AppRouter.shared.push(.chat(peer))
    }

    @objc private func promptSpaceSearch() {
        let alert = UIAlertController(title: "搜索 TA 的投稿 / 动态", message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.placeholder = "输入关键词（留空重置）"
            tf.text = self.currentTab == .dynamic ? self.model.dynamics.keyword : self.model.keyword
        }
        alert.addAction(UIAlertAction(title: "搜索", style: .default) { [weak self] _ in
            guard let self else { return }
            let q = alert.textFields?.first?.text ?? ""
            if self.currentTab == .dynamic {
                self.model.dynamics.search(q)
            } else {
                self.currentTab = .videos
                self.model.search(q)
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func shareSpace() {
        let url = URL(string: "https://space.bilibili.com/\(model.mid)")!
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        present(vc, animated: true)
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh(currentTab)
            refreshControl.endRefreshing()
        }
    }
}

extension SpaceViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .topVideo(let bvid), .masterpiece(let bvid):
            guard let card = videoCardMap[bvid] else { return }
            let desc = (collectionView.cellForItem(at: indexPath) as? VideoCoverCellProtocol)?.makeTransitionDescriptor(in: collectionView, bvid: card.bvid)
            VideoStage.shared.open(card, from: desc)
        case .video(let aid):
            guard let v = spaceVideoMap[aid] else { return }
            let desc = (collectionView.cellForItem(at: indexPath) as? VideoCoverCellProtocol)?.makeTransitionDescriptor(in: collectionView, bvid: v.card.bvid)
            VideoStage.shared.open(v.card, from: desc)
        case .favorite(let id):
            if let f = favMap[id] {
                AppRouter.shared.push(.favoriteFolder(id: f.id, title: f.title))
            }
        case .season(let id):
            if let s = seasonMap[id], let first = s.archives?.first {
                let owner = model.profile.map { Owner(mid: model.mid, name: $0.card.name, face: $0.card.face) }
                VideoStage.shared.open(first.card(owner: owner))
            }
        default:
            break
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        switch currentTab {
        case .videos:
            if indexPath.item >= max(0, model.videos.count - 4), let last = model.videos.last {
                model.loadMore(after: last)
            }
        case .dynamic:
            let remaining = model.dynamics.items.count - 1 - indexPath.item
            model.dynamics.loadMoreIfNeeded(remainingCount: remaining)
        case .seasons:
            let count = model.seasons?.count ?? 0
            if indexPath.item >= max(0, count - 4) {
                Task { await model.loadSeasons(next: true) }
            }
        case .favorites:
            let count = model.favorites?.count ?? 0
            if indexPath.item >= max(0, count - 4) {
                Task { await model.loadFavorites(next: true) }
            }
        case .home:
            break
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            guard let item = dataSource.itemIdentifier(for: indexPath) else { continue }
            switch item {
            case .video(let aid):
                if let pic = spaceVideoMap[aid]?.pic {
                    RemoteImage.prefetch([pic], size: CompactVideoRowCell.coverSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
                }
            case .favorite(let id):
                if let cover = favMap[id]?.cover {
                    RemoteImage.prefetch([cover], size: CGSize(width: 200, height: 125), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
                }
            default:
                break
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            guard let item = dataSource.itemIdentifier(for: indexPath) else { continue }
            switch item {
            case .video(let aid):
                if let pic = spaceVideoMap[aid]?.pic {
                    RemoteImage.cancelPrefetch([pic], size: CompactVideoRowCell.coverSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
                }
            case .favorite(let id):
                if let cover = favMap[id]?.cover {
                    RemoteImage.cancelPrefetch([cover], size: CGSize(width: 200, height: 125), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
                }
            default:
                break
            }
        }
    }
}

// MARK: - Space Cells

private final class SpaceHeaderCell: UICollectionViewCell {
    static let reuseID = "SpaceHeaderCell"
    private let banner = RemoteImageView()
    private let avatar = RemoteImageView()
    private let nameLabel = UILabel()
    private let metaLabel = UILabel()
    private let signLabel = UILabel()
    private let statsStack = UIStackView()
    private let followersBtn = UIButton(type: .system)
    private let followingsBtn = UIButton(type: .system)
    private let followBtn = UIButton(type: .system)
    private let messageBtn = UIButton(type: .system)

    private var onFollow: (() -> Void)?
    private var onMessage: (() -> Void)?
    private var onFollowers: (() -> Void)?
    private var onFollowings: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        banner.contentMode = .scaleAspectFill
        banner.clipsToBounds = true
        banner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(banner)

        avatar.layer.cornerRadius = 34
        avatar.layer.borderWidth = 2.5
        avatar.layer.borderColor = Theme.uiBackground.cgColor
        avatar.clipsToBounds = true
        avatar.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(avatar)

        followBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        followBtn.layer.cornerRadius = 16
        followBtn.clipsToBounds = true
        followBtn.addTarget(self, action: #selector(followTapped), for: .touchUpInside)
        followBtn.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(followBtn)

        messageBtn.setImage(UIImage(systemName: "envelope"), for: .normal)
        messageBtn.tintColor = .label
        messageBtn.backgroundColor = Theme.uiCard
        messageBtn.layer.cornerRadius = 16
        messageBtn.clipsToBounds = true
        messageBtn.addTarget(self, action: #selector(messageTapped), for: .touchUpInside)
        messageBtn.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(messageBtn)

        nameLabel.font = .systemFont(ofSize: 20, weight: .bold)
        nameLabel.textColor = .label
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(nameLabel)

        metaLabel.font = .systemFont(ofSize: 12)
        metaLabel.textColor = Theme.uiSecondaryText
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(metaLabel)

        signLabel.font = .systemFont(ofSize: 13)
        signLabel.textColor = Theme.uiSecondaryText
        signLabel.numberOfLines = 3
        signLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(signLabel)

        statsStack.axis = .horizontal
        statsStack.spacing = 16
        statsStack.translatesAutoresizingMaskIntoConstraints = false
        followersBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        followersBtn.setTitleColor(.label, for: .normal)
        followersBtn.addTarget(self, action: #selector(followersTapped), for: .touchUpInside)
        followingsBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        followingsBtn.setTitleColor(.label, for: .normal)
        followingsBtn.addTarget(self, action: #selector(followingsTapped), for: .touchUpInside)
        statsStack.addArrangedSubview(followersBtn)
        statsStack.addArrangedSubview(followingsBtn)
        contentView.addSubview(statsStack)

        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: contentView.topAnchor),
            banner.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            banner.heightAnchor.constraint(equalToConstant: 120),

            avatar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            avatar.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: -28),
            avatar.widthAnchor.constraint(equalToConstant: 68),
            avatar.heightAnchor.constraint(equalToConstant: 68),

            followBtn.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            followBtn.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 10),
            followBtn.widthAnchor.constraint(equalToConstant: 82),
            followBtn.heightAnchor.constraint(equalToConstant: 32),

            messageBtn.trailingAnchor.constraint(equalTo: followBtn.leadingAnchor, constant: -8),
            messageBtn.centerYAnchor.constraint(equalTo: followBtn.centerYAnchor),
            messageBtn.widthAnchor.constraint(equalToConstant: 36),
            messageBtn.heightAnchor.constraint(equalToConstant: 32),

            nameLabel.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 10),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            metaLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 4),
            metaLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),

            signLabel.topAnchor.constraint(equalTo: metaLabel.bottomAnchor, constant: 6),
            signLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            signLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),

            statsStack.topAnchor.constraint(equalTo: signLabel.bottomAnchor, constant: 10),
            statsStack.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            statsStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(
        profile: SpaceCard?,
        location: String?,
        followerCount: Int,
        isFollowing: Bool,
        isSelf: Bool,
        onFollow: @escaping () -> Void,
        onMessage: @escaping () -> Void,
        onFollowers: @escaping () -> Void,
        onFollowings: @escaping () -> Void
    ) {
        self.onFollow = onFollow
        self.onMessage = onMessage
        self.onFollowers = onFollowers
        self.onFollowings = onFollowings

        banner.configure(url: profile?.space?.lImg, size: CGSize(width: 420, height: 140))
        avatar.configure(url: profile?.card.face, size: CGSize(width: 68, height: 68))
        nameLabel.text = profile?.card.name ?? "加载中…"
        var metaParts: [String] = []
        if let lv = profile?.card.levelInfo?.currentLevel { metaParts.append("LV\(lv)") }
        if let loc = location, !loc.isEmpty { metaParts.append("IP 属地：\(loc)") }
        if let likes = profile?.likeNum { metaParts.append("获赞 \(likes.biliCount)") }
        metaLabel.text = metaParts.joined(separator: " · ")
        signLabel.text = profile?.card.sign.isEmpty == false ? profile?.card.sign : "这个人很懒，什么都没写"

        followersBtn.setTitle("\(followerCount.biliCount) 粉丝", for: .normal)
        followingsBtn.setTitle("\((profile?.card.attention ?? 0).biliCount) 关注", for: .normal)

        followBtn.isHidden = isSelf
        messageBtn.isHidden = isSelf
        followBtn.setTitle(isFollowing ? "已关注" : "+ 关注", for: .normal)
        followBtn.setTitleColor(isFollowing ? Theme.uiSecondaryText : .white, for: .normal)
        followBtn.backgroundColor = isFollowing ? Theme.uiSelection : Theme.currentUIAccent
    }

    @objc private func followTapped() { onFollow?() }
    @objc private func messageTapped() { onMessage?() }
    @objc private func followersTapped() { onFollowers?() }
    @objc private func followingsTapped() { onFollowings?() }
}

private final class SpaceTabBarCell: UICollectionViewCell {
    static let reuseID = "SpaceTabBarCell"
    private let segmented = UISegmentedControl(items: SpaceModel.Tab.allCases.map(\.rawValue))
    private var onChange: ((SpaceModel.Tab) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        segmented.addTarget(self, action: #selector(changed), for: .valueChanged)
        segmented.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(segmented)
        NSLayoutConstraint.activate([
            segmented.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            segmented.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            segmented.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(selected: SpaceModel.Tab, onChange: @escaping (SpaceModel.Tab) -> Void) {
        self.onChange = onChange
        if let idx = SpaceModel.Tab.allCases.firstIndex(of: selected), segmented.selectedSegmentIndex != idx {
            segmented.selectedSegmentIndex = idx
        }
    }

    @objc private func changed() {
        let tabs = SpaceModel.Tab.allCases
        let idx = segmented.selectedSegmentIndex
        if idx >= 0, idx < tabs.count { onChange?(tabs[idx]) }
    }
}

private final class SpaceDynamicCell: UICollectionViewCell {
    static let reuseID = "SpaceDynamicCell"
    private let card = UIView()
    private let metaLabel = UILabel()
    private let bodyText = RichTextView()
    private let videoCover = RemoteImageView()
    private let videoTitle = UILabel()
    private let likeBtn = UIButton(type: .system)
    private var currentVideo: VideoCard?
    private var onLike: (() -> Void)?
    private var onVideoTap: ((VideoCard, UIView) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = Theme.uiCard
        card.layer.cornerRadius = 14
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        metaLabel.font = .systemFont(ofSize: 12)
        metaLabel.textColor = Theme.uiSecondaryText
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        bodyText.translatesAutoresizingMaskIntoConstraints = false

        videoCover.layer.cornerRadius = 10
        videoCover.clipsToBounds = true
        videoCover.isUserInteractionEnabled = true
        videoCover.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(videoTapped)))
        videoCover.translatesAutoresizingMaskIntoConstraints = false

        videoTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        videoTitle.numberOfLines = 2
        videoTitle.translatesAutoresizingMaskIntoConstraints = false

        likeBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        likeBtn.addTarget(self, action: #selector(likeTapped), for: .touchUpInside)
        likeBtn.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [metaLabel, bodyText, videoCover, videoTitle, likeBtn])
        stack.axis = .vertical
        stack.spacing = 8
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),

            videoCover.heightAnchor.constraint(equalTo: videoCover.widthAnchor, multiplier: 9.0 / 16.0),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        videoCover.cancel()
        currentVideo = nil
    }

    func configure(item: DynamicItem, liked: Bool, likeCount: Int, onLike: @escaping () -> Void, onVideoTap: @escaping (VideoCard, UIView) -> Void) {
        self.onLike = onLike
        self.onVideoTap = onVideoTap
        let pub = item.modules.author?.pubTime ?? ""
        let action = item.modules.author?.pubAction ?? ""
        metaLabel.text = [pub, action].filter { !$0.isEmpty }.joined(separator: " · ")

        if let text = item.modules.dynamic?.text, !text.text.isEmpty {
            bodyText.isHidden = false
            bodyText.configure(message: text.text, emotes: text.emotes, fontSize: 14)
        } else {
            bodyText.isHidden = true
        }

        if let video = item.modules.dynamic?.video(author: item.modules.author) {
            currentVideo = video
            videoCover.isHidden = false
            videoTitle.isHidden = false
            videoCover.configure(url: video.pic, size: CGSize(width: 360, height: 202))
            videoTitle.text = video.title
        } else {
            currentVideo = nil
            videoCover.isHidden = true
            videoTitle.isHidden = true
        }

        likeBtn.setImage(UIImage(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup"), for: .normal)
        likeBtn.setTitle(" \(likeCount > 0 ? likeCount.biliCount : "赞")", for: .normal)
        likeBtn.tintColor = liked ? Theme.currentUIAccent : Theme.uiSecondaryText
        likeBtn.contentHorizontalAlignment = .leading
    }

    @objc private func likeTapped() { onLike?() }
    @objc private func videoTapped() {
        if let v = currentVideo { onVideoTap?(v, videoCover) }
    }
}

private final class SpaceSeasonCell: UICollectionViewCell {
    static let reuseID = "SpaceSeasonCell"
    private let cover = RemoteImageView()
    private let titleLabel = UILabel()
    private let subLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.layer.cornerRadius = 10
        cover.clipsToBounds = true
        contentView.addSubview(cover)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.numberOfLines = 2
        contentView.addSubview(titleLabel)

        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = Theme.uiSecondaryText
        contentView.addSubview(subLabel)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        cover.cancel()
    }

    func configure(season: SpaceSeason) {
        cover.configure(url: season.meta.cover ?? season.archives?.first?.pic, size: CGSize(width: 128, height: 72))
        titleLabel.text = season.meta.name
        let kind = season.isSeries ? "系列" : "合集"
        let total = season.meta.total ?? season.archives?.count ?? 0
        subLabel.text = "\(kind) · 共 \(total) 个视频"
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        cover.frame = CGRect(x: 0, y: 6, width: 128, height: 72)
        let tx: CGFloat = 140
        let tw = max(0, w - tx)
        titleLabel.frame = CGRect(x: tx, y: 10, width: tw, height: 40)
        subLabel.frame = CGRect(x: tx, y: 56, width: tw, height: 18)
    }
}

final class FavFolderGridCell: UICollectionViewCell {
    static let reuseID = "FavFolderGridCell"
    private let cover = RemoteImageView()
    private let countBadge = UILabel()
    private let titleLabel = UILabel()
    private let subLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.layer.cornerRadius = 12
        cover.clipsToBounds = true
        cover.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cover)

        countBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        countBadge.textColor = .white
        countBadge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        countBadge.layer.cornerRadius = 9
        countBadge.clipsToBounds = true
        countBadge.textAlignment = .center
        countBadge.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(countBadge)

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(titleLabel)

        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = Theme.uiSecondaryText
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(subLabel)

        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: contentView.topAnchor),
            cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor, multiplier: 10.0 / 16.0),

            countBadge.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -6),
            countBadge.bottomAnchor.constraint(equalTo: cover.bottomAnchor, constant: -6),
            countBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 32),
            countBadge.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            subLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            subLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        cover.cancel()
    }

    func configure(folder: FavFolder) {
        cover.configure(url: folder.cover, size: CGSize(width: 200, height: 125))
        countBadge.text = " \(folder.mediaCount) "
        titleLabel.text = (folder.isPrivate ? "🔒 " : "") + folder.title
        subLabel.text = "\(folder.mediaCount) 个内容"
    }
}
