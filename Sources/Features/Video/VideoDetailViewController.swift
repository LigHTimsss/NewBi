import UIKit
import SwiftUI

/// 纯 UIKit 视频详情页：
/// - 顶部 16:9 `PlayerHostView`（展开态独占播放器画面，下滑收起舞台）
/// - 下方原生 `UISegmentedControl`（简介 / 评论）+ 横向分页容器
/// - 简介页使用 `UICollectionView` 承载 UP 主栏、标题/简介、一键三连操作条、分 P 横向选择、相关推荐
/// - 评论页直接嵌入纯 UIKit `CommentViewController`
@MainActor
final class VideoDetailViewController: UIViewController {
    let model: VideoDetailModel

    private let playerContainer = UIView()
    private let playerHost = PlayerHostView()
    private let posterView = RemoteImageView()
    private let playerOverlay = UIView()
    private let topGradient = CAGradientLayer()
    private let bottomGradient = CAGradientLayer()
    private let backButton = GlassCircleUIButton(systemImage: "chevron.left", accessibilityLabel: "返回", diameter: 36)
    private let moreButton = GlassCircleUIButton(systemImage: "ellipsis", accessibilityLabel: "更多", diameter: 36)
    private let playButton = UIButton(type: .system)
    private let timeLabel = UILabel()
    private let slider = UISlider()
    private let fullscreenButton = UIButton(type: .system)

    private let upNextBanner = UIVisualEffectView(effect: UIGlassEffect())
    private let upNextTitleLabel = UILabel()
    private let upNextPlayButton = UIButton(type: .system)
    private let upNextCancelButton = UIButton(type: .system)

    private let tabBarContainer = UIView()
    private let segmentedControl = UISegmentedControl(items: ["简介", "评论"])
    private let tabSeparator = UIView()
    private let pageScrollView = UIScrollView()

    private let infoVC: VideoInfoCollectionViewController
    private var commentVC: CommentViewController

    private var controlsVisible = true
    private var isScrubbing = false
    private var boundCommentModelID: ObjectIdentifier
    private var upNextTask: Task<Void, Never>?
    private var observer: ObservationToken?

    init(model: VideoDetailModel) {
        self.model = model
        self.infoVC = VideoInfoCollectionViewController(model: model)
        self.commentVC = CommentViewController(model: model.comments, linksToSpace: true)
        self.boundCommentModelID = ObjectIdentifier(model.comments)
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        upNextTask?.cancel()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.uiBackground

        // 1. 顶部播放区
        playerContainer.backgroundColor = .black
        playerContainer.clipsToBounds = true
        view.addSubview(playerContainer)

        playerContainer.addSubview(playerHost)
        posterView.configure(url: model.card.pic, size: VideoPoster.size, fill: true, placeholderColor: .black)
        playerContainer.addSubview(posterView)
        playerContainer.addSubview(playerOverlay)

        topGradient.colors = [UIColor.black.withAlphaComponent(0.55).cgColor, UIColor.clear.cgColor]
        playerOverlay.layer.addSublayer(topGradient)
        bottomGradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.65).cgColor]
        playerOverlay.layer.addSublayer(bottomGradient)

        backButton.onTap = { VideoStage.shared.back() }
        playerOverlay.addSubview(backButton)

        moreButton.onTap = { [weak self] in self?.presentMoreMenu() }
        playerOverlay.addSubview(moreButton)

        playButton.tintColor = .white
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        playerOverlay.addSubview(playButton)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        timeLabel.textColor = .white
        playerOverlay.addSubview(timeLabel)

        slider.minimumTrackTintColor = Theme.currentUIAccent
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.32)
        slider.addTarget(self, action: #selector(sliderDown), for: .touchDown)
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        playerOverlay.addSubview(slider)

        let fsCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        fullscreenButton.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: fsCfg), for: .normal)
        fullscreenButton.tintColor = .white
        fullscreenButton.accessibilityLabel = "全屏播放"
        fullscreenButton.addTarget(self, action: #selector(enterFullscreen), for: .touchUpInside)
        playerOverlay.addSubview(fullscreenButton)

        let tap = UITapGestureRecognizer(target: self, action: #selector(togglePlayerOverlay))
        playerContainer.addGestureRecognizer(tap)

        let downPan = UIPanGestureRecognizer(target: self, action: #selector(handlePlayerDownPan(_:)))
        playerContainer.addGestureRecognizer(downPan)

        upNextBanner.layer.cornerRadius = 16
        upNextBanner.clipsToBounds = true
        upNextBanner.isHidden = true
        playerContainer.addSubview(upNextBanner)

        upNextTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        upNextTitleLabel.textColor = .white
        upNextTitleLabel.lineBreakMode = .byTruncatingTail
        upNextBanner.contentView.addSubview(upNextTitleLabel)

        var playNowCfg = UIButton.Configuration.filled()
        playNowCfg.title = "立即播放"
        playNowCfg.cornerStyle = .capsule
        playNowCfg.baseBackgroundColor = Theme.currentUIAccent
        playNowCfg.baseForegroundColor = .white
        playNowCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        playNowCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        upNextPlayButton.configuration = playNowCfg
        upNextPlayButton.addTarget(self, action: #selector(playUpNextNow), for: .touchUpInside)
        upNextBanner.contentView.addSubview(upNextPlayButton)

        upNextCancelButton.setTitle("取消", for: .normal)
        upNextCancelButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        upNextCancelButton.setTitleColor(.white.withAlphaComponent(0.9), for: .normal)
        upNextCancelButton.addTarget(self, action: #selector(cancelUpNext), for: .touchUpInside)
        upNextBanner.contentView.addSubview(upNextCancelButton)

        // 2. 分段条（简介 / 评论）
        tabBarContainer.backgroundColor = Theme.uiBackground
        view.addSubview(tabBarContainer)

        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.selectedSegmentTintColor = Theme.currentUIAccent.withAlphaComponent(0.2)
        segmentedControl.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
        tabBarContainer.addSubview(segmentedControl)

        tabSeparator.backgroundColor = Theme.uiSeparator
        tabBarContainer.addSubview(tabSeparator)

        // 3. 横向分页容器
        pageScrollView.isPagingEnabled = true
        pageScrollView.showsHorizontalScrollIndicator = false
        pageScrollView.bounces = false
        pageScrollView.delegate = self
        view.addSubview(pageScrollView)

        addChild(infoVC)
        pageScrollView.addSubview(infoVC.view)
        infoVC.didMove(toParent: self)

        addChild(commentVC)
        pageScrollView.addSubview(commentVC.view)
        commentVC.didMove(toParent: self)

        configureQueue()

        observer = ObservationToken { [weak self] in
            guard let model = self?.model else { return }
            let p = model.player
            _ = p.isPlaying
            _ = p.hasFrame
            _ = p.currentTime
            _ = p.duration
            let comments = model.comments
            _ = comments.total
            _ = model.upNext?.bvid
        } apply: { [weak self] in
            self?.refreshPlayerUI()
        }
        refreshPlayerUI()
    }

    /// 接入队列连播：当前视频播完后若有下一项，弹出可交互的「即将播放 / 立即播放 / 取消」条，3 秒后自动切换
    private func configureQueue() {
        let bvid = model.card.bvid
        model.player.onReplay = { [weak self] in
            self?.cancelUpNext()
        }
        model.player.onEnded = { [weak self] in
            guard let self, let next = PlayQueue.shared.next(after: bvid) else { return }
            self.model.upNext = next
            self.syncUpNextBanner()
            self.upNextTask?.cancel()
            self.upNextTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self,
                      VideoStage.shared.model === self.model,
                      self.model.upNext?.bvid == next.bvid else { return }
                self.model.upNext = nil
                self.syncUpNextBanner()
                VideoStage.shared.advance(to: next)
            }
        }
    }

    private func syncUpNextBanner() {
        if let next = model.upNext {
            upNextTitleLabel.text = "即将播放 · \(next.title)"
            upNextBanner.isHidden = false
            view.setNeedsLayout()
        } else {
            upNextBanner.isHidden = true
        }
    }

    @objc private func playUpNextNow() {
        upNextTask?.cancel()
        upNextTask = nil
        guard let next = model.upNext else { return }
        model.upNext = nil
        syncUpNextBanner()
        VideoStage.shared.advance(to: next)
    }

    @objc private func cancelUpNext() {
        upNextTask?.cancel()
        upNextTask = nil
        model.upNext = nil
        syncUpNextBanner()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        let safeTop = view.safeAreaInsets.top
        let videoH = floor(b.width * 9 / 16)

        playerContainer.frame = CGRect(x: 0, y: safeTop, width: b.width, height: videoH)
        playerHost.frame = playerContainer.bounds
        posterView.frame = playerContainer.bounds
        playerOverlay.frame = playerContainer.bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topGradient.frame = CGRect(x: 0, y: 0, width: b.width, height: 56)
        bottomGradient.frame = CGRect(x: 0, y: videoH - 52, width: b.width, height: 52)
        CATransaction.commit()

        backButton.frame = CGRect(x: 12, y: 10, width: 36, height: 36)
        moreButton.frame = CGRect(x: b.width - 48, y: 10, width: 36, height: 36)

        let barY = videoH - 40
        playButton.frame = CGRect(x: 8, y: barY, width: 36, height: 36)
        fullscreenButton.frame = CGRect(x: b.width - 44, y: barY, width: 36, height: 36)
        timeLabel.frame = CGRect(x: playButton.frame.maxX + 4, y: barY + 10, width: 88, height: 16)
        let sliderX = timeLabel.frame.maxX + 6
        slider.frame = CGRect(x: sliderX, y: barY + 3, width: max(40, fullscreenButton.frame.minX - sliderX - 6), height: 30)

        let bannerW = min(b.width - 24, 420)
        upNextBanner.frame = CGRect(x: (b.width - bannerW) / 2, y: videoH - 54, width: bannerW, height: 42)
        let cancelW: CGFloat = 44
        let playW: CGFloat = 76
        upNextCancelButton.frame = CGRect(x: bannerW - cancelW - 8, y: 7, width: cancelW, height: 28)
        upNextPlayButton.frame = CGRect(x: upNextCancelButton.frame.minX - playW - 4, y: 7, width: playW, height: 28)
        upNextTitleLabel.frame = CGRect(x: 12, y: 11, width: max(40, upNextPlayButton.frame.minX - 20), height: 20)

        let segH: CGFloat = 44
        tabBarContainer.frame = CGRect(x: 0, y: playerContainer.frame.maxY, width: b.width, height: segH)
        segmentedControl.frame = CGRect(x: 16, y: 6, width: min(200, b.width - 32), height: 32)
        tabSeparator.frame = CGRect(x: 0, y: segH - 0.5, width: b.width, height: 0.5)

        let pageY = tabBarContainer.frame.maxY
        let pageH = max(0, b.height - pageY)
        pageScrollView.frame = CGRect(x: 0, y: pageY, width: b.width, height: pageH)
        pageScrollView.contentSize = CGSize(width: b.width * 2, height: pageH)
        infoVC.view.frame = CGRect(x: 0, y: 0, width: b.width, height: pageH)
        commentVC.view.frame = CGRect(x: b.width, y: 0, width: b.width, height: pageH)
    }

    func hostPlayerView(_ videoView: UIView, danmaku: DanmakuEngine, mirrored: Bool) {
        playerHost.attach(danmaku)
        playerHost.setVideo(videoView)
        playerHost.mirrored = mirrored
        posterView.isHidden = model.player.hasFrame
    }

    private func refreshPlayerUI() {
        let p = model.player
        posterView.isHidden = p.hasFrame
        let icon = p.isPlaying ? "pause.fill" : "play.fill"
        let cfg = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        playButton.setImage(UIImage(systemName: icon, withConfiguration: cfg), for: .normal)
        if !isScrubbing {
            slider.minimumValue = 0
            slider.maximumValue = Float(max(p.duration, 1))
            slider.value = Float(min(max(p.currentTime, 0), max(p.duration, 1)))
            timeLabel.text = "\(Int(p.currentTime).durationText) / \(Int(p.duration).durationText)"
        }
        // BV 链接路由初始化时 comments.oid == 0，详情返回后会替换为真实 aid 的 CommentModel，须及时重新绑定
        let currentCommentID = ObjectIdentifier(model.comments)
        if currentCommentID != boundCommentModelID {
            boundCommentModelID = currentCommentID
            commentVC.rebind(model: model.comments)
        }
        syncUpNextBanner()
        if let total = model.comments.total, total > 0 {
            segmentedControl.setTitle("评论 \(total.biliCount)", forSegmentAt: 1)
        } else {
            segmentedControl.setTitle("评论", forSegmentAt: 1)
        }
    }

    @objc private func togglePlayerOverlay() {
        controlsVisible.toggle()
        UIView.animate(withDuration: 0.18) {
            self.playerOverlay.alpha = self.controlsVisible ? 1 : 0
        }
    }

    @objc private func togglePlay() {
        model.player.togglePlay()
    }

    @objc private func enterFullscreen() {
        VideoStage.shared.setFullscreen(.landscape)
    }

    @objc private func sliderDown() { isScrubbing = true }
    @objc private func sliderChanged() {
        timeLabel.text = "\(Int(slider.value).durationText) / \(Int(model.player.duration).durationText)"
    }
    @objc private func sliderUp() {
        isScrubbing = false
        model.player.seek(seconds: Double(slider.value))
    }

    @objc private func segmentChanged() {
        let x = CGFloat(segmentedControl.selectedSegmentIndex) * pageScrollView.bounds.width
        pageScrollView.setContentOffset(CGPoint(x: x, y: 0), animated: true)
    }

    @objc private func handlePlayerDownPan(_ gesture: UIPanGestureRecognizer) {
        let t = gesture.translation(in: view)
        let translation = CGSize(width: t.x, height: t.y)
        switch gesture.state {
        case .began, .changed:
            if t.y > 0 {
                VideoStage.shared.pageDragChanged(translation, kind: .down)
            }
        case .ended:
            let v = gesture.velocity(in: view)
            VideoStage.shared.pageDragEnded(translation, velocity: CGSize(width: v.x, height: v.y), kind: .down)
        case .cancelled, .failed:
            VideoStage.shared.pageDragEnded(.zero, velocity: .zero, kind: .down)
        default:
            break
        }
    }

    private func presentMoreMenu() {
        let alert = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "分享视频", style: .default) { [weak self] _ in
            guard let self else { return }
            ShareCenter.shared.video(bvid: self.model.card.bvid, title: self.model.detail?.title ?? self.model.card.title)
        })
        alert.addAction(UIAlertAction(title: "加入稍后再看", style: .default) { [weak self] _ in
            guard let self else { return }
            Task {
                do {
                    try await WatchLater.add(aid: self.model.detail?.aid ?? self.model.card.id)
                    ToastCenter.shared.show("已添加到稍后再看")
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = alert.popoverPresentationController {
            pop.sourceView = moreButton
            pop.sourceRect = moreButton.bounds
        }
        present(alert, animated: true)
    }
}

extension VideoDetailViewController: UIScrollViewDelegate {
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pageScrollView, scrollView.bounds.width > 0 else { return }
        let idx = Int(round(scrollView.contentOffset.x / scrollView.bounds.width))
        if segmentedControl.selectedSegmentIndex != idx {
            segmentedControl.selectedSegmentIndex = idx
        }
    }
}

// MARK: - 简介与相关推荐（纯 UIKit UICollectionView）

@MainActor
final class VideoInfoCollectionViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private enum Section: Int, CaseIterable {
        case header, parts, related
    }

    private enum Item: Hashable {
        case header
        case part(Int)
        case related(String)
    }

    private let model: VideoDetailModel
    private let prefetchOwner = PrefetchOwnerID()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var relatedByBvid: [String: VideoCard] = [:]
    private var observer: ObservationToken?

    init(model: VideoDetailModel) {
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
        collectionView.register(VideoDetailHeaderCell.self, forCellWithReuseIdentifier: VideoDetailHeaderCell.reuseID)
        collectionView.register(VideoPartChipCell.self, forCellWithReuseIdentifier: VideoPartChipCell.reuseID)
        collectionView.register(CompactVideoRowCell.self, forCellWithReuseIdentifier: CompactVideoRowCell.reuseID)
        view.addSubview(collectionView)

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self else { return UICollectionViewCell() }
            switch item {
            case .header:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: VideoDetailHeaderCell.reuseID, for: indexPath) as! VideoDetailHeaderCell
                cell.configure(model: self.model, onOpenSpace: { mid in
                    AppRouter.shared.push(.space(mid: mid))
                }, onCoin: { [weak self] in
                    self?.presentCoinSheet()
                }, onFavorite: { [weak self] in
                    self?.presentFavoriteSheet()
                })
                return cell
            case .part(let idx):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: VideoPartChipCell.reuseID, for: indexPath) as! VideoPartChipCell
                if self.model.pages.indices.contains(idx) {
                    let page = self.model.pages[idx]
                    cell.configure(index: idx, title: page.part, selected: idx == self.model.partIndex)
                }
                return cell
            case .related(let bvid):
                let cell = cv.dequeueReusableCell(withReuseIdentifier: CompactVideoRowCell.reuseID, for: indexPath) as! CompactVideoRowCell
                if let card = self.relatedByBvid[bvid] {
                    let meta = [
                        card.stat?.view.map { "▶︎ \($0.biliCount)" },
                        card.stat?.danmaku.map { "💬 \($0.biliCount)" }
                    ].compactMap { $0 }.joined(separator: "  ")
                    cell.configure(
                        bvid: card.bvid,
                        pic: card.pic,
                        title: card.title,
                        subtitle: card.owner?.name,
                        meta: meta,
                        durationText: card.duration.durationText
                    )
                }
                return cell
            }
        }

        observer = ObservationToken { [model] in
            _ = model.detail?.aid
            _ = model.related.count
            _ = model.partIndex
            _ = model.isLiked
            _ = model.coins
            _ = model.isFavoured
            _ = model.relation?.isFollowing
        } apply: { [weak self] in
            self?.applySnapshot()
        }
        applySnapshot()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collectionView.frame = view.bounds
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIdx, _ in
            guard let section = self?.dataSource?.sectionIdentifier(for: sectionIdx) else { return nil }
            switch section {
            case .header:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(220)))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(220)), subitems: [item])
                return NSCollectionLayoutSection(group: group)
            case .parts:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .estimated(120), heightDimension: .absolute(36)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .estimated(120), heightDimension: .absolute(36)), subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.orthogonalScrollingBehavior = .continuous
                sec.interGroupSpacing = 8
                sec.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16)
                return sec
            case .related:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(CompactVideoRowCell.rowHeight)))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(CompactVideoRowCell.rowHeight)), subitems: [item])
                return NSCollectionLayoutSection(group: group)
            }
        }
    }

    private func applySnapshot() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.header])
        snapshot.appendItems([.header], toSection: .header)

        if model.pages.count > 1 {
            snapshot.appendSections([.parts])
            snapshot.appendItems((0..<model.pages.count).map { .part($0) }, toSection: .parts)
        }

        // 去重，确保 Diffable Snapshot ID 唯一
        var seen = Set<String>()
        var uniqueRelated: [Item] = []
        relatedByBvid = [:]
        for card in model.related where !card.bvid.isEmpty && seen.insert(card.bvid).inserted {
            relatedByBvid[card.bvid] = card
            uniqueRelated.append(.related(card.bvid))
        }
        if !uniqueRelated.isEmpty {
            snapshot.appendSections([.related])
            snapshot.appendItems(uniqueRelated, toSection: .related)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
        if snapshot.itemIdentifiers(inSection: .header).contains(.header) {
            var reconfig = dataSource.snapshot()
            reconfig.reconfigureItems([.header])
            dataSource.apply(reconfig, animatingDifferences: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .header:
            break
        case .part(let idx):
            Task { await model.selectPart(idx) }
        case .related(let bvid):
            if let card = relatedByBvid[bvid] {
                VideoStage.shared.open(card, from: nil)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { ip -> String? in
            guard case .related(let bvid) = dataSource.itemIdentifier(for: ip) else { return nil }
            return relatedByBvid[bvid]?.pic
        }
        RemoteImage.prefetch(urls, size: CompactVideoRowCell.coverSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { ip -> String? in
            guard case .related(let bvid) = dataSource.itemIdentifier(for: ip) else { return nil }
            return relatedByBvid[bvid]?.pic
        }
        RemoteImage.cancelPrefetch(urls, size: CompactVideoRowCell.coverSize, scale: max(traitCollection.displayScale, 2.0), owner: prefetchOwner)
    }

    private func presentCoinSheet() {
        let vc = NewBiHostingController(rootView: CoinSheet(model: model) { msg in
            ToastCenter.shared.show(msg)
        })
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }

    private func presentFavoriteSheet() {
        guard let mid = AppRouter.shared.session.mid else {
            ToastCenter.shared.show("登录后才能收藏")
            return
        }
        guard let aid = model.detail?.aid else { return }
        let vc = NewBiHostingController(rootView: FavoriteSheet(aid: aid, mid: mid) { [weak self] favoured in
            self?.model.setFavoured(favoured)
        })
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }
}

/// 简介头部 Cell（UP 主行 + 标题 + 统计 + 点赞/投币/收藏/分享）
@MainActor
private final class VideoDetailHeaderCell: UICollectionViewCell {
    static let reuseID = "VideoDetailHeaderCell"

    private let stack = UIStackView()
    private let avatarView = RemoteImageView()
    private let authorNameLabel = UILabel()
    private let followButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let statsLabel = UILabel()
    private let descLabel = UILabel()
    private let likeButton = UIButton(type: .system)
    private let coinButton = UIButton(type: .system)
    private let favButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)

    private weak var model: VideoDetailModel?
    private var onOpenSpace: ((Int) -> Void)?
    private var onCoin: (() -> Void)?
    private var onFavorite: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
        ])

        // UP 主行
        let authorRow = UIStackView()
        authorRow.axis = .horizontal
        authorRow.alignment = .center
        authorRow.spacing = 10

        avatarView.translatesAutoresizingMaskIntoConstraints = false
        avatarView.layer.cornerRadius = 19
        avatarView.clipsToBounds = true
        NSLayoutConstraint.activate([
            avatarView.widthAnchor.constraint(equalToConstant: 38),
            avatarView.heightAnchor.constraint(equalToConstant: 38),
        ])
        avatarView.isUserInteractionEnabled = true
        avatarView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openAuthor)))

        authorNameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        authorNameLabel.textColor = .label
        authorNameLabel.isUserInteractionEnabled = true
        authorNameLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openAuthor)))

        var followCfg = UIButton.Configuration.filled()
        followCfg.cornerStyle = .capsule
        followCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        followButton.configuration = followCfg
        followButton.addTarget(self, action: #selector(toggleFollow), for: .touchUpInside)

        authorRow.addArrangedSubview(avatarView)
        authorRow.addArrangedSubview(authorNameLabel)
        authorRow.addArrangedSubview(followButton)
        stack.addArrangedSubview(authorRow)

        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        stack.addArrangedSubview(titleLabel)

        statsLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        statsLabel.textColor = Theme.uiSecondaryText
        stack.addArrangedSubview(statsLabel)

        descLabel.font = .systemFont(ofSize: 13)
        descLabel.textColor = Theme.uiSecondaryText
        descLabel.numberOfLines = 3
        stack.addArrangedSubview(descLabel)

        let actionRow = UIStackView(arrangedSubviews: [likeButton, coinButton, favButton, shareButton])
        actionRow.axis = .horizontal
        actionRow.distribution = .fillEqually
        actionRow.spacing = 8
        for btn in [likeButton, coinButton, favButton, shareButton] {
            var cfg = UIButton.Configuration.plain()
            cfg.imagePlacement = .top
            cfg.imagePadding = 4
            btn.configuration = cfg
        }
        likeButton.addTarget(self, action: #selector(handleLike), for: .touchUpInside)
        coinButton.addTarget(self, action: #selector(handleCoin), for: .touchUpInside)
        favButton.addTarget(self, action: #selector(handleFav), for: .touchUpInside)
        shareButton.addTarget(self, action: #selector(handleShare), for: .touchUpInside)
        stack.addArrangedSubview(actionRow)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(model: VideoDetailModel, onOpenSpace: @escaping (Int) -> Void, onCoin: @escaping () -> Void, onFavorite: @escaping () -> Void) {
        self.model = model
        self.onOpenSpace = onOpenSpace
        self.onCoin = onCoin
        self.onFavorite = onFavorite

        let owner = model.detail?.owner ?? model.card.owner
        avatarView.configure(url: owner?.face, size: CGSize(width: 38, height: 38))
        authorNameLabel.text = owner?.name ?? ""

        let isFollowing = model.relation?.isFollowing ?? false
        var followCfg = followButton.configuration ?? .filled()
        followCfg.title = isFollowing ? "已关注" : "+ 关注"
        followCfg.baseBackgroundColor = isFollowing ? Theme.uiSelection : Theme.currentUIAccent.accentFill
        followCfg.baseForegroundColor = isFollowing ? Theme.uiSecondaryText : .white
        followButton.configuration = followCfg

        titleLabel.text = model.detail?.title ?? model.card.title
        let stat = model.detail?.stat ?? model.card.stat
        var parts: [String] = []
        if let v = stat?.view { parts.append("\(v.biliCount)播放") }
        if let dm = stat?.danmaku { parts.append("\(dm.biliCount)弹幕") }
        if let date = VideoPublication.text(model.detail?.pubdate ?? model.card.pubdate) { parts.append(date) }
        if let online = model.onlineText { parts.append("\(online)人在看") }
        statsLabel.text = parts.joined(separator: " · ")

        let desc = (model.detail?.desc ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        descLabel.text = desc
        descLabel.isHidden = desc.isEmpty

        let accent = Theme.currentUIAccent.accentText(for: traitCollection.userInterfaceStyle)
        let likeCount = (stat?.like ?? 0) + model.likeDelta
        updateActionButton(likeButton, title: likeCount > 0 ? likeCount.biliCount : "点赞", systemImage: model.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup", active: model.isLiked, accent: accent)

        let coinCount = (stat?.coin ?? 0) + model.coinDelta
        updateActionButton(coinButton, title: coinCount > 0 ? coinCount.biliCount : "投币", systemImage: model.coins > 0 ? "b.circle.fill" : "b.circle", active: model.coins > 0, accent: accent)

        let favCount = (stat?.favorite ?? 0) + model.favDelta
        updateActionButton(favButton, title: favCount > 0 ? favCount.biliCount : "收藏", systemImage: model.isFavoured ? "star.fill" : "star", active: model.isFavoured, accent: accent)

        updateActionButton(shareButton, title: "分享", systemImage: "square.and.arrow.up", active: false, accent: accent)
    }

    private func updateActionButton(_ btn: UIButton, title: String, systemImage: String, active: Bool, accent: UIColor) {
        var cfg = btn.configuration ?? .plain()
        cfg.title = title
        cfg.image = UIImage(systemName: systemImage)
        cfg.baseForegroundColor = active ? accent : Theme.uiSecondaryText
        btn.configuration = cfg
    }

    @objc private func openAuthor() {
        if let mid = model?.detail?.owner.mid ?? model?.card.owner?.mid, mid > 0 {
            onOpenSpace?(mid)
        }
    }

    @objc private func toggleFollow() {
        guard let relation = model?.relation else { return }
        Task {
            do { try await relation.toggle() } catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }

    @objc private func handleLike() {
        guard let model else { return }
        Task {
            do { try await model.toggleLike() } catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }

    @objc private func handleCoin() { onCoin?() }
    @objc private func handleFav() { onFavorite?() }
    @objc private func handleShare() {
        guard let model else { return }
        ShareCenter.shared.video(bvid: model.card.bvid, title: model.detail?.title ?? model.card.title)
    }
}

/// 多 P 选择胶囊 Cell
@MainActor
private final class VideoPartChipCell: UICollectionViewCell {
    static let reuseID = "VideoPartChipCell"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 10
        contentView.layer.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textAlignment = .center
        contentView.addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(index: Int, title: String, selected: Bool) {
        label.text = "P\(index + 1) \(title)"
        let accent = Theme.currentUIAccent.accentText(for: traitCollection.userInterfaceStyle)
        contentView.backgroundColor = selected ? accent.withAlphaComponent(0.16) : Theme.uiCard
        label.textColor = selected ? accent : .label
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds.insetBy(dx: 12, dy: 4)
    }
}
