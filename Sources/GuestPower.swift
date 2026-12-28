import UIKit

/// Tells a device in Light Touch's engine whether this iPhone is plugged in and how full its battery is, so that the
/// device shows the same.
@MainActor
final class GuestPower {
    private var observers: [NSObjectProtocol] = []
    private var task: Task<Void, Never>?

    /// With less than this, a device could turn itself off or refuse to start.
    private static let lowestLevel = 5

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let changes = [
            UIDevice.batteryStateDidChangeNotification, UIDevice.batteryLevelDidChangeNotification,
            // For what has changed while the app wasn't running
            UIApplication.didBecomeActiveNotification,
        ]
        observers = changes.map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        update()
    }

    deinit {
        task?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func update() {
        let (pluggedIn, level) = Self.power(state: UIDevice.current.batteryState, level: UIDevice.current.batteryLevel)
        task?.cancel()
        task = Task {
            // The engine takes it once it has made the device, which is before that starts.
            while !Task.isCancelled, !lighttouch_set_power(pluggedIn, Int32(level)) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    /// What a device shall show. An iPhone that doesn't know its state, like the simulator, counts as plugged in and full.
    static func power(state: UIDevice.BatteryState, level: Float) -> (pluggedIn: Bool, level: Int) {
        guard state != .unknown, level >= 0 else { return (true, 100) }
        return (state != .unplugged, max(lowestLevel, min(100, Int((level * 100).rounded()))))
    }
}
