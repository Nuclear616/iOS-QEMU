import SwiftUI
import Observation

/// How the app looks. All of them have the same pages.
enum Theme: String, CaseIterable {
    case standard, red, darkBlue, ios7, ios7Dark

    var title: String {
        switch self {
        case .standard: "Default"
        case .red: "Red"
        case .darkBlue: "Dark Blue"
        case .ios7: "iOS 7"
        case .ios7Dark: "iOS 7 Dark"
        }
    }

    var explanation: String {
        switch self {
        case .standard: "As the Settings app in iOS 6"
        case .red: "The same in red"
        case .darkBlue: "The same in dark colors"
        case .ios7: "White and flat"
        case .ios7Dark: "Black and flat"
        }
    }

    /// What its button in the list shows
    var colors: [Int] {
        switch self {
        case .standard: [0xB0BCCD, 0x6D84A2]
        case .red: [0xE0746E, 0x971B17]
        case .darkBlue: [0x3F6199, 0x13294E]
        case .ios7: [0x1AD6FD, 0x1D62F0]
        case .ios7Dark: [0x4A4A4C, 0x1C1C1E]
        }
    }

    var palette: Palette {
        switch self {
        case .standard: .standard
        case .red: .red
        case .darkBlue: .darkBlue
        case .ios7: .ios7
        case .ios7Dark: .ios7Dark
        }
    }
}

/// The colors of a theme. Three of them in a row are a gradient from the top to the bottom.
struct Palette {
    /// Without gradients, edges and shadows
    var isFlat = false
    /// Whether the clock of the iPhone is white
    var scheme = ColorScheme.dark

    var background = 0xC5CCD4, stripes = 0xCBD2D8
    /// Titles and explanations between the lists, and the light below their letters
    var header = 0x4D576B, headerLight: Color = .white
    var cell = 0xF7F7F7, line = 0xABABAB, cellEdge: Color = .white
    var text = 0x000000, secondary = 0x737373, symbols = 0x8C8C8C
    var detail = 0x385487, warning = 0xB23A00
    var pressed = [0x058CF5, 0x015DE6]

    var bar = [0xB0BCCD, 0x8EA0B9, 0x6D84A2], barTop = 0x7D90AB, barLine = 0x2D3642
    var back = [0x8FA3BE, 0x5C7698, 0x4A6487], done = [0x7FA8EC, 0x3A74DD, 0x2463DE], barEdge = 0x2F4460

    var switchOn = [0x0A62C4, 0x1B80EA, 0x63B3FB], selected = [0x3667AE, 0x4C86D6, 0x5B96E4]
    var unselected = [0xFFFFFF, 0xF1F1F1, 0xDDDDDD], unselectedText = 0x6B6B6B
    var progress = [0x8DBBF2, 0x3F82DC, 0x2D6CC6]
    var main = [0x7EB0EE, 0x2F74D0, 0x1C5AB4]
    var tab = [0xE6F3FF, 0x6DB8FA, 0x1E7CE4], tabGlow = 0x3AA0F8

    static let standard = Palette()

    static let red: Palette = {
        var red = Palette()
        red.background = 0xD6CBCA
        red.stripes = 0xDCD2D1
        red.header = 0x6B4543
        red.detail = 0x8E1F1B
        red.pressed = [0xE4544D, 0xB11C17]
        red.bar = [0xE0746E, 0xBD3832, 0x971B17]
        red.barTop = 0xA72722
        red.barLine = 0x420B09
        red.back = [0xD2625C, 0x9E2823, 0x7F1713]
        red.done = [0xF0A29D, 0xD1433C, 0xB32A24]
        red.barEdge = 0x5A100D
        red.switchOn = [0xA41B16, 0xD1362F, 0xF0807A]
        red.selected = [0x9C211C, 0xC63B35, 0xD9534C]
        red.progress = [0xF0A09B, 0xD1433C, 0xAE2620]
        red.main = [0xEE8F89, 0xCB352E, 0xA31A15]
        red.tab = [0xFFE9E7, 0xF98C85, 0xDE2F27]
        red.tabGlow = 0xF0473F
        return red
    }()

    static let darkBlue: Palette = {
        var blue = Palette()
        blue.background = 0x14223B
        blue.stripes = 0x182844
        blue.header = 0xB9C8E4
        blue.headerLight = .black.opacity(0.6)
        blue.cell = 0x22365B
        blue.line = 0x0C172B
        blue.cellEdge = .white.opacity(0.14)
        blue.text = 0xFFFFFF
        blue.secondary = 0xA6B6D2
        blue.symbols = 0x92A5C6
        blue.detail = 0x8FBCFF
        blue.warning = 0xFFA45C
        blue.pressed = [0x3C7DE0, 0x1E54AE]
        blue.bar = [0x4A6DA6, 0x284A80, 0x15305A]
        blue.barTop = 0x35588F
        blue.barLine = 0x050B16
        blue.back = [0x4D6FA6, 0x25447A, 0x17315C]
        blue.barEdge = 0x0A1830
        blue.unselected = [0x35507F, 0x2A426C, 0x21365A]
        blue.unselectedText = 0xB9C8E4
        return blue
    }()

    static let ios7: Palette = {
        var flat = Palette()
        flat.isFlat = true
        flat.scheme = .light
        flat.background = 0xEFEFF4
        flat.stripes = 0xEFEFF4
        flat.header = 0x6D6D72
        flat.headerLight = .clear
        flat.cell = 0xFFFFFF
        flat.line = 0xC8C7CC
        flat.cellEdge = .clear
        flat.secondary = 0x8E8E93
        flat.symbols = 0xB4B4B9
        flat.detail = 0x007AFF
        flat.warning = 0xFF3B30
        flat.pressed = [0xD9D9D9, 0xD9D9D9]
        flat.bar = [0xF8F8F8, 0xF8F8F8]
        flat.barTop = 0xF8F8F8
        flat.barLine = 0xB2B2B2
        flat.switchOn = [0x4CD964, 0x4CD964]
        flat.selected = [0x007AFF, 0x007AFF]
        flat.unselected = [0xFFFFFF, 0xFFFFFF]
        flat.unselectedText = 0x007AFF
        flat.progress = [0x007AFF, 0x007AFF]
        flat.main = [0x007AFF, 0x007AFF]
        flat.tab = [0x007AFF, 0x007AFF]
        return flat
    }()

    static let ios7Dark: Palette = {
        var dark = ios7
        dark.scheme = .dark
        dark.background = 0x000000
        dark.stripes = 0x000000
        dark.header = 0x8E8E93
        dark.cell = 0x1C1C1E
        dark.line = 0x38383A
        dark.text = 0xFFFFFF
        dark.symbols = 0x6C6C70
        dark.detail = 0x0A84FF
        dark.warning = 0xFF453A
        dark.pressed = [0x3A3A3C, 0x3A3A3C]
        dark.bar = [0x161618, 0x161618]
        dark.barTop = 0x161618
        dark.barLine = 0x2C2C2E
        dark.switchOn = [0x30D158, 0x30D158]
        dark.unselected = [0x1C1C1E, 0x1C1C1E]
        dark.unselectedText = 0x0A84FF
        for color in [\Palette.selected, \.progress, \.main, \.tab] { dark[keyPath: color] = [0x0A84FF, 0x0A84FF] }
        return dark
    }()
}

/// What the user chose. The pages that read its colors change with it.
@MainActor @Observable
final class Look {
    static let shared = Look()

    /// For test/ui, it can be chosen with the launch argument -theme.
    var theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .standard {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }
}
