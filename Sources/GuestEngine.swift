import CoreGraphics
import Foundation
import HostRuntime
import UIKit

/// One of the two emulators in this app, for the screen that shows the running device.
protocol GuestEngine: AnyObject {
    /// The size of the panel before the guest has drawn anything.
    var panelSize: CGSize { get }
    var state: qemu_ios_engine_state { get }
    /// The newest picture, if there is one after the given one.
    func frame(after sequence: UInt64) -> (image: CGImage, sequence: UInt64)?
    /// The most fingers that it can follow.
    var fingers: Int { get }
    /// x and y are fractions of the panel.
    func send(_ phase: lighttouch_touch_phase, finger: Int, x: Double, y: Double)
    func send(_ button: qemu_ios_button, down: Bool)
    /// Tells the device how it is held. False if it doesn't run yet.
    func hold(_ orientation: UIDeviceOrientation) -> Bool
    func setPaused(_ paused: Bool)
    func requestStop()
    /// Whether requestStop() lets the device turn itself off. A second one does not wait for that.
    var turnsItselfOff: Bool { get }
    /// The apps and files of the device that runs, if they can be read now.
    @MainActor var files: DeviceFiles? { get }
}

extension GuestEngine {
    var turnsItselfOff: Bool { false }
    func hold(_ orientation: UIDeviceOrientation) -> Bool { true }
    @MainActor var files: DeviceFiles? { nil }
}

/// Copies pictures of an engine, which come as 32-bit words of the form 0xXXRRGGBB.
final class FrameCopier {
    private var capacity: Int

    init(panelSize: CGSize) {
        capacity = Int(panelSize.width) * Int(panelSize.height) * 4
    }

    /// Calls copy with a buffer for the pixels. It fails if there is no new picture, or if the buffer is too small.
    func frame(after sequence: UInt64, copy: (UnsafeMutableRawPointer, Int, inout qemu_ios_frame_info) -> Bool)
        -> (image: CGImage, sequence: UInt64)? {
        // The second attempt is for when the guest has changed resolution.
        for _ in 0..<2 {
            var info = qemu_ios_frame_info()
            info.sequence = sequence
            guard capacity > 0, let pixels = malloc(capacity) else { return nil }
            if copy(pixels, capacity, &info) {
                let size = Int(info.stride) * Int(info.height)
                let data = Data(bytesNoCopy: pixels, count: size, deallocator: .free)
                return Self.image(data, info).map { ($0, info.sequence) }
            }
            free(pixels)
            let needed = Int(info.stride) * Int(info.height)
            guard needed > capacity else { return nil }
            capacity = needed
        }
        return nil
    }

    private static func image(_ data: Data, _ info: qemu_ios_frame_info) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        return CGImage(width: Int(info.width), height: Int(info.height),
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(info.stride),
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: format, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The engine that is linked into the app, see engine/ios-bridge.c. It runs the iPod touch 2G with version 2.1.1.
final class BuiltInEngine: GuestEngine {
    static let panel = CGSize(width: Int(QEMU_IOS_DISPLAY_WIDTH), height: Int(QEMU_IOS_DISPLAY_HEIGHT))
    let panelSize = panel
    let fingers = 1
    private lazy var copier = FrameCopier(panelSize: panelSize)

    var state: qemu_ios_engine_state { qemu_ios_state() }

    func frame(after sequence: UInt64) -> (image: CGImage, sequence: UInt64)? {
        guard qemu_ios_display_sequence() != sequence else { return nil }
        return copier.frame(after: sequence) { qemu_ios_display_copy($0, $1, &$2) }
    }

    func send(_ phase: lighttouch_touch_phase, finger: Int, x: Double, y: Double) {
        qemu_ios_send_touch(Float(x), Float(y), phase != LIGHTTOUCH_TOUCH_ENDED)
    }

    func send(_ button: qemu_ios_button, down: Bool) { qemu_ios_send_button(button, down) }
    func setPaused(_ paused: Bool) { qemu_ios_set_paused(paused) }
    func requestStop() { qemu_ios_request_stop() }
}

/// Light Touch's engine, which runs the other devices.
final class LightTouchGuestEngine: GuestEngine {
    let panelSize: CGSize
    let fingers = 2
    private lazy var copier = FrameCopier(panelSize: panelSize)
    private var audio: GuestAudio?
    private var camera: GuestCamera?
    private var power: GuestPower?
    /// The version, if the device has the helper for its files.
    private let helped: (version: String, board: Board)?
    /// The seconds that the device gets to turn itself off when it is stopped, which leaves its disk in order
    private let turnsOffWithin: TimeInterval?
    private var isStopping = false
    /// Whether the device has lost its power while it ran
    private(set) var wasCut = false
    var turnsItselfOff: Bool { turnsOffWithin != nil }

    init(panelSize: CGSize, helped: (version: String, board: Board)? = nil, turnsOffWithin: TimeInterval? = nil) {
        (self.panelSize, self.helped, self.turnsOffWithin) = (panelSize, helped, turnsOffWithin)
    }

    var state: qemu_ios_engine_state { qemu_ios_engine_state(UInt32(lighttouch_state())) }

    @MainActor func startParts() {
        audio = GuestAudio()
        camera = GuestCamera()
        power = GuestPower()
    }

    func frame(after sequence: UInt64) -> (image: CGImage, sequence: UInt64)? {
        copier.frame(after: sequence) { lighttouch_copy_frame($0, $1, &$2) }
    }

    func send(_ phase: lighttouch_touch_phase, finger: Int, x: Double, y: Double) {
        lighttouch_send_touch(Int32(finger), phase, x, y)
    }

    func send(_ button: qemu_ios_button, down: Bool) { lighttouch_send_button(button, down) }

    func hold(_ orientation: UIDeviceOrientation) -> Bool { lighttouch_set_orientation(Int32(orientation.rawValue)) }

    @MainActor var files: DeviceFiles? {
        helped.map { DeviceFiles(GuestAgent(version: $0.version), version: $0.version, board: $0.board) }
    }

    func setPaused(_ paused: Bool) {
        lighttouch_set_paused(paused)
        audio?.setPaused(paused)
        camera?.setPaused(paused)
    }

    func requestStop() {
        audio?.stop()
        audio = nil
        camera?.stop()
        camera = nil
        power = nil
        guard let turnsOffWithin, !isStopping else { return cut() }
        isStopping = true
        lighttouch_set_paused(false)
        lighttouch_request_powerdown()
        // One that has not started yet, or hangs, does not listen. Asking a second time does not wait either.
        DispatchQueue.main.asyncAfter(deadline: .now() + turnsOffWithin) { [weak self] in
            if self?.state == QEMU_IOS_STATE_RUNNING { self?.cut() }
        }
    }

    private func cut() {
        wasCut = true
        lighttouch_request_stop()
    }
}
