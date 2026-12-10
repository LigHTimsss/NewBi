import UIKit

/// 纯 UIKit 评论区控制器（UICollectionView + TextKit 2 RichTextView + keyboardLayoutGuide 输入条 + 楼中楼）
@MainActor
final class CommentViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private enum Section: Int { case main }
    private struct Item: Hashable {
        let rpid: Int
        let isTop: Bool
    }

    private(set) var model: CommentModel
    let linksToSpace: Bool
    var onClose: (() -> Void)?

    private var prefetchOwner = PrefetchOwnerID()
    private let headerBar = UIView()
    private let titleLabel = UILabel()
    private let sortButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let refreshControl = UIRefreshControl()

    private let composerBar = UIView()
    private let composerField = UITextField()
    private let sendButton = UIButton(type: .system)
    private var replyTarget: Reply?

    private var repliesByID: [Int: Reply] = [:]
    private var observer: ObservationToken?

    init(model: CommentModel, linksToSpace: Bool = true, onClose: (() -> Void)? = nil) {
        self.model = model
        self.linksToSpace = linksToSpace
        self.onClose = onClose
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

        setupHeader()
        setupCollectionView()
        setupComposer()

        bindModelObservation()
        model.loadIfNeeded()
        syncUI()
    }

    /// 当详情页从 BV 路由（初始 oid = 0）解析出真实 aid 并替换 CommentModel 实例时，重新绑定观测与列表数据
    func rebind(model newModel: CommentModel) {
        guard newModel !== model else { return }
        let oldOwner = prefetchOwner
        prefetchOwner = PrefetchOwnerID()
        Task { await ImagePipeline.shared.cancelAllPrefetches(owner: oldOwner) }
        observer?.invalidate()
        self.model = newModel
        replyTarget = nil
        composerField.placeholder = "发一条友善的评论…"
        repliesByID.removeAll(keepingCapacity: true)
        guard isViewLoaded else { return }
        bindModelObservation()
        newModel.loadIfNeeded()
        syncUI()
    }

    private func bindModelObservation() {
        observer?.invalidate()
        observer = ObservationToken { [weak self] in
            guard let model = self?.model else { return }
            _ = model.top.count
            _ = model.replies.count
            _ = model.total
            _ = model.sort
            _ = model.isLoading
            _ = model.isEnd
            _ = model.error
            _ = model.likeOverrides
        } apply: { [weak self] in
            self?.syncUI()
        }
    }

    private func setupHeader() {
        headerBar.backgroundColor = Theme.uiBackground
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerBar)

        titleLabel.font = .serif(17, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(titleLabel)

        var sortCfg = UIButton.Configuration.filled()
        sortCfg.baseBackgroundColor = Theme.uiSelection
        sortCfg.baseForegroundColor = Theme.uiSecondaryText
        sortCfg.cornerStyle = .capsule
        sortCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        sortCfg.image = UIImage(systemName: "arrow.up.arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        sortCfg.imagePadding = 4
        sortButton.configuration = sortCfg
        sortButton.translatesAutoresizingMaskIntoConstraints = false
        sortButton.addTarget(self, action: #selector(toggleSort), for: .touchUpInside)
        headerBar.addSubview(sortButton)

        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
        closeButton.tintColor = Theme.uiSecondaryText
        closeButton.backgroundColor = Theme.uiSelection
        closeButton.layer.cornerRadius = 15
        closeButton.isHidden = (onClose == nil)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        headerBar.addSubview(closeButton)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 46),

            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -16),
            closeButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 30),
            closeButton.heightAnchor.constraint(equalToConstant: 30),

            sortButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            sortButton.trailingAnchor.constraint(equalTo: onClose == nil ? headerBar.trailingAnchor : closeButton.leadingAnchor, constant: onClose == nil ? -16 : -8),
        ])
    }

    private func setupCollectionView() {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(110)))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(110)), subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        let footer = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(60)),
            elementKind: UICollectionView.elementKindSectionFooter,
            alignment: .bottom
        )
        section.boundarySupplementaryItems = [footer]
        let layout = UICollectionViewCompositionalLayout(section: section)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = Theme.uiBackground
        collectionView.keyboardDismissMode = .interactive
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(CommentCell.self, forCellWithReuseIdentifier: CommentCell.reuseID)
        collectionView.register(
            FeedFooterReusableView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
            withReuseIdentifier: FeedFooterReusableView.reuseID
        )

        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.refreshControl = refreshControl
        view.addSubview(collectionView)

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self,
                  let cell = cv.dequeueReusableCell(withReuseIdentifier: CommentCell.reuseID, for: indexPath) as? CommentCell else {
                return UICollectionViewCell()
            }
            if let reply = self.repliesByID[item.rpid] {
                cell.configure(
                    reply: reply,
                    model: self.model,
                    isTop: item.isTop,
                    linksToSpace: self.linksToSpace,
                    onLike: { [weak self] in self?.toggleLike(reply) },
                    onReply: { [weak self] in self?.beginReply(to: reply) },
                    onOpenThread: { [weak self] in self?.openThread(root: reply) },
                    onOpenImages: { [weak self] urls, idx in ImageViewerController.present(from: self, urls: urls, index: idx) }
                )
            }
            return cell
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

    private func setupComposer() {
        composerBar.backgroundColor = Theme.uiBackground
        composerBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(composerBar)

        let topLine = UIView()
        topLine.backgroundColor = Theme.uiSeparator
        topLine.translatesAutoresizingMaskIntoConstraints = false
        composerBar.addSubview(topLine)

        composerField.placeholder = "发一条友善的评论"
        composerField.font = .systemFont(ofSize: 14)
        composerField.backgroundColor = Theme.uiCard
        composerField.layer.cornerRadius = 18
        composerField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        composerField.leftViewMode = .always
        composerField.returnKeyType = .send
        composerField.translatesAutoresizingMaskIntoConstraints = false
        composerField.addTarget(self, action: #selector(handleSend), for: .editingDidEndOnExit)
        composerBar.addSubview(composerField)

        var sendCfg = UIButton.Configuration.filled()
        sendCfg.title = "发送"
        sendCfg.cornerStyle = .capsule
        sendCfg.baseBackgroundColor = Theme.currentUIAccent.accentFill
        sendCfg.baseForegroundColor = .white
        sendCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        sendButton.configuration = sendCfg
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.addTarget(self, action: #selector(handleSend), for: .touchUpInside)
        composerBar.addSubview(sendButton)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: composerBar.topAnchor),

            composerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composerBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            composerBar.heightAnchor.constraint(equalToConstant: 52),

            topLine.topAnchor.constraint(equalTo: composerBar.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 0.5),

            composerField.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 12),
            composerField.centerYAnchor.constraint(equalTo: composerBar.centerYAnchor),
            composerField.heightAnchor.constraint(equalToConstant: 36),

            sendButton.leadingAnchor.constraint(equalTo: composerField.trailingAnchor, constant: 8),
            sendButton.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -12),
            sendButton.centerYAnchor.constraint(equalTo: composerBar.centerYAnchor),
        ])
    }

    private func syncUI() {
        let countText = model.total.map { " \($0.biliCount)" } ?? ""
        titleLabel.text = "评论\(countText)"
        var cfg = sortButton.configuration
        cfg?.title = model.sort.title
        sortButton.configuration = cfg

        var map: [Int: Reply] = [:]
        var items: [Item] = []
        var seen = Set<Int>()
        for r in model.top where seen.insert(r.id).inserted {
            map[r.id] = r
            items.append(Item(rpid: r.id, isTop: true))
        }
        for r in model.replies where seen.insert(r.id).inserted {
            map[r.id] = r
            items.append(Item(rpid: r.id, isTop: false))
        }
        repliesByID = map

        // 后台预热新到评论的富文本模板
        let preheatPayload = (model.top + model.replies).prefix(40).map { r -> (String, [String: String], RichText.Links) in
            var links = r.content.links
            links.timestamps = model.type == 1
            if !linksToSpace { links.mentions = [:] }
            return (r.content.message, r.content.emoteURLs, links)
        }
        RichTextEngine.preheatTemplates(preheatPayload)

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.main])
        snapshot.appendItems(items, toSection: .main)
        dataSource.apply(snapshot, animatingDifferences: false)

        if let footer = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionFooter,
            at: IndexPath(item: 0, section: 0)
        ) as? FeedFooterReusableView {
            configureFooter(footer)
        }
    }

    private func configureFooter(_ footer: FeedFooterReusableView) {
        if model.isLoading {
            footer.configure(.loading)
        } else if let error = model.error, model.replies.isEmpty {
            footer.configure(.error(error)) { [weak self] in
                Task { await self?.model.reload() }
            }
        } else if model.replies.isEmpty, model.top.isEmpty {
            footer.configure(.end("还没有评论，来抢沙发吧"))
        } else if model.isEnd {
            footer.configure(.end("没有更多评论了"))
        } else {
            footer.configure(.hidden)
        }
    }

    private func toggleLike(_ reply: Reply) {
        Task {
            do {
                try await model.toggleLike(reply)
                // 就地 reconfigure 单个评论，不整表重刷
                let isTop = model.top.contains(where: { $0.id == reply.id })
                let targetItem = Item(rpid: reply.id, isTop: isTop)
                var snap = dataSource.snapshot()
                if snap.itemIdentifiers.contains(targetItem) {
                    snap.reconfigureItems([targetItem])
                    await dataSource.apply(snap, animatingDifferences: false)
                }
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func beginReply(to reply: Reply) {
        replyTarget = reply
        composerField.placeholder = "回复 @\(reply.member.uname)："
        composerField.becomeFirstResponder()
    }

    private func openThread(root: Reply) {
        composerField.resignFirstResponder()
        let vc = ReplyThreadViewController(commentModel: model, root: root, linksToSpace: linksToSpace)
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }

    @objc private func toggleSort() { model.toggleSort() }
    @objc private func handleClose() { onClose?() }
    @objc private func handleRefresh() {
        Task {
            await model.reload()
            refreshControl.endRefreshing()
        }
    }

    @objc private func handleSend() {
        let text = composerField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, !model.isSending else { return }
        let target = replyTarget
        sendButton.isEnabled = false
        Task {
            defer { sendButton.isEnabled = true }
            do {
                try await model.send(text, root: target)
                if composerField.text?.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                    composerField.text = nil
                    replyTarget = nil
                    composerField.placeholder = "发一条友善的评论"
                    composerField.resignFirstResponder()
                }
                ToastCenter.shared.show(target == nil ? "评论成功" : "回复成功")
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        let total = dataSource.snapshot().numberOfItems(inSection: .main)
        let remaining = max(0, total - 1 - indexPath.item)
        if remaining <= 4 {
            model.loadMoreIfNeeded(remainingCount: remaining)
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { ip -> String? in
            guard let item = dataSource.itemIdentifier(for: ip) else { return nil }
            return repliesByID[item.rpid]?.member.avatar
        }
        RemoteImage.prefetch(urls, size: CGSize(width: 34, height: 34), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { ip -> String? in
            guard let item = dataSource.itemIdentifier(for: ip) else { return nil }
            return repliesByID[item.rpid]?.member.avatar
        }
        RemoteImage.cancelPrefetch(urls, size: CGSize(width: 34, height: 34), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
    }
}

/// 纯 UIKit 单条评论 Cell（TextKit 2 RichTextView + 附件隔离）
@MainActor
final class CommentCell: UICollectionViewCell {
    static let reuseID = "CommentCell"

    private let avatarView = RemoteImageView()
    private let nameLabel = UILabel()
    private let badgeLabel = UILabel()
    private let richTextView = RichTextView()
    private let metaLabel = UILabel()
    private let likeButton = UIButton(type: .system)
    private let replyButton = UIButton(type: .system)
    private let threadButton = UIButton(type: .system)
    private let separator = UIView()
    private let stack = UIStackView()

    private var onLike: (() -> Void)?
    private var onReply: (() -> Void)?
    private var onOpenThread: (() -> Void)?
    private var authorMid: Int?
    private var linksToSpace = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear

        avatarView.translatesAutoresizingMaskIntoConstraints = false
        avatarView.layer.cornerRadius = 17
        avatarView.clipsToBounds = true
        avatarView.isUserInteractionEnabled = true
        avatarView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap)))
        contentView.addSubview(avatarView)

        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        let nameRow = UIStackView(arrangedSubviews: [nameLabel, badgeLabel, UIView()])
        nameRow.axis = .horizontal
        nameRow.spacing = 6
        nameRow.alignment = .center
        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        badgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textAlignment = .center
        badgeLabel.layer.cornerRadius = 4
        badgeLabel.layer.borderWidth = 1
        stack.addArrangedSubview(nameRow)

        richTextView.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(richTextView)

        let actionRow = UIStackView()
        actionRow.axis = .horizontal
        actionRow.alignment = .center
        actionRow.spacing = 14
        metaLabel.font = .systemFont(ofSize: 12)
        metaLabel.textColor = Theme.uiSecondaryText

        var likeCfg = UIButton.Configuration.plain()
        likeCfg.imagePadding = 4
        likeCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
        likeButton.configuration = likeCfg
        likeButton.addTarget(self, action: #selector(handleLike), for: .touchUpInside)

        replyButton.setImage(UIImage(systemName: "bubble.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)), for: .normal)
        replyButton.tintColor = Theme.uiSecondaryText
        replyButton.addTarget(self, action: #selector(handleReply), for: .touchUpInside)

        actionRow.addArrangedSubview(metaLabel)
        actionRow.addArrangedSubview(UIView())
        actionRow.addArrangedSubview(likeButton)
        actionRow.addArrangedSubview(replyButton)
        stack.addArrangedSubview(actionRow)

        var threadCfg = UIButton.Configuration.filled()
        threadCfg.baseBackgroundColor = Theme.uiCard
        threadCfg.baseForegroundColor = Theme.uiSecondaryText
        threadCfg.cornerStyle = .medium
        threadCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        threadButton.configuration = threadCfg
        threadButton.contentHorizontalAlignment = .leading
        threadButton.addTarget(self, action: #selector(handleThread), for: .touchUpInside)
        stack.addArrangedSubview(threadButton)

        separator.backgroundColor = Theme.uiSeparator
        separator.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(separator)

        NSLayoutConstraint.activate([
            avatarView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            avatarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            avatarView.widthAnchor.constraint(equalToConstant: 34),
            avatarView.heightAnchor.constraint(equalToConstant: 34),

            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),

            separator.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancel()
        richTextView.reset()
        onLike = nil
        onReply = nil
        onOpenThread = nil
        authorMid = nil
    }

    func configure(
        reply: Reply,
        model: CommentModel,
        isTop: Bool,
        linksToSpace: Bool,
        onLike: @escaping () -> Void,
        onReply: @escaping () -> Void,
        onOpenThread: @escaping () -> Void,
        onOpenImages: @escaping ([String], Int) -> Void
    ) {
        self.onLike = onLike
        self.onReply = onReply
        self.onOpenThread = onOpenThread
        self.linksToSpace = linksToSpace
        self.authorMid = reply.member.midValue

        avatarView.configure(url: reply.member.avatar, size: CGSize(width: 34, height: 34))

        let accent = Theme.currentUIAccent.accentText(for: traitCollection.userInterfaceStyle)
        nameLabel.text = reply.member.uname
        nameLabel.textColor = reply.isVIP ? accent : Theme.uiSecondaryText

        if isTop {
            badgeLabel.text = " 置顶 "
            badgeLabel.textColor = accent
            badgeLabel.layer.borderColor = accent.cgColor
            badgeLabel.isHidden = false
        } else if let lv = reply.member.levelInfo?.currentLevel {
            badgeLabel.text = " LV\(lv) "
            let c = lv >= 6 ? accent : Theme.uiSecondaryText
            badgeLabel.textColor = c
            badgeLabel.layer.borderColor = c.cgColor
            badgeLabel.isHidden = false
        } else {
            badgeLabel.isHidden = true
        }

        var links = reply.content.links
        links.timestamps = model.type == 1
        if !linksToSpace { links.mentions = [:] }
        richTextView.configure(message: reply.content.message, emotes: reply.content.emoteURLs, links: links, fontSize: 15)

        metaLabel.text = reply.metaText

        let liked = model.isLiked(reply)
        let count = model.likeCount(reply)
        var likeCfg = likeButton.configuration ?? .plain()
        likeCfg.image = UIImage(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13))
        likeCfg.title = count > 0 ? count.biliCount : nil
        likeCfg.baseForegroundColor = liked ? accent : Theme.uiSecondaryText
        likeButton.configuration = likeCfg

        if reply.rcount > 0 {
            var cfg = threadButton.configuration ?? .filled()
            cfg.title = "共 \(reply.rcount.biliCount) 条回复 ›"
            threadButton.configuration = cfg
            threadButton.isHidden = false
        } else {
            threadButton.isHidden = true
        }
    }

    @objc private func handleAvatarTap() {
        guard linksToSpace, let mid = authorMid, mid > 0 else { return }
        AppRouter.shared.push(.space(mid: mid))
    }

    @objc private func handleLike() { onLike?() }
    @objc private func handleReply() { onReply?() }
    @objc private func handleThread() { onOpenThread?() }
}

/// 纯 UIKit 楼中楼回复详情页（含完整回复指定人与底部键盘输入栏）
@MainActor
final class ReplyThreadViewController: UIViewController, UICollectionViewDelegate, UITextFieldDelegate {
    private enum Section: Int { case root, sub }
    private let commentModel: CommentModel
    private let threadModel: ReplyThreadModel
    private let linksToSpace: Bool

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Int>!
    private var repliesByID: [Int: Reply] = [:]
    private var observer: ObservationToken?

    private let composerBar = UIView()
    private let composerField = UITextField()
    private let sendButton = UIButton(type: .system)
    private var replyTarget: Reply?

    init(commentModel: CommentModel, root: Reply, linksToSpace: Bool) {
        self.commentModel = commentModel
        self.threadModel = ReplyThreadModel(oid: commentModel.oid, type: commentModel.type, root: root)
        self.linksToSpace = linksToSpace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground

        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(100)))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(100)), subitems: [item])
        let layout = UICollectionViewCompositionalLayout(section: NSCollectionLayoutSection(group: group))

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = Theme.uiBackground
        collectionView.keyboardDismissMode = .interactive
        collectionView.delegate = self
        collectionView.register(CommentCell.self, forCellWithReuseIdentifier: CommentCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        setupThreadComposer()

        dataSource = UICollectionViewDiffableDataSource<Section, Int>(collectionView: collectionView) { [weak self] cv, indexPath, rpid in
            guard let self,
                  let cell = cv.dequeueReusableCell(withReuseIdentifier: CommentCell.reuseID, for: indexPath) as? CommentCell,
                  let reply = self.repliesByID[rpid] else {
                return UICollectionViewCell()
            }
            cell.configure(
                reply: reply,
                model: self.commentModel,
                isTop: false,
                linksToSpace: self.linksToSpace,
                onLike: { [weak self] in
                    guard let self else { return }
                    Task {
                        try? await self.commentModel.toggleLike(reply)
                        var snap = self.dataSource.snapshot()
                        if snap.itemIdentifiers.contains(rpid) {
                            snap.reconfigureItems([rpid])
                            await self.dataSource.apply(snap, animatingDifferences: false)
                        }
                    }
                },
                onReply: { [weak self] in
                    guard let self else { return }
                    self.replyTarget = reply
                    self.composerField.placeholder = "回复 @\(reply.member.uname)"
                    self.composerField.becomeFirstResponder()
                },
                onOpenThread: {},
                onOpenImages: { [weak self] urls, idx in ImageViewerController.present(from: self, urls: urls, index: idx) }
            )
            return cell
        }

        observer = ObservationToken { [weak self] in
            guard let self else { return }
            _ = self.threadModel.replies.count
            _ = self.threadModel.isLoading
        } apply: { [weak self] in
            self?.syncSnapshot()
        }

        syncSnapshot()
        Task { await threadModel.loadMore() }
    }

    private func setupThreadComposer() {
        composerBar.backgroundColor = Theme.uiBackground
        composerBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(composerBar)

        let topLine = UIView()
        topLine.backgroundColor = Theme.uiSeparator
        topLine.translatesAutoresizingMaskIntoConstraints = false
        composerBar.addSubview(topLine)

        composerField.placeholder = "回复 @\(threadModel.root.member.uname)"
        composerField.font = .systemFont(ofSize: 14)
        composerField.backgroundColor = Theme.uiSelection
        composerField.layer.cornerRadius = 18
        composerField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        composerField.leftViewMode = .always
        composerField.returnKeyType = .send
        composerField.delegate = self
        composerField.translatesAutoresizingMaskIntoConstraints = false
        composerBar.addSubview(composerField)

        sendButton.setTitle("发送", for: .normal)
        sendButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        sendButton.setTitleColor(Theme.currentUIAccent, for: .normal)
        sendButton.addTarget(self, action: #selector(sendThreadReply), for: .touchUpInside)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        composerBar.addSubview(sendButton)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: composerBar.topAnchor),

            composerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composerBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            composerBar.heightAnchor.constraint(equalToConstant: 52),

            topLine.topAnchor.constraint(equalTo: composerBar.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 0.5),

            composerField.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 14),
            composerField.centerYAnchor.constraint(equalTo: composerBar.centerYAnchor),
            composerField.heightAnchor.constraint(equalToConstant: 36),
            composerField.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),

            sendButton.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -14),
            sendButton.centerYAnchor.constraint(equalTo: composerBar.centerYAnchor),
            sendButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
        ])
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendThreadReply()
        return true
    }

    @objc private func sendThreadReply() {
        let text = (composerField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !commentModel.isSending else { return }
        let target = replyTarget
        let root = threadModel.root
        sendButton.isEnabled = false
        Task {
            defer { sendButton.isEnabled = true }
            do {
                if let sent = try await commentModel.send(text, root: root, parent: target ?? root) {
                    threadModel.append(sent)
                }
                if composerField.text?.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                    composerField.text = nil
                    replyTarget = nil
                    composerField.placeholder = "回复 @\(root.member.uname)"
                    composerField.resignFirstResponder()
                }
                ToastCenter.shared.show("回复成功")
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func syncSnapshot() {
        var map: [Int: Reply] = [threadModel.root.id: threadModel.root]
        var subIDs: [Int] = []
        var seen: Set<Int> = [threadModel.root.id]
        for r in threadModel.replies where seen.insert(r.id).inserted {
            map[r.id] = r
            subIDs.append(r.id)
        }
        repliesByID = map

        var snap = NSDiffableDataSourceSnapshot<Section, Int>()
        snap.appendSections([.root, .sub])
        snap.appendItems([threadModel.root.id], toSection: .root)
        snap.appendItems(subIDs, toSection: .sub)
        dataSource.apply(snap, animatingDifferences: false)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard indexPath.section == Section.sub.rawValue else { return }
        let count = dataSource.snapshot().numberOfItems(inSection: .sub)
        if count - 1 - indexPath.item <= 4 {
            Task { await threadModel.loadMore() }
        }
    }
}
