import UIKit

// MARK: - 消息中心 (UIKit)

@MainActor
final class MessageCenterViewController: UIViewController {
    private let model = ChatSessionsModel()
    private let prefetchOwner = PrefetchOwnerID()
    private var obsToken: ObservationToken?

    private enum Section: Int { case entries, sessions }
    private enum Item: Hashable {
        case entries
        case session(String)
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let refreshControl = UIRefreshControl()
    private var rowMap: [String: ChatSessionsModel.Row] = [:]

    deinit {
        let owner = prefetchOwner
        Task { await ImagePipeline.shared.cancelAllPrefetches(owner: owner) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = "消息"
        setupCollectionView()
        setupDataSource()
        bindObservation()
        render()
        if AppRouter.shared.session.isLoggedIn {
            Task {
                await model.refresh()
                await MessageBadge.shared.check(loggedIn: true)
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, _ in
            guard let self, let section = self.dataSource.sectionIdentifier(for: sectionIndex) else {
                let i = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(68)))
                let g = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(68)), subitems: [i])
                return NSCollectionLayoutSection(group: g)
            }
            switch section {
            case .entries:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(96)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(96)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
                return sec
            case .sessions:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(72)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(72)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 24, trailing: 16)
                return sec
            }
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.register(NoticeEntriesCell.self, forCellWithReuseIdentifier: NoticeEntriesCell.reuseID)
        collectionView.register(ChatSessionRowCell.self, forCellWithReuseIdentifier: ChatSessionRowCell.reuseID)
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
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self else { return nil }
            switch item {
            case .entries:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: NoticeEntriesCell.reuseID, for: indexPath) as! NoticeEntriesCell
                cell.configure(counts: MessageBadge.shared.counts) { kind in
                    AppRouter.shared.push(.notices(kind))
                }
                return cell
            case .session(let id):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: ChatSessionRowCell.reuseID, for: indexPath) as! ChatSessionRowCell
                if let row = self.rowMap[id] {
                    cell.configure(row: row)
                }
                return cell
            }
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.rows
            _ = MessageBadge.shared.counts
            _ = MessageBadge.shared.chat
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20
        rowMap.removeAll(keepingCapacity: true)
        var seen = Set<String>()
        var ids: [Item] = []
        for r in model.rows where seen.insert(r.id).inserted {
            rowMap[r.id] = r
            ids.append(.session(r.id))
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.entries, .sessions])
        snapshot.appendItems([.entries], toSection: .entries)
        snapshot.appendItems(ids, toSection: .sessions)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    @objc private func handleRefresh() {
        Task {
            await model.refresh()
            await MessageBadge.shared.check(loggedIn: AppRouter.shared.session.isLoggedIn)
            refreshControl.endRefreshing()
        }
    }
}

extension MessageCenterViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard case .session(let id) = dataSource.itemIdentifier(for: indexPath),
              let row = rowMap[id] else { return }
        if row.unread > 0 {
            MessageBadge.shared.readChat(row.unread)
            model.markRead(row)
        }
        AppRouter.shared.push(.chat(row.peer))
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if case .session(let id) = dataSource.itemIdentifier(for: indexPath),
           let last = model.rows.last, id == last.id {
            Task { await model.loadMore(after: last) }
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if case .session(let id) = dataSource.itemIdentifier(for: indexPath), let face = rowMap[id]?.face {
                RemoteImage.prefetch([face], size: CGSize(width: 48, height: 48), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if case .session(let id) = dataSource.itemIdentifier(for: indexPath), let face = rowMap[id]?.face {
                RemoteImage.cancelPrefetch([face], size: CGSize(width: 48, height: 48), scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
            }
        }
    }
}

// MARK: - 通知列表 (UIKit)

@MainActor
final class NoticeListViewController: UIViewController {
    private let model: NoticeListModel
    private var obsToken: ObservationToken?

    private enum Section: Int { case main }
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Int>!
    private let refreshControl = UIRefreshControl()
    private var noticeMap: [Int: Notice] = [:]

    init(kind: NoticeKind) {
        self.model = NoticeListModel(kind: kind)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = model.kind.title
        MessageBadge.shared.clear(model.kind)
        setupCollectionView()
        setupDataSource()
        bindObservation()
        Task { await model.refresh() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    private func setupCollectionView() {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(100)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(100)), subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 10
        section.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 24, trailing: 16)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.register(NoticeItemCell.self, forCellWithReuseIdentifier: NoticeItemCell.reuseID)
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
            guard let self, let notice = self.noticeMap[id] else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: NoticeItemCell.reuseID, for: indexPath) as! NoticeItemCell
            cell.configure(notice: notice)
            return cell
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.items
            _ = VideoStage.shared.showsMini
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        collectionView.contentInset.bottom = VideoStage.shared.showsMini ? 88 : 20
        noticeMap.removeAll(keepingCapacity: true)
        var seen = Set<Int>()
        var ids: [Int] = []
        for n in model.items where seen.insert(n.id).inserted {
            noticeMap[n.id] = n
            ids.append(n.id)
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

extension NoticeListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let notice = noticeMap[id] else { return }
        if let link = notice.link {
            AppRouter.shared.handleAppLink(link)
        } else if let mid = notice.users.first?.mid {
            AppRouter.shared.push(.space(mid: mid))
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if indexPath.item >= max(0, model.items.count - 4), let last = model.items.last {
            Task { await model.loadMore(after: last) }
        }
    }
}

// MARK: - 私信聊天 (UIKit + keyboardLayoutGuide)

@MainActor
final class ChatViewController: UIViewController {
    private let model: ChatModel
    private var obsToken: ObservationToken?
    private var pollTask: Task<Void, Never>?

    private enum Section: Int { case messages, pending }
    private enum Item: Hashable {
        case message(Int)
        case pending(UUID)
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let inputBar = UIVisualEffectView(effect: UIGlassEffect())
    private let inputField = UITextField()
    private let sendButton = UIButton(type: .system)

    private var messageMap: [Int: ChatMessage] = [:]
    private var pendingMap: [UUID: ChatModel.Pending] = [:]
    private var lastCount = 0

    init(peer: ChatPeer) {
        self.model = ChatModel(peer: peer)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground
        title = model.peer.name
        setupCollectionView()
        setupInputBar()
        setupDataSource()
        bindObservation()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        model.isVisible = true
        startPolling()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.isVisible = false
        pollTask?.cancel()
        pollTask = nil
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            await self.model.load()
            await self.model.markRead()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { break }
                await self.model.poll()
            }
        }
    }

    private func setupCollectionView() {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64)), subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 8
        section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 16, trailing: 14)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
        collectionView.backgroundColor = .clear
        collectionView.keyboardDismissMode = .interactive
        collectionView.delegate = self
        collectionView.register(ChatBubbleCell.self, forCellWithReuseIdentifier: ChatBubbleCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
    }

    private func setupInputBar() {
        inputBar.isHidden = model.peer.isSystem
        inputBar.layer.cornerRadius = 22
        inputBar.clipsToBounds = true
        inputBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(inputBar)

        inputField.placeholder = "发消息…"
        inputField.font = .systemFont(ofSize: 15)
        inputField.returnKeyType = .send
        inputField.delegate = self
        inputField.translatesAutoresizingMaskIntoConstraints = false
        inputBar.contentView.addSubview(inputField)

        sendButton.setImage(UIImage(systemName: "arrow.up.circle.fill"), for: .normal)
        sendButton.tintColor = Theme.currentUIAccent
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        inputBar.contentView.addSubview(sendButton)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: model.peer.isSystem ? view.bottomAnchor : inputBar.topAnchor, constant: -8),

            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            inputBar.heightAnchor.constraint(equalToConstant: 44),
            inputBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),

            inputField.leadingAnchor.constraint(equalTo: inputBar.contentView.leadingAnchor, constant: 16),
            inputField.centerYAnchor.constraint(equalTo: inputBar.contentView.centerYAnchor),
            inputField.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),

            sendButton.trailingAnchor.constraint(equalTo: inputBar.contentView.trailingAnchor, constant: -6),
            sendButton.centerYAnchor.constraint(equalTo: inputBar.contentView.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 32),
            sendButton.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self else { return nil }
            let cell = cv.dequeueReusableCell(withReuseIdentifier: ChatBubbleCell.reuseID, for: indexPath) as! ChatBubbleCell
            let selfUID = AppRouter.shared.session.mid ?? 0
            switch item {
            case .message(let seq):
                if let msg = self.messageMap[seq] {
                    let isMe = msg.senderUID == selfUID
                    let text = msg.isRecalled ? "撤回了一条消息" : msg.preview
                    cell.configure(text: text, isMe: isMe, isSystemNote: msg.isRecalled, avatarURL: isMe ? nil : self.model.peer.face)
                }
            case .pending(let uuid):
                if let p = self.pendingMap[uuid] {
                    cell.configure(text: p.failed ? "\(p.text)（发送失败）" : p.text, isMe: true, isSystemNote: false, avatarURL: nil)
                }
            }
            return cell
        }
    }

    private func bindObservation() {
        obsToken = ObservationToken(track: { [weak self] in
            guard let self else { return }
            _ = self.model.messages
            _ = self.model.pending
        }, apply: { [weak self] in
            self?.render()
        })
    }

    private func render() {
        messageMap.removeAll(keepingCapacity: true)
        pendingMap.removeAll(keepingCapacity: true)
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.messages, .pending])

        var seenMsg = Set<Int>()
        let msgItems: [Item] = model.messages.compactMap { m in
            guard seenMsg.insert(m.seqno).inserted else { return nil }
            messageMap[m.seqno] = m
            return .message(m.seqno)
        }
        snapshot.appendItems(msgItems, toSection: .messages)

        let pendItems: [Item] = model.pending.map { p in
            pendingMap[p.id] = p
            return .pending(p.id)
        }
        snapshot.appendItems(pendItems, toSection: .pending)

        dataSource.apply(snapshot, animatingDifferences: false)

        let total = msgItems.count + pendItems.count
        if total > lastCount, total > 0 {
            let lastSection = pendItems.isEmpty ? 0 : 1
            let lastRow = (pendItems.isEmpty ? msgItems.count : pendItems.count) - 1
            if lastRow >= 0 {
                collectionView.scrollToItem(at: IndexPath(item: lastRow, section: lastSection), at: .bottom, animated: lastCount > 0)
            }
        }
        lastCount = total
    }

    @objc private func sendTapped() {
        let text = (inputField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let sender = AppRouter.shared.session.mid else { return }
        inputField.text = ""
        Task {
            do { try await model.send(text, from: sender) }
            catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }
}

extension ChatViewController: UITextFieldDelegate, UICollectionViewDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendTapped()
        return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.contentOffset.y < 60, model.hasMore {
            Task { await model.loadOlder() }
        }
    }
}

// MARK: - Message Cells

private final class NoticeEntriesCell: UICollectionViewCell {
    static let reuseID = "NoticeEntriesCell"
    private let stack = UIStackView()
    private var buttons: [NoticeKind: UIButton] = [:]
    private var badges: [NoticeKind: UnreadBadgeView] = [:]
    private var onSelect: ((NoticeKind) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        for kind in NoticeKind.allCases {
            let container = UIView()
            let btn = UIButton(type: .system)
            var config = UIButton.Configuration.filled()
            config.image = UIImage(systemName: kind.icon)
            config.baseForegroundColor = .white
            config.baseBackgroundColor = UIColor(kind.tint)
            config.cornerStyle = .capsule
            btn.configuration = config
            btn.tag = NoticeKind.allCases.firstIndex(of: kind) ?? 0
            btn.addTarget(self, action: #selector(entryTapped(_:)), for: .touchUpInside)
            btn.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(btn)

            let badge = UnreadBadgeView()
            badge.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(badge)

            let label = UILabel()
            label.text = kind.title
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)

            NSLayoutConstraint.activate([
                btn.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
                btn.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                btn.widthAnchor.constraint(equalToConstant: 48),
                btn.heightAnchor.constraint(equalToConstant: 48),

                badge.topAnchor.constraint(equalTo: btn.topAnchor, constant: -4),
                badge.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: 6),

                label.topAnchor.constraint(equalTo: btn.bottomAnchor, constant: 6),
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
            buttons[kind] = btn
            badges[kind] = badge
            stack.addArrangedSubview(container)
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(counts: [NoticeKind: Int], onSelect: @escaping (NoticeKind) -> Void) {
        self.onSelect = onSelect
        for kind in NoticeKind.allCases {
            badges[kind]?.setCount(counts[kind] ?? 0)
        }
    }

    @objc private func entryTapped(_ sender: UIButton) {
        let all = NoticeKind.allCases
        if sender.tag >= 0, sender.tag < all.count {
            onSelect?(all[sender.tag])
        }
    }
}

private final class ChatSessionRowCell: UICollectionViewCell {
    static let reuseID = "ChatSessionRowCell"
    private let avatar = RemoteImageView()
    private let nameLabel = UILabel()
    private let timeLabel = UILabel()
    private let previewLabel = UILabel()
    private let badge = UnreadBadgeView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.layer.cornerRadius = 24
        avatar.clipsToBounds = true
        contentView.addSubview(avatar)

        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        contentView.addSubview(nameLabel)

        timeLabel.font = .systemFont(ofSize: 11)
        timeLabel.textColor = Theme.uiSecondaryText
        timeLabel.textAlignment = .right
        contentView.addSubview(timeLabel)

        previewLabel.font = .systemFont(ofSize: 13)
        previewLabel.textColor = Theme.uiSecondaryText
        contentView.addSubview(previewLabel)

        contentView.addSubview(badge)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatar.cancel()
    }

    func configure(row: ChatSessionsModel.Row) {
        avatar.configure(url: row.face, size: CGSize(width: 48, height: 48))
        nameLabel.text = row.name
        timeLabel.text = row.session.date?.messageTime ?? ""
        previewLabel.text = row.session.lastMsg?.preview ?? ""
        badge.setCount(row.unread)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        avatar.frame = CGRect(x: 0, y: 12, width: 48, height: 48)
        let tx: CGFloat = 60
        let timeW: CGFloat = 68
        timeLabel.frame = CGRect(x: w - timeW, y: 14, width: timeW, height: 16)
        nameLabel.frame = CGRect(x: tx, y: 12, width: max(0, w - tx - timeW - 8), height: 20)
        let badgeSize = badge.intrinsicContentSize
        badge.frame = CGRect(x: w - badgeSize.width, y: 38, width: badgeSize.width, height: badgeSize.height)
        previewLabel.frame = CGRect(x: tx, y: 38, width: max(0, w - tx - badgeSize.width - 8), height: 18)
    }
}

private final class NoticeItemCell: UICollectionViewCell {
    static let reuseID = "NoticeItemCell"
    private let card = UIView()
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let quoteLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = Theme.uiCard
        card.layer.cornerRadius = 12
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.numberOfLines = 2
        bodyLabel.font = .systemFont(ofSize: 14)
        bodyLabel.numberOfLines = 4
        quoteLabel.font = .systemFont(ofSize: 12)
        quoteLabel.textColor = Theme.uiSecondaryText
        quoteLabel.numberOfLines = 2

        let stack = UIStackView(arrangedSubviews: [titleLabel, bodyLabel, quoteLabel])
        stack.axis = .vertical
        stack.spacing = 6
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
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(notice: Notice) {
        let names = notice.users.prefix(2).map(\.nickname).joined(separator: "、")
        titleLabel.text = notice.title ?? "\(names) \(notice.action)"
        bodyLabel.text = notice.content
        bodyLabel.isHidden = notice.content == nil
        quoteLabel.text = notice.quote
        quoteLabel.isHidden = notice.quote == nil
    }
}

private final class ChatBubbleCell: UICollectionViewCell {
    static let reuseID = "ChatBubbleCell"
    private let avatar = RemoteImageView()
    private let bubble = UIView()
    private let label = UILabel()
    private var leadingC: NSLayoutConstraint!
    private var trailingC: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.layer.cornerRadius = 16
        avatar.clipsToBounds = true
        avatar.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(avatar)

        bubble.layer.cornerRadius = 16
        bubble.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bubble)

        label.font = .systemFont(ofSize: 15)
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(label)

        leadingC = bubble.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 8)
        trailingC = bubble.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)

        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            avatar.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            avatar.widthAnchor.constraint(equalToConstant: 32),
            avatar.heightAnchor.constraint(equalToConstant: 32),

            bubble.topAnchor.constraint(equalTo: contentView.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.72),

            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -12),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatar.cancel()
    }

    func configure(text: String, isMe: Bool, isSystemNote: Bool, avatarURL: String?) {
        label.text = text
        if isSystemNote {
            avatar.isHidden = true
            bubble.backgroundColor = .clear
            label.textColor = Theme.uiSecondaryText
            label.font = .systemFont(ofSize: 12)
            leadingC.isActive = true
            trailingC.isActive = false
            return
        }
        label.font = .systemFont(ofSize: 15)
        avatar.isHidden = isMe
        if !isMe { avatar.configure(url: avatarURL, size: CGSize(width: 32, height: 32)) }
        bubble.backgroundColor = isMe ? Theme.currentUIAccent : Theme.uiCard
        label.textColor = isMe ? .white : .label
        leadingC.isActive = !isMe
        trailingC.isActive = isMe
    }
}
