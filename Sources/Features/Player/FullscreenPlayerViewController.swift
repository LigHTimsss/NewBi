import UIKit
import SwiftUI

/// 纯 UIKit 全屏播放器：
/// - 独占 `PlayerHostView` + `DanmakuEngine.layer`（单宿主所有权，零黑屏）
/// - 手势：单击显隐控件、双击播放/暂停、长按临时倍速、横向拖进度、左侧上下亮度、右侧上下系统音量（SystemPlaybackVolume.shared）
@MainActor
final class FullscreenPlayerViewController: UIViewController {
    private let model: VideoDetailModel
    private let mode: VideoStage.FullscreenMode

    private let playerHost = PlayerHostView()
    private let overlayView = UIView()
    private let topGradient = CAGradientLayer()
    private let bottomGradient = CAGradientLayer()

    private let backButton = GlassCircleUIButton(systemImage: "chevron.left", accessibilityLabel: "退出全屏", diameter: 40)
    private let titleLabel = UILabel()
    private let moreButton = GlassCircleUIButton(systemImage: "ellipsis", accessibilityLabel: "播放设置", diameter: 40)

    private let playButton = UIButton(type: .system)
    private let timeLabel = UILabel()
    private let slider = UISlider()
    private let danmakuButton = UIButton(type: .system)
    private let qualityButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let hudLabel = UILabel()

    private var controlsVisible = true
    private var isScrubbing = false
    private var autoHideTask: Task<Void, Never>?
    private var observer: ObservationToken?

    private enum PanMode { case none, seek, brightness, volume }
    private var panMode: PanMode = .none
    private var panStartValue: Double = 0

    init(model: VideoDetailModel, mode: VideoStage.FullscreenMode) {
        self.model = model
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { !controlsVisible }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        view.addSubview(playerHost)
        view.addSubview(overlayView)

        topGradient.colors = [UIColor.black.withAlphaComponent(0.65).cgColor, UIColor.clear.cgColor]
        overlayView.layer.addSublayer(topGradient)

        bottomGradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.72).cgColor]
        overlayView.layer.addSublayer(bottomGradient)

        backButton.onTap = { VideoStage.shared.setFullscreen(nil) }
        overlayView.addSubview(backButton)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        overlayView.addSubview(titleLabel)

        moreButton.onTap = { [weak self] in self?.presentSettingsSheet() }
        overlayView.addSubview(moreButton)

        playButton.tintColor = .white
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        overlayView.addSubview(playButton)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        timeLabel.textColor = .white
        overlayView.addSubview(timeLabel)

        slider.minimumTrackTintColor = Theme.currentUIAccent
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.32)
        slider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        overlayView.addSubview(slider)

        danmakuButton.tintColor = .white
        danmakuButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        danmakuButton.addTarget(self, action: #selector(toggleDanmaku), for: .touchUpInside)
        overlayView.addSubview(danmakuButton)

        qualityButton.tintColor = .white
        qualityButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        qualityButton.addTarget(self, action: #selector(presentQualityMenu), for: .touchUpInside)
        overlayView.addSubview(qualityButton)

        speedButton.tintColor = .white
        speedButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        speedButton.addTarget(self, action: #selector(cycleSpeed), for: .touchUpInside)
        overlayView.addSubview(speedButton)

        hudLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        hudLabel.textColor = .white
        hudLabel.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        hudLabel.textAlignment = .center
        hudLabel.layer.cornerRadius = 10
        hudLabel.clipsToBounds = true
        hudLabel.isHidden = true
        view.addSubview(hudLabel)

        setupGestures()

        observer = ObservationToken { [model] in
            let p = model.player
            _ = p.isPlaying
            _ = p.currentTime
            _ = p.duration
            _ = p.danmakuEnabled
            _ = p.rate
            _ = p.quality
            _ = p.qualities
            _ = model.detail?.title
        } apply: { [weak self] in
            self?.refreshControls()
        }
        refreshControls()
        scheduleAutoHide()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        let safe = view.safeAreaInsets
        playerHost.frame = b
        overlayView.frame = b

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topGradient.frame = CGRect(x: 0, y: 0, width: b.width, height: safe.top + 72)
        bottomGradient.frame = CGRect(x: 0, y: b.height - safe.bottom - 96, width: b.width, height: safe.bottom + 96)
        CATransaction.commit()

        let topY = max(safe.top, 12) + 8
        let leftX = max(safe.left, 16)
        let rightX = b.width - max(safe.right, 16)
        backButton.frame = CGRect(x: leftX, y: topY, width: 40, height: 40)
        moreButton.frame = CGRect(x: rightX - 40, y: topY, width: 40, height: 40)
        titleLabel.frame = CGRect(x: backButton.frame.maxX + 12, y: topY + 10, width: max(0, moreButton.frame.minX - backButton.frame.maxX - 24), height: 20)

        let bottomY = b.height - max(safe.bottom, 12) - 44
        playButton.frame = CGRect(x: leftX, y: bottomY, width: 38, height: 38)
        speedButton.frame = CGRect(x: rightX - 48, y: bottomY, width: 48, height: 38)
        qualityButton.frame = CGRect(x: speedButton.frame.minX - 60, y: bottomY, width: 56, height: 38)
        danmakuButton.frame = CGRect(x: qualityButton.frame.minX - 48, y: bottomY, width: 44, height: 38)

        timeLabel.frame = CGRect(x: playButton.frame.maxX + 8, y: bottomY + 10, width: 96, height: 18)
        let sliderX = timeLabel.frame.maxX + 8
        let sliderW = max(60, danmakuButton.frame.minX - sliderX - 10)
        slider.frame = CGRect(x: sliderX, y: bottomY + 4, width: sliderW, height: 30)

        let hudW: CGFloat = 156
        hudLabel.frame = CGRect(x: (b.width - hudW) / 2, y: topY + 56, width: hudW, height: 34)
    }

    func hostPlayerView(_ videoView: UIView, danmaku: DanmakuEngine, mirrored: Bool) {
        playerHost.attach(danmaku)
        playerHost.setVideo(videoView)
        playerHost.mirrored = mirrored
    }

    private func refreshControls() {
        let p = model.player
        titleLabel.text = model.detail?.title ?? model.card.title
        let icon = p.isPlaying ? "pause.fill" : "play.fill"
        let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        playButton.setImage(UIImage(systemName: icon, withConfiguration: cfg), for: .normal)
        if !isScrubbing {
            slider.minimumValue = 0
            slider.maximumValue = Float(max(p.duration, 1))
            slider.value = Float(min(max(p.currentTime, 0), max(p.duration, 1)))
            timeLabel.text = "\(Int(p.currentTime).durationText) / \(Int(p.duration).durationText)"
        }
        danmakuButton.setTitle(p.danmakuEnabled ? "弹幕" : "弹关", for: .normal)
        danmakuButton.alpha = p.danmakuEnabled ? 1 : 0.55
        let qName = p.qualities.first(where: { $0.id == p.quality })?.shortName ?? "画质"
        qualityButton.setTitle(qName, for: .normal)
        speedButton.setTitle(p.rate.speedLabel, for: .normal)
    }

    private func setupGestures() {
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(togglePlay))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(toggleControls))
        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(singleTap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        view.addGestureRecognizer(longPress)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        view.addGestureRecognizer(pan)
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard controlsVisible, !isScrubbing else { return }
        autoHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.controlsVisible, !self.isScrubbing else { return }
            self.setControlsVisible(false)
        }
    }

    private func setControlsVisible(_ visible: Bool) {
        controlsVisible = visible
        UIView.animate(withDuration: 0.2) {
            self.overlayView.alpha = visible ? 1 : 0
        }
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        if visible { scheduleAutoHide() }
    }

    @objc private func toggleControls() {
        setControlsVisible(!controlsVisible)
    }

    @objc private func togglePlay() {
        model.player.togglePlay()
        scheduleAutoHide()
    }

    @objc private func toggleDanmaku() {
        model.player.danmakuEnabled.toggle()
        scheduleAutoHide()
    }

    @objc private func cycleSpeed() {
        let speeds = PlayerController.speeds
        let idx = speeds.firstIndex(of: model.player.rate) ?? 2
        let next = speeds[(idx + 1) % speeds.count]
        model.player.setRate(next)
        scheduleAutoHide()
    }

    @objc private func presentQualityMenu() {
        let qualities = model.player.qualities
        guard !qualities.isEmpty else { return }
        let alert = UIAlertController(title: "选择画质", message: nil, preferredStyle: .actionSheet)
        for q in qualities where q.available {
            let title = q.id == model.player.quality ? "✓ \(q.name)" : q.name
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                Task { await self.model.player.changeQuality(q.id) }
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = qualityButton
            popover.sourceRect = qualityButton.bounds
        }
        present(alert, animated: true)
    }

    private func presentSettingsSheet() {
        let sheet = NewBiHostingController(rootView: PlaybackQuickSettingsSheet(player: model.player))
        sheet.modalPresentationStyle = .pageSheet
        if let detent = sheet.sheetPresentationController {
            detent.detents = [.medium()]
            detent.prefersGrabberVisible = true
        }
        present(sheet, animated: true)
    }

    @objc private func sliderTouchDown() {
        isScrubbing = true
        autoHideTask?.cancel()
    }

    @objc private func sliderChanged() {
        let target = Double(slider.value)
        timeLabel.text = "\(Int(target).durationText) / \(Int(model.player.duration).durationText)"
    }

    @objc private func sliderTouchUp() {
        isScrubbing = false
        model.player.seek(seconds: Double(slider.value))
        scheduleAutoHide()
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            model.player.setBoost(true)
            showHUD("倍速播放中")
        case .ended, .cancelled, .failed:
            model.player.setBoost(false)
            hideHUD()
        default:
            break
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let loc = gesture.location(in: view)
        let trans = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            panMode = .none
        case .changed:
            if panMode == .none {
                if abs(trans.x) > abs(trans.y) {
                    panMode = .seek
                    panStartValue = model.player.currentTime
                } else if loc.x < view.bounds.midX {
                    panMode = .brightness
                    panStartValue = Double(ScreenBrightness.current)
                } else {
                    panMode = .volume
                    panStartValue = Double(SystemPlaybackVolume.shared.value)
                }
            }
            switch panMode {
            case .seek:
                let delta = Double(trans.x / max(view.bounds.width, 320)) * 90
                let target = min(max(panStartValue + delta, 0), max(model.player.duration, 1))
                showHUD("\(Int(target).durationText) / \(Int(model.player.duration).durationText)")
            case .brightness:
                let delta = Double(-trans.y / max(view.bounds.height * 0.65, 200))
                let next = min(max(panStartValue + delta, 0), 1)
                ScreenBrightness.set(CGFloat(next))
                showHUD("亮度 \(Int(next * 100))%")
            case .volume:
                let delta = Double(-trans.y / max(view.bounds.height * 0.65, 200))
                let next = Float(min(max(panStartValue + delta, 0), 1))
                SystemPlaybackVolume.shared.set(next)
                showHUD("音量 \(Int(next * 100))%")
            case .none:
                break
            }
        case .ended:
            if panMode == .seek {
                let delta = Double(trans.x / max(view.bounds.width, 320)) * 90
                let target = min(max(panStartValue + delta, 0), max(model.player.duration, 1))
                model.player.seek(seconds: target)
            }
            panMode = .none
            hideHUD()
        case .cancelled, .failed:
            panMode = .none
            hideHUD()
        default:
            break
        }
    }

    private func showHUD(_ text: String) {
        hudLabel.text = text
        hudLabel.isHidden = false
    }

    private func hideHUD() {
        hudLabel.isHidden = true
    }
}

/// 轻量全屏快捷设置面板（常规静态控件保留 SwiftUI）
private struct PlaybackQuickSettingsSheet: View {
    let player: PlayerController

    var body: some View {
        NavigationStack {
            List {
                Section("弹幕与画面") {
                    Toggle("显示弹幕", isOn: Bindable(player).danmakuEnabled)
                    Toggle("画面铺满", isOn: Bindable(player).fillScreen)
                    Toggle("镜像翻转", isOn: Bindable(player).mirrored)
                }
                Section("播完动作") {
                    Picker("播完后", selection: Bindable(player).endAction) {
                        ForEach(PlayerController.EndAction.allCases, id: \.self) { action in
                            Text(action.title).tag(action)
                        }
                    }
                }
                if let label = player.streamLabel {
                    Section("当前流信息") {
                        Text(label).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("播放设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
