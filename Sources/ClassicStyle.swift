import SwiftUI
import UIKit

/// The colors and fonts of the Settings app in iOS 6, or those of another theme
enum Classic {
    @MainActor static var look: Palette { Look.shared.theme.palette }
    @MainActor static var detail: Color { color(look.detail) }
    @MainActor static var header: Color { color(look.header) }
    @MainActor static var line: Color { color(look.line) }
    @MainActor static var text: Color { color(look.text) }
    @MainActor static var secondary: Color { color(look.secondary) }
    /// Trash cans and the like
    @MainActor static var symbols: Color { color(look.symbols) }
    static let pageWidth: CGFloat = 560

    static func font(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "HelveticaNeue-Bold" : "HelveticaNeue", size: size)
    }

    static func color(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }

    static func gradient(_ colors: Int...) -> LinearGradient { gradient(colors) }

    static func gradient(_ colors: [Int]) -> LinearGradient {
        LinearGradient(colors: colors.map(color), startPoint: .top, endPoint: .bottom)
    }

    /// Light falls on it from above, with an edge in the middle.
    static let gloss = LinearGradient(
        stops: [.init(color: .white.opacity(0.5), location: 0), .init(color: .white.opacity(0.18), location: 0.5),
                .init(color: .clear, location: 0.5), .init(color: .white.opacity(0.08), location: 1)],
        startPoint: .top, endPoint: .bottom)
}

/// The pinstripes behind lists
struct ClassicBackground: View {
    var body: some View {
        let look = Classic.look
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Classic.color(look.background)))
            guard look.stripes != look.background else { return }
            var stripes = Path()
            for x in stride(from: CGFloat(5), to: size.width, by: 7) {
                stripes.addRect(CGRect(x: x, y: 0, width: 2, height: size.height))
            }
            context.fill(stripes, with: .color(Classic.color(look.stripes)))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Pages

extension EnvironmentValues {
    /// The pages that were opened close when it changes.
    @Entry var returnsToFirstPage = 0
    /// The pages of the others are there too, but VoiceOver must not find them.
    @Entry var isTabShown = true
}

/// A page with the bar at the top. The page that it was opened from has the title back.
struct ClassicPage<Content: View>: View {
    let title: String
    var back: String?
    var done: (() -> Void)?
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.returnsToFirstPage) private var returns
    @Environment(\.isTabShown) private var isTabShown

    var body: some View {
        VStack(spacing: 0) {
            bar.zIndex(1)
            ScrollView {
                VStack(spacing: 20) { content }
                    .padding(.horizontal, Classic.look.isFlat ? 0 : 10).padding(.top, 18).padding(.bottom, 28)
                    .frame(maxWidth: Classic.pageWidth).frame(maxWidth: .infinity)
            }
        }
        .background { ClassicBackground().ignoresSafeArea() }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: returns) { if back != nil { dismiss() } }
        .background { PagesForVoiceOver(isHidden: !isTabShown) }
    }

    private var bar: some View {
        let look = Classic.look
        return Text(title).font(.custom(look.isFlat ? "HelveticaNeue-Medium" : "HelveticaNeue-Bold", fixedSize: look.isFlat ? 17 : 20))
            .foregroundStyle(look.isFlat ? Classic.text : .white)
            .shadow(color: .black.opacity(look.isFlat ? 0 : 0.5), radius: 0, y: -1)
            .lineLimit(1).minimumScaleFactor(0.6)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, back == nil && done == nil ? 12 : 104)
            .frame(maxWidth: .infinity).frame(height: 44)
            .overlay(alignment: .leading) {
                if let back {
                    Button { dismiss() } label: {
                        if look.isFlat {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.left").font(.system(size: 20, weight: .medium))
                                barText(back)
                            }
                            .foregroundStyle(Classic.detail)
                        } else {
                            barText(back).padding(.leading, 16).padding(.trailing, 9)
                        }
                    }
                    .buttonStyle(BarButtonStyle(shape: BackArrow(), colors: look.back))
                    .frame(maxWidth: 100, alignment: .leading).padding(.leading, look.isFlat ? 8 : 6)
                    .accessibilityLabel(back).accessibilityIdentifier("Back")
                }
            }
            .overlay(alignment: .trailing) {
                if let done {
                    Button(action: done) { barText("Done").padding(.horizontal, 11) }
                        .buttonStyle(BarButtonStyle(shape: RoundedRectangle(cornerRadius: 5), colors: look.done))
                        .padding(.trailing, 6)
                }
            }
            .background {
                Classic.gradient(look.bar)
                    .overlay(alignment: .top) { Color.white.opacity(look.isFlat ? 0 : 0.35).frame(height: 1) }
                    // The bar for the time has its color.
                    .background(alignment: .bottom) { Classic.color(look.barTop).ignoresSafeArea(edges: .top) }
            }
            .overlay(alignment: .bottom) { Classic.color(look.barLine).frame(height: look.isFlat ? 0.5 : 1) }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.black.opacity(look.isFlat ? 0 : 0.3), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 4).offset(y: 4).allowsHitTesting(false)
            }
    }

    private func barText(_ text: String) -> some View {
        let isFlat = Classic.look.isFlat
        return Text(text).font(.custom(isFlat ? "HelveticaNeue" : "HelveticaNeue-Bold", fixedSize: isFlat ? 17 : 12))
            .foregroundStyle(isFlat ? Classic.detail : .white)
            .shadow(color: .black.opacity(isFlat ? 0 : 0.5), radius: 0, y: -1).lineLimit(1).truncationMode(.tail)
    }
}

/// Hides all pages of a NavigationStack from VoiceOver. SwiftUI only makes them transparent.
private struct PagesForVoiceOver: UIViewRepresentable {
    let isHidden: Bool

    final class Finder: UIView {
        var hidesPages = false { didSet { update() } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            update()
        }

        private func update() {
            var next: UIResponder? = self
            while let responder = next, !(responder is UINavigationController) { next = responder.next }
            (next as? UINavigationController)?.view.isHidden = hidesPages
        }
    }

    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Finder, context: Context) { view.hidesPages = isHidden }
}

private struct BackArrow: InsettableShape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset), tip: CGFloat = 11, corner: CGFloat = 5
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addCurve(to: CGPoint(x: rect.minX + tip + 3, y: rect.minY),
                      control1: CGPoint(x: rect.minX + tip * 0.6, y: rect.minY + rect.height * 0.2),
                      control2: CGPoint(x: rect.minX + tip * 0.8, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: corner)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: corner)
        path.addLine(to: CGPoint(x: rect.minX + tip + 3, y: rect.maxY))
        path.addCurve(to: CGPoint(x: rect.minX, y: rect.midY),
                      control1: CGPoint(x: rect.minX + tip * 0.8, y: rect.maxY),
                      control2: CGPoint(x: rect.minX + tip * 0.6, y: rect.maxY - rect.height * 0.2))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> BackArrow { BackArrow(inset: inset + amount) }
}

private struct BarButtonStyle<S: InsettableShape>: ButtonStyle {
    let shape: S
    let colors: [Int]

    func makeBody(configuration: Configuration) -> some View {
        let look = Classic.look
        if look.isFlat {
            configuration.label.opacity(configuration.isPressed ? 0.3 : 1).frame(height: 44).contentShape(Rectangle())
        } else {
            configuration.label
                .frame(height: 30)
                .background { shape.fill(Classic.gradient(colors)) }
                .overlay { if configuration.isPressed { shape.fill(.black.opacity(0.35)) } }
                .overlay { shape.strokeBorder(Classic.color(look.barEdge).opacity(0.85), lineWidth: 1) }
                .shadow(color: .white.opacity(0.35), radius: 0, y: 1)
                .frame(height: 44).contentShape(Rectangle())
        }
    }
}

/// Without the bar of the system, iOS would also take away going back with a swipe from the edge.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        // Not while another page still moves in, which would leave the pages mixed up.
        viewControllers.count > 1 && transitionCoordinator == nil
    }
}

// MARK: - Lists

/// Some rows that belong together, with a title above and an explanation below
struct ClassicGroup<Content: View>: View {
    var header: String?
    var footer: String?
    @ViewBuilder let content: Content

    var body: some View {
        let look = Classic.look
        let shape = RoundedRectangle(cornerRadius: look.isFlat ? 0 : 10)
        VStack(alignment: .leading, spacing: 8) {
            if let header {
                Text(look.isFlat ? header.uppercased() : header)
                    .font(look.isFlat ? Classic.font(13) : Classic.font(17, bold: true)).foregroundStyle(Classic.header)
                    .shadow(color: look.headerLight, radius: 0, y: 1).padding(.horizontal, look.isFlat ? 15 : 10)
                    .accessibilityLabel(header).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity)
                .background(Classic.color(look.cell))
                .clipShape(shape)
                .overlay {
                    if look.isFlat {
                        VStack { Classic.line.frame(height: 0.5); Spacer(minLength: 0); Classic.line.frame(height: 0.5) }
                            .allowsHitTesting(false)
                    } else {
                        shape.strokeBorder(Classic.line, lineWidth: 1)
                    }
                }
                .background { shape.fill(look.cellEdge).offset(y: 1) }
            if let footer {
                ClassicNote(text: footer)
            }
        }
    }
}

/// Something that isn't in a list, in its place between two groups
struct ClassicNote: View {
    let text: String

    var body: some View {
        let look = Classic.look
        Text(text).font(Classic.font(look.isFlat ? 13 : 14)).foregroundStyle(Classic.header)
            .shadow(color: look.headerLight, radius: 0, y: 1)
            .multilineTextAlignment(look.isFlat ? .leading : .center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: look.isFlat ? .leading : .center).padding(.horizontal, look.isFlat ? 15 : 10)
    }
}

private struct IsPressedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Whether a finger is on the row, which turns blue then
    fileprivate(set) var isPressedRow: Bool {
        get { self[IsPressedKey.self] }
        set { self[IsPressedKey.self] = newValue }
    }
}

extension View {
    /// A row with something else in it
    func classicRow() -> some View {
        padding(.horizontal, Classic.look.isFlat ? 15 : 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
            .overlay(alignment: .bottom) {
                Classic.line.frame(height: Classic.look.isFlat ? 0.5 : 1).padding(.leading, Classic.look.isFlat ? 15 : 0)
            }
    }
}

/// A row that one can tap
struct ClassicRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.classicRow()
            .background { if configuration.isPressed { Classic.gradient(Classic.look.pressed) } }
            .environment(\.isPressedRow, configuration.isPressed && !Classic.look.isFlat)
            .contentShape(Rectangle())
    }
}

/// What most rows have: an icon, a name, and what it is set to
struct ClassicLabel: View {
    var icon: ClassicIcon?
    let title: String
    var detail: String?
    var value: String?
    /// Whether it leads to another page
    var leads = false
    @Environment(\.isPressedRow) private var isPressed

    var body: some View {
        HStack(spacing: 10) {
            if let icon { icon }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Classic.font(17, bold: !Classic.look.isFlat)).foregroundStyle(isPressed ? .white : Classic.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(Classic.font(13)).foregroundStyle(isPressed ? .white : Classic.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            if let value {
                Text(value).font(Classic.font(17)).foregroundStyle(isPressed ? .white : Classic.look.isFlat ? Classic.secondary : Classic.detail)
                    .multilineTextAlignment(.trailing)
            }
            if leads {
                Image(systemName: "chevron.right").font(.system(size: 14, weight: Classic.look.isFlat ? .semibold : .heavy))
                    .foregroundStyle(isPressed ? .white : Classic.symbols).accessibilityHidden(true)
            }
        }
    }
}

/// A row that leads to another page
struct ClassicLink<Destination: View>: View {
    var icon: ClassicIcon?
    let title: String
    var detail: String?
    var value: String?
    @ViewBuilder let destination: Destination

    var body: some View {
        NavigationLink { destination } label: {
            ClassicLabel(icon: icon, title: title, detail: detail, value: value, leads: true)
        }
        .buttonStyle(ClassicRowStyle())
    }
}

/// One of several rows, of which one is chosen
struct ClassicChoice: View {
    var icon: ClassicIcon?
    let title: String
    var detail: String?
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack {
                ClassicLabel(icon: icon, title: title, detail: detail)
                Image(systemName: "checkmark").font(.system(size: 17, weight: .bold)).foregroundStyle(Classic.detail)
                    .opacity(isChosen ? 1 : 0).accessibilityHidden(true)
            }
        }
        .buttonStyle(ClassicRowStyle()).accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The glossy square in front of a row, with a symbol or a number
struct ClassicIcon: View {
    let symbol: String
    let colors: [Int]
    var size: CGFloat = 29

    private var isFlat: Bool { Classic.look.isFlat }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.2)
            .fill(LinearGradient(colors: colors.map(Classic.color), startPoint: .top, endPoint: .bottom))
            .overlay {
                mark.foregroundStyle(.white)
                    .shadow(color: .black.opacity(isFlat ? 0 : 0.45), radius: 0.5, y: 1)
            }
            .overlay(alignment: .top) {
                // The shine ends in a curve.
                if !isFlat { Ellipse().fill(LinearGradient(colors: [.white.opacity(0.6), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom))
                    .frame(width: size * 1.7, height: size).offset(y: -size * 0.5) }
            }
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2))
            .overlay { RoundedRectangle(cornerRadius: size * 0.2).strokeBorder(.black.opacity(isFlat ? 0 : 0.35), lineWidth: 0.7) }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(isFlat ? 0 : 0.35), radius: 0.5, y: 1)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var mark: some View {
        if Int(symbol) == nil {
            Image(systemName: symbol).font(.system(size: size * 0.55, weight: .semibold))
        } else {
            Text(symbol).font(.custom("HelveticaNeue-Bold", fixedSize: size * 0.68))
        }
    }
}

// MARK: - Controls

/// ON and OFF, with a silver knob
struct ClassicToggle: View {
    var icon: ClassicIcon?
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            ClassicLabel(icon: icon, title: title)
            ClassicSwitch(isOn: isOn)
        }
        .classicRow().contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { isOn.toggle() } }
        .accessibilityRepresentation { Toggle(title, isOn: $isOn) }
    }
}

private struct ClassicSwitch: View {
    let isOn: Bool
    private let width: CGFloat = 77, height: CGFloat = 27

    var body: some View {
        if Classic.look.isFlat { flat } else { glossy }
    }

    private var flat: some View {
        Capsule().fill(isOn ? Classic.color(Classic.look.switchOn[0]) : Classic.look.scheme == .dark ? Color(white: 0.22) : Color(white: 0.9)).frame(width: 51, height: 31)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.25), radius: 2, y: 2)
            }
            .accessibilityHidden(true)
    }

    private var glossy: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                word("ON", .white, shadow: -1).background(Classic.gradient(Classic.look.switchOn))
                word("OFF", Color(white: 0.5), shadow: 1).background(Classic.gradient(0xCFCFCF, 0xF0F0F0, 0xFFFFFF))
            }
            .offset(x: isOn ? 0 : height - width)
            Circle().fill(Classic.gradient(0xCDCDCD, 0xF5F5F5, 0xFFFFFF))
                .overlay { Circle().strokeBorder(Color(white: 0.55), lineWidth: 1) }
                .frame(width: height, height: height)
                .shadow(color: .black.opacity(0.3), radius: 1.5)
                .offset(x: isOn ? width - height : 0)
        }
        .frame(width: width, height: height, alignment: .leading)
        .clipShape(Capsule())
        .overlay { Capsule().strokeBorder(Color(white: 0.45).opacity(0.8), lineWidth: 1) }
        .overlay(alignment: .top) {
            Capsule().stroke(.black.opacity(0.25), lineWidth: 2).blur(radius: 1).offset(y: 1)
                .mask(Capsule()).allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }

    private func word(_ text: String, _ color: Color, shadow: CGFloat) -> some View {
        Text(text).font(.custom("HelveticaNeue-Bold", fixedSize: 16)).foregroundStyle(color)
            .shadow(color: shadow < 0 ? .black.opacity(0.4) : .white, radius: 0, y: shadow)
            .frame(width: width - height / 2, height: height)
            // Below the knob, there is no word.
            .offset(x: text == "ON" ? -height / 4 : height / 4)
    }
}

/// Two or three choices next to each other
struct ClassicSegments<Value: Hashable>: View {
    let choices: [(title: String, value: Value)]
    @Binding var selection: Value

    var body: some View {
        let look = Classic.look
        HStack(spacing: 0) {
            ForEach(choices.indices, id: \.self) { index in
                let isSelected = choices[index].value == selection
                Button { selection = choices[index].value } label: {
                    Text(choices[index].title).font(.custom("HelveticaNeue-Bold", fixedSize: 14)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(isSelected ? .white : Classic.color(look.unselectedText))
                        .shadow(color: look.isFlat ? .clear : isSelected ? .black.opacity(0.4) : look.headerLight, radius: 0, y: isSelected ? -1 : 1)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background { Classic.gradient(isSelected ? look.selected : look.unselected) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
                .overlay(alignment: .trailing) {
                    if index + 1 < choices.count { (look.isFlat ? Classic.detail : Classic.line).frame(width: 1) }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(look.isFlat ? Classic.detail : Color(white: 0.55), lineWidth: 1) }
        .background { RoundedRectangle(cornerRadius: 8).fill(look.cellEdge).offset(y: 1) }
    }
}

/// The small buttons of the App Store
struct ClassicButtonStyle: ButtonStyle {
    enum Tint { case gray, blue, green, red }
    var tint = Tint.gray
    /// As wide as the page
    var isBig = false
    @Environment(\.isEnabled) private var isEnabled

    private var colors: [Int] {
        guard isEnabled else { return [0xCACACA, 0xB2B2B2, 0xA6A6A6] }
        switch tint {
        case .gray: return [0xA9B0BA, 0x7F8894, 0x6B7480]
        case .blue: return Classic.look.main
        case .green: return [0x8FCB62, 0x4CA022, 0x378012]
        case .red: return [0xE98F8F, 0xC9302C, 0xA01612]
        }
    }

    /// Of the text and the frame around it, in a flat theme
    private var flatColor: Color {
        guard isEnabled else { return Classic.symbols }
        switch tint {
        case .gray: return Classic.secondary
        case .blue: return Classic.detail
        case .green: return Classic.color(0x2FB344)
        case .red: return Classic.color(0xFF3B30)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: isBig ? 10 : 5)
        if Classic.look.isFlat {
            configuration.label
                .font(.custom("HelveticaNeue-Medium", fixedSize: isBig ? 18 : 14))
                .foregroundStyle(configuration.isPressed ? .white : flatColor).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 12).frame(maxWidth: isBig ? .infinity : nil).frame(height: isBig ? 46 : 30)
                .background { if configuration.isPressed { shape.fill(flatColor) } }
                .overlay { shape.strokeBorder(flatColor, lineWidth: 1) }
                .padding(.vertical, isBig ? 0 : 7).contentShape(Rectangle())
        } else {
            glossy(configuration, shape)
        }
    }

    private func glossy(_ configuration: Configuration, _ shape: RoundedRectangle) -> some View {
        configuration.label
            .font(.custom("HelveticaNeue-Bold", fixedSize: isBig ? 18 : 14)).foregroundStyle(.white)
            .shadow(color: .black.opacity(0.45), radius: 0, y: -1).lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 12).frame(maxWidth: isBig ? .infinity : nil).frame(height: isBig ? 46 : 30)
            .background { shape.fill(LinearGradient(colors: colors.map(Classic.color), startPoint: .top, endPoint: .bottom)) }
            .overlay { shape.fill(LinearGradient(
                stops: [.init(color: .white.opacity(0.32), location: 0), .init(color: .white.opacity(0.1), location: 0.5),
                        .init(color: .clear, location: 0.5)], startPoint: .top, endPoint: .bottom)).allowsHitTesting(false) }
            .overlay { if configuration.isPressed { shape.fill(.black.opacity(0.3)) } }
            .overlay { shape.strokeBorder(.black.opacity(0.45), lineWidth: 1) }
            .background { shape.fill(Classic.look.cellEdge.opacity(0.9)).offset(y: 1) }
            // Easier to hit than it looks
            .padding(.vertical, isBig ? 0 : 7).contentShape(Rectangle())
    }
}

/// How far something is, from 0 to 1
struct ClassicProgress: View {
    let value: Double

    var body: some View {
        let look = Classic.look
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(look.isFlat ? Classic.gradient([look.symbols, look.symbols]) : Classic.gradient(0xB9B9B9, 0xECECEC, 0xFFFFFF))
                Capsule().fill(Classic.gradient(look.progress))
                    .overlay(alignment: .top) {
                        Capsule().fill(.white.opacity(look.isFlat ? 0 : 0.4)).frame(height: 4).padding(.horizontal, 3).padding(.top, 1)
                    }
                    .frame(width: max(11, space.size.width * min(max(value, 0), 1)))
            }
            .clipShape(Capsule()).overlay { Capsule().strokeBorder(Color(white: 0.45), lineWidth: look.isFlat ? 0 : 1) }
        }
        .frame(height: look.isFlat ? 3 : 11)
        .accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(value * 100)) percent")
    }
}

/// The black bar at the bottom
struct ClassicTabBar: View {
    @Binding var selection: Int
    static let items = [
        ("Home", "house.fill"),
        ("iOS Versions", "square.stack.3d.up.fill"),
        ("Settings", "gearshape.fill")
    ]

    var body: some View {
        let look = Classic.look
        HStack(spacing: 4) {
            ForEach(Self.items.indices, id: \.self) { index in
                let isSelected = selection == index
                Button { selection = index } label: {
                    VStack(spacing: 2) {
                        Image(systemName: Self.items[index].1).font(.system(size: 22)).frame(height: 27)
                            .foregroundStyle(isSelected ? Classic.gradient(look.tab)
                                             : Classic.gradient(0x9A9A9A, 0x6E6E6E, 0x5A5A5A))
                            .shadow(color: look.isFlat ? .clear : isSelected ? Classic.color(look.tabGlow).opacity(0.6) : .black, radius: isSelected ? 4 : 0, y: isSelected ? 0 : -1)
                        Text(Self.items[index].0).font(.custom("HelveticaNeue-Bold", fixedSize: 10))
                            .foregroundStyle(look.isFlat ? (isSelected ? Classic.detail : Color(white: 0.5)) : isSelected ? .white : Color(white: 0.6))
                    }
                    .frame(maxWidth: 180).frame(height: 45)
                    .background {
                        if isSelected && !look.isFlat {
                            RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.14))
                                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.06), lineWidth: 1) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4).frame(maxWidth: .infinity).frame(height: 49)
        .background {
            if look.isFlat {
                Classic.color(look.bar[0]).overlay(alignment: .top) { Classic.color(look.barLine).frame(height: 0.5) }
                    .ignoresSafeArea(edges: .bottom)
            } else {
                LinearGradient(
                    stops: [.init(color: Color(white: 0.27), location: 0), .init(color: Color(white: 0.12), location: 0.5),
                            .init(color: Color(white: 0.02), location: 0.5), .init(color: .black, location: 1)],
                    startPoint: .top, endPoint: .bottom)
                    .overlay(alignment: .top) { Color.white.opacity(0.25).frame(height: 1) }
                    .overlay(alignment: .top) { Color.black.frame(height: 1).offset(y: -1) }
                    .background { Color.black.ignoresSafeArea(edges: .bottom) }
            }
        }
    }
}

extension View {
    /// A small explanation in a row
    func note(_ text: String) -> some View {
        Text(text).font(Classic.font(13)).foregroundStyle(Classic.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// One of the things to do, in their order
    func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(Classic.font(17, bold: true)).foregroundStyle(Classic.detail)
            Text(text).font(Classic.font(15)).foregroundStyle(Classic.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Something that didn't work, or that has to be done
    func warning(_ text: String) -> some View {
        Text(text).font(Classic.font(14, bold: true)).foregroundStyle(Classic.color(Classic.look.warning))
            .fixedSize(horizontal: false, vertical: true)
    }
}
