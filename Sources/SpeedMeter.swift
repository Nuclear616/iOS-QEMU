import UIKit

/// A line on the picture of the device that says how fast it is, once a second. Settings can turn it on.
final class SpeedMeter: UILabel {
    private var pictures: [CFTimeInterval] = []
    private var last = (time: CACurrentMediaTime(), processor: SpeedMeter.processorTime)

    init() {
        super.init(frame: .zero)
        font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        textColor = .white
        backgroundColor = UIColor.black.withAlphaComponent(0.6)
        textAlignment = .center
        adjustsFontSizeToFitWidth = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func countPicture() { pictures.append(CACurrentMediaTime()) }

    func update() {
        let now = CACurrentMediaTime(), time = now - last.time
        guard time >= 1 else { return }
        let processor = Self.processorTime
        text = Self.describe(pictures, processor: (processor - last.processor) / time, heat: ProcessInfo.processInfo.thermalState)
        last = (now, processor)
        pictures = Array(pictures.suffix(1).filter { now - $0 < Self.pause })
    }

    /// Nothing has moved for so long, which is not the device being slow.
    private static let pause = 0.15

    static func describe(_ pictures: [Double], processor: Double, heat: ProcessInfo.ThermalState) -> String {
        let gaps = zip(pictures.dropFirst(), pictures).map(-).filter { $0 < pause }
        let total = gaps.reduce(0, +)
        let motion = gaps.count < 3 || total == 0 ? "still"
            : "\(Int((Double(gaps.count) / total).rounded()))/s, longest \(Int((gaps.max() ?? 0) * 1000)) ms"
        let warmth = [ProcessInfo.ThermalState.nominal: "cool", .fair: "warm", .serious: "hot", .critical: "very hot"][heat] ?? ""
        return "\(motion) · \(String(format: "%.1f", processor)) cores · \(warmth)"
    }

    /// Seconds that all threads of the app have worked together
    private static var processorTime: Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return [usage.ru_utime, usage.ru_stime].reduce(0) { $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1e6 }
    }
}
