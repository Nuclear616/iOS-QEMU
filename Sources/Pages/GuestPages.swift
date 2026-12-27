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
        var youTube: YouTube?
        if let search = Bundle.main.url(forResource: "YouTube", withExtension: "js"),
           let search = try? String(contentsOf: search, encoding: .utf8),
           let clip = Bundle.main.url(forResource: "YouTube", withExtension: "mp4"), let clip = try? Data(contentsOf: clip) {
            youTube = YouTube(script: search, clip: clip, getPicture: oldPicture) {
                await WebPage(size: CGSize(width: 390, height: 700), scale: 1, quality: 0.5)
            } show: { id, title, page in
                await VideoPlayer.play(id, title: title, page: page)
            }
        }
        let server = PageServer(script: text, youTube: youTube, width: width, screen: height) {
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

    /// The pictures of videos are 480 x 360, with black above and below most of them.
    private static func oldPicture(_ url: URL) async -> Data? {
        if url.scheme == "symbol" { return drawing(of: String(url.absoluteString.dropFirst(7))) }
        guard let (data, _) = try? await URLSession.shared.data(from: url), let picture = UIImage(data: data) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, true)
        let size = CGSize(width: 360, height: 270)
        let place = CGPoint(x: (size.width - picture.size.width) / 2, y: (size.height - picture.size.height) / 2)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            picture.draw(at: place)
        }
    }

    /// A white symbol on YouTube's red
    private static func drawing(of symbol: String) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, true)
        let size = CGSize(width: 360, height: 270), look = UIImage.SymbolConfiguration(pointSize: 130, weight: .semibold)
        guard let picture = UIImage(systemName: symbol, withConfiguration: look)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor(red: 0.8, green: 0.09, blue: 0.09, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            picture.draw(at: CGPoint(x: (size.width - picture.size.width) / 2, y: (size.height - picture.size.height) / 2))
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
