import Foundation

/// What counts more for the emulated devices: that they are fast, or how they look
enum Speed: String, CaseIterable {
    case performance, balanced, quality

    static var current: Speed { Speed(rawValue: UserDefaults.standard.string(forKey: "speed") ?? "") ?? .balanced }

    var title: String {
        switch self {
        case .performance: "Performance"
        case .balanced: "Balanced"
        case .quality: "Quality"
        }
    }

    var explanation: String {
        switch self {
        case .performance: "The screen of the device draws 30 pictures per second at most. That leaves more time for everything else, so apps open faster and lag less. Web pages have smaller pictures. The best choice for iOS 7 to 10."
        case .balanced: "Up to 60 pictures per second, and fewer while the device can’t keep up."
        case .quality: "Up to 60 pictures per second, and the sharpest pictures of web pages. They take longer to load."
        }
    }

    /// How often the screen of the device draws, per second
    var refreshRate: Int { self == .performance ? 30 : 60 }

    /// Of the pictures of web pages, see WebPage. Those of 1 are exact, and several times as large.
    var pictureQuality: Double {
        switch self {
        case .performance: 0.5
        case .balanced: 0.7
        case .quality: 0.92
        }
    }
}
