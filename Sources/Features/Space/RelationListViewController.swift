import UIKit

/// 纯 UIKit 关注 / 粉丝列表：DiffableDataSource + 就地关注/回关/取关 + 预取取消
@MainActor
final class RelationListViewController: UIViewController {
    private let model: RelationListModel
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    private enum Section: Int { case main }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Int>!
    private let refreshControl = UIRefreshControl()
    private var userMap: [Int: RelationUser] = [:]

    init(mid: Int, kind: RelationKind) {
        self.model = RelationListModel(mid: mid, kind: kind)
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
        let ownList = model.mid == AppRouter.shared.session.mid
        title = ownList ? model.kind.title : (model.kind == .followers ? "粉丝" : "关注")

        setupCollectionView()
        setupDataSource()
        bindObservation()
        model.loadIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        Task { await AppRouter.shared.session.refresh() }
    }

    private func setupCollectionView() {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(66)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(66)), subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 24, trailing: 16)
        let footer = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64)),
            elementKind: UICollectionView.elementKindSectionFooter,
            alignment: .bottom
        )
        section.boundarySupplementaryItems = [footer]

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.register(RelationUserCell.self, forCellWithReuseIdentifier: RelationUserCell.reuseID)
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

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Int>(collectionView: collectionView) { [weak self] cv, indexPath, mid in
            guard let self, let user = self.userMap[mid] else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: RelationUserCell.reuseID, for: indexPath) as! RelationUserCell
            let rel = self.model.relation(for: user)
            let ownList = self.model.mid == AppRouter.shared.session.mid
            cell.configure(
                user: user,
                isFollowing: rel.isFollowing,
                followsMe: self.model.followsMe(user),
                showAction: ownList
            ) { [weak self] in
                self?.toggleRelation(user: user, relation: rel)
            }
            return cell
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionFooter, let self else { return nil }
            let footer = cv.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: FeedFooterReusableView.reuseID, for: indexPath) as! FeedFooterReusableView
            if self.model.isLoading {
                footer.configure(.loading)
            } else if let err = self.model.error {
                footer.configure(.error(err)) { [weak self] in self?.model.retry() }
            } else if self.model.users.isEmpty {
                footer.configure(.end(self.model.kind.emptyText))
            } else if !self.model.hasMore {
                footer.configure(.end("没有更多了"))
            } else {
                footer.configure(.hidden)
            }
            return footer
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.users
            _ = self.model.isLoading
            _ = self.model.error
            _ = self.model.hasMore
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20
        userMap.removeAll(keepingCapacity: true)
        var seen = Set<Int>()
        var ids: [Int] = []
        for u in model.users where seen.insert(u.id).inserted {
            userMap[u.id] = u
            ids.append(u.id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int>()
        snapshot.appendSections([.main])
        snapshot.appendItems(ids, toSection: .main)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func toggleRelation(user: RelationUser, relation: RelationModel) {
        if relation.isFollowing {
            let alert = UIAlertController(title: "取消关注「\(user.uname)」？", message: nil, preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: "取消关注", style: .destructive) { [weak self] _ in
                Task {
                    do {
                        try await relation.toggle()
                        self?.reconfigure(mid: user.mid)
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        } else {
            Task {
                do {
                    try await relation.toggle()
                    reconfigure(mid: user.mid)
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        }
    }

    private func reconfigure(mid: Int) {
        var snapshot = dataSource.snapshot()
        if snapshot.indexOfItem(mid) != nil {
            snapshot.reconfigureItems([mid])
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh()
            refreshControl.endRefreshing()
        }
    }
}

extension RelationListViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let mid = dataSource.itemIdentifier(for: indexPath) else { return }
        AppRouter.shared.push(.space(mid: mid))
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if indexPath.item >= max(0, model.users.count - 5), let last = model.users.last {
            model.loadMore(after: last)
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let mid = dataSource.itemIdentifier(for: indexPath), let face = userMap[mid]?.face {
                RemoteImage.prefetch([face], size: CGSize(width: 46, height: 46), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let mid = dataSource.itemIdentifier(for: indexPath), let face = userMap[mid]?.face {
                RemoteImage.cancelPrefetch([face], size: CGSize(width: 46, height: 46), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }
}

private final class RelationUserCell: UICollectionViewCell {
    static let reuseID = "RelationUserCell"
    private let avatar = RemoteImageView()
    private let nameLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private let sep = UIView()
    private var onToggle: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.layer.cornerRadius = 23
        avatar.clipsToBounds = true
        contentView.addSubview(avatar)

        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        contentView.addSubview(nameLabel)

        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = Theme.uiSecondaryText
        contentView.addSubview(subtitleLabel)

        actionButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        actionButton.layer.cornerRadius = 14
        actionButton.clipsToBounds = true
        actionButton.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        contentView.addSubview(actionButton)

        sep.backgroundColor = Theme.uiSeparator
        contentView.addSubview(sep)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatar.cancel()
        onToggle = nil
    }

    func configure(user: RelationUser, isFollowing: Bool, followsMe: Bool, showAction: Bool, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        avatar.configure(url: user.face, size: CGSize(width: 46, height: 46))
        nameLabel.text = user.uname
        nameLabel.textColor = user.isVIP ? Theme.currentUIAccent : .label
        subtitleLabel.text = user.subtitle
        subtitleLabel.isHidden = user.subtitle == nil

        actionButton.isHidden = !showAction
        if isFollowing {
            actionButton.setTitle(followsMe ? "已互关" : "已关注", for: .normal)
            actionButton.setTitleColor(Theme.uiSecondaryText, for: .normal)
            actionButton.backgroundColor = Theme.uiSelection
        } else {
            actionButton.setTitle(followsMe ? "回关" : "关注", for: .normal)
            actionButton.setTitleColor(.white, for: .normal)
            actionButton.backgroundColor = Theme.currentUIAccent
        }
        setNeedsLayout()
    }

    @objc private func tapped() { onToggle?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        avatar.frame = CGRect(x: 0, y: 10, width: 46, height: 46)
        let btnW: CGFloat = actionButton.isHidden ? 0 : 68
        if !actionButton.isHidden {
            actionButton.frame = CGRect(x: w - btnW, y: 19, width: btnW, height: 28)
        }
        let tx: CGFloat = 58
        let tw = max(0, w - tx - (btnW > 0 ? btnW + 10 : 0))
        if subtitleLabel.isHidden {
            nameLabel.frame = CGRect(x: tx, y: 23, width: tw, height: 20)
        } else {
            nameLabel.frame = CGRect(x: tx, y: 13, width: tw, height: 20)
            subtitleLabel.frame = CGRect(x: tx, y: 36, width: tw, height: 16)
        }
        sep.frame = CGRect(x: tx, y: contentView.bounds.height - 1 / UIScreen.main.scale, width: w - tx, height: 1 / UIScreen.main.scale)
    }
}
