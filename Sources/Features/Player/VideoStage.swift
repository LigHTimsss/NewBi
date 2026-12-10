import SwiftUI
import UIKit

/// 卡片转场目标身份描述符：
/// 每次开、收和中断恢复时均实时核验来源 Cell 仍绑定同一 `bvid` 且位于窗口可见区域内，
/// 彻底杜绝 Cell 被复用为其他视频后误落点或误隐藏。
@MainActor
final class TransitionSourceDescriptor {
    let id = UUID()
    let bvid: String
    let cornerRadius: CGFloat
    private let resolver: @MainActor () -> UIView?

    init(bvid: String, cornerRadius: CGFloat = 12, resolver: @escaping @MainActor () -> UIView?) {
        self.bvid = bvid
        self.cornerRadius = cornerRadius
        self.resolver = resolver
    }

    func resolveVisibleView(in container: UIView) -> (view: UIView, rect: CGRect)? {
        guard let view = resolver(), view.window != nil, !view.isHidden || VideoStage.shared.isHidingSource(bvid: bvid, view: view) else {
            return nil
        }
        let rect = view.convert(view.bounds, to: container)
        guard rect.width > 1, rect.height > 1, container.bounds.intersects(rect) else { return nil }
        return (view, rect)
    }
}

/// 视频舞台核心状态机（120Hz UIKit + Core Animation 驱动）
@MainActor
@Observable
final class VideoStage {
    static let shared = VideoStage()

    enum Anchor: Equatable {
        case card
        case capsule
        case none
    }

    enum DragKind { case edge, down }
    enum FullscreenMode { case portrait, landscape }

    struct Drag: Equatable {
        var scale: CGFloat = 1
        var offset: CGSize = .zero
        static let zero = Drag()
    }

    private(set) var model: VideoDetailModel?
    private(set) var progress: CGFloat = 0
    private(set) var anchor: Anchor = .none
    private(set) var drag = Drag.zero
    private(set) var isAnimating = false
    private(set) var isClosing = false
    private(set) var isMinimized = false
    private(set) var cardFrame: CGRect = .zero
    private(set) var cardRadius: CGFloat = 12
    private(set) var miniShift: CGFloat = 0
    private(set) var fade: CGFloat = 1
    private(set) var fullscreenMode: FullscreenMode?
    var isFullscreen: Bool { fullscreenMode != nil }

    @ObservationIgnored private var sourceDescriptor: TransitionSourceDescriptor?
    @ObservationIgnored private weak var hiddenCoverView: UIView?
    @ObservationIgnored private var hiddenBvid: String?
    @ObservationIgnored private var history: [VideoCard] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var dragKind: DragKind?
    @ObservationIgnored private var miniAxis: Axis?
    @ObservationIgnored weak var hostController: VideoStageViewController?
    @ObservationIgnored var canvasSize = CGSize(width: 393, height: 852)

    var showsMini: Bool { model != nil && anchor == .capsule }
    var pageInteractive: Bool { model != nil && !isMinimized && !isAnimating }
    var coversApp: Bool { model != nil && !isMinimized }
    var canDragPage: Bool { pageInteractive && !isFullscreen }

    private var miniEnabled: Bool { UserDefaults.standard.object(forKey: "miniPlayer") as? Bool ?? true }

    func attach(_ controller: VideoStageViewController) {
        self.hostController = controller
    }

    func updateCapsuleLift(isAtRoot: Bool) {
        hostController?.updateCapsuleLift(isAtRoot: isAtRoot)
    }

    func isHidingSource(bvid: String, view: UIView) -> Bool {
        hiddenBvid == bvid && hiddenCoverView === view
    }

    private func setHiddenSource(view: UIView?, bvid: String?) {
        if let prev = hiddenCoverView, prev !== view {
            prev.isHidden = false
        }
        hiddenCoverView = view
        hiddenBvid = bvid
        view?.isHidden = (view != nil)
    }

    func setFullscreen(_ mode: FullscreenMode?, preferred: UIInterfaceOrientationMask? = nil) {
        fullscreenMode = mode
        if mode == .landscape {
            Orientation.lock(.landscape, preferred: preferred ?? .landscapeRight)
        } else {
            Orientation.lock(.portrait)
        }
        hostController?.syncFullscreenPresentation(mode: mode)
    }

    // MARK: 打开

    func open(_ card: VideoCard, from source: TransitionSourceDescriptor? = nil, pinsPart: Bool = false) {
        if isClosing { tearDown() }
        PlayQueue.shared.claimOpen()
        let pinned = pinsPart ? card.cid : nil

        if let model, !isMinimized {
            if model.card.bvid != card.bvid || !model.show(part: pinned) {
                swap(to: card, pinnedCid: pinned, remember: true)
            }
            return
        }
        if let model, model.card.bvid == card.bvid, model.show(part: pinned) {
            expand()
            return
        }
        if model != nil { tearDown() }

        let created = VideoDetailModel(card: card, pinnedCid: pinned)
        // 展开途中播放器归舞台宿主，铺满后交接给视频页宿主（严格单宿主）
        created.player.isMinimized = true
        Task { await created.loadIfNeeded() }

        if let source, let container = hostController?.view, let resolved = source.resolveVisibleView(in: container) {
            sourceDescriptor = source
            cardFrame = resolved.rect
            cardRadius = source.cornerRadius
            anchor = .card
            setHiddenSource(view: resolved.view, bvid: card.bvid)
        } else {
            sourceDescriptor = nil
            anchor = .none
            setHiddenSource(view: nil, bvid: nil)
        }

        history = []
        drag = .zero
        fade = 1
        miniShift = 0
        isMinimized = false
        progress = 0
        model = created
        BackGesture.shared.isBlocked = true

        hostController?.mountModel(created)
        hostController?.applyLayoutImmediate()
        runSpring(kind: .open, toProgress: 1) { [weak self] in
            self?.settleExpanded()
        }
    }

    func expand(initialVelocity: CGVector = .zero) {
        guard let model, anchor == .capsule, isMinimized, !isAnimating, !isClosing, miniAxis == nil else { return }
        isMinimized = false
        model.player.isMinimized = true
        BackGesture.shared.isBlocked = true
        hostController?.syncPlayerOwnership()
        runSpring(kind: .expand, toProgress: 1, initialVelocity: initialVelocity) { [weak self] in
            self?.settleExpanded()
        }
    }

    private func settleExpanded() {
        drag = .zero
        model?.player.isMinimized = false
        setHiddenSource(view: nil, bvid: nil)
        hostController?.syncPlayerOwnership()
        hostController?.applyLayoutImmediate()
    }

    // MARK: 收起

    func back() {
        if let previous = history.popLast() {
            swap(to: previous, remember: false)
        } else {
            collapse()
        }
    }

    func collapse(toCapsule force: Bool = false, initialVelocity: CGVector = .zero) {
        guard let model, !isMinimized, !isFullscreen else { return }
        let mini = force || (miniEnabled && model.player.isPlaying)
        if mini {
            anchor = .capsule
            setHiddenSource(view: nil, bvid: nil)
        } else if let source = sourceDescriptor,
                  let container = hostController?.view,
                  let resolved = source.resolveVisibleView(in: container) {
            cardFrame = resolved.rect
            cardRadius = source.cornerRadius
            anchor = .card
            setHiddenSource(view: resolved.view, bvid: source.bvid)
        } else {
            anchor = .none
            setHiddenSource(view: nil, bvid: nil)
        }

        dragKind = nil
        model.player.isMinimized = true
        hostController?.syncPlayerOwnership()
        runSpring(kind: .close, toProgress: 0, initialVelocity: initialVelocity) { [weak self] in
            guard let self else { return }
            self.drag = .zero
            if mini {
                self.isMinimized = true
                BackGesture.shared.isBlocked = false
                self.hostController?.applyLayoutImmediate()
            } else {
                self.tearDown()
            }
        }
    }

    func makeRoom() {
        guard model != nil, !isMinimized else { return }
        if isFullscreen { setFullscreen(nil) }
        collapse(toCapsule: true)
    }

    func close(towards direction: CGFloat = 0) {
        guard let closingModel = model, !isClosing else { return }
        isClosing = true
        miniAxis = nil
        generation += 1
        let expectedGeneration = generation
        let targetShift = direction != 0 ? direction * canvasSize.width * 0.6 : 0
        hostController?.animateCloseCapsule(targetShift: targetShift) { [weak self] in
            guard let self, self.generation == expectedGeneration, self.model === closingModel else { return }
            self.tearDown()
        }
    }

    private func tearDown() {
        guard let model else { return }
        model.player.pause()
        model.flushProgress()
        model.close()
        generation += 1
        isAnimating = false
        isClosing = false
        self.model = nil
        sourceDescriptor = nil
        setHiddenSource(view: nil, bvid: nil)
        history = []
        isMinimized = false
        anchor = .none
        progress = 0
        drag = .zero
        fade = 1
        miniShift = 0
        if isFullscreen { setFullscreen(nil) }
        dragKind = nil
        miniAxis = nil
        BackGesture.shared.isBlocked = false
        hostController?.unmountModel()
    }

    // MARK: 换视频

    func advance(to card: VideoCard) {
        swap(to: card, remember: false)
    }

    private func swap(to card: VideoCard, pinnedCid: Int? = nil, remember: Bool) {
        guard let current = model, !isClosing else { return }
        if isFullscreen { setFullscreen(nil) }
        if remember { history.append(current.card) }
        current.player.pause()
        current.flushProgress()
        let minimized = current.player.isMinimized
        current.close()

        let next = VideoDetailModel(card: card, pinnedCid: pinnedCid)
        next.player.isMinimized = minimized
        Task { await next.loadIfNeeded() }
        sourceDescriptor = nil
        setHiddenSource(view: nil, bvid: nil)
        model = next
        hostController?.mountModel(next)
        hostController?.syncPlayerOwnership()
        hostController?.applyLayoutImmediate()
    }

    // MARK: 跟手拖拽（零 SwiftUI 刷新，直接更新 CALayer）

    func pageDragChanged(_ translation: CGSize, kind: DragKind) {
        guard canDragPage else { return }
        dragKind = kind
        let distance = kind == .edge ? max(0, translation.width) : max(0, translation.height)
        let ratio = min(max(distance / max(canvasSize.width, 320), 0), 1)
        drag = Drag(
            scale: max(0.76, 1 - ratio * 0.24),
            offset: CGSize(
                width: kind == .edge ? distance * 0.65 : translation.width * 0.35,
                height: kind == .down ? distance * 0.65 : translation.height * 0.25
            )
        )
        hostController?.applyLayoutImmediate()
    }

    func pageDragEnded(_ translation: CGSize, velocity: CGSize, kind: DragKind) {
        guard dragKind == kind else { return }
        dragKind = nil
        let distance = kind == .edge ? translation.width : translation.height
        let speed = kind == .edge ? velocity.width : velocity.height
        if distance > 90 || speed > 500 {
            let v = CGVector(dx: min(max(velocity.width / 800, -4), 4), dy: min(max(velocity.height / 800, -4), 4))
            collapse(initialVelocity: v)
        } else {
            runSpring(kind: .restoreDrag, toProgress: 1) {}
        }
    }

    func miniDragChanged(_ translation: CGSize) {
        guard isMinimized, !isAnimating, !isClosing else { return }
        if miniAxis == nil {
            miniAxis = abs(translation.height) > abs(translation.width) ? .vertical : .horizontal
        }
        if miniAxis == .horizontal {
            miniShift = translation.width
            hostController?.applyLayoutImmediate()
        } else if translation.height < 0 {
            let p = min(max(-translation.height / max(canvasSize.height * 0.55, 240), 0), 0.75)
            progress = p
            hostController?.applyLayoutImmediate()
        }
    }

    func miniDragEnded(_ translation: CGSize, velocity: CGSize) {
        guard let axis = miniAxis else { return }
        miniAxis = nil
        if axis == .horizontal {
            if abs(translation.width) > 90 || abs(velocity.width) > 450 {
                close(towards: translation.width >= 0 ? 1 : -1)
            } else {
                miniShift = 0
                hostController?.animateRestoreMiniShift()
            }
        } else {
            if -translation.height > 70 || -velocity.height > 400 {
                isMinimized = false
                model?.player.isMinimized = true
                BackGesture.shared.isBlocked = true
                hostController?.syncPlayerOwnership()
                runSpring(kind: .expand, toProgress: 1) { [weak self] in self?.settleExpanded() }
            } else {
                runSpring(kind: .close, toProgress: 0) {}
            }
        }
    }

    // MARK: 动画协调

    enum SpringKind { case open, expand, close, restoreDrag }

    private func runSpring(kind: SpringKind, toProgress: CGFloat, initialVelocity: CGVector = .zero, done: @escaping @MainActor () -> Void) {
        generation += 1
        let token = generation
        isAnimating = true
        hostController?.animateStage(
            kind: kind,
            toProgress: toProgress,
            resetDrag: kind == .restoreDrag || toProgress == 1 || toProgress == 0,
            initialVelocity: initialVelocity
        ) { [weak self] in
            guard let self, self.generation == token else { return }
            self.progress = toProgress
            if kind == .restoreDrag { self.drag = .zero }
            self.isAnimating = false
            done()
        }
    }
}

// MARK: - 舞台几何计算（纯数学）

struct StageMetrics {
    static let capsuleHeight: CGFloat = 56
    static let capsuleInset: CGFloat = 16

    var progress: CGFloat
    var scale: CGFloat
    var dx: CGFloat
    var dy: CGFloat
    var capsuleBottom: CGFloat
    var size: CGSize
    var insets: UIEdgeInsets
    var anchor: VideoStage.Anchor
    var card: CGRect
    var cardRadius: CGFloat

    var capsule: CGRect {
        let w = max(size.width - Self.capsuleInset * 2, 1)
        return CGRect(x: Self.capsuleInset, y: size.height - capsuleBottom - Self.capsuleHeight, width: w, height: Self.capsuleHeight)
    }

    var pageRect: CGRect {
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(x: (size.width - w) / 2 + dx, y: (size.height - h) / 2 + dy, width: w, height: h)
    }

    var anchorRect: CGRect {
        switch anchor {
        case .card:
            return card
        case .capsule:
            return capsule
        case .none:
            let w = size.width * 0.88, h = size.height * 0.88
            return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2 + 24, width: w, height: h)
        }
    }

    var rect: CGRect { lerp(anchorRect, pageRect, progress) }

    var radius: CGFloat {
        let from: CGFloat = switch anchor {
        case .card: cardRadius
        case .capsule: Self.capsuleHeight / 2
        case .none: 24
        }
        let dragRadius: CGFloat = scale < 0.999 ? 28 * (1 - scale) / 0.24 : 0
        return max(0, from * (1 - progress) + dragRadius * progress)
    }

    var pageVideo: CGRect {
        let w = size.width
        return CGRect(x: 0, y: insets.top, width: w, height: floor(w * 9 / 16))
    }

    var thumbRect: CGRect {
        CGRect(x: capsule.minX + 10, y: capsule.minY + (Self.capsuleHeight - 36) / 2, width: 64, height: 36)
    }

    var video: CGRect {
        let to = CGRect(
            x: pageRect.minX + pageVideo.minX * scale,
            y: pageRect.minY + pageVideo.minY * scale,
            width: pageVideo.width * scale,
            height: pageVideo.height * scale
        )
        let from: CGRect = switch anchor {
        case .card: card
        case .capsule: thumbRect
        case .none: to
        }
        return lerp(from, to, progress)
    }

    var videoRadius: CGFloat {
        let from: CGFloat = switch anchor {
        case .card: cardRadius
        case .capsule: 8
        case .none: 0
        }
        return max(0, from * (1 - progress))
    }

    var pageAlpha: CGFloat { anchor == .capsule ? ramp(progress, 0.45, 0.95) : ramp(progress, 0.3, 0.9) }
    var solidBackdropAlpha: CGFloat { anchor == .capsule ? ramp(progress, 0.1, 0.6) : ramp(progress, 0, 0.45) }
    var miniAlpha: CGFloat { anchor == .capsule ? 1 - ramp(progress, 0, 0.3) : 0 }
    var scrimAlpha: CGFloat { ramp(progress, 0, 1) * (anchor == .capsule ? 0.18 : 0.28) }
    var containerAlpha: CGFloat { anchor == .none ? ramp(progress, 0, 0.5) : 1 }

    private func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: a.minX + (b.minX - a.minX) * t,
            y: a.minY + (b.minY - a.minY) * t,
            width: max(a.width + (b.width - a.width) * t, 1),
            height: max(a.height + (b.height - a.height) * t, 1)
        )
    }

    private func ramp(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

// MARK: - 120Hz UIKit 视频舞台控制器

/// 透明穿透根容器：仅在激活舞台/胶囊区域拦截触摸
@MainActor
final class StagePassThroughView: UIView {
    var activeRectProvider: (() -> CGRect?)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let rect = activeRectProvider?(), rect.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

@MainActor
final class VideoStageViewController: UIViewController, UIGestureRecognizerDelegate {
    private let passThroughView = StagePassThroughView()
    private let scrimView = UIView()
    private let clipContainer = UIView()
    /// 严格遵守 Apple 规范：UIVisualEffectView 及其祖先 alpha 恒为 1，通过实色遮罩覆盖与 isHidden 切换
    private let backdropGlassView: UIVisualEffectView = {
        let glass = UIGlassEffect()
        glass.isInteractive = true
        let v = UIVisualEffectView(effect: glass)
        v.clipsToBounds = true
        return v
    }()
    private let backdropSolidView = UIView()
    private let pageSlotView = UIView()
    private let videoSlotView = UIView()
    private let stagePlayerHost = PlayerHostView()
    private let stagePosterView = RemoteImageView()
    private let miniBar = MiniPlayerBar()

    private var detailVC: VideoDetailViewController?
    private var fullscreenVC: FullscreenPlayerViewController?
    private var activeAnimator: UIViewPropertyAnimator?
    private var capsuleLift: CGFloat = 72
    private var playerObserver: ObservationToken?

    override func loadView() {
        view = passThroughView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        passThroughView.activeRectProvider = { [weak self] in
            guard let self, VideoStage.shared.model != nil, !VideoStage.shared.isClosing else { return nil }
            if VideoStage.shared.isMinimized {
                return self.clipContainer.frame
            }
            return self.view.bounds
        }

        scrimView.backgroundColor = .black
        scrimView.alpha = 0
        scrimView.isUserInteractionEnabled = false
        view.addSubview(scrimView)

        clipContainer.clipsToBounds = true
        clipContainer.layer.cornerCurve = .continuous
        clipContainer.isHidden = true
        view.addSubview(clipContainer)

        clipContainer.addSubview(backdropGlassView)
        backdropSolidView.backgroundColor = Theme.uiBackground
        clipContainer.addSubview(backdropSolidView)

        clipContainer.addSubview(pageSlotView)

        videoSlotView.clipsToBounds = true
        videoSlotView.layer.cornerCurve = .continuous
        videoSlotView.isUserInteractionEnabled = false
        videoSlotView.addSubview(stagePlayerHost)
        stagePosterView.backgroundColor = .black
        videoSlotView.addSubview(stagePosterView)
        clipContainer.addSubview(videoSlotView)

        clipContainer.addSubview(miniBar)

        let edgePan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        edgePan.edges = .left
        edgePan.delegate = self
        view.addGestureRecognizer(edgePan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        VideoStage.shared.canvasSize = view.bounds.size
        scrimView.frame = view.bounds
        if activeAnimator == nil {
            applyLayoutImmediate()
        }
    }

    func updateCapsuleLift(isAtRoot: Bool) {
        let nextLift: CGFloat = isAtRoot ? 72 : 8
        guard nextLift != capsuleLift else { return }
        capsuleLift = nextLift
        if VideoStage.shared.showsMini {
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0) {
                self.applyLayoutImmediate()
            }
        }
    }

    func mountModel(_ model: VideoDetailModel) {
        if let existing = detailVC {
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
        }
        let vc = VideoDetailViewController(model: model)
        addChild(vc)
        pageSlotView.addSubview(vc.view)
        vc.didMove(toParent: self)
        detailVC = vc

        miniBar.bind(model: model)
        stagePosterView.configure(url: model.card.pic, size: VideoPoster.size, fill: true, placeholderColor: .black)

        playerObserver = ObservationToken {
            _ = model.player.engine
            _ = model.player.hasFrame
            _ = model.player.isMinimized
            _ = model.player.mirrored
        } apply: { [weak self] in
            self?.syncPlayerOwnership()
        }

        clipContainer.isHidden = false
        syncPlayerOwnership()
    }

    func unmountModel() {
        activeAnimator?.stopAnimation(true)
        activeAnimator = nil
        playerObserver?.invalidate()
        playerObserver = nil

        if let existing = detailVC {
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            detailVC = nil
        }
        clipContainer.isHidden = true
        scrimView.alpha = 0
    }

    /// 单宿主协调器：任一时刻仅有一个 PlayerHostView 持有 engine.view
    func syncPlayerOwnership() {
        guard let model = VideoStage.shared.model else { return }
        let player = model.player
        let engineView = player.engine.view
        let hasFrame = player.hasFrame

        if VideoStage.shared.isFullscreen, let fullscreenVC {
            videoSlotView.isHidden = true
            fullscreenVC.hostPlayerView(engineView, danmaku: player.danmaku, mirrored: player.mirrored)
        } else if player.isMinimized {
            videoSlotView.isHidden = false
            stagePlayerHost.setVideo(engineView)
            stagePlayerHost.mirrored = player.mirrored
            stagePosterView.isHidden = hasFrame
        } else {
            videoSlotView.isHidden = true
            detailVC?.hostPlayerView(engineView, danmaku: player.danmaku, mirrored: player.mirrored)
        }
    }

    func syncFullscreenPresentation(mode: VideoStage.FullscreenMode?) {
        guard let model = VideoStage.shared.model else { return }
        if let mode {
            if fullscreenVC == nil {
                let vc = FullscreenPlayerViewController(model: model, mode: mode)
                vc.modalPresentationStyle = .fullScreen
                fullscreenVC = vc
                present(vc, animated: false) { [weak self] in
                    self?.syncPlayerOwnership()
                }
            }
        } else if let vc = fullscreenVC {
            fullscreenVC = nil
            vc.dismiss(animated: false) { [weak self] in
                self?.syncPlayerOwnership()
            }
        }
    }

    func applyLayoutImmediate() {
        let stage = VideoStage.shared
        guard stage.model != nil else {
            clipContainer.isHidden = true
            return
        }
        let m = currentMetrics()
        apply(metrics: m, miniShift: stage.miniShift)
    }

    private func currentMetrics(progressOverride: CGFloat? = nil, resetDrag: Bool = false) -> StageMetrics {
        let stage = VideoStage.shared
        return StageMetrics(
            progress: progressOverride ?? stage.progress,
            scale: resetDrag ? 1 : stage.drag.scale,
            dx: resetDrag ? 0 : stage.drag.offset.width,
            dy: resetDrag ? 0 : stage.drag.offset.height,
            capsuleBottom: view.safeAreaInsets.bottom + capsuleLift,
            size: view.bounds.size,
            insets: view.safeAreaInsets,
            anchor: stage.anchor,
            card: stage.cardFrame,
            cardRadius: stage.cardRadius
        )
    }

    private func apply(metrics m: StageMetrics, miniShift: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let r = m.rect.offsetBy(dx: miniShift, dy: 0)
        clipContainer.frame = r
        clipContainer.layer.cornerRadius = m.radius
        // UIVisualEffectView 祖先保持 alpha = 1（仅在 anchor == .none 时无玻璃层，允许淡出）
        clipContainer.alpha = m.anchor == .capsule ? 1 : m.containerAlpha

        backdropGlassView.isHidden = (m.anchor != .capsule)
        backdropGlassView.frame = clipContainer.bounds
        backdropGlassView.layer.cornerRadius = m.radius

        backdropSolidView.frame = clipContainer.bounds
        backdropSolidView.alpha = m.solidBackdropAlpha

        pageSlotView.frame = CGRect(origin: .zero, size: m.size)
        let pageScale = r.width / max(m.size.width, 1)
        pageSlotView.transform = CGAffineTransform(scaleX: pageScale, y: pageScale)
        pageSlotView.frame.origin = .zero
        pageSlotView.alpha = m.pageAlpha
        pageSlotView.isUserInteractionEnabled = VideoStage.shared.pageInteractive
        detailVC?.view.frame = CGRect(origin: .zero, size: m.size)

        let v = m.video
        videoSlotView.frame = CGRect(
            x: v.minX - m.rect.minX,
            y: v.minY - m.rect.minY,
            width: v.width,
            height: v.height
        )
        videoSlotView.layer.cornerRadius = m.videoRadius
        stagePlayerHost.frame = videoSlotView.bounds
        stagePosterView.frame = videoSlotView.bounds

        miniBar.frame = CGRect(x: 0, y: 0, width: m.capsule.width, height: StageMetrics.capsuleHeight)
        miniBar.alpha = m.miniAlpha
        miniBar.isUserInteractionEnabled = VideoStage.shared.isMinimized && !VideoStage.shared.isAnimating

        scrimView.alpha = (m.progress > 0.001 && m.progress < 0.999) ? m.scrimAlpha : 0

        CATransaction.commit()
    }

    func animateStage(
        kind: VideoStage.SpringKind,
        toProgress: CGFloat,
        resetDrag: Bool,
        initialVelocity: CGVector,
        completion: @escaping @MainActor () -> Void
    ) {
        // 如果有在途动画，从当前 presentation 值接续
        if let prev = activeAnimator {
            if let presented = clipContainer.layer.presentation() {
                clipContainer.frame = presented.frame
                clipContainer.layer.cornerRadius = presented.cornerRadius
            }
            prev.stopAnimation(true)
            activeAnimator = nil
        }

        let target = currentMetrics(progressOverride: toProgress, resetDrag: resetDrag)
        let animator: UIViewPropertyAnimator = switch kind {
        case .open: Motion.stageOpenAnimator(initialVelocity: initialVelocity)
        case .expand: Motion.stageExpandAnimator(initialVelocity: initialVelocity)
        case .close: Motion.stageCloseAnimator(initialVelocity: initialVelocity)
        case .restoreDrag: Motion.componentAnimator()
        }

        animator.isInterruptible = true
        animator.addAnimations { [weak self] in
            self?.apply(metrics: target, miniShift: 0)
        }
        animator.addCompletion { [weak self] position in
            if position == .end {
                self?.activeAnimator = nil
                completion()
            }
        }
        activeAnimator = animator
        animator.startAnimation()
    }

    func animateCloseCapsule(targetShift: CGFloat, completion: @escaping @MainActor () -> Void) {
        activeAnimator?.stopAnimation(true)
        activeAnimator = nil
        let animator = Motion.componentAnimator()
        animator.addAnimations { [weak self] in
            guard let self else { return }
            self.clipContainer.frame = self.clipContainer.frame.offsetBy(dx: targetShift, dy: 0)
            self.clipContainer.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        }
        animator.addCompletion { [weak self] position in
            if let self, self.activeAnimator === animator {
                self.activeAnimator = nil
            }
            self?.clipContainer.transform = .identity
            if position == .end {
                completion()
            }
        }
        activeAnimator = animator
        animator.startAnimation()
    }

    func animateRestoreMiniShift() {
        let animator = Motion.componentAnimator()
        animator.addAnimations { [weak self] in
            self?.applyLayoutImmediate()
        }
        animator.startAnimation()
    }

    // MARK: 边缘右滑收起手势

    @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
        let t = gesture.translation(in: view)
        let translation = CGSize(width: t.x, height: t.y)
        switch gesture.state {
        case .began, .changed:
            VideoStage.shared.pageDragChanged(translation, kind: .edge)
        case .ended:
            let v = gesture.velocity(in: view)
            VideoStage.shared.pageDragEnded(translation, velocity: CGSize(width: v.x, height: v.y), kind: .edge)
        case .cancelled, .failed:
            VideoStage.shared.pageDragEnded(.zero, velocity: .zero, kind: .edge)
        default:
            break
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        VideoStage.shared.canDragPage
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer is UIPanGestureRecognizer
    }
}

// MARK: - SwiftUI 兼容垫片（供保留的常规 SwiftUI 页面复用，零 .onGeometryChange 开销）

struct VideoPoster: View {
    let card: VideoCard
    static let size = CGSize(width: 430, height: 242)

    var body: some View {
        RemoteImage(url: card.pic, size: Self.size, background: .black)
    }
}

extension EnvironmentValues {
    @Entry var pageActive = true
    @Entry var inStage = false
    @Entry var openRoute: (@MainActor (Route) -> Void)? = nil
}

struct VideoLink<Label: View>: View {
    let card: VideoCard
    var morphs = true
    var pinsPart = false
    var beforeOpen: (() -> Void)? = nil
    @ViewBuilder var label: Label

    var body: some View {
        Button {
            beforeOpen?()
            VideoStage.shared.open(card, from: nil, pinsPart: pinsPart)
        } label: {
            label
        }
    }
}

extension View {
    func videoCover(cornerRadius: CGFloat = 12) -> some View { self }
}

struct RouteLink<Label: View>: View {
    let route: Route
    @ViewBuilder var label: Label
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        Button {
            if let openRoute {
                openRoute(route)
            } else {
                AppRouter.shared.push(route)
            }
        } label: {
            label
        }
    }
}
