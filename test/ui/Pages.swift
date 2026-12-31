import Foundation
import SwiftUI
import UIKit

/// Asks for web pages as the browser of a device does, see pages.sh. Saves what that one would show.
@_cdecl("ui_test_pages")
func uiTestPages(_: UnsafeMutableRawPointer?) {
    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Pages", isDirectory: true)
    Task { @MainActor in
        // Once the app has its window
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        // Only a device with a screen of this size, for a picture of its buttons
        if let panel = ProcessInfo.processInfo.environment["UI_TEST_PANEL"]?.split(separator: "x").compactMap({ Double($0) }), panel.count == 2 {
            return showDevice(CGSize(width: panel[0], height: panel[1]))
        }
        GuestPages.prepare(enabled: true, pixels: CGSize(width: 640, height: 960), scale: 2, quality: 0.7)
        Task.detached {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var failures = 0
            for (index, address) in (ProcessInfo.processInfo.environment["UI_TEST_PAGES"] ?? "").split(separator: " ").enumerated() {
                do {
                    try visit(String(address), folder.appendingPathComponent("\(index + 1)"))
                } catch {
                    failures += 1
                    print("PAGES_TEST failed: \(address): \(error)")
                }
            }
            print(failures == 0 ? "PAGES_TEST passed" : "PAGES_TEST failed: \(failures)")
            exit(0)
        }
    }
}

private struct Problem: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// address is one of a page. After a +, there is what to search for with the first field of the page.
private func visit(_ address: String, _ file: URL) throws {
    if address == "youtube" { return try watch(file) }
    if address.hasPrefix("youtube:") { return list(String(address.dropFirst(8)), file) }
    let parts = address.components(separatedBy: "+"), start = Date()
    guard let url = URL(string: parts[0]) else { throw Problem("no address") }
    var (page, html) = try open(url)
    print("PAGES_TEST \(page.absoluteString): \(html.count) bytes, \(html.components(separatedBy: "<a ").count - 1) links, "
          + String(format: "%.1f s", Date().timeIntervalSince(start)))
    if parts.count > 1 {
        try html.write(to: file.appendingPathExtension("html"), atomically: true, encoding: .utf8)
        guard let field = html.range(of: #"name="f\d+""#, options: .regularExpression),
              let form = html.range(of: #"/\.ios-qemu/\d+/form"#, options: .regularExpression) else {
            throw Problem("no field to search with")
        }
        let name = html[field].dropFirst(6).dropLast()
        let answer = try ask(page, String(html[form]), body: "\(name)=\(parts[1])")
        guard let next = next(in: text(answer)) else { throw Problem("searching led nowhere: \(text(answer).prefix(300))") }
        (page, html) = try open(next)
        print("PAGES_TEST the search led to \(page.absoluteString)")
    }
    // The first screens of it, one below the other
    let sources = pictures(in: html).prefix(3)
    guard !sources.isEmpty else { throw Problem("no pictures: \(html.prefix(300))") }
    let images = try sources.map { source in
        guard let image = UIImage(data: try ask(page, source).body) else { throw Problem("\(source) is no picture") }
        return image
    }
    guard images[0].size.width == 640 else { throw Problem("the picture has a width of \(images[0].size.width)") }
    let size = CGSize(width: images[0].size.width, height: images.map(\.size.height).reduce(0, +))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let all = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
        var y = 0.0
        for image in images {
            image.draw(at: CGPoint(x: 0, y: y))
            y += image.size.height
        }
    }
    try all.write(to: file.appendingPathExtension("png"))
    try html.write(to: file.appendingPathExtension("html"), atomically: true, encoding: .utf8)
}

/// What the YouTube app of a device does
private func watch(_ file: URL) throws {
    DispatchQueue.main.async { MainActor.assumeIsolated { showDevice() } }
    let server = URL(string: "http://gdata.youtube.com/")!
    func feed(_ target: String) throws -> [Substring] {
        let start = Date(), answer = text(try ask(server, target))
        guard XMLParser(data: Data(answer.utf8)).parse() else { throw Problem("\(target) is no XML") }
        let videos = answer.components(separatedBy: "<entry").dropFirst().map { $0[...] }
        print("PAGES_TEST \(target): \(videos.count) videos in " + String(format: "%.1f s", Date().timeIntervalSince(start)))
        for video in videos.prefix(4) {
            print("PAGES_TEST    " + ["<title type='text'>[^<]*", "<name>[^<]*", "seconds='[0-9]*", "viewCount='[0-9]*", "<published>[^<]*"].map {
                video.range(of: $0, options: .regularExpression).map { String(video[$0].split(whereSeparator: { ">'".contains($0) }).last ?? "") } ?? "-"
            }.joined(separator: " | "))
        }
        guard !videos.isEmpty else { throw Problem("\(target) has no videos") }
        return videos
    }
    _ = try feed("/feeds/api/videos/?start-index=1&max-results=25&orderby=updated")
    _ = try feed("/feeds/standardfeeds/top_rated?start-index=1&max-results=25")
    _ = try feed("/feeds/api/standardfeeds/US/recently_featured?start-index=1&max-results=25")
    let found = try feed("/feeds/videos?vq=me+at+the+zoo&start-index=1&max-results=25")
    guard let place = found[0].range(of: "ios-qemu/[^.]*", options: .regularExpression),
          let name = found[0].range(of: "<name>[^<]*", options: .regularExpression),
          let author = found[0][name].dropFirst(6).addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    else { throw Problem("the video has no name") }
    let id = found[0][place].dropFirst(9)
    _ = try feed("/feeds/videos/\(id)/related?max-results=10")
    _ = try feed("/feeds/users/\(author)/uploads?max-results=10")
    let picture = try ask(server, "/ios-qemu/\(id).jpg").body
    guard UIImage(data: picture)?.size == CGSize(width: 360, height: 270) else { throw Problem("the picture is wrong") }
    try picture.write(to: file.appendingPathExtension("jpg"))
    guard try ask(server, "/ios-qemu/\(id).mp4").body.count > 1000 else { throw Problem("no clip") }
    // pages.sh takes a picture for each of these.
    func show(_ name: String, _ change: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(change) }
        sleep(12)
        print("PAGES_TEST shows \(name)")
        sleep(6)
    }
    show("upright") {}
    show("turned") { VideoPlayer.current?.turn(x: -1, y: 0) }
    show("closed") { VideoPlayer.current?.close() }
    print("PAGES_TEST YouTube's player said \(states()), and it wants a sign-in from GitHub's computers instead of playing")
    guard states().contains("ready") else { throw Problem("YouTube's player doesn't come") }
    // One that plays for 25 seconds, to see what the app does then
    DispatchQueue.main.sync {
        MainActor.assumeIsolated {
            VideoPlayer.states = []
            VideoPlayer.api = "data:text/javascript;base64," + Data("""
                window.YT = { Player: class {
                    constructor(id, options) {
                        document.getElementById(id).innerHTML = '<h1 style="color: white; font: 40px Helvetica">Plays ' + options.videoId;
                        this.tell = options.events;
                        setTimeout(() => this.tell.onReady({ target: this }), 500);
                    }
                    unMute() {}
                    playVideo() {
                        setTimeout(() => this.tell.onStateChange({ data: 1 }), 500);
                        setTimeout(() => this.tell.onStateChange({ data: 0 }), 25000);
                    }
                } };
                onYouTubeIframeAPIReady();
                """.utf8).base64EncodedString()
        }
    }
    // The app gives the page of YouTube back to the device once somebody closes it. Only a Short is left to test.
    let shorts = try feed("/feeds/standardfeeds/most_viewed?start-index=1&max-results=25&time=this_week")
    guard let place = shorts[0].range(of: "ios-qemu/[^.]*", options: .regularExpression) else { throw Problem("no Short") }
    guard try ask(server, "/\(shorts[0][place]).mp4").body.count > 1000 else { throw Problem("no clip for the Short") }
    show("short") {}
    guard states() == ["ready", "plays"], isOpen() else { throw Problem("the Short doesn't play: \(states())") }
    show("ended") {}
    guard states() == ["ready", "plays", "ended"], !isOpen() else { throw Problem("the player stays: \(states())") }
}

/// What the player said
private func states() -> [String] {
    DispatchQueue.main.sync { MainActor.assumeIsolated { VideoPlayer.states } }
}

private func isOpen() -> Bool {
    DispatchQueue.main.sync { MainActor.assumeIsolated { VideoPlayer.current != nil } }
}

/// Shows a device, for what plays on it. It is as wide as an iPhone, and only shows a color.
@MainActor
private func showDevice(_ size: CGSize = CGSize(width: 320, height: 480)) {
    final class Device: GuestEngine {
        let panelSize: CGSize, fingers = 1
        init(_ size: CGSize) { panelSize = size }
        let state = QEMU_IOS_STATE_RUNNING
        private lazy var picture = UIGraphicsImageRenderer(size: panelSize).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: panelSize))
        }.cgImage!
        func frame(after sequence: UInt64) -> (image: CGImage, sequence: UInt64)? { sequence == 0 ? (picture, 1) : nil }
        func send(_ phase: lighttouch_touch_phase, finger: Int, x: Double, y: Double) {}
        func send(_ button: qemu_ios_button, down: Bool) {}
        func setPaused(_ paused: Bool) {}
        func requestStop() {}
    }
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    window?.rootViewController = UIHostingController(rootView: EmulatorScreen(engine: Device(size)).environmentObject(QEMUFileStore()))
}

/// The videos on a page of YouTube. Saves what the page has about them, too.
private func list(_ address: String, _ file: URL) {
    let done = DispatchSemaphore(value: 0)
    Task {
        let script = try! String(contentsOf: Bundle.main.url(forResource: "YouTube", withExtension: "js")!, encoding: .utf8)
        let page = { @Sendable () async -> OpenPage in
            await WebPage(size: CGSize(width: 390, height: 700), scale: 1, quality: 0.5)
        }
        let videos = await YouTube(script: script, clip: Data(), getPicture: { _ in nil }, makePage: page, show: { _, _, _ in }).read(URL(string: address)!)
        print("PAGES_TEST \(address): \(videos.count) videos, " + videos.prefix(5).map(\.title).joined(separator: " | "))
        if let video = videos.first { print("PAGES_TEST    \(video)") }
        if let short = videos.first(where: \.isShort) { print("PAGES_TEST    \(short)") }
        let content = await page()
        if await content.open(URL(string: address)!),
           let data = try? await content.run("return [...document.scripts].map(one => one.textContent).find(one => one.includes('ytInitialData =')) || ''") {
            try? data.write(to: file.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        }
        await content.close()
        done.signal()
    }
    done.wait()
}

private func pictures(in html: String) -> [String] {
    var found: [String] = [], rest = html[...]
    while let range = rest.range(of: #"/\.ios-qemu/\d+/\d+/\d+\.jpg"#, options: .regularExpression) {
        found.append(String(rest[range]))
        rest = rest[range.upperBound...]
    }
    return found
}

private typealias Reply = (status: Int, location: String?, body: Data)
private func text(_ reply: Reply) -> String { String(decoding: reply.body, as: UTF8.self) }

private func next(in html: String) -> URL? {
    guard let place = html.range(of: #"<script type="text/javascript">location\.replace\('[^']+"#, options: .regularExpression)
    else { return nil }
    return html[place].split(separator: "'").last.flatMap { URL(string: String($0)) }
}

/// Follows where it leads to.
private func open(_ url: URL) throws -> (URL, String) {
    var url = url
    for _ in 0..<5 {
        let path = (url.path.isEmpty ? "/" : url.path) + (url.query.map { "?" + $0 } ?? "")
        let reply = try ask(url, path)
        if let location = reply.location, let next = URL(string: location, relativeTo: url) {
            url = next.absoluteURL
            continue
        }
        guard reply.status == 200 else { throw Problem("status \(reply.status)") }
        // What a script on an empty page leads to
        if let next = next(in: text(reply)) {
            url = next
            continue
        }
        return (url, text(reply))
    }
    throw Problem("too many redirects")
}

/// What the engine does, see open_page in net/guest-tls.c
private func ask(_ page: URL, _ target: String, body: String? = nil) throws -> Reply {
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Problem("no sockets") }
    guard let opener = engine_get_page_opener(), opener(pair[1]) else { throw Problem("the app doesn't want the page") }
    defer { close(pair[0]) }
    var limit = timeval(tv_sec: 60, tv_usec: 0)
    setsockopt(pair[0], SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    let scheme = page.scheme ?? "", host = page.host ?? ""
    var request = "\(scheme) \(host) \(page.port ?? (scheme == "https" ? 443 : 80))\n"
    request += "\(body == nil ? "GET" : "POST") \(target) HTTP/1.1\r\nHost: \(host)\r\nAccept: text/html,*/*\r\n"
    if let body { request += "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: \(body.utf8.count)\r\n" }
    let bytes = Array((request + "\r\n" + (body ?? "")).utf8)
    guard write(pair[0], bytes, bytes.count) == bytes.count else { throw Problem("cannot ask") }
    var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let size = read(pair[0], &buffer, buffer.count)
        guard size > 0 else { break }
        data.append(contentsOf: buffer[..<size])
    }
    guard data.first == UInt8(ascii: "T"), let end = data.range(of: Data("\r\n\r\n".utf8)) else {
        throw Problem(data.first == UInt8(ascii: "P") ? "the device would have to show it itself" : "no answer")
    }
    let lines = String(decoding: data[1..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
    let location = lines.first { $0.hasPrefix("Location: ") }.map { String($0.dropFirst(10)) }
    return (Int(lines[0].split(separator: " ")[1]) ?? 0, location, Data(data[end.upperBound...]))
}
