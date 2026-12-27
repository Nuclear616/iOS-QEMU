import Foundation
import UIKit

/// Asks for web pages as the browser of a device does, see pages.sh. Saves what that one would show.
@_cdecl("ui_test_pages")
func uiTestPages(_: UnsafeMutableRawPointer?) {
    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Pages", isDirectory: true)
    Task { @MainActor in
        // Once the app has its window
        try? await Task.sleep(nanoseconds: 3_000_000_000)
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
    let parts = address.components(separatedBy: "+"), start = Date()
    guard let url = URL(string: parts[0]) else { throw Problem("no address") }
    var (page, html) = try open(url)
    print("PAGES_TEST \(page.absoluteString): \(html.count) bytes, \(html.components(separatedBy: "<a ").count - 1) links, "
          + String(format: "%.1f s", Date().timeIntervalSince(start)))
    if parts.count > 1 {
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
