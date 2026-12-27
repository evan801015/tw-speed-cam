import CoreMotion
import Foundation

/// 利用 iPhone 內建氣壓高度計 (CMAltimeter) 偵測 18 秒內的相對爬升／下降高度，
/// 相對精度可達 ±0.5 公尺，專用於精準偵測「開上高架匝道」或「下交流道回平面」。
final class BarometerTracker {
    enum RampEvent {
        case climbedToElevated(deltaMeters: Double)
        case descendedToSurface(deltaMeters: Double)
    }

    private let altimeter = CMAltimeter()
    private let queue = OperationQueue()
    private var samples: [(date: Date, relAlt: Double)] = []
    private var lastTriggerTime: Date = .distantPast
    private let windowSeconds: TimeInterval = 18.0
    private let triggerThresholdMeters: Double = 5.0

    var onDeltaUpdate: ((Double) -> Void)?
    var onRampEvent: ((RampEvent) -> Void)?

    var isAvailable: Bool {
        CMAltimeter.isRelativeAltitudeAvailable()
    }

    init() {
        queue.name = "com.personal.twspeedcam.barometer"
        queue.maxConcurrentOperationCount = 1
    }

    func start() {
        guard isAvailable else { return }
        samples.removeAll()
        altimeter.startRelativeAltitudeUpdates(to: queue) { [weak self] data, error in
            guard let self = self, error == nil, let data = data else { return }
            let now = Date()
            let alt = data.relativeAltitude.doubleValue
            self.samples.append((now, alt))

            // 僅保留最近 18 秒滑動視窗
            let cutoff = now.addingTimeInterval(-self.windowSeconds)
            self.samples.removeAll { $0.date < cutoff }

            guard let oldest = self.samples.first else { return }
            let delta = alt - oldest.relAlt

            DispatchQueue.main.async {
                self.onDeltaUpdate?(delta)
            }

            // 冷卻 25 秒避免同一條匝道重複觸發
            guard now.timeIntervalSince(self.lastTriggerTime) >= 25.0 else { return }

            if delta >= self.triggerThresholdMeters {
                self.lastTriggerTime = now
                DispatchQueue.main.async {
                    self.onRampEvent?(.climbedToElevated(deltaMeters: delta))
                }
            } else if delta <= -self.triggerThresholdMeters {
                self.lastTriggerTime = now
                DispatchQueue.main.async {
                    self.onRampEvent?(.descendedToSurface(deltaMeters: delta))
                }
            }
        }
    }

    func stop() {
        altimeter.stopRelativeAltitudeUpdates()
        samples.removeAll()
    }
}
