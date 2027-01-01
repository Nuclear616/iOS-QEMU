import PhotosUI
import SwiftUI

/// Themes, and what else of the look can be changed. All of it counts at once.
struct ThemePage: View {
    /// Can be shown with the launch argument -settings customize, for test/ui.
    @State private var customizes = UserDefaults.standard.string(forKey: "customize") != nil

    var body: some View {
        let look = Look.shared
        ClassicPage(title: "Theme", back: "Settings") {
            ClassicGroup {
                Button { customizes = true } label: {
                    ClassicLabel(icon: ClassicIcon(symbol: "slider.horizontal.3", colors: [0xF7A45B, 0xE0533D]), title: "Customize",
                                 value: look.isCustomized ? "Changed" : "", leads: true)
                }
                .buttonStyle(ClassicRowStyle())
            }
            group("Classic", [.standard, .red, .darkBlue, .graphite, .forest, .wood, .aqua])
            group("Modern", [.liquidGlass, .ios18, .ios7])
            group("Something Else", [.terminal], footer: "All of this changes this app, not the emulated devices.")
        }
        .navigationDestination(isPresented: $customizes) { CustomizePage() }
    }

    private func group(_ header: String, _ themes: [Theme], footer: String? = nil) -> some View {
        ClassicGroup(header: header, footer: footer) {
            ForEach(themes, id: \.self) { theme in
                ClassicChoice(icon: ClassicIcon(symbol: "paintbrush.fill", colors: theme.colors), title: theme.title,
                              detail: theme.explanation, isChosen: Look.shared.theme == theme) { Look.shared.theme = theme }
            }
        }
    }
}

private struct CustomizePage: View {
    @State private var photo: PhotosPickerItem?
    @State private var icon = AppIcon.current
    @State private var problem: String?

    private static let accents = [0x0A7AFF, 0x5E5CE6, 0xAF52DE, 0xFF2D55, 0xE0382E, 0xFF8A00, 0xE0A800, 0x34A853, 0x1FA8A8, 0x7A7A80]

    var body: some View {
        @Bindable var look = Look.shared
        ClassicPage(title: "Customize", back: "Theme") {
            if look.theme.hasAppearances {
                ClassicGroup(header: "Appearance") {
                    ClassicSegments(choices: Appearance.allCases.map { ($0.title, $0) }, selection: $look.appearance)
                        .padding(.horizontal, 10).padding(.vertical, 10)
                }
            }
            ClassicGroup(header: "Color") {
                colors
                HStack {
                    ClassicLabel(title: "Any Color")
                    ColorPicker("Any Color", selection: Binding { Classic.color(look.accent ?? look.palette.detail) } set: { look.accent = Self.hex($0) },
                                supportsOpacity: false).labelsHidden()
                }
                .classicRow()
                ClassicChoice(title: "From the Theme", isChosen: look.accent == nil) { look.accent = nil }
            }
            ClassicGroup(header: "Background") {
                ForEach(Backdrop.allCases.filter { $0 != .photo }, id: \.self) { one in
                    ClassicChoice(icon: one.colors.map { ClassicIcon(symbol: "circle.hexagongrid.fill", colors: $0.base) }, title: one.title,
                                  isChosen: look.backdrop == one) { look.backdrop = one }
                }
                if look.picture != nil {
                    ClassicChoice(icon: ClassicIcon(symbol: "photo.fill", colors: [0x67B2F7, 0x155FC2]), title: Backdrop.photo.title,
                                  isChosen: look.backdrop == .photo) { look.backdrop = .photo }
                }
                PhotosPicker(selection: $photo, matching: .images) {
                    ClassicLabel(title: look.picture == nil ? "Choose a Photo" : "Choose Another Photo", leads: true)
                }
                .buttonStyle(ClassicRowStyle())
            }
            ClassicGroup(header: "Letters") {
                ForEach(Lettering.allCases, id: \.self) { one in
                    ClassicChoice(title: one.title, isChosen: look.lettering == one) { look.lettering = one }
                }
            }
            ClassicGroup(header: "Icons in Lists") {
                ForEach(IconStyle.allCases, id: \.self) { one in
                    ClassicChoice(title: one.title, isChosen: look.icons == one) { look.icons = one }
                }
            }
            if AppIcon.canChange {
                ClassicGroup(header: "Icon of the App", footer: problem) {
                    ForEach(AppIcon.allCases, id: \.self) { one in
                        ClassicChoice(icon: ClassicIcon(symbol: "iphone.gen1", colors: one.colors), title: one.title, isChosen: icon == one) {
                            choose(one)
                        }
                    }
                }
            }
            if look.isCustomized {
                Button("Use the Theme as It Is") { look.reset() }.buttonStyle(ClassicButtonStyle(tint: .red, isBig: true))
            }
        }
        .onChange(of: photo) { _, chosen in
            guard let chosen else { return }
            Task {
                if let data = try? await chosen.loadTransferable(type: Data.self), let image = UIImage(data: data) { look.use(image) }
                photo = nil
            }
        }
    }

    private var colors: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 12) {
            ForEach(Self.accents, id: \.self) { color in
                let isChosen = Look.shared.accent == color
                Button { Look.shared.accent = color } label: {
                    Circle().fill(Classic.color(color))
                        .overlay { if !Classic.look.isFlat { Circle().fill(Classic.gloss) } }
                        .overlay { Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.7) }
                        .padding(4)
                        .overlay { if isChosen { Circle().strokeBorder(Classic.text, lineWidth: 2) } }
                        .frame(width: 40, height: 40).contentShape(Circle())
                }
                .buttonStyle(.plain).accessibilityLabel(Self.name(color)).accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .classicRow()
    }

    private static func name(_ color: Int) -> String {
        let names = ["Blue", "Indigo", "Purple", "Pink", "Red", "Orange", "Yellow", "Green", "Teal", "Gray"]
        return accents.firstIndex(of: color).map { names[$0] } ?? ""
    }

    private static func hex(_ color: Color) -> Int {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        return [red, green, blue].reduce(0) { $0 << 8 | Int((min(max($1, 0), 1) * 255).rounded()) }
    }

    private func choose(_ new: AppIcon) {
        UIApplication.shared.setAlternateIconName(new.file) { error in
            Task { @MainActor in
                problem = error == nil ? nil : "iOS did not change it. Some ways of installing the app leave the other icons out."
                icon = .current
            }
        }
    }
}

/// What the app looks like on the Home screen, made by icons/make-icons.py
enum AppIcon: String, CaseIterable {
    case blue, red, graphite, forest, flat, glass

    var title: String {
        switch self {
        case .blue: "Blue"
        case .red: "Red"
        case .graphite: "Graphite"
        case .forest: "Forest"
        case .flat: "iOS 7"
        case .glass: "Liquid Glass"
        }
    }

    var colors: [Int] {
        switch self {
        case .blue: [0x6DB3FA, 0x0562D2]
        case .red: [0xF0847C, 0xA3120C]
        case .graphite: [0x7A7A7E, 0x17171A]
        case .forest: [0x9CD08A, 0x2A6B25]
        case .flat: [0x1AD6FD, 0x1D62F0]
        case .glass: [0x9FE3F2, 0xA48BF0]
        }
    }

    /// Its name in the app. The one that the app comes with has none.
    var file: String? { self == .blue ? nil : "AppIcon-" + rawValue }

    @MainActor static var canChange: Bool { UIApplication.shared.supportsAlternateIcons }
    @MainActor static var current: AppIcon { allCases.first { $0.file == UIApplication.shared.alternateIconName } ?? .blue }
}
