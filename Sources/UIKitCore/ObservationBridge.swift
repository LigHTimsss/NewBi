import Foundation
import Observation

/// 轻量 `@Observable` → UIKit 观测令牌：
/// - 配合 iOS 26 原生 `updateProperties()` 使用，用于高频列表结构（Diffable Snapshot）的显式单帧合批更新
/// - 同一 RunLoop 内多次属性变化仅触发一次回调；令牌释放时自动失效，杜绝循环引用
@MainActor
final class ObservationToken {
    private var isActive = true
    private var isScheduled = false
    private let track: @MainActor () -> Void
    private let apply: @MainActor () -> Void

    init(
        track: @escaping @MainActor () -> Void,
        apply: @escaping @MainActor () -> Void
    ) {
        self.track = track
        self.apply = apply
        register()
    }

    deinit {
        isActive = false
    }

    func invalidate() {
        isActive = false
    }

    private func register() {
        guard isActive else { return }
        withObservationTracking {
            track()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleApply()
            }
        }
    }

    private func scheduleApply() {
        guard isActive, !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive else { return }
            self.isScheduled = false
            self.apply()
            self.register()
        }
    }
}
