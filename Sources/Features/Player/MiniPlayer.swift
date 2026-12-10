import SwiftUI
import UIKit

/// 纯 UIKit 迷你播放胶囊控制条（与视频舞台共享小窗画面，支持上滑展开、左右滑关闭）
@MainActor
final class MiniPlayerBar: UIView {
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let playButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let progressTrack = UIView()
    private let progressFill = UIView()

    private weak var model: VideoDetailModel?
    private var observer: ObservationToken?

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        backgroundColor = .clear

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLabel.textColor = Theme.uiSecondaryText
        addSubview(timeLabel)

        playButton.tintColor = .label
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        addSubview(playButton)

        let fwdConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        forwardButton.setImage(UIImage(systemName: "goforward.10", withConfiguration: fwdConfig), for: .normal)
        forwardButton.tintColor = .label
        forwardButton.accessibilityLabel = "前进 10 秒"
        forwardButton.addTarget(self, action: #selector(seekForward), for: .touchUpInside)
        addSubview(forwardButton)

        let closeConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: closeConfig), for: .normal)
        closeButton.tintColor = Theme.uiSecondaryText
        closeButton.accessibilityLabel = "关闭小窗"
        closeButton.addTarget(self, action: #selector(closeMini), for: .touchUpInside)
        addSubview(closeButton)

        progressTrack.backgroundColor = .clear
        progressTrack.isUserInteractionEnabled = false
        addSubview(progressTrack)

        progressFill.backgroundColor = Theme.currentUIAccent
        progressFill.layer.cornerRadius = 1
        progressTrack.addSubview(progressFill)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func bind(model: VideoDetailModel) {
        self.model = model
        observer?.invalidate()
        observer = ObservationToken {
            _ = model.detail?.title
            _ = model.offline?.title
            _ = model.player.isPlaying
            _ = model.player.currentTime
            _ = model.player.duration
        } apply: { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    private func refresh() {
        guard let model else { return }
        let player = model.player
        titleLabel.text = model.detail?.title ?? model.offline?.title ?? model.card.title
        timeLabel.text = "\(Int(player.currentTime).durationText) / \(Int(player.duration).durationText)"

        let playConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        let icon = player.isPlaying ? "pause.fill" : "play.fill"
        playButton.setImage(UIImage(systemName: icon, withConfiguration: playConfig), for: .normal)
        playButton.accessibilityLabel = player.isPlaying ? "暂停" : "播放"

        progressFill.backgroundColor = Theme.currentUIAccent
        updateProgressFrame()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let closeW: CGFloat = 34
        let btnW: CGFloat = 38
        closeButton.frame = CGRect(x: b.width - 6 - closeW, y: 0, width: closeW, height: b.height)
        forwardButton.frame = CGRect(x: closeButton.frame.minX - btnW, y: 0, width: btnW, height: b.height)
        playButton.frame = CGRect(x: forwardButton.frame.minX - btnW, y: 0, width: btnW, height: b.height)

        let textX: CGFloat = 84 // 10pt margin + 64pt video thumb + 10pt gap
        let textW = max(0, playButton.frame.minX - textX - 6)
        titleLabel.frame = CGRect(x: textX, y: 10, width: textW, height: 18)
        timeLabel.frame = CGRect(x: textX, y: 30, width: textW, height: 15)

        progressTrack.frame = CGRect(x: 22, y: b.height - 2, width: max(0, b.width - 44), height: 2)
        updateProgressFrame()
    }

    private func updateProgressFrame() {
        guard let player = model?.player else { return }
        let fraction = player.duration > 0 ? CGFloat(min(max(player.currentTime / player.duration, 0), 1)) : 0
        progressFill.frame = CGRect(x: 0, y: 0, width: progressTrack.bounds.width * fraction, height: 2)
    }

    @objc private func togglePlay() {
        model?.player.togglePlay()
    }

    @objc private func seekForward() {
        guard let player = model?.player else { return }
        player.seek(seconds: player.currentTime + 10)
    }

    @objc private func closeMini() {
        VideoStage.shared.close()
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let loc = gesture.location(in: self)
        if loc.x < playButton.frame.minX {
            VideoStage.shared.expand()
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let t = gesture.translation(in: window)
        let translation = CGSize(width: t.x, height: t.y)
        switch gesture.state {
        case .began, .changed:
            VideoStage.shared.miniDragChanged(translation)
        case .ended:
            let v = gesture.velocity(in: window)
            VideoStage.shared.miniDragEnded(translation, velocity: CGSize(width: v.x, height: v.y))
        case .cancelled, .failed:
            VideoStage.shared.miniDragEnded(.zero, velocity: .zero)
        default:
            break
        }
    }
}

extension View {
    /// SwiftUI 常规页保留的兼容修饰器（UIKit 托管容器已自动加 additionalSafeAreaInsets）
    func miniPlayerInset(_ height: CGFloat = 68) -> some View {
        self
    }
}
