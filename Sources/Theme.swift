import SwiftUI
import Observation

/// How the app looks. All of them have the same pages.
enum Theme: String, CaseIterable {
    case standard, red, darkBlue, graphite, forest, wood, aqua, terminal, ios7, ios18, liquidGlass

    var title: String {
        switch self {
        case .standard: "Default"
        case .red: "Red"
        case .darkBlue: "Dark Blue"
        case .graphite: "Graphite"
        case .forest: "Forest"
        case .wood: "Wood"
        case .aqua: "Aqua"
        case .terminal: "Terminal"
        case .ios7: "iOS 7"
        case .ios18: "iOS 18"
        case .liquidGlass: "Liquid Glass"
        }
    }

    var explanation: String {
        switch self {
        case .standard: "As the Settings app in iOS 6"
        case .red: "The same in red"
        case .darkBlue: "The same in dark colors"
        case .graphite: "The same in black, as the iPod app was"
        case .forest: "The same in green"
        case .wood: "A bar of wood above pages of paper, as in iBooks"
        case .aqua: "The blue stripes of old Macs"
        case .terminal: "Green letters on black"
        case .ios7: "White and flat, or black"
        case .ios18: "Large titles and rounded lists"
        case .liquidGlass: "As iOS 26, in front of something colorful"
        }
    }

    /// What its button in the list shows
    var colors: [Int] {
        switch self {
        case .standard: [0xB0BCCD, 0x6D84A2]
        case .red: [0xE0746E, 0x971B17]
        case .darkBlue: [0x3F6199, 0x13294E]
        case .graphite: [0x6A6A6A, 0x161616]
        case .forest: [0x8DBB7C, 0x2F6B2A]
        case .wood: [0xB98452, 0x6B3F1D]
        case .aqua: [0x9CCBFA, 0x2C7FE0]
        case .terminal: [0x123D1B, 0x050C06]
        case .ios7: [0x1AD6FD, 0x1D62F0]
        case .ios18: [0xF7A45B, 0xB14FE0]
        case .liquidGlass: [0x9FE3F2, 0xA48BF0]
        }
    }

    /// These follow the light or dark appearance. The others have colors of their own.
    var hasAppearances: Bool { self == .ios7 || self == .ios18 || self == .liquidGlass }

    func palette(isDark: Bool) -> Palette {
        switch self {
        case .standard: .standard
        case .red: .red
        case .darkBlue: .darkBlue
        case .graphite: .graphite
        case .forest: .forest
        case .wood: .wood
        case .aqua: .aqua
        case .terminal: .terminal
        case .ios7: isDark ? .ios7Dark : .ios7
        case .ios18: isDark ? .ios18Dark : .ios18
        case .liquidGlass: isDark ? .glassDark : .glass
        }
    }
}

enum Appearance: String, CaseIterable {
    case automatic, light, dark

    var title: String { rawValue.capitalized }
}

/// What is behind the lists
enum Backdrop: String, CaseIterable {
    case automatic, plain, aurora, sunset, ocean, meadow, night, photo

    var title: String {
        switch self {
        case .automatic: "From the Theme"
        case .plain: "One Color"
        case .aurora: "Aurora"
        case .sunset: "Sunset"
        case .ocean: "Ocean"
        case .meadow: "Meadow"
        case .night: "Night"
        case .photo: "My Photo"
        }
    }

    /// From the top to the bottom, and then the lights in front of it
    var colors: (base: [Int], lights: [Int])? {
        switch self {
        case .automatic, .plain, .photo: nil
        case .aurora: ([0x1B2A6B, 0x2D1E63], [0x2BD9B4, 0x8A4DF0, 0x2F8CF5])
        case .sunset: ([0xF08A5D, 0x7A2F6B], [0xFFC46B, 0xE8456B, 0x5B2C83])
        case .ocean: ([0x2FA7C7, 0x0B3C78], [0x7BE0E0, 0x1C6FD0, 0x0F8FA8])
        case .meadow: ([0x6DB86B, 0x1D6A5B], [0xD3E26F, 0x2C9E7E, 0x3E8E41])
        case .night: ([0x0E1430, 0x05070F], [0x2C3F87, 0x46307A, 0x123A5C])
        }
    }
}

enum Lettering: String, CaseIterable {
    case automatic, helvetica, system, rounded, serif, typewriter

    var title: String {
        switch self {
        case .automatic: "From the Theme"
        case .helvetica: "Helvetica Neue"
        case .system: "San Francisco"
        case .rounded: "Rounded"
        case .serif: "New York"
        case .typewriter: "Typewriter"
        }
    }
}

enum IconStyle: String, CaseIterable {
    case automatic, glossy, flat, tinted

    var title: String {
        switch self {
        case .automatic: "From the Theme"
        case .glossy: "Glossy"
        case .flat: "Flat"
        case .tinted: "One Color"
        }
    }
}

/// The colors of a theme. Three of them in a row are a gradient from the top to the bottom.
struct Palette {
    /// How things are drawn: as in iOS 6, 7, 18 and 26
    enum Style { case glossy, flat, rounded, glass }

    var style = Style.glossy
    /// Lines of wood in the bar
    var grain = false
    /// Without gradients, edges and shadows
    var isFlat: Bool { style != .glossy }
    /// With large titles, round lists, and the switches of iOS itself
    var isModern: Bool { style == .rounded || style == .glass }
    /// The corners of lists
    var corner: CGFloat {
        switch style {
        case .glossy: 10
        case .flat: 0
        case .rounded: 12
        case .glass: 24
        }
    }
    var lettering = Lettering.helvetica
    /// Something colorful, or dark, is behind the lists, so what is between them is white.
    var isOnPicture = false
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
        flat.style = .flat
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

    static let graphite: Palette = {
        var gray = Palette.standard.tinted(0x5E5E62)
        gray.background = 0x232325
        gray.stripes = 0x29292B
        gray.header = 0xC2C2C6
        gray.headerLight = .black.opacity(0.7)
        gray.cell = 0x38383B
        gray.line = 0x151516
        gray.cellEdge = .white.opacity(0.12)
        gray.text = 0xFFFFFF
        gray.secondary = 0xAEAEB3
        gray.symbols = 0x98989D
        gray.detail = 0x9CC7FF
        gray.warning = 0xFFA45C
        gray.bar = [0x6C6C6E, 0x343436, 0x141415]
        gray.barTop = 0x4A4A4C
        gray.barLine = 0x000000
        gray.back = [0x6A6A6D, 0x3C3C3F, 0x252527]
        gray.barEdge = 0x000000
        gray.unselected = [0x55555A, 0x414145, 0x333336]
        gray.unselectedText = 0xC2C2C6
        gray.main = Palette.standard.main
        gray.selected = Palette.standard.selected
        gray.switchOn = Palette.standard.switchOn
        gray.progress = Palette.standard.progress
        gray.pressed = [0x3C7DE0, 0x1E54AE]
        gray.tab = [0xFFFFFF, 0xD5D5D8, 0x9A9AA0]
        gray.tabGlow = 0xFFFFFF
        return gray
    }()

    static let forest: Palette = {
        var green = Palette.standard.tinted(0x4C8A3F)
        green.background = 0xD0D8CB
        green.stripes = 0xD7DED2
        green.header = 0x475943
        return green
    }()

    static let wood: Palette = {
        var brown = Palette.standard.tinted(0x8C5A30)
        brown.background = 0xEADFC8
        brown.stripes = 0xEADFC8
        brown.header = 0x6A4B2D
        brown.cell = 0xFBF6EA
        brown.line = 0xC4AD88
        brown.grain = true
        brown.lettering = .serif
        return brown
    }()

    static let aqua: Palette = {
        var blue = Palette.standard.tinted(0x3B8DEB)
        blue.background = 0xE8EEF6
        blue.stripes = 0xDDE6F1
        blue.header = 0x35506F
        blue.bar = [0xD6EAFF, 0x86BDF7, 0x4E9BF0]
        blue.barTop = 0xA9D0FA
        return blue
    }()

    static let terminal: Palette = {
        var green = Palette.ios7Dark.tinted(0x33FF66)
        green.background = 0x020402
        green.stripes = 0x020402
        green.header = 0x1FA845
        green.cell = 0x07110A
        green.line = 0x14532A
        green.text = 0x33FF66
        green.secondary = 0x22B34B
        green.symbols = 0x1C8A3B
        green.bar = [0x07110A, 0x07110A]
        green.barTop = 0x07110A
        green.barLine = 0x14532A
        green.pressed = [0x0F3A1C, 0x0F3A1C]
        green.unselected = [0x07110A, 0x07110A]
        green.switchOn = [0x1C8A3B, 0x1C8A3B]
        green.selected = [0x1C8A3B, 0x1C8A3B]
        green.main = [0x1C8A3B, 0x1C8A3B]
        green.lettering = .typewriter
        return green
    }()

    static let ios18: Palette = {
        var light = ios7
        light.style = .rounded
        light.lettering = .system
        light.background = 0xF2F2F7
        light.stripes = 0xF2F2F7
        light.line = 0xD9D9DD
        light.bar = [0xF2F2F7, 0xF2F2F7]
        light.barTop = 0xF2F2F7
        light.barLine = 0xD9D9DD
        light.switchOn = [0x34C759, 0x34C759]
        return light
    }()

    static let ios18Dark: Palette = {
        var dark = ios7Dark
        dark.style = .rounded
        dark.lettering = .system
        dark.bar = [0x000000, 0x000000]
        dark.barTop = 0x000000
        return dark
    }()

    static let glass: Palette = {
        var light = ios18
        light.style = .glass
        light.detail = 0x0070F0
        light.header = 0x5B5B66
        light.secondary = 0x6A6A74
        light.symbols = 0x8E8E99
        return light
    }()

    static let glassDark: Palette = {
        var dark = ios18Dark
        dark.style = .glass
        dark.detail = 0x4DA3FF
        dark.header = 0xB9B9C6
        dark.secondary = 0xB4B4C0
        dark.symbols = 0x9A9AA6
        dark.line = 0x55555F
        return dark
    }()

    private static func mix(_ color: Int, _ other: Int, _ part: Double) -> Int {
        [16, 8, 0].reduce(0) { sum, shift in
            let one = Double(color >> shift & 0xff), two = Double(other >> shift & 0xff)
            return sum | Int((one + (two - one) * part).rounded()) << shift
        }
    }

    /// How light it is, from 0 to 1
    private static func light(_ color: Int) -> Double {
        (0.299 * Double(color >> 16 & 0xff) + 0.587 * Double(color >> 8 & 0xff) + 0.114 * Double(color & 0xff)) / 255
    }

    /// The same with another color, for everything that isn't gray
    func tinted(_ wanted: Int) -> Palette {
        var new = self
        let isDark = Self.light(cell) < 0.5
        // White letters are on it, or it is on white itself.
        var color = wanted
        if !isFlat || !isDark {
            let limit = isFlat ? 0.72 : 0.58
            if Self.light(color) > limit { color = Self.mix(color, 0, 1 - limit / Self.light(color)) }
        } else if Self.light(color) < 0.35 {
            color = Self.mix(color, 0xFFFFFF, 0.35)
        }
        func darker(_ part: Double) -> Int { Self.mix(color, 0, part) }
        func lighter(_ part: Double) -> Int { Self.mix(color, 0xFFFFFF, part) }
        if isFlat {
            new.detail = color
            new.unselectedText = color
            for part in [\Palette.selected, \.progress, \.main, \.tab] { new[keyPath: part] = [color, color] }
            return new
        }
        new.background = Self.mix(background, color, 0.06)
        new.stripes = Self.mix(stripes, color, 0.05)
        new.detail = isDark ? lighter(0.5) : darker(0.3)
        new.pressed = [lighter(0.12), darker(0.25)]
        new.bar = [lighter(0.38), color, darker(0.25)]
        new.barTop = darker(0.04)
        new.barLine = darker(0.72)
        new.back = [lighter(0.14), darker(0.2), darker(0.36)]
        new.done = [lighter(0.5), lighter(0.12), darker(0.1)]
        new.barEdge = darker(0.6)
        new.switchOn = [darker(0.25), color, lighter(0.42)]
        new.selected = [darker(0.28), color, lighter(0.15)]
        new.progress = [lighter(0.45), color, darker(0.15)]
        new.main = [lighter(0.4), color, darker(0.25)]
        new.tab = [lighter(0.86), lighter(0.4), color]
        new.tabGlow = color
        return new
    }
}

/// What the user chose. The pages that read its colors change with it.
@MainActor @Observable
final class Look {
    static let shared = Look()
    static let photo = URL.applicationSupportDirectory.appendingPathComponent("background.jpg")

    /// For test/ui, all of them can be chosen with launch arguments, as -theme.
    var theme: Theme { didSet { keep(theme.rawValue, "theme") } }
    var appearance: Appearance { didSet { keep(appearance.rawValue, "appearance") } }
    /// 0xRRGGBB, or nil for the one of the theme
    var accent: Int? { didSet { keep(accent.map(String.init), "accent") } }
    var backdrop: Backdrop { didSet { keep(backdrop.rawValue, "backdrop") } }
    var lettering: Lettering { didSet { keep(lettering.rawValue, "lettering") } }
    var icons: IconStyle { didSet { keep(icons.rawValue, "icons") } }
    /// Another picture has the same name.
    private(set) var picture: UIImage?

    private(set) var palette = Palette.standard
    /// The appearance that iOS has, whatever the app asks for
    private var isSystemDark = UIScreen.main.traitCollection.userInterfaceStyle == .dark

    private init() {
        func kept(_ name: String) -> String { UserDefaults.standard.string(forKey: name) ?? "" }
        // It was a theme of its own before there were appearances.
        let wasDark = kept("theme") == "ios7Dark"
        theme = wasDark ? .ios7 : Theme(rawValue: kept("theme")) ?? .standard
        appearance = wasDark ? .dark : Appearance(rawValue: kept("appearance")) ?? .automatic
        accent = Int(kept("accent"))
        backdrop = Backdrop(rawValue: kept("backdrop")) ?? .automatic
        lettering = Lettering(rawValue: kept("lettering")) ?? .automatic
        icons = IconStyle(rawValue: kept("icons")) ?? .automatic
        picture = UIImage(contentsOfFile: Self.photo.path)
        update()
    }

    private func keep(_ value: String?, _ name: String) {
        UserDefaults.standard.set(value, forKey: name)
        update()
    }

    /// Whether somebody has changed more than the theme
    var isCustomized: Bool {
        appearance != .automatic || accent != nil || backdrop != .automatic || lettering != .automatic || icons != .automatic
    }

    func reset() {
        appearance = .automatic
        accent = nil
        backdrop = .automatic
        lettering = .automatic
        icons = .automatic
    }

    /// iOS may have another appearance now.
    func followSystem() {
        let isDark = UIScreen.main.traitCollection.userInterfaceStyle == .dark
        guard isDark != isSystemDark else { return }
        isSystemDark = isDark
        update()
    }

    private func update() {
        let isOnPicture = backdrop == .photo ? picture != nil : backdrop.colors != nil
        // A picture shines through glass, which is dark there, as its letters have to be light.
        let isDark = appearance == .automatic ? isSystemDark : appearance == .dark
        var new = theme.palette(isDark: isDark || (isOnPicture && theme == .liquidGlass))
        if let accent { new = new.tinted(accent) }
        if lettering != .automatic { new.lettering = lettering }
        if backdrop == .plain { new.stripes = new.background }
        new.isOnPicture = isOnPicture
        if isOnPicture {
            new.header = 0xFFFFFF
            new.headerLight = .black.opacity(0.5)
            if new.isModern { new.scheme = .dark }
        }
        palette = new
    }

    /// Keeps a picture for behind the lists, not larger than any screen needs.
    func use(_ image: UIImage) {
        let scale = min(1, 2000 / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        try? FileManager.default.createDirectory(at: Self.photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? small.jpegData(compressionQuality: 0.85)?.write(to: Self.photo)
        picture = small
        backdrop = .photo
    }
}
