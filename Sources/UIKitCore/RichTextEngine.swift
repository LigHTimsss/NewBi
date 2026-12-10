import UIKit

/// 纯 TextKit 2 富文本后台解析与排版高度缓存引擎：
/// - 严禁触发 UITextView.layoutManager（不退回 TextKit 1 兼容模式）
/// - 缓存仅存放不可变 Token 模板与测量高度，绝不共享可变 NSTextAttachment 实例
/// - 缓存键覆盖内容版本、列宽、字号与界面动态字号
enum RichTextEngine {
    enum Token: Sendable {
        case text(String, link: URL?)
        case emote(key: String, urlString: String)
    }

    struct Template: Sendable {
        let tokens: [Token]
        let emoteURLStrings: [String: String]
    }

    private final class TemplateBox: @unchecked Sendable {
        let value: Template
        init(_ value: Template) { self.value = value }
    }

    private final class HeightBox: @unchecked Sendable {
        let value: CGFloat
        init(_ value: CGFloat) { self.value = value }
    }

    nonisolated(unsafe) private static let templateCache: NSCache<NSString, TemplateBox> = {
        let cache = NSCache<NSString, TemplateBox>()
        cache.countLimit = 800
        return cache
    }()

    nonisolated(unsafe) private static let heightCache: NSCache<NSString, HeightBox> = {
        let cache = NSCache<NSString, HeightBox>()
        cache.countLimit = 1200
        return cache
    }()

    static let linkAttributeKey = NSAttributedString.Key("NewBiRichTextLink")

    /// 生成稳定缓存键（纯值，可跨线程使用）
    static func templateKey(message: String, emotes: [String: String], links: RichText.Links) -> String {
        let emoteKeys = emotes.keys.sorted().joined(separator: ",")
        let mentions = links.mentions.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        let jumps = links.jumps.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        return "\(links.timestamps ? 1 : 0)|\(emoteKeys)|\(mentions)|\(jumps)|\(message)"
    }

    /// 线程安全的模板解析（可直接在后台并发队列预热，也可同步命中缓存）
    static func template(message: String, emotes: [String: String], links: RichText.Links) -> Template {
        let key = templateKey(message: message, emotes: emotes, links: links) as NSString
        if let hit = templateCache.object(forKey: key) {
            return hit.value
        }
        let built = parseTemplate(message: message, emotes: emotes, links: links)
        templateCache.setObject(TemplateBox(built), forKey: key)
        return built
    }

    /// 为单个 RichTextView 构建独立的 NSAttributedString 与私有附件映射（不共享可变附件）
    @MainActor
    static func buildAttributedString(
        from template: Template,
        fontSize: CGFloat,
        textColor: UIColor,
        linkColor: UIColor,
        scale: CGFloat
    ) -> (attributed: NSMutableAttributedString, attachments: [(key: String, url: URL, attachment: NSTextAttachment, range: NSRange)]) {
        let font = UIFont.systemFont(ofSize: fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3

        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ]

        let result = NSMutableAttributedString()
        var pendingAttachments: [(key: String, url: URL, attachment: NSTextAttachment, range: NSRange)] = []
        let emotePoint = round(fontSize * 1.35)
        let emoteYOffset = round(-fontSize * 0.22)
        let emoteBounds = CGRect(x: 0, y: emoteYOffset, width: emotePoint, height: emotePoint)
        let pixel = emotePoint * max(scale, 2.0)

        for token in template.tokens {
            switch token {
            case .text(let chunk, let link):
                var attrs = baseAttrs
                if let link {
                    attrs[.foregroundColor] = linkColor
                    attrs[linkAttributeKey] = link
                }
                result.append(NSAttributedString(string: chunk, attributes: attrs))

            case .emote(let key, let urlString):
                let attachment = NSTextAttachment()
                attachment.bounds = emoteBounds
                let requestURL = urlString.biliResized(CGSize(width: pixel, height: pixel))
                if let requestURL, let cached = ImageMemory.shared.image(for: requestURL) {
                    attachment.image = cached
                } else {
                    attachment.image = Self.transparentPlaceholder
                }
                let range = NSRange(location: result.length, length: 1)
                let piece = NSMutableAttributedString(attachment: attachment)
                piece.addAttributes(baseAttrs, range: NSRange(location: 0, length: 1))
                result.append(piece)
                if let requestURL, attachment.image === Self.transparentPlaceholder {
                    pendingAttachments.append((key, requestURL, attachment, range))
                }
            }
        }
        return (result, pendingAttachments)
    }

    /// TextKit 2 精确测量高度（与 UITextView 渲染管线 100% 一致），并按 `(contentKey, width, fontSize, dynamicType)` 缓存
    @MainActor
    static func measureHeight(
        message: String,
        emotes: [String: String],
        links: RichText.Links,
        width: CGFloat,
        fontSize: CGFloat,
        traitCollection: UITraitCollection
    ) -> CGFloat {
        let clampedWidth = max(1, floor(width))
        let contentKey = templateKey(message: message, emotes: emotes, links: links)
        let cacheKey = "\(contentKey)|w=\(Int(clampedWidth))|f=\(Int(fontSize * 10))|dt=\(traitCollection.preferredContentSizeCategory.rawValue)" as NSString
        if let hit = heightCache.object(forKey: cacheKey) {
            return hit.value
        }
        let tpl = template(message: message, emotes: emotes, links: links)
        let built = buildAttributedString(
            from: tpl,
            fontSize: fontSize,
            textColor: .label,
            linkColor: .label,
            scale: traitCollection.displayScale
        )
        let height = measureTextKit2Height(attributed: built.attributed, width: clampedWidth)
        heightCache.setObject(HeightBox(height), forKey: cacheKey)
        return height
    }

    /// 纯 TextKit 2 测量（NSTextContentStorage + NSTextLayoutManager + NSTextContainer）
    @MainActor
    static func measureTextKit2Height(attributed: NSAttributedString, width: CGFloat) -> CGFloat {
        let contentStorage = NSTextContentStorage()
        contentStorage.attributedString = attributed
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.textContainer = container
        layoutManager.ensureLayout(for: layoutManager.documentRange)

        var maxY: CGFloat = 0
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: [.ensuresLayout]) { fragment in
            maxY = max(maxY, fragment.layoutFragmentFrame.maxY)
            return true
        }
        return ceil(max(maxY, 18))
    }

    /// 后台预热一批富文本模板（仅做正则与分词，不接触 UIKit 对象）
    static func preheatTemplates(_ items: [(message: String, emotes: [String: String], links: RichText.Links)]) {
        guard !items.isEmpty else { return }
        Task.detached(priority: .utility) {
            for item in items {
                guard !Task.isCancelled else { return }
                _ = RichTextEngine.template(message: item.message, emotes: item.emotes, links: item.links)
            }
        }
    }

    @MainActor
    private static let transparentPlaceholder: UIImage = {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        return renderer.image { _ in }
    }()

    // MARK: 模板解析

    private static func parseTemplate(message: String, emotes: [String: String], links: RichText.Links) -> Template {
        let emoteKeys = Set(emotes.keys)
        var rawSegments: [(isEmote: Bool, text: String)] = []

        if emoteKeys.isEmpty {
            rawSegments = [(false, message)]
        } else {
            var rest = message[...]
            while let range = rest.firstRange(of: /\[[^\[\]]{1,24}\]/) {
                let key = String(rest[range])
                if emoteKeys.contains(key) {
                    if range.lowerBound > rest.startIndex {
                        rawSegments.append((false, String(rest[..<range.lowerBound])))
                    }
                    rawSegments.append((true, key))
                } else {
                    rawSegments.append((false, String(rest[..<range.upperBound])))
                }
                rest = rest[range.upperBound...]
            }
            if !rest.isEmpty {
                rawSegments.append((false, String(rest)))
            }
        }

        var tokens: [Token] = []
        for seg in rawSegments {
            if seg.isEmote, let url = emotes[seg.text] {
                tokens.append(.emote(key: seg.text, urlString: url))
            } else {
                tokens.append(contentsOf: scanLinks(in: seg.text, links: links))
            }
        }
        return Template(tokens: tokens, emoteURLStrings: emotes)
    }

    private static func scanLinks(in text: String, links: RichText.Links) -> [Token] {
        var matches: [(range: Range<String.Index>, url: URL)] = []
        func add(_ range: Range<String.Index>, _ url: URL?) {
            guard let url, !matches.contains(where: { $0.range.overlaps(range) }) else { return }
            matches.append((range, url))
        }
        for (name, mid) in links.mentions {
            var start = text.startIndex
            while let range = text.range(of: "@" + name, range: start..<text.endIndex) {
                add(range, AppLink.space(mid))
                start = range.upperBound
            }
        }
        for match in text.matches(of: /https?:\/\/[^\s，。！？、；）)】」]+/) {
            add(match.range, AppLink.web(String(text[match.range])))
        }
        for match in text.matches(of: /BV[0-9A-Za-z]{10}/) {
            add(match.range, AppLink.video(String(text[match.range])))
        }
        if links.timestamps {
            for match in text.matches(of: /\b(?:(\d{1,2}):)?([0-5]?\d):([0-5]\d)\b/) {
                let hours = match.output.1.flatMap { Int($0) } ?? 0
                let seconds = hours * 3600 + (Int(match.output.2) ?? 0) * 60 + (Int(match.output.3) ?? 0)
                add(match.range, AppLink.seek(seconds))
            }
        }
        for (keyword, target) in links.jumps where !keyword.isEmpty {
            if let range = text.range(of: keyword) { add(range, AppLink.web(target)) }
        }

        guard !matches.isEmpty else { return [.text(text, link: nil)] }
        matches.sort { $0.range.lowerBound < $1.range.lowerBound }
        var result: [Token] = []
        var cursor = text.startIndex
        for (range, url) in matches {
            if cursor < range.lowerBound {
                result.append(.text(String(text[cursor..<range.lowerBound]), link: nil))
            }
            result.append(.text(String(text[range]), link: url))
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            result.append(.text(String(text[cursor...]), link: nil))
        }
        return result
    }
}

/// 纯 TextKit 2 富文本视图：
/// - 绝不访问 `layoutManager`，始终停留在 TextKit 2
/// - 异步表情回填仅修改当前视图私有 `NSTextAttachment.image`，不污染共享缓存、不引起行高跳动
@MainActor
final class RichTextView: UIView {
    private let textView: UITextView
    private var emoteTask: Task<Void, Never>?
    private var currentKey: String?
    var onOpenLink: ((URL) -> Void)?

    override init(frame: CGRect = .zero) {
        // 显式使用 TextKit 2 初始化
        self.textView = UITextView(usingTextLayoutManager: true)
        super.init(frame: frame)

        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.isSelectable = true
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.dataDetectorTypes = []
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.setContentHuggingPriority(.required, for: .vertical)
        textView.setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        textView.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        emoteTask?.cancel()
    }

    func configure(
        message: String,
        emotes: [String: String],
        links: RichText.Links = RichText.Links(),
        fontSize: CGFloat = 15,
        textColor: UIColor = .label,
        linkColor: UIColor? = nil
    ) {
        let key = RichTextEngine.templateKey(message: message, emotes: emotes, links: links) + "|f=\(fontSize)|style=\(traitCollection.userInterfaceStyle.rawValue)"
        if currentKey == key, textView.attributedText?.length ?? 0 > 0 {
            return
        }
        emoteTask?.cancel()
        emoteTask = nil
        currentKey = key

        let resolvedLinkColor = linkColor ?? Theme.currentUIAccent.accentText(for: traitCollection.userInterfaceStyle)
        let template = RichTextEngine.template(message: message, emotes: emotes, links: links)
        let scale = max(traitCollection.displayScale, 2.0)
        let built = RichTextEngine.buildAttributedString(
            from: template,
            fontSize: fontSize,
            textColor: textColor,
            linkColor: resolvedLinkColor,
            scale: scale
        )
        textView.attributedText = built.attributed
        textView.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()

        guard !built.attachments.isEmpty else { return }
        let pixel = round(fontSize * 1.35) * scale
        let expectedKey = key
        let pending = built.attachments

        emoteTask = Task { [weak self] in
            var fetchedImages: [URL: UIImage] = [:]
            let uniqueURLs = Array(Set(pending.map(\.url)))
            await withTaskGroup(of: (URL, UIImage?).self) { group in
                for url in uniqueURLs {
                    group.addTask { (url, await ImagePipeline.shared.image(for: url, maxPixel: pixel)) }
                }
                for await (url, img) in group {
                    if let img { fetchedImages[url] = img }
                }
            }
            guard !Task.isCancelled, let self, self.currentKey == expectedKey, !fetchedImages.isEmpty else { return }
            for entry in pending {
                if let img = fetchedImages[entry.url] {
                    entry.attachment.image = img
                }
            }
            // 使用 TextKit 2 API 触发显示重绘，绝不访问 layoutManager
            if let tlm = self.textView.textLayoutManager {
                tlm.invalidateLayout(for: tlm.documentRange)
            }
            self.textView.setNeedsDisplay()
            self.textView.invalidateIntrinsicContentSize()
            self.invalidateIntrinsicContentSize()
        }
    }

    func reset() {
        emoteTask?.cancel()
        emoteTask = nil
        currentKey = nil
        textView.attributedText = nil
        textView.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        textView.intrinsicContentSize
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended,
              let tlm = textView.textLayoutManager,
              let contentStorage = tlm.textContentManager as? NSTextContentStorage,
              let attributed = contentStorage.attributedString else { return }

        let point = gesture.location(in: textView)
        guard let fragment = tlm.textLayoutFragment(for: point) else { return }
        let localPoint = CGPoint(x: point.x - fragment.layoutFragmentFrame.minX, y: point.y - fragment.layoutFragmentFrame.minY)
        guard let line = fragment.textLineFragments.first(where: { $0.typographicBounds.contains(localPoint) }) else { return }
        let charIndexInLine = line.characterIndex(for: localPoint)
        let fragmentOffset = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
        let index = fragmentOffset + line.characterRange.location + charIndexInLine
        guard index >= 0, index < attributed.length else { return }
        if let url = attributed.attribute(RichTextEngine.linkAttributeKey, at: index, effectiveRange: nil) as? URL {
            if let onOpenLink {
                onOpenLink(url)
            } else {
                AppRouter.shared.handleAppLink(url)
            }
        }
    }
}
