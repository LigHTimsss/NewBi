import SwiftUI
import UIKit
import ImageIO

/// 解码好的图片的内存缓存，主线程可同步读：滚回来的卡片、舞台上的封面在第一帧就有图，不闪、不再淡入一次。
/// NSCache 本身线程安全，管线（后台）写、视图（主线程）读。
final class ImageMemory: @unchecked Sendable {
    static let shared = ImageMemory()

    private let exact = NSCache<NSURL, UIImage>()
    /// 同一张图（去掉尺寸后缀）最近解码过的任意尺寸：要的尺寸还在路上时先拿它顶上
    private final class Preview {
        let image: UIImage
        let cropped: Bool
        init(_ image: UIImage, url: URL) {
            self.image = image
            cropped = url.lastPathComponent.contains("_1c.")
        }
    }
    private let anySize = NSCache<NSString, Preview>()

    init() {
        exact.totalCostLimit = 80 * 1024 * 1024
        anySize.totalCostLimit = 30 * 1024 * 1024
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            // 收到内存警告时优先清空二级预览缓存，减轻主缓存淘汰压力
            self?.anySize.removeAllObjects()
        }
    }

    func image(for url: URL) -> UIImage? {
        exact.object(forKey: url as NSURL)
    }

    /// 清理存储空间时一并清掉内存里的图
    func removeAll() {
        exact.removeAllObjects()
        anySize.removeAllObjects()
    }

    func anySize(for url: URL, allowCropped: Bool = true) -> UIImage? {
        guard let preview = anySize.object(forKey: Self.base(url)), allowCropped || !preview.cropped else { return nil }
        return preview.image
    }

    func store(_ image: UIImage, for url: URL) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        exact.setObject(image, forKey: url as NSURL, cost: cost)
        anySize.setObject(Preview(image, url: url), forKey: Self.base(url), cost: cost)
    }

    /// 同一张图的「任意尺寸」键：B 站图去掉 `@…` 尺寸后缀；本地文件去掉 `#宽x高` 尺寸标记
    private static func base(_ url: URL) -> NSString {
        if url.isFileURL { return url.path as NSString }
        let string = url.absoluteString
        guard let at = string.firstIndex(of: "@") else { return string as NSString }
        return String(string[..<at]) as NSString
    }
}

/// 预取请求方身份：按请求方引用计数取消，避免列表 A 取消列表 B 仍在等待的同 URL 图片
struct PrefetchOwnerID: Hashable, Sendable {
    let rawValue: UUID
    init() { rawValue = UUID() }
    static let anonymous = PrefetchOwnerID()
}

/// 轻量图片管线：URLCache 磁盘缓存 + 内存缓存（ImageMemory）+ ImageIO 下采样。
/// - 同一地址同时只下载一次；显示中的请求离屏且没有别人在等时取消下载
/// - 预取按请求方（PrefetchOwnerID）计数，支持 UICollectionViewDataSourcePrefetching 精准取消
actor ImagePipeline {
    static let shared = ImagePipeline()

    private struct Entry {
        let task: Task<UIImage?, Never>
        /// 正在等它的显示请求数
        var consumers: Int
        /// 正在等待它的预取请求方集合
        var prefetchOwners: Set<PrefetchOwnerID>
        var isPrefetched: Bool { !prefetchOwners.isEmpty }
    }

    private struct QueuedPrefetch {
        let url: URL
        let maxPixel: CGFloat
        var owners: Set<PrefetchOwnerID>
    }

    private static let maxPrefetching = 4
    private static let prefetchBacklog = 48

    private let session: URLSession
    /// 图片的磁盘缓存（200 MB），「设置 → 清理存储空间」里显示和清理
    private let diskCache = URLCache(memoryCapacity: 0, diskCapacity: 200 * 1024 * 1024)
    private var inflight: [URL: Entry] = [:]
    private var prefetchQueue: [QueuedPrefetch] = []
    private var prefetching = 0

    init() {
        let config = URLSessionConfiguration.default
        config.urlCache = diskCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpAdditionalHeaders = ["Referer": "https://www.bilibili.com/"]
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)
    }

    /// 图片磁盘缓存占用（字节）
    func diskUsage() -> Int { diskCache.currentDiskUsage }

    /// 清掉磁盘和内存里的图片缓存（之后用到再重新下载）
    func clearCache() {
        diskCache.removeAllCachedResponses()
        ImageMemory.shared.removeAll()
    }

    func image(for url: URL, maxPixel: CGFloat, priority: TaskPriority = .userInitiated) async -> UIImage? {
        if let cached = ImageMemory.shared.image(for: url) { return cached }
        let task: Task<UIImage?, Never>
        if var entry = inflight[url] {
            entry.consumers += 1
            inflight[url] = entry
            task = entry.task
        } else {
            task = load(url, maxPixel: maxPixel, priority: priority)
            inflight[url] = Entry(task: task, consumers: 1, prefetchOwners: [])
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(url, task) }
        }
    }

    /// 预取：按请求方登记，列表新一页到达或 UICollectionViewDataSourcePrefetching 触发时调用
    func prefetch(_ urls: [URL], maxPixel: CGFloat, owner: PrefetchOwnerID = .anonymous) {
        for url in urls where ImageMemory.shared.image(for: url) == nil {
            if var existing = inflight[url] {
                existing.prefetchOwners.insert(owner)
                inflight[url] = existing
                continue
            }
            if let idx = prefetchQueue.firstIndex(where: { $0.url == url }) {
                prefetchQueue[idx].owners.insert(owner)
            } else {
                prefetchQueue.append(QueuedPrefetch(url: url, maxPixel: maxPixel, owners: [owner]))
            }
        }
        if prefetchQueue.count > Self.prefetchBacklog {
            prefetchQueue.removeFirst(prefetchQueue.count - Self.prefetchBacklog)
        }
        pumpPrefetch()
    }

    /// 按请求方取消预取：仅当没有其他请求方且没有正在显示的 consumer 时才取消在途下载
    func cancelPrefetch(_ urls: [URL], owner: PrefetchOwnerID) {
        let targets = Set(urls)
        guard !targets.isEmpty else { return }

        // 1. 清理排队中的预取
        var idx = prefetchQueue.count - 1
        while idx >= 0 {
            if targets.contains(prefetchQueue[idx].url) {
                prefetchQueue[idx].owners.remove(owner)
                if prefetchQueue[idx].owners.isEmpty {
                    prefetchQueue.remove(at: idx)
                }
            }
            idx -= 1
        }

        // 2. 释放进行中的预取引用
        for url in targets {
            guard var entry = inflight[url] else { continue }
            entry.prefetchOwners.remove(owner)
            if entry.consumers <= 0 && entry.prefetchOwners.isEmpty {
                entry.task.cancel()
                inflight[url] = nil
            } else {
                inflight[url] = entry
            }
        }
    }

    /// 页面销毁时释放该请求方的全部预取引用
    func cancelAllPrefetches(owner: PrefetchOwnerID) {
        var idx = prefetchQueue.count - 1
        while idx >= 0 {
            prefetchQueue[idx].owners.remove(owner)
            if prefetchQueue[idx].owners.isEmpty {
                prefetchQueue.remove(at: idx)
            }
            idx -= 1
        }
        for (url, var entry) in inflight {
            guard entry.prefetchOwners.remove(owner) != nil else { continue }
            if entry.consumers <= 0 && entry.prefetchOwners.isEmpty {
                entry.task.cancel()
                inflight[url] = nil
            } else {
                inflight[url] = entry
            }
        }
    }

    private func pumpPrefetch() {
        while prefetching < Self.maxPrefetching, !prefetchQueue.isEmpty {
            let next = prefetchQueue.removeFirst()
            guard ImageMemory.shared.image(for: next.url) == nil, inflight[next.url] == nil else { continue }
            let task = load(next.url, maxPixel: next.maxPixel, priority: .utility)
            inflight[next.url] = Entry(task: task, consumers: 0, prefetchOwners: next.owners)
            prefetching += 1
            Task {
                _ = await task.value
                self.prefetchFinished()
            }
        }
    }

    private func prefetchFinished() {
        prefetching = max(0, prefetching - 1)
        pumpPrefetch()
    }

    /// 下载、解码都放到后台，不占用 actor 串行队列，也不占主线程；结束时自己从 inflight 里摘掉
    private func load(_ url: URL, maxPixel: CGFloat, priority: TaskPriority) -> Task<UIImage?, Never> {
        let session = session
        let task = Task.detached(priority: priority) { () -> UIImage? in
            let image: UIImage?
            if url.isFileURL {
                image = Self.downsample(file: URL(filePath: url.path), maxPixel: maxPixel)
            } else {
                guard let (data, _) = try? await session.data(from: url), !Task.isCancelled else { return nil }
                image = Self.downsample(data, maxPixel: maxPixel)
            }
            if let image { ImageMemory.shared.store(image, for: url) }
            return image
        }
        Task { [weak self] in
            _ = await task.value
            await self?.finished(url, task)
        }
        return task
    }

    private func finished(_ url: URL, _ task: Task<UIImage?, Never>) {
        if inflight[url]?.task == task { inflight[url] = nil }
    }

    /// 显示请求离屏：没人再等这张图（也没有预取方持有）就取消下载
    private func leave(_ url: URL, _ task: Task<UIImage?, Never>) {
        guard var entry = inflight[url], entry.task == task else { return }
        entry.consumers -= 1
        if entry.consumers <= 0, !entry.isPrefetched {
            task.cancel()
            inflight[url] = nil
        } else {
            inflight[url] = entry
        }
    }

    private static func downsample(file url: URL, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    private static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    private static func thumbnail(_ source: CGImageSource, maxPixel: CGFloat) -> UIImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// SwiftUI 远程图片（供常规低频 SwiftUI 页面使用；高频列表请使用 UIKit 的 `RemoteImageView`）
struct RemoteImage: View {
    let url: String?
    let size: CGSize
    var fill = true
    var cropOnServer = true
    var background: Color = Theme.card
    @State private var loaded: Loaded?
    @Environment(\.displayScale) private var scale

    private struct Loaded {
        let url: URL
        let image: UIImage
    }

    var body: some View {
        let request = Self.request(url, size: size, scale: scale, fill: fill && cropOnServer)
        let memory = ImageMemory.shared
        let shown = image(for: request)
        background
            .overlay {
                if let shown {
                    Image(uiImage: shown)
                        .resizable()
                        .aspectRatio(contentMode: fill ? .fill : .fit)
                        .transition(.opacity.animation(Motion.micro))
                }
            }
            .clipped()
            .task(id: request) {
                guard let request, memory.image(for: request) == nil else { return }
                let pixel = CGSize(width: size.width * scale, height: size.height * scale)
                if let image = await ImagePipeline.shared.image(for: request, maxPixel: max(pixel.width, pixel.height)),
                   !Task.isCancelled {
                    loaded = Loaded(url: request, image: image)
                }
            }
    }

    private func image(for request: URL?) -> UIImage? {
        if let loaded, loaded.url == request { return loaded.image }
        guard let request else { return nil }
        return ImageMemory.shared.image(for: request) ?? ImageMemory.shared.anySize(for: request, allowCropped: fill)
    }

    /// 实际请求的地址（服务端按像素裁好）：显示和预取用同一套规则，才能命中同一份缓存
    static func request(_ url: String?, size: CGSize, scale: CGFloat, fill: Bool = true) -> URL? {
        let pixel = CGSize(width: size.width * scale, height: size.height * scale)
        if let url, url.hasPrefix("file:"), var components = URLComponents(string: url) {
            components.fragment = "\(Int(pixel.width))x\(Int(pixel.height))"
            return components.url
        }
        return fill ? url?.biliResized(pixel) : url?.biliResized(width: pixel.width)
    }

    /// 预取一批封面（和显示时同样的尺寸）
    static func prefetch(_ urls: [String], size: CGSize, scale: CGFloat, owner: PrefetchOwnerID = .anonymous) {
        let requests = urls.compactMap { request($0, size: size, scale: scale) }
        guard !requests.isEmpty else { return }
        let maxPixel = max(size.width, size.height) * scale
        Task { await ImagePipeline.shared.prefetch(requests, maxPixel: maxPixel, owner: owner) }
    }

    static func cancelPrefetch(_ urls: [String], size: CGSize, scale: CGFloat, owner: PrefetchOwnerID) {
        let requests = urls.compactMap { request($0, size: size, scale: scale) }
        guard !requests.isEmpty else { return }
        Task { await ImagePipeline.shared.cancelPrefetch(requests, owner: owner) }
    }
}

extension String {
    /// B 站图床支持 `@{w}w_{h}h_1c.webp` 服务端裁剪：省流量、省解码
    func biliResized(_ pixel: CGSize) -> URL? {
        guard let base = biliBase else { return nil }
        return URL(string: base + "@\(Int(pixel.width))w_\(Int(pixel.height))h_1c.webp")
    }

    /// 只限宽、保持原比例（大图查看）
    func biliResized(width: CGFloat) -> URL? {
        guard let base = biliBase else { return nil }
        return URL(string: base + "@\(Int(width))w.webp")
    }

    private var biliBase: String? {
        guard !isEmpty else { return nil }
        var base = hasPrefix("//") ? "https:" + self : self
        base = base.replacingOccurrences(of: "http://", with: "https://")
        if let at = base.firstIndex(of: "@") { base = String(base[..<at]) }
        return base
    }
}
