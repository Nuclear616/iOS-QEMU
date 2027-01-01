import SwiftUI
import UIKit

/// Shows the guest's panel and forwards touches to it.
struct GuestScreen: UIViewRepresentable {
    let engine: GuestEngine
    /// Called once, on the main thread, when the first frame is on screen.
    var onFirstFrame: () -> Void = {}

    func makeUIView(context: Context) -> GuestScreenView {
        let view = GuestScreenView(engine: engine)
        view.onFirstFrame = onFirstFrame
        return view
    }

    func updateUIView(_ view: GuestScreenView, context: Context) {
        view.onFirstFrame = onFirstFrame
    }

    static func dismantleUIView(_ view: GuestScreenView, coordinator: ()) {
        YouTubeApp.shared.end()
        view.stop()
    }
}

/// The engine keeps the newest picture. This view checks it on every screen
/// refresh and only redraws if it has changed.
final class GuestScreenView: UIView {
    var onFirstFrame: () -> Void = {}
    private(set) static weak var current: GuestScreenView?
    /// Lies on the guest's picture, and gets the touches there.
    var cover: UIView? {
        didSet {
            guard cover !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let cover { addSubview(cover) }
            isAccessibilityElement = cover == nil
            for finger in fingers.indices { end(finger) }
            setNeedsLayout()
        }
    }

    private var displayLink: CADisplayLink?
    private var isFollowing = false
    private var shownSequence: UInt64 = 0
    private let engine: GuestEngine
    private var guestSize: CGSize
    /// The iPad's panel is mounted on its side, with the top of the device at its left edge.
    private let isPad: Bool
    /// How the device is held. The iPad turns with the window, as its apps do. The screen of an iPhone stays as it is,
    /// and the device learns how the real one is held.
    private var held = UIDeviceOrientation.portrait
    private var isHoldKnown = false
    /// The quarter turns to the right that the panel's picture needs
    private var turns: Int {
        guard isPad else { return 0 }
        switch held {
        case .landscapeLeft: return 0
        case .landscapeRight: return 2
        case .portraitUpsideDown: return 3
        default: return 1
        }
    }
    private let screenLayer = CALayer()
    private var meter: SpeedMeter?
    /// The fingers that the guest knows of, at most as many as the engine can follow.
    private var fingers: [UITouch?]

    init(engine: GuestEngine) {
        self.engine = engine
        guestSize = engine.panelSize
        isPad = guestSize.width > guestSize.height
        fingers = Array(repeating: nil, count: engine.fingers)
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = engine.fingers > 1
        isAccessibilityElement = true
        accessibilityLabel = "Emulated display"
        accessibilityTraits = .allowsDirectInteraction
        screenLayer.isOpaque = true
        screenLayer.contentsGravity = .resize
        screenLayer.magnificationFilter = .linear
        screenLayer.minificationFilter = .trilinear
        // A new picture must replace the old one at once, without a crossfade.
        screenLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        layer.addSublayer(screenLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Drawing

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { Self.current = self }
        if window == nil {
            stop()
            if isFollowing { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
            isFollowing = false
        } else if displayLink == nil {
            // The proxy keeps the display link from retaining this view.
            let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
            // Also for a device that draws less often, since it doesn't do that in step with this one.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
            if UserDefaults.standard.bool(forKey: "showsSpeed") {
                let meter = SpeedMeter()
                addSubview(meter)
                self.meter = meter
            }
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            isFollowing = true
        }
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        for finger in fingers.indices { end(finger) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = guestRect
        screenLayer.position = CGPoint(x: rect.midX, y: rect.midY)
        screenLayer.bounds.size = turns % 2 == 1 ? CGSize(width: rect.height, height: rect.width) : rect.size
        screenLayer.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2))
        cover?.frame = rect
        // Below the picture if there is room, else on the bar with the time: many apps have their buttons at the bottom.
        let hasRoom = bounds.maxY - rect.maxY >= 18
        meter?.frame = CGRect(x: rect.minX + 4, y: hasRoom ? rect.maxY + 2 : rect.minY + 1, width: rect.width - 8, height: 16)
    }

    /// The guest picture, centred and as large as fits without distortion.
    private var guestRect: CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let upright = turns % 2 == 1 ? CGSize(width: guestSize.height, height: guestSize.width) : guestSize
        let scale = min(bounds.width / upright.width, bounds.height / upright.height)
        let size = CGSize(width: upright.width * scale, height: upright.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// Also finds out about a turn from one side to the other, which no view gets laid out for.
    private func followHolding() {
        let now: UIDeviceOrientation
        if isPad {
            // A part of the real iPad's screen can have another shape than the whole.
            guard let window, let scene = window.windowScene else { return }
            let isWide = window.bounds.width > window.bounds.height
            switch scene.interfaceOrientation {
            case .landscapeLeft: now = isWide ? .landscapeRight : .portrait
            case .portraitUpsideDown: now = isWide ? .landscapeLeft : .portraitUpsideDown
            default: now = isWide ? .landscapeLeft : .portrait
            }
        } else if UIDevice.current.userInterfaceIdiom == .phone, (1...4).contains(UIDevice.current.orientation.rawValue) {
            now = UIDevice.current.orientation
        } else {
            now = held
        }
        if now != held {
            for finger in fingers.indices { end(finger) }
            (held, isHoldKnown) = (now, false)
            setNeedsLayout()
        }
        if !isHoldKnown { isHoldKnown = engine.hold(held) }
    }

    fileprivate func refresh() {
        meter?.update()
        followHolding()
        guard let frame = engine.frame(after: shownSequence) else { return }
        meter?.countPicture()
        if let meter, meter !== subviews.last { bringSubviewToFront(meter) }
        let isFirst = shownSequence == 0
        shownSequence = frame.sequence
        let size = CGSize(width: frame.image.width, height: frame.image.height)
        if size != guestSize {
            guestSize = size
            setNeedsLayout()
        }
        screenLayer.contents = frame.image
        if isFirst { onFirstFrame() }
    }

    // MARK: Touch

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where guestRect.contains(touch.location(in: self)) {
            guard let finger = fingers.firstIndex(where: { $0 == nil }) else { return }
            fingers[finger] = touch
            send(finger, LIGHTTOUCH_TOUCH_BEGAN)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for (finger, touch) in fingers.enumerated() {
            if let touch, touches.contains(touch) { send(finger, LIGHTTOUCH_TOUCH_MOVED) }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for (finger, touch) in fingers.enumerated() {
            if let touch, touches.contains(touch) { end(finger) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private func end(_ finger: Int) {
        guard fingers[finger] != nil else { return }
        send(finger, LIGHTTOUCH_TOUCH_ENDED)
        fingers[finger] = nil
    }

    private func send(_ finger: Int, _ phase: lighttouch_touch_phase) {
        let rect = guestRect
        guard let touch = fingers[finger], rect.width > 0, rect.height > 0 else { return }
        let point = touch.location(in: self)
        // Drags may run past the edge of the panel.
        let x = min(max((point.x - rect.minX) / rect.width, 0), 1)
        let y = min(max((point.y - rect.minY) / rect.height, 0), 1)
        let (panelX, panelY) = [(x, y), (y, 1 - x), (1 - x, 1 - y), (1 - y, x)][turns]
        engine.send(phase, finger: finger, x: panelX, y: panelY)
    }
}

private final class DisplayLinkProxy: NSObject {
    private weak var view: GuestScreenView?
    init(_ view: GuestScreenView) { self.view = view }
    @objc func tick() { view?.refresh() }
}

/// The click of a real button, made by the phone's haptic engine: one when it goes down and a lighter one when it
/// comes back up. A device without that engine, such as an iPad, does nothing.
@MainActor
private enum ButtonClick {
    private static let engine = UIImpactFeedbackGenerator(style: .rigid)

    /// Wakes the haptic engine, so that the next click comes without a delay.
    static func prepare() { engine.prepare() }

    static func play(down: Bool) {
        engine.impactOccurred(intensity: down ? 1 : 0.6)
        engine.prepare()
    }
}

/// A hardware button which stays pressed for as long as the finger is down, so
/// that long presses (power off, icon rearranging) work as on the device.
@MainActor
struct HardwareButton<Label: View>: View {
    let engine: GuestEngine
    let button: qemu_ios_button
    let name: String
    /// Whether it can be felt.
    var clicks = false
    @ViewBuilder let label: () -> Label
    @State private var isPressed = false
    /// iOS can take a finger away for a gesture of its own, such as those for multitasking on the iPad. That ends
    /// this, but not the gesture.
    @GestureState private var isTouched = false

    var body: some View {
        label()
            .opacity(isPressed ? 0.55 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($isTouched) { _, isTouched, _ in isTouched = true }
                .onChanged { _ in setPressed(true) }
                .onEnded { _ in setPressed(false) })
            .onChange(of: isTouched) { _, isTouched in if !isTouched { setPressed(false) } }
            .onAppear { if clicks { ButtonClick.prepare() } }
            .onDisappear { setPressed(false) }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                engine.send(button, down: true)
                engine.send(button, down: false)
            }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        // Both lead away from the new YouTube app, which lies over the old one.
        if pressed, button == QEMU_IOS_BUTTON_HOME || button == QEMU_IOS_BUTTON_POWER { YouTubeApp.shared.close() }
        engine.send(button, down: pressed)
        if clicks { ButtonClick.play(down: pressed) }
    }
}

/// The running device: full screen, with its hardware buttons.
struct EmulatorScreen: View {
    let engine: GuestEngine
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var hasPicture = false
    @State private var confirmingStop = false
    @State private var files: DeviceFiles?

    var body: some View {
        GeometryReader { space in
            // An iPad on its side has room for the buttons beside the screen. The views stay the same ones, as the
            // screen would start anew otherwise.
            let isWide = space.size.width > space.size.height
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let bar = isWide ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                bar { controls }
                    .buttonStyle(.plain)
                    .padding(isWide ? .vertical : .horizontal, 8)
                screen
                homeButton.offset(y: isWide ? 0 : homeButtonOffset(in: space))
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .background(Color.black.ignoresSafeArea())
        .persistentSystemOverlays(.hidden)
    }

    /// The picture fills the height or the width of its place, in the middle. The button goes halfway between its lower
    /// edge and that of the phone, which is further down than where views end on a phone without a home button.
    private func homeButtonOffset(in space: GeometryProxy) -> CGFloat {
        let panel = engine.panelSize, ratio = max(panel.width, panel.height) / max(min(panel.width, panel.height), 1)
        let height = space.size.height - Self.barHeight - Self.homeButtonHeight
        return (space.safeAreaInsets.bottom - max(height - space.size.width * ratio, 0) / 2) / 2
    }

    private static let barHeight: CGFloat = 44, homeButtonHeight: CGFloat = 76

    @ViewBuilder
    private var controls: some View {
        HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_POWER, name: "Sleep/Wake") { icon("power") }
        HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_VOLUME_DOWN, name: "Volume down") { icon("speaker.minus.fill") }
        HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_VOLUME_UP, name: "Volume up") { icon("speaker.plus.fill") }
        Spacer(minLength: 0)
        if engine.files != nil {
            Button { files = engine.files } label: { icon("folder.fill") }
                .accessibilityLabel("Apps and files of the device")
                .disabled(fileStore.isPaused)
                .sheet(item: $files) { DevicePage(title: "This Device", files: $0) }
        }
        Button { fileStore.setPaused(!fileStore.isPaused) } label: {
            icon(fileStore.isPaused ? "play.fill" : "pause.fill")
        }
        .accessibilityLabel(fileStore.isPaused ? "Resume" : "Pause")
        Button { confirmingStop = true } label: { icon("xmark") }
            .accessibilityLabel("Stop the device")
            // The iPad shows it at the view that has it.
            .confirmationDialog(fileStore.isStopping ? "The device is turning itself off." : "Stop the device?",
                                isPresented: $confirmingStop, titleVisibility: .visible) {
                Button(fileStore.isStopping ? "Cut Its Power" : "Stop", role: .destructive) { fileStore.stopBoot() }
            } message: {
                if engine.turnsItselfOff, !fileStore.isStopping {
                    Text("It turns itself off first, which can take a minute.")
                } else {
                    Text("Changes from the last half minute may be lost.")
                }
            }
    }

    private var screen: some View {
        GuestScreen(engine: engine) { hasPicture = true }
            .overlay {
                if !hasPicture {
                    VStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("Starting…").font(.footnote).foregroundStyle(.white.opacity(0.7))
                    }
                } else if fileStore.isPaused {
                    Label("Paused", systemImage: "pause.fill")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(.black.opacity(0.7), in: Capsule())
                }
            }
    }

    private var homeButton: some View {
        HardwareButton(engine: engine, button: QEMU_IOS_BUTTON_HOME, name: "Home", clicks: true) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Color(white: 0.05), Color(white: 0.2)],
                                             startPoint: .top, endPoint: .bottom))
                Circle().stroke(.white.opacity(0.18), lineWidth: 1)
                RoundedRectangle(cornerRadius: 5).stroke(.white.opacity(0.7), lineWidth: 2)
                    .frame(width: 20, height: 20)
            }
            .frame(width: 60, height: 60)
            .frame(width: Self.homeButtonHeight, height: Self.homeButtonHeight)
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 48, height: Self.barHeight)
            .contentShape(Rectangle())
    }
}
