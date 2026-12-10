import UIKit
import SwiftUI

/// 原生 UIKit 搜索页：
/// - 顶部 iOS 26 玻璃搜索栏（UITextField）+ 取消按钮
/// - 空闲态：搜索历史 + 热门搜索词流式标签（全 UIKit）
/// - 联想态：防抖实时建议列表
/// - 结果态：视频（2 列 / 列表）+ UP 主两套 DiffableDataSource 独立状态，支持排序切换、下拉刷新与提前翻页
@MainActor
final class SearchViewController: UIViewController {
    private let model = SearchModel()
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    // MARK: - Top Search Bar

    private let headerContainer = UIView()
    private let searchFieldContainer = UIVisualEffectView(effect: UIGlassEffect())
    private let searchIcon = UIImageView()
    private let searchField = UITextField()
    private let clearButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    // MARK: - Filter Bar (Results Phase)

    private let filterBar = UIView()
    private let kindSegmented = UISegmentedControl(items: SearchModel.Kind.allCases.map(\.rawValue))
    private let orderButton = UIButton(type: .system)

    // MARK: - Collection View

    private enum Section: Int, Hashable {
        case historyHeader
        case history
        case hotHeader
        case hot
        case suggestions
        case videos
        case users
    }

    private enum Item: Hashable {
        case historyHeader
        case historyWord(String)
        case hotHeader
        case hotWord(String, String) // keyword, display
        case suggestion(String)
        case video(Int) // aid
        case user(Int)  // mid
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let refreshControl = UIRefreshControl()
    private var videoMap: [Int: SearchVideo] = [:]
    private var userMap: [Int: SearchUser] = [:]
    private var didAutoFocus = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        setupHeader()
        setupFilterBar()
        setupCollectionView()
        setupDataSource()
        bindObservation()
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { await model.loadHot() }
        if !didAutoFocus, model.submitted == nil, !VideoStage.shared.coversApp {
            didAutoFocus = true
            searchField.becomeFirstResponder()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        searchField.resignFirstResponder()
    }

    deinit {
        let owner = prefetchOwner
        Task {
            await ImagePipeline.shared.cancelAllPrefetches(owner: owner)
        }
    }

    // MARK: - Setup

    private func setupHeader() {
        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerContainer)

        searchFieldContainer.translatesAutoresizingMaskIntoConstraints = false
        searchFieldContainer.layer.cornerRadius = 18
        searchFieldContainer.clipsToBounds = true
        headerContainer.addSubview(searchFieldContainer)

        searchIcon.image = UIImage(systemName: "magnifyingglass")
        searchIcon.tintColor = Theme.uiSecondaryText
        searchIcon.contentMode = .scaleAspectFit
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchFieldContainer.contentView.addSubview(searchIcon)

        searchField.placeholder = "搜索视频、UP 主"
        searchField.font = .systemFont(ofSize: 15)
        searchField.returnKeyType = .search
        searchField.autocorrectionType = .no
        searchField.autocapitalizationType = .none
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(queryDidChange), for: .editingChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchFieldContainer.contentView.addSubview(searchField)

        clearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        clearButton.tintColor = Theme.uiSecondaryText
        clearButton.isHidden = true
        clearButton.addTarget(self, action: #selector(clearQuery), for: .touchUpInside)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        searchFieldContainer.contentView.addSubview(clearButton)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        cancelButton.setTitleColor(.label, for: .normal)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(cancelButton)

        NSLayoutConstraint.activate([
            headerContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            headerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            headerContainer.heightAnchor.constraint(equalToConstant: 40),

            searchFieldContainer.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
            searchFieldContainer.topAnchor.constraint(equalTo: headerContainer.topAnchor),
            searchFieldContainer.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            searchFieldContainer.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -10),

            cancelButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),

            searchIcon.leadingAnchor.constraint(equalTo: searchFieldContainer.contentView.leadingAnchor, constant: 12),
            searchIcon.centerYAnchor.constraint(equalTo: searchFieldContainer.contentView.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 16),
            searchIcon.heightAnchor.constraint(equalToConstant: 16),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 8),
            searchField.centerYAnchor.constraint(equalTo: searchFieldContainer.contentView.centerYAnchor),
            searchField.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -6),

            clearButton.trailingAnchor.constraint(equalTo: searchFieldContainer.contentView.trailingAnchor, constant: -10),
            clearButton.centerYAnchor.constraint(equalTo: searchFieldContainer.contentView.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 20),
            clearButton.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    private func setupFilterBar() {
        filterBar.translatesAutoresizingMaskIntoConstraints = false
        filterBar.isHidden = true
        view.addSubview(filterBar)

        kindSegmented.selectedSegmentIndex = 0
        kindSegmented.addTarget(self, action: #selector(kindChanged), for: .valueChanged)
        kindSegmented.translatesAutoresizingMaskIntoConstraints = false
        filterBar.addSubview(kindSegmented)

        var config = UIButton.Configuration.plain()
        config.title = model.order.title
        config.image = UIImage(systemName: "arrow.up.arrow.down")
        config.imagePadding = 4
        config.baseForegroundColor = Theme.uiSecondaryText
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .medium)
            return out
        }
        orderButton.configuration = config
        orderButton.showsMenuAsPrimaryAction = true
        orderButton.translatesAutoresizingMaskIntoConstraints = false
        updateOrderMenu()
        filterBar.addSubview(orderButton)

        NSLayoutConstraint.activate([
            filterBar.topAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: 8),
            filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            filterBar.heightAnchor.constraint(equalToConstant: 36),

            kindSegmented.leadingAnchor.constraint(equalTo: filterBar.leadingAnchor),
            kindSegmented.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            kindSegmented.widthAnchor.constraint(equalToConstant: 160),

            orderButton.trailingAnchor.constraint(equalTo: filterBar.trailingAnchor),
            orderButton.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
        ])
    }

    private func updateOrderMenu() {
        let actions = SearchModel.Order.allCases.map { order in
            UIAction(
                title: order.title,
                state: model.order == order ? .on : .off
            ) { [weak self] _ in
                self?.model.order = order
                self?.updateOrderMenu()
            }
        }
        orderButton.menu = UIMenu(children: actions)
        orderButton.configuration?.title = model.order.title
    }

    private var collectionTopToHeader: NSLayoutConstraint!
    private var collectionTopToFilter: NSLayoutConstraint!

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, env in
            guard let self,
                  let section = self.dataSource.sectionIdentifier(for: sectionIndex) else {
                return Self.listSectionLayout()
            }
            switch section {
            case .historyHeader, .hotHeader:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(34)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(34)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 4, trailing: 16)
                return sec
            case .history, .hot:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .estimated(80), heightDimension: .absolute(32)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(32)), subitems: [item])
                group.interItemSpacing = .fixed(8)
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 8
                sec.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16)
                return sec
            case .suggestions:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16)
                return sec
            case .videos:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(96)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(96)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 12
                sec.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 24, trailing: 16)
                let footer = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64)),
                    elementKind: UICollectionView.elementKindSectionFooter,
                    alignment: .bottom
                )
                sec.boundarySupplementaryItems = [footer]
                return sec
            case .users:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(72)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(72)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 6
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16)
                let footer = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64)),
                    elementKind: UICollectionView.elementKindSectionFooter,
                    alignment: .bottom
                )
                sec.boundarySupplementaryItems = [footer]
                return sec
            }
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)

        collectionView.register(SearchSectionHeaderCell.self, forCellWithReuseIdentifier: SearchSectionHeaderCell.reuseID)
        collectionView.register(SearchChipCell.self, forCellWithReuseIdentifier: SearchChipCell.reuseID)
        collectionView.register(SearchSuggestionCell.self, forCellWithReuseIdentifier: SearchSuggestionCell.reuseID)
        collectionView.register(CompactVideoRowCell.self, forCellWithReuseIdentifier: CompactVideoRowCell.reuseID)
        collectionView.register(SearchUserCell.self, forCellWithReuseIdentifier: SearchUserCell.reuseID)
        collectionView.register(FeedFooterReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: FeedFooterReusableView.reuseID)

        collectionTopToHeader = collectionView.topAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: 8)
        collectionTopToFilter = collectionView.topAnchor.constraint(equalTo: filterBar.bottomAnchor, constant: 4)

        NSLayoutConstraint.activate([
            collectionTopToHeader,
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private static func listSectionLayout() -> NSCollectionLayoutSection {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)), subitems: [item])
        return NSCollectionLayoutSection(group: group)
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self else { return nil }
            switch item {
            case .historyHeader:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SearchSectionHeaderCell.reuseID, for: indexPath) as! SearchSectionHeaderCell
                cell.configure(title: "最近搜索", actionTitle: "清空") { [weak self] in
                    self?.model.clearHistory()
                }
                return cell
            case .historyWord(let word):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SearchChipCell.reuseID, for: indexPath) as! SearchChipCell
                cell.configure(text: word, isHot: false)
                return cell
            case .hotHeader:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SearchSectionHeaderCell.reuseID, for: indexPath) as! SearchSectionHeaderCell
                cell.configure(title: "热门搜索", actionTitle: nil, onAction: nil)
                return cell
            case .hotWord(_, let display):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SearchChipCell.reuseID, for: indexPath) as! SearchChipCell
                cell.configure(text: display, isHot: true)
                return cell
            case .suggestion(let text):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SearchSuggestionCell.reuseID, for: indexPath) as! SearchSuggestionCell
                cell.configure(text: text)
                return cell
            case .video(let aid):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: CompactVideoRowCell.reuseID, for: indexPath) as! CompactVideoRowCell
                if let v = self.videoMap[aid] {
                    cell.configure(card: v.card, subtitle: "\(v.author) · \(v.play.biliCount)播放")
                }
                return cell
            case .user(let mid):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: SearchUserCell.reuseID, for: indexPath) as! SearchUserCell
                if let u = self.userMap[mid] {
                    cell.configure(user: u)
                }
                return cell
            }
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionFooter,
                  let self else { return nil }
            let footer = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: FeedFooterReusableView.reuseID, for: indexPath) as! FeedFooterReusableView
            let k = self.model.kind
            if self.model.isLoading(k) {
                footer.configure(.loading)
            } else if let err = self.model.error(for: k) {
                footer.configure(.error(err)) { [weak self] in
                    self?.model.retry(k)
                }
            } else if self.model.isEmpty(k) {
                footer.configure(.end(k == .video ? "没有找到相关视频" : "没有找到相关 UP 主"))
            } else if !self.model.hasMore(k) {
                footer.configure(.end("没有更多了"))
            } else {
                footer.configure(.hidden)
            }
            return footer
        }
    }

    // MARK: - Observation

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.query
            _ = self.model.phase
            _ = self.model.kind
            _ = self.model.order
            _ = self.model.history
            _ = self.model.hot
            _ = self.model.suggestions
            _ = self.model.videos
            _ = self.model.users
            _ = self.model.isLoading(.video)
            _ = self.model.isLoading(.user)
            _ = self.model.error(for: .video)
            _ = self.model.error(for: .user)
            _ = VideoStage.shared.coversApp
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        if VideoStage.shared.coversApp, searchField.isFirstResponder {
            searchField.resignFirstResponder()
        }
        if searchField.text != model.query {
            searchField.text = model.query
        }
        clearButton.isHidden = model.query.isEmpty

        let isResults = model.phase == .results
        filterBar.isHidden = !isResults
        orderButton.isHidden = model.kind != .video
        collectionTopToHeader.isActive = !isResults
        collectionTopToFilter.isActive = isResults
        collectionView.refreshControl = isResults ? refreshControl : nil
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        switch model.phase {
        case .idle:
            if !model.history.isEmpty {
                snapshot.appendSections([.historyHeader, .history])
                snapshot.appendItems([.historyHeader], toSection: .historyHeader)
                var seen = Set<String>()
                let items = model.history.filter { seen.insert($0).inserted }.map { Item.historyWord($0) }
                snapshot.appendItems(items, toSection: .history)
            }
            if !model.hot.isEmpty {
                snapshot.appendSections([.hotHeader, .hot])
                snapshot.appendItems([.hotHeader], toSection: .hotHeader)
                var seen = Set<String>()
                let items = model.hot.filter { seen.insert($0.keyword).inserted }.map { Item.hotWord($0.keyword, $0.showName ?? $0.keyword) }
                snapshot.appendItems(items, toSection: .hot)
            }
        case .suggesting:
            snapshot.appendSections([.suggestions])
            var seen = Set<String>()
            let items = model.suggestions.filter { seen.insert($0).inserted }.map { Item.suggestion($0) }
            snapshot.appendItems(items, toSection: .suggestions)
        case .results:
            switch model.kind {
            case .video:
                videoMap.removeAll(keepingCapacity: true)
                var seen = Set<Int>()
                var ids: [Item] = []
                for v in model.videos where seen.insert(v.id).inserted {
                    videoMap[v.id] = v
                    ids.append(.video(v.id))
                }
                snapshot.appendSections([.videos])
                snapshot.appendItems(ids, toSection: .videos)
            case .user:
                userMap.removeAll(keepingCapacity: true)
                var seen = Set<Int>()
                var ids: [Item] = []
                for u in model.users where seen.insert(u.id).inserted {
                    userMap[u.id] = u
                    ids.append(.user(u.id))
                }
                snapshot.appendSections([.users])
                snapshot.appendItems(ids, toSection: .users)
            }
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: - Actions

    @objc private func queryDidChange() {
        model.query = searchField.text ?? ""
        model.queryChanged()
        clearButton.isHidden = model.query.isEmpty
    }

    @objc private func clearQuery() {
        model.query = ""
        searchField.text = ""
        model.queryChanged()
        searchField.becomeFirstResponder()
    }

    @objc private func cancelTapped() {
        searchField.resignFirstResponder()
        navigationController?.popViewController(animated: true)
    }

    @objc private func kindChanged() {
        let kinds = SearchModel.Kind.allCases
        let idx = kindSegmented.selectedSegmentIndex
        if idx >= 0, idx < kinds.count {
            model.kind = kinds[idx]
        }
    }

    @objc private func handleRefresh() {
        let kind = model.kind
        Task {
            await model.refresh(kind)
            refreshControl.endRefreshing()
        }
    }
}

// MARK: - UITextFieldDelegate

extension SearchViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        model.search(textField.text ?? "")
        return true
    }
}

// MARK: - UICollectionViewDelegate & Prefetching

extension SearchViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .historyWord(let word), .hotWord(let word, _), .suggestion(let word):
            searchField.resignFirstResponder()
            model.search(word)
        case .video(let aid):
            guard let v = videoMap[aid] else { return }
            let descriptor = (collectionView.cellForItem(at: indexPath) as? VideoCoverCellProtocol)?.makeTransitionDescriptor(in: collectionView, bvid: v.card.bvid)
            VideoStage.shared.open(v.card, from: descriptor)
        case .user(let mid):
            AppRouter.shared.push(.space(mid: mid))
        case .historyHeader, .hotHeader:
            break
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard model.phase == .results else { return }
        switch model.kind {
        case .video:
            if indexPath.item >= max(0, model.videos.count - 4), let last = model.videos.last {
                model.loadMore(after: last.id, in: .video)
            }
        case .user:
            if indexPath.item >= max(0, model.users.count - 4), let last = model.users.last {
                model.loadMore(after: last.id, in: .user)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard case .video(let aid) = dataSource.itemIdentifier(for: indexPath),
              let v = videoMap[aid] else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in VideoContextMenuBuilder.menu(for: v.card) }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            guard let item = dataSource.itemIdentifier(for: indexPath) else { continue }
            switch item {
            case .video(let aid):
                if let pic = videoMap[aid]?.pic {
                    RemoteImage.prefetch([pic], size: CompactVideoRowCell.coverSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
                }
            case .user(let mid):
                if let upic = userMap[mid]?.upic {
                    RemoteImage.prefetch([upic], size: CGSize(width: 48, height: 48), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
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
                if let pic = videoMap[aid]?.pic {
                    RemoteImage.cancelPrefetch([pic], size: CompactVideoRowCell.coverSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
                }
            case .user(let mid):
                if let upic = userMap[mid]?.upic {
                    RemoteImage.cancelPrefetch([upic], size: CGSize(width: 48, height: 48), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
                }
            default:
                break
            }
        }
    }
}

// MARK: - Search Auxiliary Cells

private final class SearchSectionHeaderCell: UICollectionViewCell {
    static let reuseID = "SearchSectionHeaderCell"
    private let titleLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private var onAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .serif(16, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(titleLabel)

        actionButton.titleLabel?.font = .systemFont(ofSize: 13)
        actionButton.setTitleColor(Theme.uiSecondaryText, for: .normal)
        actionButton.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(actionButton)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            actionButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            actionButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, actionTitle: String?, onAction: (() -> Void)?) {
        titleLabel.text = title
        actionButton.setTitle(actionTitle, for: .normal)
        actionButton.isHidden = actionTitle == nil
        self.onAction = onAction
    }

    @objc private func tapped() { onAction?() }
}

private final class SearchChipCell: UICollectionViewCell {
    static let reuseID = "SearchChipCell"
    private let pill = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.backgroundColor = Theme.uiCard
        pill.layer.cornerRadius = 16
        pill.clipsToBounds = true
        pill.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pill)

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)

        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: contentView.topAnchor),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            pill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, isHot: Bool) {
        label.text = text
        pill.backgroundColor = isHot ? Theme.uiSelection : Theme.uiCard
    }
}

private final class SearchSuggestionCell: UICollectionViewCell {
    static let reuseID = "SearchSuggestionCell"
    private let icon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let label = UILabel()
    private let sep = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.tintColor = Theme.uiSecondaryText
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(icon)

        label.font = .systemFont(ofSize: 15)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)

        sep.backgroundColor = Theme.uiSeparator
        sep.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sep)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),

            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            sep.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            sep.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(text: String) {
        label.text = text
    }
}

private final class SearchUserCell: UICollectionViewCell {
    static let reuseID = "SearchUserCell"
    private let avatar = RemoteImageView()
    private let nameLabel = UILabel()
    private let statsLabel = UILabel()
    private let signLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.layer.cornerRadius = 24
        avatar.clipsToBounds = true
        contentView.addSubview(avatar)

        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.textColor = .label
        contentView.addSubview(nameLabel)

        statsLabel.font = .systemFont(ofSize: 12)
        statsLabel.textColor = Theme.uiSecondaryText
        contentView.addSubview(statsLabel)

        signLabel.font = .systemFont(ofSize: 12)
        signLabel.textColor = Theme.uiSecondaryText
        contentView.addSubview(signLabel)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatar.cancel()
    }

    func configure(user: SearchUser) {
        avatar.configure(url: user.upic, size: CGSize(width: 48, height: 48))
        nameLabel.text = "\(user.uname)  LV\(user.level)"
        statsLabel.text = "\(user.fans.biliCount)粉丝 · \(user.videos)个视频"
        signLabel.text = user.usign
        signLabel.isHidden = user.usign.isEmpty
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        avatar.frame = CGRect(x: 0, y: 12, width: 48, height: 48)
        let tx: CGFloat = 60
        let tw = max(0, w - tx)
        nameLabel.frame = CGRect(x: tx, y: 10, width: tw, height: 20)
        statsLabel.frame = CGRect(x: tx, y: 32, width: tw, height: 16)
        signLabel.frame = CGRect(x: tx, y: 50, width: tw, height: 16)
    }
}
