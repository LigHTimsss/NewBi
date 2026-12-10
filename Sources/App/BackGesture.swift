import UIKit

/// 侧滑返回：直接绑定到纯 UIKit `RootNavigationController`，不再需要 SwiftUI `BackGestureEnabler` 桥接。
/// 横屏全屏播放或视频舞台覆盖 App 时自动停用。
@MainActor
final class BackGesture: NSObject, UIGestureRecognizerDelegate {
    static let shared = BackGesture()

    private weak var navigation: UINavigationController?
    private weak var contentPop: UIGestureRecognizer?

    var isBlocked = false {
        didSet {
            guard isBlocked != oldValue else { return }
            navigation?.interactivePopGestureRecognizer?.isEnabled = !isBlocked
            contentPop?.isEnabled = !isBlocked
        }
    }

    func attach(to navigation: UINavigationController) {
        guard self.navigation !== navigation else { return }
        self.navigation = navigation
        navigation.interactivePopGestureRecognizer?.delegate = self
        navigation.interactivePopGestureRecognizer?.isEnabled = !isBlocked
        let key = "interactiveContentPopGestureRecognizer"
        if navigation.responds(to: NSSelectorFromString(key)),
           let gesture = navigation.value(forKey: key) as? UIGestureRecognizer {
            contentPop = gesture
            gesture.isEnabled = !isBlocked
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        !isBlocked && (navigation?.viewControllers.count ?? 0) > 1
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}
