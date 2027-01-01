import AudioToolbox
import SwiftUI

/// The keyboard for the fields of the new YouTube app. That app is not inside the emulated device, so the device's own keyboard
/// can't write there, and the one of the real iPhone would push the picture up. This one looks like it did until iOS 6.
@MainActor @Observable
final class OldKeyboard {
    static let shared = OldKeyboard()

    private(set) var isShown = false
    /// Width to height, as on an iPhone or an iPad
    var shape: CGFloat = 320 / 216
    @ObservationIgnored private(set) weak var input: (UIView & UITextInput)?
    @ObservationIgnored fileprivate(set) weak var view: OldKeyboardView?

    /// Somebody tapped a field.
    func begin(_ field: UIView & UITextInput) {
        input = field
        // An empty view is there in the place of the keyboard of the real iPhone.
        let none = UIView(frame: .zero)
        if let field = field as? UITextField { field.inputView = none } else { (field as? UITextView)?.inputView = none }
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.reloadInputViews()
        isShown = true
        view?.start()
        // The page is shorter now, and the field may be below its end.
        Task { @MainActor [weak field] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let field else { return }
            var above = field.superview
            while let next = above, !(next is UIScrollView) { above = next.superview }
            guard let page = above as? UIScrollView else { return }
            page.scrollRectToVisible(field.convert(field.bounds.insetBy(dx: 0, dy: -24), to: page), animated: true)
        }
    }

    /// It stays when another field follows at once.
    func end() {
        Task { @MainActor in if input?.isFirstResponder != true { isShown = false } }
    }

    func close() {
        input?.resignFirstResponder()
        isShown = false
    }

    // MARK: What the keys do

    fileprivate var returnTitle: String {
        switch (input as? UITextField)?.returnKeyType {
        case .search: "Search"
        case .go: "Go"
        case .done: "Done"
        case .next: "Next"
        case .send: "Send"
        default: "return"
        }
    }

    /// At the start of a sentence
    fileprivate var wantsCapital: Bool {
        let kind = (input as? UITextField)?.autocapitalizationType ?? (input as? UITextView)?.autocapitalizationType ?? .none
        let before = textBefore
        switch kind {
        case .allCharacters: return true
        case .words: return before.last.map { $0.isWhitespace } ?? true
        case .sentences:
            let end = before.trimmingCharacters(in: .whitespaces)
            return end.isEmpty || end.hasSuffix("\n") || (before.last == " " && ".!?".contains(end.last!))
        default: return false
        }
    }

    private var textBefore: String {
        guard let input, let here = input.selectedTextRange?.start, let range = input.textRange(from: input.beginningOfDocument, to: here)
        else { return "" }
        return input.text(in: range) ?? ""
    }

    fileprivate func write(_ text: String) {
        let before = textBefore
        // Two spaces end a sentence.
        if text == " ", before.last == " ", let last = before.dropLast().last, last.isLetter || last.isNumber {
            input?.deleteBackward()
            input?.insertText(". ")
        } else {
            input?.insertText(text)
        }
    }

    fileprivate func delete() { input?.deleteBackward() }

    fileprivate func finish() {
        guard let field = input as? UITextField else {
            input?.insertText("\n")
            return
        }
        if field.delegate?.textFieldShouldReturn?(field) != false { field.sendActions(for: .editingDidEndOnExit) }
        if field.isFirstResponder { field.resignFirstResponder() }
    }
}

/// Its place on the screen
struct OldKeyboardPanel: UIViewRepresentable {
    func makeUIView(context: Context) -> OldKeyboardView {
        let view = OldKeyboardView()
        OldKeyboard.shared.view = view
        view.start()
        return view
    }

    func updateUIView(_ view: OldKeyboardView, context: Context) {}
}

final class OldKeyboardView: UIView {
    enum Key: Equatable {
        case text(String), space, shift, delete, finish, page(Page, String)
    }
    enum Page { case letters, numbers, signs }
    private enum Shift { case off, once, locked }

    private var page = Page.letters { didSet { change() } }
    private var shift = Shift.off { didSet { setNeedsDisplay() } }
    private var keys: [(key: Key, frame: CGRect)] = []
    private var fingers: [UITouch: Key] = [:]
    private var lastShift = Date.distantPast
    private var repeating: Timer?
    private let bubble = Bubble()

    init() {
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        contentMode = .redraw
        clipsToBounds = false
        bubble.isHidden = true
        addSubview(bubble)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A field is there to write in.
    func start() {
        page = .letters
        shift = OldKeyboard.shared.wantsCapital ? .once : .off
    }

    // MARK: The keys

    override func layoutSubviews() {
        super.layoutSubviews()
        change()
    }

    private func change() {
        var new: [(Key, CGRect)] = []
        /// Places as on the 320 points of an old iPhone
        func add(_ key: Key, _ x: CGFloat, _ row: CGFloat, _ width: CGFloat) { new.append((key, CGRect(x: x, y: row * 53 + 11, width: width, height: 40))) }
        func add(_ letters: String, row: CGFloat, from start: CGFloat, step: CGFloat = 32) {
            for (index, letter) in letters.enumerated() { add(.text(String(letter)), start + CGFloat(index) * step + 3, row, step - 6) }
        }
        switch page {
        case .letters:
            add("qwertyuiop", row: 0, from: 0)
            add("asdfghjkl", row: 1, from: 16)
            add("zxcvbnm", row: 2, from: 48)
            add(.shift, 3, 2, 37)
        case .numbers:
            add("1234567890", row: 0, from: 0)
            add("-/:;()$&@\"", row: 1, from: 0)
            add(".,?!'", row: 2, from: 48, step: 44.8)
            add(.page(.signs, "#+="), 3, 2, 37)
        case .signs:
            add("[]{}#%^*+=", row: 0, from: 0)
            add("_\\|~<>€£¥•", row: 1, from: 0)
            add(".,?!'", row: 2, from: 48, step: 44.8)
            add(.page(.numbers, "123"), 3, 2, 37)
        }
        add(.delete, 280, 2, 37)
        add(page == .letters ? .page(.numbers, "123") : .page(.letters, "ABC"), 3, 3, 74)
        add(.space, 83, 3, 154)
        add(.finish, 243, 3, 74)
        let size = CGSize(width: bounds.width / 320, height: bounds.height / 216)
        keys = new.map { ($0, CGRect(x: $1.minX * size.width, y: $1.minY * size.height, width: $1.width * size.width, height: $1.height * size.height)) }
        accessibilityElements = keys.map { item in
            let element = KeyElement(accessibilityContainer: self)
            element.accessibilityLabel = name(item.key)
            element.accessibilityTraits = .keyboardKey
            element.accessibilityFrameInContainerSpace = item.frame
            element.press = { [weak self] in self?.press(item.key) }
            return element
        }
        setNeedsDisplay()
    }

    private func name(_ key: Key) -> String {
        switch key {
        case .text(let text): text
        case .space: "space"
        case .shift: "shift"
        case .delete: "delete"
        case .finish: OldKeyboard.shared.returnTitle
        case .page(_, let title): title
        }
    }

    /// For the test: a key by its name
    func press(named name: String) -> Bool {
        guard let item = keys.first(where: { self.name($0.key) == name }) else { return false }
        press(item.key)
        return true
    }

    private func press(_ key: Key) {
        let keyboard = OldKeyboard.shared
        switch key {
        case .text(let text):
            keyboard.write(shift == .off ? text : text.uppercased())
            if shift != .locked { shift = keyboard.wantsCapital ? .once : .off }
            if text == "'" { page = .letters }
        case .space:
            keyboard.write(" ")
            if page != .letters { page = .letters }
            if shift != .locked { shift = keyboard.wantsCapital ? .once : .off }
        case .shift:
            let isDouble = lastShift.timeIntervalSinceNow > -0.35
            lastShift = Date()
            shift = isDouble ? .locked : shift == .off ? .once : .off
        case .delete:
            keyboard.delete()
            if shift != .locked { shift = keyboard.wantsCapital ? .once : .off }
        case .finish:
            keyboard.finish()
        case .page(let new, _):
            page = new
        }
    }

    // MARK: Fingers

    /// The nearest one. There is no place between the keys.
    private func key(at touch: UITouch) -> Key? {
        let point = touch.location(in: self)
        func distance(_ frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
        }
        return keys.min { distance($0.frame) < distance($1.frame) }?.key
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // Who types fast puts the next finger down before the last one is up.
            for (earlier, key) in fingers where isOnRelease(key) {
                fingers[earlier] = nil
                press(key)
            }
            guard let key = key(at: touch) else { continue }
            AudioServicesPlaySystemSound(1104)
            fingers[touch] = key
            guard !isOnRelease(key) else { continue }
            press(key)
            if key == .delete {
                repeating?.invalidate()
                repeating = .scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.repeatDelete() } }
            }
        }
        show()
    }

    private func repeatDelete() {
        press(.delete)
        repeating = .scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.press(.delete) } }
    }

    /// Letters count once the finger is up, as it can still move to the right one. The others act at once.
    private func isOnRelease(_ key: Key) -> Bool {
        switch key {
        case .text, .space, .finish: true
        default: false
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let old = fingers[touch], case .text = old, let new = key(at: touch), case .text = new else { continue }
            fingers[touch] = new
        }
        show()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let key = fingers.removeValue(forKey: touch) else { continue }
            if isOnRelease(key) { press(key) }
        }
        if !fingers.values.contains(.delete) { repeating?.invalidate() }
        show()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { fingers[touch] = nil }
        if !fingers.values.contains(.delete) { repeating?.invalidate() }
        show()
    }

    /// The letter under the finger, larger and above it
    private func show() {
        setNeedsDisplay()
        let held = fingers.values.compactMap { key -> (String, CGRect)? in
            guard case .text(let text) = key, let frame = keys.first(where: { $0.key == key })?.frame else { return nil }
            return (text.uppercased(), frame)
        }.last
        bubble.isHidden = held == nil
        guard let (text, frame) = held else { return }
        let more = min(frame.width * 0.45, 20), width = frame.width + more * 2
        bubble.frame = CGRect(x: min(max(frame.midX - width / 2, 0), bounds.width - width), y: frame.minY - frame.height * 1.35,
                              width: width, height: frame.height * 2.35 + 3)
        bubble.key = CGRect(x: frame.minX - bubble.frame.minX, y: frame.height * 1.35, width: frame.width, height: frame.height)
        bubble.text = text
        bubble.setNeedsDisplay()
    }

    // MARK: The picture

    fileprivate static let white = [0xFCFCFC, 0xE9EAEC, 0xD3D6DA], grey = [0x9AA3B0, 0x737D8C, 0x5B6574], blue = [0x7FAEF2, 0x3B7BE2, 0x1F58C6]

    fileprivate static func fill(_ path: UIBezierPath, _ colors: [Int], in context: CGContext) {
        let list = colors.map { UIColor(Classic.color($0)).cgColor } as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: list, locations: nil) else { return }
        context.saveGState()
        path.addClip()
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: path.bounds.minY), end: CGPoint(x: 0, y: path.bounds.maxY), options: [])
        context.restoreGState()
    }

    fileprivate static func write(_ text: String, size: CGFloat, color: UIColor, light: UIColor, offset: CGFloat, in frame: CGRect) {
        let shadow = NSShadow()
        shadow.shadowColor = light
        shadow.shadowOffset = CGSize(width: 0, height: offset)
        let words = NSAttributedString(string: text, attributes: [
            .font: UIFont(name: "Helvetica-Bold", size: size) ?? .boldSystemFont(ofSize: size), .foregroundColor: color, .shadow: shadow
        ])
        let room = words.size()
        words.draw(at: CGPoint(x: frame.midX - room.width / 2, y: frame.midY - room.height / 2))
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        let scale = min(bounds.width / 320, bounds.height / 216)
        Self.fill(UIBezierPath(rect: bounds), [0x97A0AE, 0x69727F], in: context)
        UIColor(white: 0.25, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1))
        UIColor(white: 1, alpha: 0.4).setFill()
        context.fill(CGRect(x: 0, y: 1, width: bounds.width, height: 1))
        let held = Array(fingers.values)
        for (key, frame) in keys {
            let path = UIBezierPath(roundedRect: frame, cornerRadius: 5 * scale)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 1, color: UIColor(white: 0.08, alpha: 0.9).cgColor)
            UIColor(white: 0.2, alpha: 1).setFill()
            path.fill()
            context.restoreGState()
            var colors = Self.grey
            switch key {
            case .text: colors = Self.white
            case .space: colors = held.contains(key) ? [0xB9BDC4, 0xA5AAB3] : Self.white
            case .shift: if shift == .locked { colors = Self.blue }
            case .finish: if name(key) != "return" { colors = Self.blue }
            default: break
            }
            if held.contains(key), colors == Self.grey || colors == Self.blue { colors = [0x4A5260, 0x6B7584] }
            Self.fill(path, colors, in: context)
            switch key {
            case .text(let text):
                Self.write(text.uppercased(), size: 22 * scale, color: .black, light: .white, offset: 1, in: frame)
            case .space:
                Self.write("space", size: 16 * scale, color: UIColor(white: 0.3, alpha: 1), light: .white, offset: 1, in: frame)
            case .page, .finish:
                Self.write(name(key), size: (frame.width < 50 * scale ? 14 : 16) * scale, color: .white, light: UIColor(white: 0, alpha: 0.6), offset: -1, in: frame)
            case .shift:
                symbol(shift == .off ? "shift" : "shift.fill", 18 * scale, shift == .once ? UIColor(Classic.color(0xBFE0FF)) : .white, in: frame)
            case .delete:
                symbol("delete.left.fill", 18 * scale, .white, in: frame)
            }
        }
    }

    private func symbol(_ name: String, _ size: CGFloat, _ color: UIColor, in frame: CGRect) {
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
        guard let image else { return }
        image.draw(at: CGPoint(x: frame.midX - image.size.width / 2, y: frame.midY - image.size.height / 2))
    }
}

/// A key with its letter above the finger
private final class Bubble: UIView {
    var text = ""
    var key = CGRect.zero

    init() {
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), !text.isEmpty else { return }
        let top = CGRect(x: 1, y: 1, width: bounds.width - 2, height: key.minY * 0.84), round: CGFloat = 9, small: CGFloat = 5
        let path = UIBezierPath()
        path.move(to: CGPoint(x: top.minX + round, y: top.minY))
        path.addArc(withCenter: CGPoint(x: top.maxX - round, y: top.minY + round), radius: round, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: top.maxX, y: top.maxY - round))
        path.addCurve(to: CGPoint(x: key.maxX, y: key.minY + 6), controlPoint1: CGPoint(x: top.maxX, y: top.maxY), controlPoint2: CGPoint(x: key.maxX, y: top.maxY))
        path.addArc(withCenter: CGPoint(x: key.maxX - small, y: key.maxY - small), radius: small, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addArc(withCenter: CGPoint(x: key.minX + small, y: key.maxY - small), radius: small, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: key.minX, y: key.minY + 6))
        path.addCurve(to: CGPoint(x: top.minX, y: top.maxY - round), controlPoint1: CGPoint(x: key.minX, y: top.maxY), controlPoint2: CGPoint(x: top.minX, y: top.maxY))
        path.addArc(withCenter: CGPoint(x: top.minX + round, y: top.minY + round), radius: round, startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        path.close()
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: UIColor(white: 0, alpha: 0.7).cgColor)
        UIColor.white.setFill()
        path.fill()
        context.restoreGState()
        OldKeyboardView.fill(path, OldKeyboardView.white, in: context)
        OldKeyboardView.write(text, size: top.height * 0.72, color: .black, light: .white, offset: 1, in: top)
    }
}

private final class KeyElement: UIAccessibilityElement {
    var press: (@MainActor () -> Void)?

    override func accessibilityActivate() -> Bool {
        press?()
        return press != nil
    }
}
