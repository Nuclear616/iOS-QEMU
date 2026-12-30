import CoreGraphics
import Foundation

/// Follows a 64-bit iPhone while it starts. It leaves its screen off, so this presses Home for the Lock screen to appear.
final class PhoneStart {
    private let phone: VirtualPhone
    private var start: VirtualPhone.Start
    private let screen: UnsafeMutableRawPointer
    private var info = qemu_ios_frame_info()
    private var hasNewPicture = false

    /// With a delay, it also asks the device to turn itself off that long after its Lock screen appeared.
    init(_ phone: VirtualPhone, turnOffAfter delay: TimeInterval? = nil) {
        self.phone = phone
        start = .init(phone, turnOffAfter: delay)
        screen = .allocate(byteCount: phone.screenBytes, alignment: 16)
    }
    deinit { screen.deallocate() }

    var sawInterface: Bool { start.sawInterface }

    /// What the device shows, if that has changed since the last call
    func newPicture() -> CGImage? {
        guard hasNewPicture else { return nil }
        hasNewPicture = false
        let format = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        return CGContext(
            data: screen, width: phone.width, height: phone.height, bitsPerComponent: 8,
            bytesPerRow: phone.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format)?.makeImage()
    }

    /// Has to be called about twice a second.
    func step() {
        let isNew = lighttouch_copy_frame(screen, phone.screenBytes, &info)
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
    static func follow(_ phone: VirtualPhone) {
        Thread.detachNewThread {
            let start = PhoneStart(phone)
            while !start.sawInterface, lighttouch_state() != Int32(QEMU_IOS_STATE_FINISHED.rawValue) {
                start.step()
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }
}
