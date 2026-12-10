import UIKit

/// 纯 UIKit 动态页控制器（UP 主横向头像条 + 筛选分段 + 卡片流 UICollectionView + TextKit 2 富文本 + 预取）
@MainActor
final class DynamicViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private enum Section: Int, CaseIterable {
        case ups, feed
    }

    private enum Item: Hashable {
        case up(Int)
        case dynamic(String)
    }

    let model: DynamicModel
    private let prefetchOwner = PrefetchOwnerID()

    private let headerBar = UIView()
    private let titleLabel = UILabel()
    private let filterControl = UISegmentedControl(items: DynamicModel.Filter.allCases.map(\.rawValue))
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let refreshControl = UIRefreshControl()
    private let loginPromptContainer = UIView()

    private var upsByMid: [Int: DynamicUp] = [:]
    private var itemsByID: [String: DynamicItem] = [:]
    private var modelObserver: ObservationToken?
    private var sessionObserver: ObservationToken?
    private var miniObserver: ObservationToken?

    init(hostMid: Int? = nil) {
        self.model = DynamicModel(hostMid: hostMid)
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

        if model.hostMid == nil {
            setupHeader()
        }
        setupCollectionView()
        setupLoginPrompt()

        modelObserver = ObservationToken { [model] in
            _ = model.items.count
            _ = model.ups.count
            _ = model.isLoading
            _ = model.hasMore
            _ = model.error
            _ = model.likeOverrides
        } apply: { [weak self] in
            self?.syncSnapshot()
        }

        sessionObserver = ObservationToken {
            _ = AppRouter.shared.session.mid
            _ = AppRouter.shared.session.isLoggedIn
        } apply: { [weak self] in
            self?.syncAccount()
        }

        miniObserver = ObservationToken {
            _ = VideoStage.shared.showsMini
        } apply: { [weak self] in
            self?.updateInsets()
        }

        syncAccount()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        let safeTop = view.safeAreaInsets.top
        if model.hostMid == nil {
            headerBar.frame = CGRect(x: 0, y: safeTop, width: b.width, height: 52)
            titleLabel.frame = CGRect(x: 16, y: 6, width: 120, height: 40)
            filterControl.frame = CGRect(x: b.width - 166, y: 8, width: 150, height: 36)
            collectionView.frame = CGRect(x: 0, y: headerBar.frame.maxY, width: b.width, height: max(0, b.height - headerBar.frame.maxY))
        } else {
            collectionView.frame = b
        }
        loginPromptContainer.frame = collectionView.frame
        updateInsets()
    }

    func triggerRefresh() {
        guard AppRouter.shared.session.isLoggedIn || model.hostMid != nil else { return }
        Task { await model.refresh() }
    }

    private func updateInsets() {
        let extraBottom: CGFloat = VideoStage.shared.showsMini ? 84 : 16
        collectionView.contentInset.bottom = extraBottom
        collectionView.verticalScrollIndicatorInsets.bottom = extraBottom
    }

    private func setupHeader() {
        headerBar.backgroundColor = Theme.uiBackground
        view.addSubview(headerBar)

        titleLabel.text = "动态"
        titleLabel.font = .serif(32, weight: .semibold)
        titleLabel.textColor = .label
        headerBar.addSubview(titleLabel)

        filterControl.selectedSegmentIndex = 0
        filterControl.selectedSegmentTintColor = Theme.currentUIAccent.withAlphaComponent(0.22)
        filterControl.addTarget(self, action: #selector(filterChanged), for: .valueChanged)
        headerBar.addSubview(filterControl)
    }

    private func setupLoginPrompt() {
        loginPromptContainer.backgroundColor = Theme.uiBackground
        loginPromptContainer.isHidden = true
        view.addSubview(loginPromptContainer)

        let label = UILabel()
        label.text = "登录后查看关注的 UP 主发布的新作品"
        label.font = .systemFont(ofSize: 15)
        label.textColor = Theme.uiSecondaryText
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        loginPromptContainer.addSubview(label)

        var cfg = UIButton.Configuration.filled()
        cfg.title = "去登录"
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = Theme.currentUIAccent.accentFill
        cfg.baseForegroundColor = .white
        let btn = UIButton(type: .system)
        btn.configuration = cfg
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.addAction(UIAction { _ in AppRouter.shared.selectTab(.mine) }, for: .touchUpInside)
        loginPromptContainer.addSubview(btn)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: loginPromptContainer.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: loginPromptContainer.centerYAnchor, constant: -24),
            label.leadingAnchor.constraint(equalTo: loginPromptContainer.leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(equalTo: loginPromptContainer.trailingAnchor, constant: -32),
            btn.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16),
            btn.centerXAnchor.constraint(equalTo: loginPromptContainer.centerXAnchor),
        ])
    }

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIdx, _ in
            guard let sec = self?.dataSource?.sectionIdentifier(for: sectionIdx) else { return nil }
            switch sec {
            case .ups:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(62), heightDimension: .absolute(82)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .absolute(62), heightDimension: .absolute(82)), subitems: [item])
                let s = NSCollectionLayoutSection(group: group)
                s.orthogonalScrollingBehavior = .continuous
                s.interGroupSpacing = 12
                s.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16)
                return s
            case .feed:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240)))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240)), subitems: [item])
                let s = NSCollectionLayoutSection(group: group)
                s.interGroupSpacing = 12
                s.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16)
                let footer = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(60)),
                    elementKind: UICollectionView.elementKindSectionFooter,
                    alignment: .bottom
                )
                s.boundarySupplementaryItems = [footer]
                return s
            }
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = Theme.uiBackground
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.alwaysBounceVertical = true
        collectionView.register(DynamicUpStripCell.self, forCellWithReuseIdentifier: DynamicUpStripCell.reuseID)
        collectionView.register(DynamicCardCell.self, forCellWithReuseIdentifier: DynamicCardCell.reuseID)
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
            case .up(let mid):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: DynamicUpStripCell.reuseID, for: indexPath) as! DynamicUpStripCell
                if let up = self.upsByMid[mid] { cell.configure(up: up) }
                return cell
            case .dynamic(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: DynamicCardCell.reuseID, for: indexPath) as! DynamicCardCell
                if let dyn = self.itemsByID[id] {
                    cell.configure(
                        item: dyn,
                        model: self.model,
                        onOpenSpace: { mid in AppRouter.shared.push(.space(mid: mid)) },
                        onOpenVideo: { card, coverView in
                            let desc = TransitionSourceDescriptor(bvid: card.bvid, cornerRadius: 12) { [weak coverView] in coverView }
                            VideoStage.shared.open(card, from: desc)
                        },
                        onOpenImages: { [weak self] urls, idx in ImageViewerController.present(from: self, urls: urls, index: idx) },
                        onComment: { [weak self] in self?.presentComments(for: dyn) },
                        onLike: { [weak self] in self?.toggleLike(dyn) }
                    )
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
    }

    private func syncAccount() {
        let session = AppRouter.shared.session
        if model.hostMid == nil {
            let loggedIn = session.isLoggedIn
            loginPromptContainer.isHidden = loggedIn
            collectionView.isHidden = !loggedIn
            if model.owner != session.mid {
                model.reset(owner: session.mid)
            }
            if loggedIn, model.items.isEmpty {
                Task { await model.refresh() }
            }
        } else {
            loginPromptContainer.isHidden = true
            collectionView.isHidden = false
            model.loadIfNeeded()
        }
    }

    private func syncSnapshot() {
        var upMap: [Int: DynamicUp] = [:]
        var upIDs: [Item] = []
        var seenUps = Set<Int>()
        for up in model.ups where seenUps.insert(up.mid).inserted {
            upMap[up.mid] = up
            upIDs.append(.up(up.mid))
        }
        upsByMid = upMap

        var itemMap: [String: DynamicItem] = [:]
        var dynIDs: [Item] = []
        var seenDyn = Set<String>()
        for item in model.items where seenDyn.insert(item.id).inserted {
            itemMap[item.id] = item
            dynIDs.append(.dynamic(item.id))
        }
        itemsByID = itemMap

        var snap = NSDiffableDataSourceSnapshot<Section, Item>()
        if !upIDs.isEmpty {
            snap.appendSections([.ups, .feed])
            snap.appendItems(upIDs, toSection: .ups)
            snap.appendItems(dynIDs, toSection: .feed)
        } else {
            snap.appendSections([.feed])
            snap.appendItems(dynIDs, toSection: .feed)
        }
        dataSource.apply(snap, animatingDifferences: false)

        if let feedIdx = snap.indexOfSection(.feed),
           let footer = collectionView.supplementaryView(
               forElementKind: UICollectionView.elementKindSectionFooter,
               at: IndexPath(item: 0, section: feedIdx)
           ) as? FeedFooterReusableView {
            configureFooter(footer)
        }
    }

    private func configureFooter(_ footer: FeedFooterReusableView) {
        if model.isLoading {
            footer.configure(.loading)
        } else if let error = model.error, model.items.isEmpty {
            footer.configure(.error(error)) { [weak self] in Task { await self?.model.refresh() } }
        } else if model.items.isEmpty {
            footer.configure(.end("暂无新动态"))
        } else if !model.hasMore {
            footer.configure(.end("没有更多了"))
        } else {
            footer.configure(.hidden)
        }
    }

    private func toggleLike(_ item: DynamicItem) {
        Task {
            do {
                try await model.toggleLike(item)
                var snap = dataSource.snapshot()
                let key = Item.dynamic(item.id)
                if snap.itemIdentifiers.contains(key) {
                    snap.reconfigureItems([key])
                    await dataSource.apply(snap, animatingDifferences: false)
                }
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func presentComments(for item: DynamicItem) {
        let target = CommentTarget(item: item)
        guard target.oid > 0 else { return }
        let cModel = CommentModel(oid: target.oid, type: target.type)
        let vc = CommentViewController(model: cModel, linksToSpace: false, onClose: nil)
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }

    @objc private func filterChanged() {
        let idx = filterControl.selectedSegmentIndex
        if DynamicModel.Filter.allCases.indices.contains(idx) {
            model.filter = DynamicModel.Filter.allCases[idx]
        }
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh()
            refreshControl.endRefreshing()
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        if case .up(let mid) = item {
            if let status = LiveStatusCenter.shared.room(for: mid), status.isLive {
                AppRouter.shared.push(.live(roomID: status.roomID))
            } else {
                AppRouter.shared.push(.space(mid: mid))
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let sec = dataSource.sectionIdentifier(for: indexPath.section), sec == .feed else { return }
        let total = dataSource.snapshot().numberOfItems(inSection: .feed)
        let remaining = max(0, total - 1 - indexPath.item)
        if remaining <= 4 {
            model.loadMoreIfNeeded(remainingCount: remaining)
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        var coverURLs: [String] = []
        var avatarURLs: [String] = []
        for ip in indexPaths {
            guard let item = dataSource.itemIdentifier(for: ip) else { continue }
            switch item {
            case .up(let mid):
                if let face = upsByMid[mid]?.face { avatarURLs.append(face) }
            case .dynamic(let id):
                if let dyn = itemsByID[id] {
                    if let face = dyn.modules.author?.face { avatarURLs.append(face) }
                    if let cover = dyn.modules.dynamic?.major?.archive?.cover { coverURLs.append(cover) }
                }
            }
        }
        let scale = max(traitCollection.displayScale, 2.0)
        RemoteImage.prefetch(avatarURLs, size: CGSize(width: 52, height: 52), scale: scale, owner: prefetchOwner)
        RemoteImage.prefetch(coverURLs, size: CGSize(width: 340, height: 192), scale: scale, owner: prefetchOwner)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        var coverURLs: [String] = []
        var avatarURLs: [String] = []
        for ip in indexPaths {
            guard let item = dataSource.itemIdentifier(for: ip) else { continue }
            switch item {
            case .up(let mid):
                if let face = upsByMid[mid]?.face { avatarURLs.append(face) }
            case .dynamic(let id):
                if let dyn = itemsByID[id] {
                    if let face = dyn.modules.author?.face { avatarURLs.append(face) }
                    if let cover = dyn.modules.dynamic?.major?.archive?.cover { coverURLs.append(cover) }
                }
            }
        }
        let scale = max(traitCollection.displayScale, 2.0)
        RemoteImage.cancelPrefetch(avatarURLs, size: CGSize(width: 52, height: 52), scale: scale, owner: prefetchOwner)
        RemoteImage.cancelPrefetch(coverURLs, size: CGSize(width: 340, height: 192), scale: scale, owner: prefetchOwner)
    }
}

/// 关注 UP 主横向头像 Cell
@MainActor
private final class DynamicUpStripCell: UICollectionViewCell {
    static let reuseID = "DynamicUpStripCell"
    private let ringView = UIView()
    private let avatarView = RemoteImageView()
    private let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        ringView.layer.cornerRadius = 28.5
        ringView.layer.borderWidth = 2
        contentView.addSubview(ringView)

        avatarView.layer.cornerRadius = 26
        avatarView.clipsToBounds = true
        contentView.addSubview(avatarView)

        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.textColor = .label
        nameLabel.textAlignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(nameLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancel()
        nameLabel.text = nil
    }

    func configure(up: DynamicUp) {
        avatarView.configure(url: up.face, size: CGSize(width: 52, height: 52))
        nameLabel.text = up.uname
        let isLive = LiveStatusCenter.shared.room(for: up.mid) != nil
        if isLive {
            ringView.layer.borderColor = Theme.uiPink.cgColor
            ringView.isHidden = false
        } else if up.hasUpdate == true {
            ringView.layer.borderColor = Theme.currentUIAccent.cgColor
            ringView.isHidden = false
        } else {
            ringView.isHidden = true
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ringView.frame = CGRect(x: 2.5, y: 0, width: 57, height: 57)
        avatarView.frame = CGRect(x: 5, y: 2.5, width: 52, height: 52)
        nameLabel.frame = CGRect(x: 0, y: 63, width: bounds.width, height: 15)
    }
}

/// 纯 UIKit 动态卡片 Cell（支持文字、视频卡、图片预览、点赞与评论）
@MainActor
private final class DynamicCardCell: UICollectionViewCell {
    static let reuseID = "DynamicCardCell"

    private let stack = UIStackView()
    private let avatarView = RemoteImageView()
    private let nameLabel = UILabel()
    private let timeLabel = UILabel()
    private let bodyTextView = RichTextView()
    private let videoBox = UIView()
    private let videoCover = RemoteImageView()
    private let videoTitleLabel = UILabel()
    private let photoStack = UIStackView()
    private let likeButton = UIButton(type: .system)
    private let commentButton = UIButton(type: .system)

    private var photoViews: [RemoteImageView] = []
    private var authorMid: Int?
    private var videoCard: VideoCard?
    private var imageURLs: [String] = []
    private var onOpenSpace: ((Int) -> Void)?
    private var onOpenVideo: ((VideoCard, UIView) -> Void)?
    private var onOpenImages: (([String], Int) -> Void)?
    private var onComment: (() -> Void)?
    private var onLike: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = Theme.uiCard
        contentView.layer.cornerRadius = 18
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true

        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
        ])

        // 作者行
        let authorRow = UIStackView()
        authorRow.axis = .horizontal
        authorRow.alignment = .center
        authorRow.spacing = 10
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        avatarView.layer.cornerRadius = 18
        avatarView.clipsToBounds = true
        NSLayoutConstraint.activate([
            avatarView.widthAnchor.constraint(equalToConstant: 36),
            avatarView.heightAnchor.constraint(equalToConstant: 36),
        ])
        let authorTextStack = UIStackView(arrangedSubviews: [nameLabel, timeLabel])
        authorTextStack.axis = .vertical
        authorTextStack.spacing = 2
        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        timeLabel.font = .systemFont(ofSize: 11)
        timeLabel.textColor = Theme.uiSecondaryText
        authorRow.addArrangedSubview(avatarView)
        authorRow.addArrangedSubview(authorTextStack)
        authorRow.isUserInteractionEnabled = true
        authorRow.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAuthorTap)))
        stack.addArrangedSubview(authorRow)

        stack.addArrangedSubview(bodyTextView)

        // 视频附件卡
        videoBox.backgroundColor = Theme.uiBackground
        videoBox.layer.cornerRadius = 12
        videoBox.layer.cornerCurve = .continuous
        videoBox.clipsToBounds = true
        videoBox.isUserInteractionEnabled = true
        videoBox.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleVideoTap)))
        videoCover.translatesAutoresizingMaskIntoConstraints = false
        videoTitleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        videoTitleLabel.textColor = .label
        videoTitleLabel.numberOfLines = 2
        videoTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        videoBox.addSubview(videoCover)
        videoBox.addSubview(videoTitleLabel)
        NSLayoutConstraint.activate([
            videoCover.topAnchor.constraint(equalTo: videoBox.topAnchor),
            videoCover.leadingAnchor.constraint(equalTo: videoBox.leadingAnchor),
            videoCover.trailingAnchor.constraint(equalTo: videoBox.trailingAnchor),
            videoCover.heightAnchor.constraint(equalTo: videoCover.widthAnchor, multiplier: 9.0 / 16.0),
            videoTitleLabel.topAnchor.constraint(equalTo: videoCover.bottomAnchor, constant: 8),
            videoTitleLabel.leadingAnchor.constraint(equalTo: videoBox.leadingAnchor, constant: 10),
            videoTitleLabel.trailingAnchor.constraint(equalTo: videoBox.trailingAnchor, constant: -10),
            videoTitleLabel.bottomAnchor.constraint(equalTo: videoBox.bottomAnchor, constant: -10),
        ])
        stack.addArrangedSubview(videoBox)

        // 图片行（最多展示前 3 张缩略图，点开看全部）
        photoStack.axis = .horizontal
        photoStack.distribution = .fillEqually
        photoStack.spacing = 6
        photoStack.translatesAutoresizingMaskIntoConstraints = false
        photoStack.heightAnchor.constraint(equalToConstant: 108).isActive = true
        for i in 0..<3 {
            let iv = RemoteImageView()
            iv.layer.cornerRadius = 10
            iv.layer.cornerCurve = .continuous
            iv.clipsToBounds = true
            iv.isUserInteractionEnabled = true
            iv.tag = i
            iv.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handlePhotoTap(_:))))
            photoViews.append(iv)
            photoStack.addArrangedSubview(iv)
        }
        stack.addArrangedSubview(photoStack)

        // 底部互动栏
        let footerRow = UIStackView(arrangedSubviews: [likeButton, commentButton, UIView()])
        footerRow.axis = .horizontal
        footerRow.spacing = 18
        for btn in [likeButton, commentButton] {
            var cfg = UIButton.Configuration.plain()
            cfg.imagePadding = 4
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
            btn.configuration = cfg
        }
        likeButton.addTarget(self, action: #selector(handleLike), for: .touchUpInside)
        commentButton.addTarget(self, action: #selector(handleComment), for: .touchUpInside)
        stack.addArrangedSubview(footerRow)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancel()
        videoCover.cancel()
        for iv in photoViews { iv.cancel() }
        bodyTextView.reset()
        videoCard = nil
        imageURLs = []
    }

    func configure(
        item: DynamicItem,
        model: DynamicModel,
        onOpenSpace: @escaping (Int) -> Void,
        onOpenVideo: @escaping (VideoCard, UIView) -> Void,
        onOpenImages: @escaping ([String], Int) -> Void,
        onComment: @escaping () -> Void,
        onLike: @escaping () -> Void
    ) {
        self.onOpenSpace = onOpenSpace
        self.onOpenVideo = onOpenVideo
        self.onOpenImages = onOpenImages
        self.onComment = onComment
        self.onLike = onLike

        let author = item.modules.author
        authorMid = author?.mid
        avatarView.configure(url: author?.face, size: CGSize(width: 36, height: 36))
        nameLabel.text = author?.name ?? ""
        let action = author?.pubAction ?? ""
        let time = author?.pubTime ?? ""
        timeLabel.text = [time, action].filter { !$0.isEmpty }.joined(separator: " · ")

        let descText = item.modules.dynamic?.desc?.text
            ?? item.modules.dynamic?.major?.opus?.summary?.text
            ?? ""
        if !descText.isEmpty {
            bodyTextView.isHidden = false
            bodyTextView.configure(message: descText, emotes: [:], fontSize: 15)
        } else {
            bodyTextView.isHidden = true
            bodyTextView.reset()
        }

        if let archive = item.modules.dynamic?.major?.archive {
            let aid = Int(archive.aid ?? "") ?? 0
            let card = VideoCard(
                id: aid,
                bvid: archive.bvid,
                cid: nil,
                title: archive.title,
                pic: archive.cover,
                duration: 0,
                owner: author.map { Owner(mid: $0.mid, name: $0.name, face: $0.face) },
                stat: nil
            )
            videoCard = card
            videoBox.isHidden = false
            videoCover.configure(url: archive.cover, size: CGSize(width: 340, height: 192))
            videoTitleLabel.text = archive.title
        } else {
            videoCard = nil
            videoBox.isHidden = true
            videoCover.cancel()
        }

        let pics: [String] = item.modules.dynamic?.major?.draw?.items.map(\.src)
            ?? item.modules.dynamic?.major?.opus?.pics?.map(\.url)
            ?? []
        imageURLs = pics
        if !pics.isEmpty {
            photoStack.isHidden = false
            for (idx, iv) in photoViews.enumerated() {
                if pics.indices.contains(idx) {
                    iv.isHidden = false
                    iv.configure(url: pics[idx], size: CGSize(width: 120, height: 108))
                } else {
                    iv.isHidden = true
                    iv.cancel()
                }
            }
        } else {
            photoStack.isHidden = true
            for iv in photoViews { iv.cancel() }
        }

        let accent = Theme.currentUIAccent.accentText(for: traitCollection.userInterfaceStyle)
        let liked = model.isLiked(item)
        let likeCount = model.likeCount(item)
        var likeCfg = likeButton.configuration ?? .plain()
        likeCfg.image = UIImage(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13))
        likeCfg.title = likeCount > 0 ? likeCount.biliCount : "赞"
        likeCfg.baseForegroundColor = liked ? accent : Theme.uiSecondaryText
        likeButton.configuration = likeCfg

        let commentCount = item.modules.stat?.comment?.count ?? 0
        var cmtCfg = commentButton.configuration ?? .plain()
        cmtCfg.image = UIImage(systemName: "bubble.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13))
        cmtCfg.title = commentCount > 0 ? commentCount.biliCount : "评论"
        cmtCfg.baseForegroundColor = Theme.uiSecondaryText
        commentButton.configuration = cmtCfg
    }

    @objc private func handleAuthorTap() {
        if let mid = authorMid, mid > 0 { onOpenSpace?(mid) }
    }
    @objc private func handleVideoTap() {
        if let videoCard { onOpenVideo?(videoCard, videoCover) }
    }
    @objc private func handlePhotoTap(_ gesture: UITapGestureRecognizer) {
        guard let tag = gesture.view?.tag, imageURLs.indices.contains(tag) else { return }
        onOpenImages?(imageURLs, tag)
    }
    @objc private func handleLike() { onLike?() }
    @objc private func handleComment() { onComment?() }
}
