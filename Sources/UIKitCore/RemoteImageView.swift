import UIKit

/// 高性能 UIKit 远程图片视图：
/// - 主线程同步命中 `ImageMemory`（零闪烁、零异步跳转）
/// - 每次 `configure` 均核验 URL（覆盖 `reconfigureItems` 不走 `prepareForReuse()` 的场景）
/// - `cancel()` / `prepareForReuse()` 立即取消在途请求，杜绝快速 Fling 复用错图
@MainActor
final class RemoteImageView: UIImageView {
    private var currentRequestURL: URL?
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        backgroundColor = Theme.uiCard
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    func configure(
        url urlString: String?,
        size: CGSize,
        fill: Bool = true,
        cropOnServer: Bool = true,
        placeholderColor: UIColor? = nil
    ) {
        contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        if let placeholderColor { backgroundColor = placeholderColor }

        let scale = max(traitCollection.displayScale, 2.0)
        let requestURL = RemoteImage.request(urlString, size: size, scale: scale, fill: fill && cropOnServer)

        // 同一请求且已有精确图像，零开销直接返回（覆盖 reconfigureItems 场景）
        if requestURL == currentRequestURL, let requestURL, ImageMemory.shared.image(for: requestURL) != nil {
            if image == nil {
                image = ImageMemory.shared.image(for: requestURL)
            }
            return
        }

        // URL 变化或清空：立即取消旧任务
        loadTask?.cancel()
        loadTask = nil
        currentRequestURL = requestURL

        guard let requestURL else {
            image = nil
            return
        }

        // 1. 同步命中精确尺寸内存缓存：首帧直出
        if let exact = ImageMemory.shared.image(for: requestURL) {
            image = exact
            return
        }

        // 2. 先用任意尺寸缓存顶上（防止留白），同时后台拉取精确尺寸
        image = ImageMemory.shared.anySize(for: requestURL, allowCropped: fill)

        let maxPixel = max(size.width * scale, size.height * scale)
        loadTask = Task { [weak self] in
            let fetched = await ImagePipeline.shared.image(for: requestURL, maxPixel: maxPixel)
            guard !Task.isCancelled, let self, self.currentRequestURL == requestURL else { return }
            if let fetched {
                self.image = fetched
            }
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
        currentRequestURL = nil
        image = nil
    }
}
