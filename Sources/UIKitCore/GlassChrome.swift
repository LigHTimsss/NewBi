import UIKit

/// iOS 26 原生 Liquid Glass 圆形按钮（保持 UIVisualEffectView 及其祖先 alpha 恒为 1）
@MainActor
final class GlassCircleUIButton: UIControl {
    private let effectView: UIVisualEffectView
    private let iconView = UIImageView()
    private let diameter: CGFloat
    var onTap: (() -> Void)?

    init(systemImage: String, accessibilityLabel: String, diameter: CGFloat = 40, onTap: (() -> Void)? = nil) {
        self.diameter = diameter
        self.onTap = onTap
        let glass = UIGlassEffect()
        glass.isInteractive = true
        self.effectView = UIVisualEffectView(effect: glass)
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))

        self.accessibilityLabel = accessibilityLabel
        self.isAccessibilityElement = true
        self.accessibilityTraits = .button

        effectView.isUserInteractionEnabled = false
        effectView.layer.cornerRadius = diameter / 2
        effectView.clipsToBounds = true
        addSubview(effectView)

        let config = UIImage.SymbolConfiguration(pointSize: diameter * 0.44, weight: .medium)
        iconView.image = UIImage(systemName: systemImage, withConfiguration: config)
        iconView.contentMode = .center
        iconView.tintColor = .label
        iconView.isUserInteractionEnabled = false
        effectView.contentView.addSubview(iconView)

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSystemImage(_ name: String) {
        let config = UIImage.SymbolConfiguration(pointSize: diameter * 0.44, weight: .medium)
        iconView.image = UIImage(systemName: name, withConfiguration: config)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: diameter, height: diameter)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        effectView.layer.cornerRadius = min(bounds.width, bounds.height) / 2
        iconView.frame = effectView.contentView.bounds
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            }
        }
    }

    @objc private func handleTap() {
        onTap?()
    }
}

/// iOS 26 原生玻璃圆形头像按钮（已登录显示头像，未登录显示人形图标）
@MainActor
final class GlassAvatarUIButton: UIControl {
    private let effectView: UIVisualEffectView
    private let avatarView = RemoteImageView()
    private let placeholderIcon = UIImageView()
    private let diameter: CGFloat
    var onTap: (() -> Void)?

    init(diameter: CGFloat = 40, onTap: (() -> Void)? = nil) {
        self.diameter = diameter
        self.onTap = onTap
        let glass = UIGlassEffect()
        glass.isInteractive = true
        self.effectView = UIVisualEffectView(effect: glass)
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))

        accessibilityLabel = "个人中心"
        isAccessibilityElement = true
        accessibilityTraits = .button

        effectView.isUserInteractionEnabled = false
        effectView.layer.cornerRadius = diameter / 2
        effectView.clipsToBounds = true
        addSubview(effectView)

        let config = UIImage.SymbolConfiguration(pointSize: diameter * 0.44, weight: .medium)
        placeholderIcon.image = UIImage(systemName: "person", withConfiguration: config)
        placeholderIcon.contentMode = .center
        placeholderIcon.tintColor = .label
        placeholderIcon.isUserInteractionEnabled = false
        effectView.contentView.addSubview(placeholderIcon)

        avatarView.isUserInteractionEnabled = false
        avatarView.layer.borderWidth = 0.5
        avatarView.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        avatarView.isHidden = true
        effectView.contentView.addSubview(avatarView)

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(avatarURL: String?) {
        if let avatarURL, !avatarURL.isEmpty {
            placeholderIcon.isHidden = true
            avatarView.isHidden = false
            avatarView.configure(url: avatarURL, size: CGSize(width: diameter, height: diameter), fill: true, placeholderColor: .clear)
        } else {
            avatarView.cancel()
            avatarView.isHidden = true
            placeholderIcon.isHidden = false
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: diameter, height: diameter)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        effectView.layer.cornerRadius = min(bounds.width, bounds.height) / 2
        placeholderIcon.frame = effectView.contentView.bounds
        let inset: CGFloat = 3
        let avatarRect = effectView.contentView.bounds.insetBy(dx: inset, dy: inset)
        avatarView.frame = avatarRect
        avatarView.layer.cornerRadius = min(avatarRect.width, avatarRect.height) / 2
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            }
        }
    }

    @objc private func handleTap() {
        onTap?()
    }
}

/// 红色未读角标
@MainActor
final class UnreadBadgeView: UIView {
    private let label = UILabel()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .systemRed
        layer.borderWidth = 1.5
        layer.borderColor = Theme.uiBackground.cgColor
        layer.cornerRadius = 8
        clipsToBounds = true
        isHidden = true

        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCount(_ count: Int) {
        guard count > 0 else {
            isHidden = true
            return
        }
        isHidden = false
        label.text = count > 99 ? "99+" : "\(count)"
        layer.borderColor = Theme.uiBackground.cgColor
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        guard !isHidden else { return .zero }
        let textSize = label.intrinsicContentSize
        let width = max(16, ceil(textSize.width) + (label.text?.count ?? 0 > 1 ? 8 : 0))
        return CGSize(width: width, height: 16)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        label.frame = bounds
    }
}

/// 全局玻璃提示条（保持 UIVisualEffectView alpha = 1，显隐走位移动画与 isHidden）
@MainActor
final class GlassToastView: UIView {
    private let effectView: UIVisualEffectView
    private let label = UILabel()
    private var dismissTask: Task<Void, Never>?

    override init(frame: CGRect = .zero) {
        let glass = UIGlassEffect()
        self.effectView = UIVisualEffectView(effect: glass)
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true

        effectView.clipsToBounds = true
        addSubview(effectView)

        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .label
        label.textAlignment = .center
        label.numberOfLines = 2
        effectView.contentView.addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ message: String?) {
        dismissTask?.cancel()
        dismissTask = nil
        guard let message, !message.isEmpty else {
            hide()
            return
        }
        label.text = message
        isHidden = false
        setNeedsLayout()
        layoutIfNeeded()
        transform = CGAffineTransform(translationX: 0, y: 18)
        UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.4, options: [.beginFromCurrentState]) {
            self.transform = .identity
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.hide()
            if ToastCenter.shared.message == message {
                ToastCenter.shared.message = nil
            }
        }
    }

    private func hide() {
        guard !isHidden else { return }
        UIView.animate(withDuration: 0.18, animations: {
            self.transform = CGAffineTransform(translationX: 0, y: 18)
        }, completion: { _ in
            self.isHidden = true
            self.transform = .identity
        })
    }

    override var intrinsicContentSize: CGSize {
        let maxW = UIScreen.main.bounds.width - 48
        let measured = label.sizeThatFits(CGSize(width: maxW - 32, height: 60))
        return CGSize(width: ceil(measured.width) + 32, height: max(36, ceil(measured.height) + 14))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        effectView.layer.cornerRadius = bounds.height / 2
        label.frame = effectView.contentView.bounds.insetBy(dx: 16, dy: 6)
    }
}

/// 列表独立 Footer 补充视图（与条目 Diff 解耦）
@MainActor
final class FeedFooterReusableView: UICollectionReusableView {
    static let reuseID = "FeedFooterReusableView"

    enum State: Equatable {
        case hidden
        case loading
        case end(String)
        case error(String)
    }

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let messageLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        spinner.hidesWhenStopped = true
        addSubview(spinner)

        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.textColor = Theme.uiSecondaryText
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 2
        addSubview(messageLabel)

        var config = UIButton.Configuration.tinted()
        config.title = "重试"
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
        retryButton.configuration = config
        retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)
        addSubview(retryButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ state: State, onRetry: (() -> Void)? = nil) {
        self.onRetry = onRetry
        switch state {
        case .hidden:
            spinner.stopAnimating()
            messageLabel.isHidden = true
            retryButton.isHidden = true
        case .loading:
            spinner.startAnimating()
            messageLabel.isHidden = true
            retryButton.isHidden = true
        case .end(let text):
            spinner.stopAnimating()
            messageLabel.text = text
            messageLabel.isHidden = false
            retryButton.isHidden = true
        case .error(let text):
            spinner.stopAnimating()
            messageLabel.text = text
            messageLabel.isHidden = false
            retryButton.isHidden = false
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let midX = bounds.midX
        spinner.center = CGPoint(x: midX, y: bounds.midY)
        if !retryButton.isHidden {
            let msgSize = messageLabel.sizeThatFits(CGSize(width: bounds.width - 32, height: 40))
            let btnSize = retryButton.intrinsicContentSize
            let totalH = msgSize.height + 8 + btnSize.height
            let startY = max(8, (bounds.height - totalH) / 2)
            messageLabel.frame = CGRect(x: 16, y: startY, width: bounds.width - 32, height: msgSize.height)
            retryButton.frame = CGRect(x: midX - btnSize.width / 2, y: startY + msgSize.height + 8, width: btnSize.width, height: btnSize.height)
        } else {
            messageLabel.frame = bounds.insetBy(dx: 16, dy: 8)
        }
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}
