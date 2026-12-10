import UIKit
import SwiftUI

// MARK: - 历史记录 (UIKit)

@MainActor
final class HistoryViewController: UIViewController {
    private let model = HistoryModel()
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<String, String>!
    private let refreshControl = UIRefreshControl()
    private var itemMap: [String: HistoryItem] = [:]

    deinit {
        let owner = prefetchOwner
        Task { await ImagePipeline.shared.cancelAllPrefetches(owner: owner) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = "历史记录"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "清空", style: .plain, target: self, action: #selector(confirmClear))
        setupCollectionView()
        setupDataSource()
        bindObservation()
        if AppRouter.shared.session.isLoggedIn {
            Task { await model.refresh() }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func setupCollectionView() {
        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.showsSeparators = false
        config.backgroundColor = .clear
        config.headerMode = .supplementary
        config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let id = self.dataSource.itemIdentifier(for: indexPath),
                  let item = self.itemMap[id] else { return nil }
            let delete = UIContextualAction(style: .destructive, title: "删除") { _, _, done in
                Task {
                    do { try await self.model.delete(item); done(true) }
                    catch { ToastCenter.shared.show(error.localizedDescription); done(false) }
                }
            }
            return UISwipeActionsConfiguration(actions: [delete])
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: config))
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.register(LibraryVideoRowCell.self, forCellWithReuseIdentifier: LibraryVideoRowCell.reuseID)
        collectionView.register(LibrarySectionHeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: LibrarySectionHeaderView.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<String, String>(collectionView: collectionView) { [weak self] cv, indexPath, id in
            guard let self, let item = self.itemMap[id] else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: LibraryVideoRowCell.reuseID, for: indexPath) as! LibraryVideoRowCell
            let badge = item.isFinished ? "已看完" : "\(item.progress.durationText) / \(item.duration.durationText)"
            let timeStr = Date(timeIntervalSince1970: TimeInterval(item.viewAt)).formatted(.dateTime.hour().minute())
            cell.configure(
                bvid: item.card.bvid,
                coverURL: item.cover,
                title: item.title,
                author: item.authorName ?? "",
                meta: timeStr,
                badge: badge,
                progress: item.progressRatio
            )
            return cell
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionHeader, let self else { return nil }
            let header = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: LibrarySectionHeaderView.reuseID, for: indexPath) as! LibrarySectionHeaderView
            let title = self.dataSource.sectionIdentifier(for: indexPath.section) ?? ""
            header.configure(title: title)
            return header
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.items
            _ = self.model.isLoading
            _ = self.model.error
            _ = AppRouter.shared.session.isLoggedIn
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        navigationItem.rightBarButtonItem?.isEnabled = AppRouter.shared.session.isLoggedIn && !model.items.isEmpty
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20

        itemMap.removeAll(keepingCapacity: true)
        var snapshot = NSDiffableDataSourceSnapshot<String, String>()
        var seen = Set<String>()
        for sec in model.sections {
            let ids = sec.items.compactMap { item -> String? in
                guard seen.insert(item.id).inserted else { return nil }
                itemMap[item.id] = item
                return item.id
            }
            if !ids.isEmpty {
                snapshot.appendSections([sec.title])
                snapshot.appendItems(ids, toSection: sec.title)
            }
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    @objc private func confirmClear() {
        let alert = UIAlertController(title: "清空全部历史记录？", message: "所有设备上的观看记录都会被删除", preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            Task {
                do { try await self?.model.clear() }
                catch { ToastCenter.shared.show(error.localizedDescription) }
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh()
            refreshControl.endRefreshing()
        }
    }
}

extension HistoryViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let item = itemMap[id] else { return }
        let desc = (collectionView.cellForItem(at: indexPath) as? VideoCoverCellProtocol)?.makeTransitionDescriptor(in: collectionView, bvid: item.card.bvid)
        VideoStage.shared.open(item.card, from: desc)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let id = dataSource.itemIdentifier(for: indexPath), let last = model.items.last, id == last.id {
            Task { await model.loadMore(after: last) }
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let id = dataSource.itemIdentifier(for: indexPath), let url = itemMap[id]?.cover {
                RemoteImage.prefetch([url], size: CGSize(width: 144, height: 81), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let id = dataSource.itemIdentifier(for: indexPath), let url = itemMap[id]?.cover {
                RemoteImage.cancelPrefetch([url], size: CGSize(width: 144, height: 81), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }
}

// MARK: - 稍后再看 (UIKit)

@MainActor
final class WatchLaterViewController: UIViewController {
    private let model = WatchLaterModel()
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    private enum Section: Int { case main }
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Int>!
    private let refreshControl = UIRefreshControl()
    private var itemMap: [Int: WatchLaterItem] = [:]

    deinit {
        let owner = prefetchOwner
        Task { await ImagePipeline.shared.cancelAllPrefetches(owner: owner) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = "稍后再看"
        setupNavMenu()
        setupCollectionView()
        setupDataSource()
        bindObservation()
        if AppRouter.shared.session.isLoggedIn {
            Task { await model.refresh() }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func setupNavMenu() {
        let playAll = UIBarButtonItem(image: UIImage(systemName: "play.fill"), style: .plain, target: self, action: #selector(playFromFirst))
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: makeMoreMenu())
        navigationItem.rightBarButtonItems = [more, playAll]
    }

    private func makeMoreMenu() -> UIMenu {
        let removeFinished = UIAction(title: "移除已看完（\(model.finishedCount)）", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
            Task {
                do { try await self?.model.removeFinished() }
                catch { ToastCenter.shared.show(error.localizedDescription) }
            }
        }
        let clear = UIAction(title: "清空", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.confirmClear()
        }
        return UIMenu(children: [removeFinished, clear])
    }

    private func setupCollectionView() {
        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.showsSeparators = false
        config.backgroundColor = .clear
        config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let id = self.dataSource.itemIdentifier(for: indexPath),
                  let item = self.itemMap[id] else { return nil }
            let delete = UIContextualAction(style: .destructive, title: "删除") { _, _, done in
                Task {
                    do { try await self.model.delete(item); done(true) }
                    catch { ToastCenter.shared.show(error.localizedDescription); done(false) }
                }
            }
            return UISwipeActionsConfiguration(actions: [delete])
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: config))
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.register(LibraryVideoRowCell.self, forCellWithReuseIdentifier: LibraryVideoRowCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Int>(collectionView: collectionView) { [weak self] cv, indexPath, id in
            guard let self, let item = self.itemMap[id] else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: LibraryVideoRowCell.reuseID, for: indexPath) as! LibraryVideoRowCell
            let badge: String
            if item.isFinished { badge = "已看完" }
            else if let p = item.progress, p > 0 { badge = "\(p.durationText) / \(item.duration.durationText)" }
            else { badge = item.duration.durationText }
            cell.configure(
                bvid: item.bvid,
                coverURL: item.pic,
                title: item.title,
                author: item.owner?.name ?? "",
                meta: "\((item.stat?.view ?? 0).biliCount)播放",
                badge: badge,
                progress: item.progressRatio
            )
            return cell
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.items
            _ = self.model.isLoading
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        navigationItem.rightBarButtonItems?.first?.menu = makeMoreMenu()
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20

        itemMap.removeAll(keepingCapacity: true)
        var seen = Set<Int>()
        var ids: [Int] = []
        for item in model.items where seen.insert(item.id).inserted {
            itemMap[item.id] = item
            ids.append(item.id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int>()
        snapshot.appendSections([.main])
        snapshot.appendItems(ids, toSection: .main)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func armQueue(from item: WatchLaterItem? = nil) {
        let start = item ?? model.items.first
        PlayQueue.shared.start(model.items.filter { !$0.isFinished || $0.id == start?.id }.map(\.card), title: "稍后再看")
    }

    @objc private func playFromFirst() {
        guard let first = model.items.first else { return }
        armQueue(from: first)
        VideoStage.shared.open(first.card)
    }

    private func confirmClear() {
        let alert = UIAlertController(title: "清空稍后再看？", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            Task {
                do { try await self?.model.clear() }
                catch { ToastCenter.shared.show(error.localizedDescription) }
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh()
            refreshControl.endRefreshing()
        }
    }
}

extension WatchLaterViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let item = itemMap[id] else { return }
        armQueue(from: item)
        let desc = (collectionView.cellForItem(at: indexPath) as? VideoCoverCellProtocol)?.makeTransitionDescriptor(in: collectionView, bvid: item.card.bvid)
        VideoStage.shared.open(item.card, from: desc)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let id = dataSource.itemIdentifier(for: indexPath), let pic = itemMap[id]?.pic {
                RemoteImage.prefetch([pic], size: CGSize(width: 144, height: 81), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let id = dataSource.itemIdentifier(for: indexPath), let pic = itemMap[id]?.pic {
                RemoteImage.cancelPrefetch([pic], size: CGSize(width: 144, height: 81), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }
}

// MARK: - 我的收藏 (UIKit)

@MainActor
final class FavoritesViewController: UIViewController {
    private let model = FavoritesModel()
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    private enum Section: Int { case main }
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Int>!
    private let refreshControl = UIRefreshControl()
    private var folderMap: [Int: FavFolder] = [:]

    deinit {
        let owner = prefetchOwner
        Task { await ImagePipeline.shared.cancelAllPrefetches(owner: owner) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = "我的收藏"
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(createFolder))
        setupCollectionView()
        setupDataSource()
        bindObservation()
        if let mid = AppRouter.shared.session.mid {
            Task { await model.refresh(mid: mid) }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func setupCollectionView() {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(0.5), heightDimension: .estimated(170)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(170)), repeatingSubitem: item, count: 2)
        group.interItemSpacing = .fixed(12)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 16
        section.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 24, trailing: 16)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.register(FavFolderGridCell.self, forCellWithReuseIdentifier: FavFolderGridCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Int>(collectionView: collectionView) { [weak self] cv, indexPath, id in
            guard let self, let folder = self.folderMap[id] else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: FavFolderGridCell.reuseID, for: indexPath) as! FavFolderGridCell
            cell.configure(folder: folder)
            return cell
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.folders
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20
        folderMap.removeAll(keepingCapacity: true)
        var seen = Set<Int>()
        var ids: [Int] = []
        for f in model.folders where seen.insert(f.id).inserted {
            folderMap[f.id] = f
            ids.append(f.id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int>()
        snapshot.appendSections([.main])
        snapshot.appendItems(ids, toSection: .main)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    @objc private func createFolder() {
        presentEditor(folder: nil)
    }

    private func presentEditor(folder: FavFolder?) {
        let editor = FolderEditor(folder: folder) { [weak self] _ in
            ToastCenter.shared.show(folder == nil ? "已新建收藏夹" : "已保存")
            if let mid = AppRouter.shared.session.mid {
                Task { await self?.model.refresh(mid: mid) }
            }
        }
        present(NewBiHostingController(rootView: editor), animated: true)
    }

    @objc private func handleRefresh() {
        guard let mid = AppRouter.shared.session.mid else {
            refreshControl.endRefreshing()
            return
        }
        Task {
            await model.refresh(mid: mid)
            refreshControl.endRefreshing()
        }
    }
}

extension FavoritesViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let folder = folderMap[id] else { return }
        AppRouter.shared.push(.favoriteFolder(id: folder.id, title: folder.title))
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath), let folder = folderMap[id] else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIAction] = [
                UIAction(title: "编辑", image: UIImage(systemName: "pencil")) { _ in
                    self?.presentEditor(folder: folder)
                }
            ]
            if !folder.isDefault {
                actions.append(UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self else { return }
                    let alert = UIAlertController(
                        title: "删除收藏夹「\(folder.title)」？",
                        message: "收藏夹里的内容会一起移除，不能恢复",
                        preferredStyle: .actionSheet
                    )
                    alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
                        Task {
                            do {
                                try await FavFolders.delete(id: folder.id)
                                ToastCenter.shared.show("已删除")
                                if let mid = AppRouter.shared.session.mid { await self?.model.refresh(mid: mid) }
                            } catch {
                                ToastCenter.shared.show(error.localizedDescription)
                            }
                        }
                    })
                    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                    self.present(alert, animated: true)
                })
            }
            return UIMenu(children: actions)
        }
    }
}

// MARK: - 收藏夹详情 (UIKit)

@MainActor
final class FolderViewController: UIViewController {
    private let model: FolderModel
    private let folderTitle: String
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    private enum Section: Int { case main }
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Int>!
    private let refreshControl = UIRefreshControl()
    private var mediaMap: [Int: FavMedia] = [:]

    init(id: Int, folderTitle: String) {
        self.model = FolderModel(id: id)
        self.folderTitle = folderTitle
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        let owner = prefetchOwner
        Task { await ImagePipeline.shared.cancelAllPrefetches(owner: owner) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = folderTitle
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "arrow.up.arrow.down"), menu: makeOrderMenu())
        setupCollectionView()
        setupDataSource()
        bindObservation()
        Task { await model.refresh() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func makeOrderMenu() -> UIMenu {
        let actions = FolderModel.Order.allCases.map { order in
            UIAction(title: order.title, state: model.order == order ? .on : .off) { [weak self] _ in
                self?.model.order = order
                self?.navigationItem.rightBarButtonItem?.menu = self?.makeOrderMenu()
            }
        }
        return UIMenu(children: actions)
    }

    private func setupCollectionView() {
        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.showsSeparators = false
        config.backgroundColor = .clear
        config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let id = self.dataSource.itemIdentifier(for: indexPath),
                  let media = self.mediaMap[id] else { return nil }
            let remove = UIContextualAction(style: .destructive, title: "取消收藏") { _, _, done in
                Task {
                    do { try await self.model.remove(media); done(true) }
                    catch { ToastCenter.shared.show(error.localizedDescription); done(false) }
                }
            }
            return UISwipeActionsConfiguration(actions: [remove])
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: config))
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.register(LibraryVideoRowCell.self, forCellWithReuseIdentifier: LibraryVideoRowCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Int>(collectionView: collectionView) { [weak self] cv, indexPath, id in
            guard let self, let media = self.mediaMap[id] else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: LibraryVideoRowCell.reuseID, for: indexPath) as! LibraryVideoRowCell
            cell.configure(
                bvid: media.card.bvid,
                coverURL: media.cover,
                title: media.title,
                author: media.upper?.name ?? "",
                meta: "\((media.cntInfo?.play ?? 0).biliCount)播放",
                badge: media.duration.durationText,
                progress: 0
            )
            return cell
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.medias
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20
        mediaMap.removeAll(keepingCapacity: true)
        var seen = Set<Int>()
        var ids: [Int] = []
        for m in model.medias where seen.insert(m.id).inserted {
            mediaMap[m.id] = m
            ids.append(m.id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int>()
        snapshot.appendSections([.main])
        snapshot.appendItems(ids, toSection: .main)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh()
            refreshControl.endRefreshing()
        }
    }
}

extension FolderViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let media = mediaMap[id], !media.isInvalid else { return }
        let desc = (collectionView.cellForItem(at: indexPath) as? VideoCoverCellProtocol)?.makeTransitionDescriptor(in: collectionView, bvid: media.card.bvid)
        VideoStage.shared.open(media.card, from: desc)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if indexPath.item >= max(0, model.medias.count - 4), let last = model.medias.last {
            Task { await model.loadMore(after: last) }
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let id = dataSource.itemIdentifier(for: indexPath), let url = mediaMap[id]?.cover {
                RemoteImage.prefetch([url], size: CGSize(width: 144, height: 81), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let id = dataSource.itemIdentifier(for: indexPath), let url = mediaMap[id]?.cover {
                RemoteImage.cancelPrefetch([url], size: CGSize(width: 144, height: 81), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }
}

// MARK: - 离线缓存 (UIKit)

@MainActor
final class DownloadsViewController: UIViewController {
    private enum Tab: Int, CaseIterable { case cached, downloading }
    private var activeTab: Tab = .cached
    private var obsToken: ObservationToken?

    private let segmented = UISegmentedControl(items: ["已缓存", "缓存中"])
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private let storageLabel = UILabel()
    private var recordMap: [String: DownloadRecord] = [:]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = "离线缓存"
        setupUI()
        setupDataSource()
        bindObservation()
        render()
        refreshUsage()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func setupUI() {
        segmented.selectedSegmentIndex = 0
        segmented.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
        segmented.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segmented)

        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.showsSeparators = false
        config.backgroundColor = .clear
        config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let id = self.dataSource.itemIdentifier(for: indexPath),
                  let record = self.recordMap[id] else { return nil }
            let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
                guard let self else { done(false); return }
                let alert = UIAlertController(title: "删除这个缓存？", message: record.title, preferredStyle: .actionSheet)
                alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
                    DownloadManager.shared.delete(record.id)
                    self?.refreshUsage()
                    done(true)
                })
                alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                    done(false)
                })
                self.present(alert, animated: true)
            }
            let swipe = UISwipeActionsConfiguration(actions: [delete])
            swipe.performsFirstActionWithFullSwipe = false
            return swipe
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: config))
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.register(LibraryVideoRowCell.self, forCellWithReuseIdentifier: LibraryVideoRowCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        storageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        storageLabel.textColor = Theme.uiSecondaryText
        storageLabel.textAlignment = .center
        storageLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(storageLabel)

        NSLayoutConstraint.activate([
            segmented.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            segmented.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            segmented.widthAnchor.constraint(equalToConstant: 240),

            collectionView.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 8),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: storageLabel.topAnchor, constant: -6),

            storageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            storageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            storageLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            storageLabel.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) { [weak self] cv, indexPath, id in
            guard let self, let rec = self.recordMap[id] else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: LibraryVideoRowCell.reuseID, for: indexPath) as! LibraryVideoRowCell
            let sizeStr = ByteCountFormatter.string(fromByteCount: rec.totalBytes, countStyle: .file)
            let progress = rec.state == .completed ? 0.0 : rec.progress
            cell.configure(
                bvid: rec.card.bvid,
                coverURL: rec.coverURL,
                title: rec.title,
                author: rec.qualityName,
                meta: rec.state == .completed ? sizeStr : "\(Int(rec.progress * 100))% · \(sizeStr)",
                badge: rec.duration.durationText,
                progress: progress
            )
            return cell
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = DownloadManager.shared.cached
            _ = DownloadManager.shared.inProgress
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        let manager = DownloadManager.shared
        segmented.setTitle(manager.cached.isEmpty ? "已缓存" : "已缓存 \(manager.cached.count)", forSegmentAt: 0)
        segmented.setTitle(manager.inProgress.isEmpty ? "缓存中" : "缓存中 \(manager.inProgress.count)", forSegmentAt: 1)

        let items = activeTab == .cached ? manager.cached : manager.inProgress
        recordMap.removeAll(keepingCapacity: true)
        var seen = Set<String>()
        var ids: [String] = []
        for r in items where seen.insert(r.id).inserted {
            recordMap[r.id] = r
            ids.append(r.id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids, toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func refreshUsage() {
        Task {
            let u = await Task.detached(priority: .utility) { DownloadPaths.usage() }.value
            let used = ByteCountFormatter.string(fromByteCount: u.used, countStyle: .file)
            let free = ByteCountFormatter.string(fromByteCount: u.free, countStyle: .file)
            storageLabel.text = "已缓存 \(used) · 手机剩余 \(free)"
        }
    }

    @objc private func tabChanged() {
        activeTab = segmented.selectedSegmentIndex == 0 ? .cached : .downloading
        render()
    }
}

extension DownloadsViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let rec = recordMap[id] else { return }
        if rec.state == .completed {
            let desc = (collectionView.cellForItem(at: indexPath) as? VideoCoverCellProtocol)?.makeTransitionDescriptor(in: collectionView, bvid: rec.card.bvid)
            VideoStage.shared.open(rec.card, from: desc, pinsPart: true)
        } else {
            if rec.state == .downloading || rec.state == .waiting {
                DownloadManager.shared.pause(rec.id)
            } else {
                DownloadManager.shared.resume(rec.id)
            }
        }
    }
}

// MARK: - Shared Library Cells

private final class LibrarySectionHeaderView: UICollectionReusableView {
    static let reuseID = "LibrarySectionHeaderView"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .serif(14, weight: .semibold)
        label.textColor = Theme.uiSecondaryText
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(title: String) { label.text = title }
}

private final class LibraryVideoRowCell: UICollectionViewCell, VideoCoverCellProtocol {
    static let reuseID = "LibraryVideoRowCell"
    private let cover = RemoteImageView()
    private let badgeLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let titleLabel = UILabel()
    private let authorLabel = UILabel()
    private let metaLabel = UILabel()

    private(set) var displayedBvid: String?
    private(set) var currentCoverURL: String?
    var transitionCoverView: UIView { cover }
    var transitionCornerRadius: CGFloat { 10 }

    private var progressRatio: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.layer.cornerRadius = 10
        cover.clipsToBounds = true
        contentView.addSubview(cover)

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        badgeLabel.textColor = .white
        badgeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        badgeLabel.layer.cornerRadius = 4
        badgeLabel.clipsToBounds = true
        badgeLabel.textAlignment = .center
        cover.addSubview(badgeLabel)

        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        cover.addSubview(progressTrack)
        progressFill.backgroundColor = Theme.currentUIAccent
        progressTrack.addSubview(progressFill)

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2
        contentView.addSubview(titleLabel)

        authorLabel.font = .systemFont(ofSize: 12)
        authorLabel.textColor = Theme.uiSecondaryText
        contentView.addSubview(authorLabel)

        metaLabel.font = .systemFont(ofSize: 12)
        metaLabel.textColor = Theme.uiSecondaryText
        contentView.addSubview(metaLabel)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        cover.cancel()
        displayedBvid = nil
        currentCoverURL = nil
    }

    func configure(bvid: String, coverURL: String?, title: String, author: String, meta: String, badge: String, progress: Double) {
        displayedBvid = bvid
        currentCoverURL = coverURL
        progressRatio = max(0, min(1, progress))
        cover.configure(url: coverURL, size: CGSize(width: 144, height: 81))
        badgeLabel.text = " \(badge) "
        titleLabel.text = title
        authorLabel.text = author
        metaLabel.text = meta
        progressTrack.isHidden = progressRatio <= 0
        progressFill.backgroundColor = Theme.currentUIAccent
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let padX: CGFloat = 16
        let coverW: CGFloat = 144
        let coverH: CGFloat = 81
        cover.frame = CGRect(x: padX, y: 6, width: coverW, height: coverH)

        let badgeSize = badgeLabel.sizeThatFits(CGSize(width: coverW - 8, height: 16))
        badgeLabel.frame = CGRect(x: coverW - badgeSize.width - 6, y: coverH - 20, width: badgeSize.width, height: 15)
        progressTrack.frame = CGRect(x: 0, y: coverH - 2.5, width: coverW, height: 2.5)
        progressFill.frame = CGRect(x: 0, y: 0, width: coverW * progressRatio, height: 2.5)

        let tx = padX + coverW + 12
        let tw = max(0, w - tx - padX)
        let titleH = min(38, titleLabel.sizeThatFits(CGSize(width: tw, height: 38)).height)
        titleLabel.frame = CGRect(x: tx, y: 6, width: tw, height: titleH)
        authorLabel.frame = CGRect(x: tx, y: 52, width: tw, height: 16)
        metaLabel.frame = CGRect(x: tx, y: 70, width: tw, height: 16)
    }

    override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        let attr = super.preferredLayoutAttributesFitting(layoutAttributes)
        attr.frame.size.height = 93
        return attr
    }
}
