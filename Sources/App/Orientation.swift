import UIKit
import OSLog

@MainActor
enum Orientation {
    private(set) static var allowed: UIInterfaceOrientationMask = .portrait
    private static var target: UIInterfaceOrientationMask = .portrait
    private static var revision = 0
    private static let logger = Logger(subsystem: "NewBi", category: "Orientation")

    static func lock(_ mask: UIInterfaceOrientationMask, preferred: UIInterfaceOrientationMask? = nil) {
        allowed = mask
        target = preferred ?? mask
        revision += 1
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        request(in: scene, mask: target, retry: true)
    }

    static func restore(in scene: UIWindowScene) {
        guard scene.activationState == .foregroundActive else { return }
        let current = scene.effectiveGeometry.interfaceOrientation
        let mask: UIInterfaceOrientationMask = current == .landscapeLeft ? .landscapeLeft : .landscapeRight
        let desired = allowed == .landscape && current.isLandscape ? mask : target
        request(in: scene, mask: desired, retry: true)
    }

    private static func request(in scene: UIWindowScene, mask: UIInterfaceOrientationMask, retry: Bool) {
        revision += 1
        let version = revision
        for window in scene.windows where window.windowLevel == .normal {
            var controller = window.rootViewController
            while let visible = controller {
                visible.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = visible.presentedViewController
            }
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { [weak scene] error in
            let reason = error.localizedDescription
            Task { @MainActor in
                guard revision == version else { return }
                logger.debug("Orientation request declined: \(reason, privacy: .public)")
                guard retry else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard revision == version, let scene, scene.activationState == .foregroundActive else { return }
                request(in: scene, mask: mask, retry: false)
            }
        }
    }

    static func interfaceMask(for device: UIDeviceOrientation) -> UIInterfaceOrientationMask? {
        switch device {
        case .landscapeLeft: .landscapeRight
        case .landscapeRight: .landscapeLeft
        default: nil
        }
    }
}

/// 全屏左侧上下滑调亮度
@MainActor
enum ScreenBrightness {
    private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
    }

    static var current: CGFloat { screen?.brightness ?? 0.5 }

    static func set(_ value: CGFloat) {
        screen?.brightness = value
    }
}
