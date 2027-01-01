import UIKit

/// The page server of the device that runs, if the user wants one
enum GuestPages {
    private static let lock = NSLock()
    private static var server: PageServer?

    private static var current: PageServer? {
        lock.lock()
        defer { lock.unlock() }
        return server
    }

    /// Before a device starts. pixels is the size of its screen, and scale how many of them make a point.
    static func prepare(enabled: Bool, pixels: CGSize, scale: Int, quality: Double) {
        close()
        guard enabled, let script = Bundle.main.url(forResource: "PageMap", withExtension: "js"),
              let text = try? String(contentsOf: script, encoding: .utf8) else { return }
        let factor = max(scale, 1)
        let width = Int(min(pixels.width, pixels.height)) / factor
        // Without the bars of Safari
        let height = Int(max(pixels.width, pixels.height)) / factor * 5 / 6
        let server = PageServer(script: text, youTube: YouTube { await YouTubeApp.shared.open() }, width: width, screen: height) {
            await WebPage(size: CGSize(width: width, height: height), scale: CGFloat(factor), quality: quality)
        }
        lock.lock()
        self.server = server
        lock.unlock()
        engine_set_page_opener { socket in
            guard let server = GuestPages.current else { return false }
            server.serve(socket)
            return true
        }
    }

    static func close() {
        engine_set_page_opener(nil)
        lock.lock()
        let server = server
        self.server = nil
        lock.unlock()
        if let server { Task { await server.close() } }
    }
}
