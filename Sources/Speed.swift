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
        case .performance: "The best choice if a device lags. Web pages have smaller pictures. Devices up to the iPhone 4 have one processor, and draw 30 pictures per second at most, which leaves more time for everything else. From iOS 13 on, it looks the same as Balanced."
        case .balanced: "Up to 60 pictures per second, and fewer while the device can’t keep up. iOS 13 and later have no blur and no widgets, as they are a lot faster without them."
        case .quality: "Up to 60 pictures per second, and the sharpest pictures of web pages. They take longer to load. iOS 13 and later have their blurred backgrounds and widgets, and are a lot slower."
        }
    }

    /// How often the screen of a device with one processor draws, per second. The others draw at their own pace: with half
    /// of the moments to show a picture, they would miss every other one, and only get slower.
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
