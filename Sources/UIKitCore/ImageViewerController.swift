import UIKit
import Photos

/// 纯 UIKit 全屏大图浏览器（UIPageViewController + UIScrollView 双击/捏合缩放 + 下拉关闭 + 保存相册）
@MainActor
final class ImageViewerController: UIViewController {
    private let urls: [String]
    private var currentIndex: Int
    private let pageVC: UIPageViewController
    private let closeButton: GlassCircleUIButton
    private let saveButton: GlassCircleUIButton
    private let counterLabel = UILabel()

    init(urls: [String], initialIndex: Int = 0) {
        self.urls = urls
        self.currentIndex = min(max(0, initialIndex), max(0, urls.count - 1))
        self.pageVC = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 16])
        self.closeButton = GlassCircleUIButton(systemImage: "xmark", accessibilityLabel: "关闭图片", diameter: 40)
        self.saveButton = GlassCircleUIButton(systemImage: "arrow.down.to.line", accessibilityLabel: "保存到相册", diameter: 40)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        pageVC.dataSource = self
        pageVC.delegate = self
        addChild(pageVC)
        view.addSubview(pageVC.view)
        pageVC.didMove(toParent: self)

        if !urls.isEmpty {
            let initialPage = ZoomableImagePageController(url: urls[currentIndex], index: currentIndex)
            initialPage.onDismiss = { [weak self] in self?.dismiss(animated: true) }
            pageVC.setViewControllers([initialPage], direction: .forward, animated: false)
        }

        closeButton.onTap = { [weak self] in self?.dismiss(animated: true) }
        saveButton.onTap = { [weak self] in self?.saveCurrentImage() }
        view.addSubview(closeButton)
        view.addSubview(saveButton)

        counterLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        counterLabel.textColor = .white
        counterLabel.textAlignment = .center
        view.addSubview(counterLabel)
        updateCounter()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        pageVC.view.frame = view.bounds
        let topY = view.safeAreaInsets.top + 12
        closeButton.frame = CGRect(x: 16, y: topY, width: 40, height: 40)
        saveButton.frame = CGRect(x: view.bounds.width - 56, y: topY, width: 40, height: 40)
        counterLabel.frame = CGRect(x: 72, y: topY + 10, width: view.bounds.width - 144, height: 20)
    }

    private func updateCounter() {
        counterLabel.isHidden = urls.count <= 1
        counterLabel.text = "\(currentIndex + 1) / \(urls.count)"
    }

    private func saveCurrentImage() {
        guard urls.indices.contains(currentIndex) else { return }
        let urlString = urls[currentIndex]
        let width = view.bounds.width * max(traitCollection.displayScale, 2.0)
        guard let url = urlString.biliResized(width: max(width, 1600)) ?? URL(string: urlString) else { return }
        Task {
            guard let image = await ImagePipeline.shared.image(for: url, maxPixel: 4096) else {
                ToastCenter.shared.show("图片尚未加载完成")
                return
            }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                ToastCenter.shared.show("请在系统设置中允许 NewBi 添加照片")
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
                ToastCenter.shared.show("已保存到相册")
            } catch {
                ToastCenter.shared.show("保存失败：\(error.localizedDescription)")
            }
        }
    }

    static func present(from presenter: UIViewController?, urls: [String], index: Int = 0) {
        guard !urls.isEmpty, let presenter else { return }
        let vc = ImageViewerController(urls: urls, initialIndex: index)
        presenter.present(vc, animated: true)
    }
}

extension ImageViewerController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? ZoomableImagePageController, page.index > 0 else { return nil }
        let prev = ZoomableImagePageController(url: urls[page.index - 1], index: page.index - 1)
        prev.onDismiss = { [weak self] in self?.dismiss(animated: true) }
        return prev
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? ZoomableImagePageController, page.index + 1 < urls.count else { return nil }
        let next = ZoomableImagePageController(url: urls[page.index + 1], index: page.index + 1)
        next.onDismiss = { [weak self] in self?.dismiss(animated: true) }
        return next
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        if completed, let current = pageViewController.viewControllers?.first as? ZoomableImagePageController {
            currentIndex = current.index
            updateCounter()
        }
    }
}

@MainActor
private final class ZoomableImagePageController: UIViewController, UIScrollViewDelegate {
    let urlString: String
    let index: Int
    var onDismiss: (() -> Void)?

    private let scrollView = UIScrollView()
    private let imageView = RemoteImageView()

    init(url: String, index: Int) {
        self.urlString = url
        self.index = index
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)

        imageView.backgroundColor = .clear
        scrollView.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        if scrollView.zoomScale == 1.0 {
            imageView.frame = scrollView.bounds
        }
        imageView.configure(url: urlString, size: view.bounds.size, fill: false, cropOnServer: false, placeholderColor: .clear)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    @objc private func handleSingleTap() {
        onDismiss?()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: scrollView.bounds.width / 2.5, height: scrollView.bounds.height / 2.5)
            let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
            scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
        }
    }
}
