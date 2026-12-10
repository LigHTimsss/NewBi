import UIKit

/// 支持视频舞台按 bvid 实时查询可见封面视图的协议（防 Cell 复用错位）
@MainActor
protocol VideoCoverCellProtocol: AnyObject {
    var displayedBvid: String? { get }
    var transitionCoverView: UIView { get }
    var transitionCornerRadius: CGFloat { get }
}

extension VideoCoverCellProtocol {
    func makeTransitionDescriptor(in collectionView: UICollectionView, bvid: String) -> TransitionSourceDescriptor {
        let radius = transitionCornerRadius
        return TransitionSourceDescriptor(bvid: bvid, cornerRadius: radius) { [weak collectionView] in
            guard let collectionView else { return nil }
            for cell in collectionView.visibleCells {
                if let coverCell = cell as? VideoCoverCellProtocol, coverCell.displayedBvid == bvid {
                    return coverCell.transitionCoverView
                }
            }
            return nil
        }
    }
}

/// 首页 / 搜索 / 空间通用双列视频卡片（纯手工 `layoutSubviews()`，零 Auto Layout 热点）
@MainActor
final class VideoCardCell: UICollectionViewCell, VideoCoverCellProtocol {
    static let reuseID = "VideoCardCell"
    /// 两列：Pro Max 上 (430 - 16*2 - 10) / 2 = 194pt
    static let coverPixelSize = CGSize(width: 194, height: 118)
    static let coverAspect: CGFloat = 106.0 / 174.0

    private(set) var displayedBvid: String?
    var transitionCoverView: UIView { coverContainer }
    var transitionCornerRadius: CGFloat { 12 }

    private let coverContainer = UIView()
    private let coverImageView = RemoteImageView()
    private let gradientLayer = CAGradientLayer()
    private let statsLabel = UILabel()
    private let durationLabel = UILabel()
    private let titleLabel = UILabel()
    private let ownerLabel = UILabel()

    private var showsOwner = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear

        coverContainer.layer.cornerRadius = 12
        coverContainer.layer.cornerCurve = .continuous
        coverContainer.clipsToBounds = true
        coverContainer.backgroundColor = Theme.uiCard
        contentView.addSubview(coverContainer)

        coverContainer.addSubview(coverImageView)

        gradientLayer.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.62).cgColor]
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        coverContainer.layer.addSublayer(gradientLayer)

        statsLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statsLabel.textColor = .white
        statsLabel.lineBreakMode = .byTruncatingTail
        coverContainer.addSubview(statsLabel)

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        durationLabel.textColor = .white
        durationLabel.textAlignment = .right
        coverContainer.addSubview(durationLabel)

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)

        ownerLabel.font = .systemFont(ofSize: 12)
        ownerLabel.textColor = Theme.uiSecondaryText
        ownerLabel.numberOfLines = 1
        ownerLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(ownerLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        displayedBvid = nil
        coverContainer.isHidden = false
        coverImageView.cancel()
        titleLabel.text = nil
        ownerLabel.text = nil
        statsLabel.text = nil
        durationLabel.text = nil
    }

    func configure(card: VideoCard, showsOwner: Bool = true, showsPublication: Bool = false) {
        self.displayedBvid = card.bvid
        self.showsOwner = showsOwner
        coverContainer.isHidden = VideoStage.shared.isHidingSource(bvid: card.bvid, view: coverContainer)

        coverImageView.configure(url: card.pic, size: Self.coverPixelSize, fill: true)

        var statParts: [String] = []
        if let view = card.stat?.view { statParts.append("▶︎ \(view.biliCount)") }
        if let dm = card.stat?.danmaku { statParts.append("💬 \(dm.biliCount)") }
        statsLabel.text = statParts.joined(separator: "  ")
        durationLabel.text = card.duration > 0 ? card.duration.durationText : ""

        titleLabel.text = card.title

        if showsOwner, let owner = card.owner {
            if showsPublication, let date = VideoPublication.text(card.pubdate) {
                ownerLabel.text = "\(owner.name) · \(date)"
            } else {
                ownerLabel.text = owner.name
            }
            ownerLabel.isHidden = false
        } else {
            ownerLabel.text = nil
            ownerLabel.isHidden = true
        }

        accessibilityLabel = "\(card.title)，\(card.owner?.name ?? "")，\(card.duration.durationText)"
        setNeedsLayout()
    }

    /// 精确计算指定列宽下的固定高度，避免 Auto Layout 估算抖动
    static func height(forWidth width: CGFloat, showsOwner: Bool = true) -> CGFloat {
        let coverH = floor(width * coverAspect)
        let titleH: CGFloat = 36 // 固定 2 行高度，视觉齐整
        let ownerH: CGFloat = showsOwner ? 20 : 0
        return coverH + 7 + titleH + (showsOwner ? 4 + ownerH : 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let coverH = floor(w * Self.coverAspect)
        coverContainer.frame = CGRect(x: 0, y: 0, width: w, height: coverH)
        coverImageView.frame = coverContainer.bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = CGRect(x: 0, y: coverH - 32, width: w, height: 32)
        CATransaction.commit()

        let durW = min(64, ceil(durationLabel.intrinsicContentSize.width))
        durationLabel.frame = CGRect(x: w - 8 - durW, y: coverH - 20, width: durW, height: 15)
        statsLabel.frame = CGRect(x: 8, y: coverH - 20, width: max(0, w - 20 - durW), height: 15)

        let titleTop = coverH + 7
        let titleSize = titleLabel.sizeThatFits(CGSize(width: w, height: 36))
        titleLabel.frame = CGRect(x: 0, y: titleTop, width: w, height: min(36, ceil(titleSize.height)))

        if showsOwner {
            ownerLabel.frame = CGRect(x: 0, y: titleTop + 40, width: w, height: 16)
        }
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.contentView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            }
        }
    }
}

/// 首页首屏焦点位 Banner（手工 `layoutSubviews()`）
@MainActor
final class FeaturedBannerCell: UICollectionViewCell, VideoCoverCellProtocol {
    static let reuseID = "FeaturedBannerCell"
    static let bannerHeight: CGFloat = 196
    static let coverPixelSize = CGSize(width: 398, height: 196)

    private(set) var displayedBvid: String?
    var transitionCoverView: UIView { coverContainer }
    var transitionCornerRadius: CGFloat { 18 }

    private let coverContainer = UIView()
    private let coverImageView = RemoteImageView()
    private let gradientLayer = CAGradientLayer()
    private let titleLabel = UILabel()
    private let dateLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        coverContainer.layer.cornerRadius = 18
        coverContainer.layer.cornerCurve = .continuous
        coverContainer.clipsToBounds = true
        coverContainer.backgroundColor = Theme.uiCard
        contentView.addSubview(coverContainer)

        coverContainer.addSubview(coverImageView)

        gradientLayer.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.68).cgColor]
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        coverContainer.layer.addSublayer(gradientLayer)

        titleLabel.font = .serif(17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        coverContainer.addSubview(titleLabel)

        dateLabel.font = .systemFont(ofSize: 12)
        dateLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        dateLabel.numberOfLines = 1
        coverContainer.addSubview(dateLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        displayedBvid = nil
        coverContainer.isHidden = false
        coverImageView.cancel()
        titleLabel.text = nil
        dateLabel.text = nil
    }

    func configure(card: VideoCard) {
        displayedBvid = card.bvid
        coverContainer.isHidden = VideoStage.shared.isHidingSource(bvid: card.bvid, view: coverContainer)
        coverImageView.configure(url: card.pic, size: Self.coverPixelSize, fill: true)
        titleLabel.text = card.title
        if let date = VideoPublication.text(card.pubdate) {
            dateLabel.text = date
            dateLabel.isHidden = false
        } else {
            dateLabel.text = nil
            dateLabel.isHidden = true
        }
        accessibilityLabel = card.title
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        coverContainer.frame = bounds
        coverImageView.frame = bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = CGRect(x: 0, y: bounds.height - 84, width: bounds.width, height: 84)
        CATransaction.commit()

        let pad: CGFloat = 14
        let textW = bounds.width - pad * 2
        if dateLabel.isHidden {
            titleLabel.frame = CGRect(x: pad, y: bounds.height - pad - 22, width: textW, height: 22)
        } else {
            dateLabel.frame = CGRect(x: pad, y: bounds.height - pad - 15, width: textW, height: 15)
            titleLabel.frame = CGRect(x: pad, y: dateLabel.frame.minY - 4 - 22, width: textW, height: 22)
        }
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.contentView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            }
        }
    }
}

/// 横向紧凑视频行（搜索结果、相关推荐、历史记录、稍后再看、收藏夹共用，手工 `layoutSubviews()`）
@MainActor
final class CompactVideoRowCell: UICollectionViewCell, VideoCoverCellProtocol {
    static let reuseID = "CompactVideoRowCell"
    static let rowHeight: CGFloat = 96
    static let coverSize = CGSize(width: 136, height: 82)

    private(set) var displayedBvid: String?
    var transitionCoverView: UIView { coverContainer }
    var transitionCornerRadius: CGFloat { 10 }

    private let coverContainer = UIView()
    private let coverImageView = RemoteImageView()
    private let durationBadge = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let metaLabel = UILabel()
    private let separatorView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear

        coverContainer.layer.cornerRadius = 10
        coverContainer.layer.cornerCurve = .continuous
        coverContainer.clipsToBounds = true
        coverContainer.backgroundColor = Theme.uiCard
        contentView.addSubview(coverContainer)
        coverContainer.addSubview(coverImageView)

        durationBadge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        durationBadge.textColor = .white
        durationBadge.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        durationBadge.textAlignment = .center
        durationBadge.layer.cornerRadius = 4
        durationBadge.clipsToBounds = true
        coverContainer.addSubview(durationBadge)

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = Theme.uiSecondaryText
        subtitleLabel.numberOfLines = 1
        contentView.addSubview(subtitleLabel)

        metaLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        metaLabel.textColor = Theme.uiSecondaryText
        metaLabel.numberOfLines = 1
        contentView.addSubview(metaLabel)

        separatorView.backgroundColor = Theme.uiSeparator
        contentView.addSubview(separatorView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        displayedBvid = nil
        coverContainer.isHidden = false
        coverImageView.cancel()
        titleLabel.text = nil
        titleLabel.attributedText = nil
        subtitleLabel.text = nil
        metaLabel.text = nil
        durationBadge.text = nil
    }

    func configure(card: VideoCard, subtitle: String?, meta: String? = nil, showsSeparator: Bool = true) {
        configure(
            bvid: card.bvid,
            pic: card.pic,
            title: card.title,
            subtitle: subtitle,
            meta: meta,
            durationText: card.duration > 0 ? card.duration.durationText : nil,
            showsSeparator: showsSeparator
        )
    }

    func configure(
        bvid: String,
        pic: String?,
        title: String,
        attributedTitle: NSAttributedString? = nil,
        subtitle: String?,
        meta: String?,
        durationText: String?,
        showsSeparator: Bool = true
    ) {
        displayedBvid = bvid
        coverContainer.isHidden = VideoStage.shared.isHidingSource(bvid: bvid, view: coverContainer)
        coverImageView.configure(url: pic, size: Self.coverSize, fill: true)

        if let attributedTitle {
            titleLabel.attributedText = attributedTitle
        } else {
            titleLabel.text = title
        }
        subtitleLabel.text = subtitle
        metaLabel.text = meta

        if let durationText, !durationText.isEmpty {
            durationBadge.text = durationText
            durationBadge.isHidden = false
        } else {
            durationBadge.isHidden = true
        }
        separatorView.isHidden = !showsSeparator
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        let padX: CGFloat = 16
        let coverY = floor((b.height - Self.coverSize.height) / 2)
        coverContainer.frame = CGRect(x: padX, y: coverY, width: Self.coverSize.width, height: Self.coverSize.height)
        coverImageView.frame = coverContainer.bounds

        if !durationBadge.isHidden {
            let badgeW = ceil(durationBadge.intrinsicContentSize.width) + 8
            durationBadge.frame = CGRect(
                x: Self.coverSize.width - badgeW - 5,
                y: Self.coverSize.height - 18 - 5,
                width: badgeW,
                height: 18
            )
        }

        let textX = coverContainer.frame.maxX + 12
        let textW = max(0, b.width - textX - padX)
        let titleH = min(38, ceil(titleLabel.sizeThatFits(CGSize(width: textW, height: 38)).height))
        titleLabel.frame = CGRect(x: textX, y: coverY + 1, width: textW, height: titleH)
        metaLabel.frame = CGRect(x: textX, y: coverContainer.frame.maxY - 15, width: textW, height: 15)
        subtitleLabel.frame = CGRect(x: textX, y: metaLabel.frame.minY - 18, width: textW, height: 16)
        separatorView.frame = CGRect(x: textX, y: b.height - 0.5, width: b.width - textX, height: 0.5)
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.contentView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.98, y: 0.98) : .identity
            }
        }
    }
}

/// 为任意 VideoCard 构建原生 UIKit 长按菜单（稍后再看、分享、本人稿件删除）
@MainActor
enum VideoContextMenuBuilder {
    static func menu(for card: VideoCard, onDelete: (() -> Void)? = nil) -> UIMenu {
        var actions: [UIAction] = []
        actions.append(UIAction(title: "稍后再看", image: UIImage(systemName: "clock")) { _ in
            Task {
                do {
                    try await WatchLater.add(aid: card.id)
                    ToastCenter.shared.show("已添加到稍后再看")
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        })
        if !card.bvid.isEmpty {
            actions.append(UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                ShareCenter.shared.video(bvid: card.bvid, title: card.title)
            })
        }
        if let onDelete {
            actions.append(UIAction(title: "删除稿件", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                onDelete()
            })
        }
        return UIMenu(title: "", children: actions)
    }
}
