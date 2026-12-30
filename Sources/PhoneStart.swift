import CoreGraphics
import Foundation

/// Follows the iPhone 5s while it starts. It leaves its screen off, so this presses Home for the Lock screen to appear.
final class PhoneStart {
    private var start: VirtualPhone.Start
    private let screen = UnsafeMutableRawPointer.allocate(byteCount: VirtualPhone.screenBytes, alignment: 16)
    private var info = qemu_ios_frame_info()
    private var hasNewPicture = false

    /// With a delay, it also asks the device to turn itself off that long after its Lock screen appeared.
    init(turnOffAfter delay: TimeInterval? = nil) { start = .init(turnOffAfter: delay) }
    deinit { screen.deallocate() }

    var sawInterface: Bool { start.sawInterface }

    /// What the device shows, if that has changed since the last call
    func newPicture() -> CGImage? {
        guard hasNewPicture else { return nil }
        hasNewPicture = false
        let format = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        return CGContext(
            data: screen, width: Int(VirtualPhone.screen.width), height: Int(VirtualPhone.screen.height), bitsPerComponent: 8,
            bytesPerRow: Int(VirtualPhone.screen.width) * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format)?.makeImage()
    }

    /// Has to be called about twice a second.
    func step() {
        let isNew = lighttouch_copy_frame(screen, VirtualPhone.screenBytes, &info)
        if isNew { hasNewPicture = true }
        switch start.step(isNew ? UnsafeRawPointer(screen) : nil) {
        case .wait: break
        case .pressHome:
            lighttouch_send_button(QEMU_IOS_BUTTON_HOME, true)
            Thread.sleep(forTimeInterval: 0.15)
            lighttouch_send_button(QEMU_IOS_BUTTON_HOME, false)
        case .turnOff: lighttouch_request_powerdown()
        }
    }

    /// Does this on its own, until the Lock screen is there or the device is off.
    static func follow() {
        Thread.detachNewThread {
            let start = PhoneStart()
            while !start.sawInterface, lighttouch_state() != Int32(QEMU_IOS_STATE_FINISHED.rawValue) {
                start.step()
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }
}
