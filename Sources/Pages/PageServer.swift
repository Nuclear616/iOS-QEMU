import Foundation

/// A page of today, open in a browser of today.
protocol OpenPage: AnyObject, Sendable {
    /// Opens the address, and returns when the page is there. False if it isn't a web page, or can't be had.
    func open(_ url: URL) async -> Bool
    /// Waits for as long as the page is on its way to another one. False as for open.
    func arrive() async -> Bool
    /// The address of what the page wanted to go to, but which isn't a web page
    func refused() async -> URL?
    /// Runs a script in the page that returns text
    func run(_ script: String) async throws -> String
    /// What the page shows on its screen at the moment, as a JPEG
    func picture() async -> Data?
    /// Lets the user use the page itself, in front of the emulator, and returns when that is done.
    func present() async
    func close() async
}

/// Shows the pages of today to the browser of an emulated device, which can't read them itself. It gets pictures of a
/// page, with links, buttons and fields on them where the page has its own. What happens to those is done in the page.
///
/// The engine hands over the requests, see open_page in net/guest-tls.c.
actor PageServer {
    /// The size of the screen that the pages are made for
    private let width: Int, screen: Int
    private static let path = "/.ios-qemu/"
    /// A live page takes memory. So the oldest one makes place for a new one.
    private static let limit = 3
    private static let fresh = 600.0
    /// In place of an area that was tapped
    private static let returnKey = -1, nothing = -2

    private struct Box: Decodable { let x, y, w, h: Int }

    private struct Area: Decodable {
        enum Kind: String, Decodable { case link, tap, text, password, select }
        let id: Int, kind: Kind, boxes: [Box], label: String
        let href, value, placeholder, color, background: String?
        let size, left, form, selected: Int?
        let options: [String]?
    }

    private struct Map: Decodable {
        let title, url, background: String
        let width, height: Int
        let rest: Bool
        let areas: [Area]

        /// Where the pictures begin. A page can't scroll further than to its last screen.
        func tops(_ screen: Int) -> [Int] { stride(from: 0, to: height, by: screen).map { min($0, max(0, height - screen)) } }
    }

    private final class Page {
        let id: Int, content: OpenPage
        var map: Map
        var version = 1
        var pictures: [Int: Data] = [:]
        var used = Date()
        /// How often it was shown again because it had changed. Some never come to rest.
        var changes = 0
        /// While the user has it in front of the emulator
        var isInFront = false
        /// What is done in a page waits for what was before it.
        var last: Task<Void, Never>?

        init(id: Int, content: OpenPage, map: Map) { (self.id, self.content, self.map) = (id, content, map) }

        var address: String { PageServer.withoutFragment(map.url) }
    }

    struct Request: Sendable {
        var isSecure = false, name = "", port = 0
        var method = "", target = "", headers: [String: String] = [:], body = Data()

        var address: String {
            let port = port == (isSecure ? 443 : 80) ? "" : ":\(port)"
            return (isSecure ? "https" : "http") + "://" + name + port + target
        }
    }

    enum Answer: Sendable, Equatable {
        /// The device gets what the server of the website has, as without this.
        case pass
        case html(String), jpeg(Data), text(String), redirect(String), missing
        /// range: the part that the device wants of it, as in its request
        case file(Data, type: String, range: String?)
    }

    private let script: String
    private let youTube: YouTube?
    private let makePage: @Sendable () async -> OpenPage
    private var pages: [Page] = []
    private var count = 0
    /// The page to show for the next request, and what the browser was sent to for it
    private var expected: (page: Int, address: String, until: Date)?
    /// The websites that the user wants to see without this
    private var originals: Set<String> = []

    init(script: String, youTube: YouTube? = nil, width: Int = 320, screen: Int = 480,
         makePage: @escaping @Sendable () async -> OpenPage) {
        (self.script, self.youTube, self.width, self.screen, self.makePage) = (script, youTube, width, screen, makePage)
    }

    func close() async {
        for page in pages { await page.content.close() }
        pages = []
    }

    // MARK: Requests

    func answer(_ request: Request) async -> Answer {
        if let youTube, YouTube.wants(request) { return await youTube.answer(request) }
        guard request.target.hasPrefix(Self.path) else {
            return request.method == "GET" ? await open(request) : .pass
        }
        let target = request.target.dropFirst(Self.path.count)
        if target.hasPrefix("original?") {
            originals.insert(request.name)
            return .redirect(String(target.dropFirst("original?".count)).removingPercentEncoding ?? "/")
        }
        let parts = target.split(separator: "/").map(String.init)
        guard parts.count >= 2, let id = Int(parts[0]), let page = pages.first(where: { $0.id == id }) else {
            // It had to make place. The browser says where it was.
            if let before = request.headers["referer"], parts.last?.hasSuffix(".jpg") != true { return Self.lead(to: before) }
            return .missing
        }
        page.used = Date()
        if parts.count == 3, parts[2].hasSuffix(".jpg"), let version = Int(parts[1]), let index = Int(parts[2].dropLast(4)) {
            return await picture(index, version: version, of: page).map { .jpeg($0) } ?? .missing
        }
        if parts[1] == "direct" { return direct(page) }
        if parts[1] == "done" { return await done(page) }
        if parts.count == 3, parts[2] == "news", let version = Int(parts[1]) { return await news(version, of: page) }
        if parts[1] == "tap", parts.count == 3, let area = Int(parts[2]) { return await act([:], area, in: page) }
        if parts[1] == "form", request.method == "POST" {
            // Old versions don't say so when it was the return key.
            var values: [String: String] = [:], tapped = Self.returnKey
            for (name, value) in Self.fields(request.body) {
                if name.hasPrefix("f") {
                    values[String(name.dropFirst())] = value
                } else if name == "chosen", value == "1" {
                    tapped = Self.nothing
                } else if name.hasPrefix("t"), let area = Int(name.dropFirst().prefix { $0.isNumber }) {
                    tapped = area
                }
            }
            return await act(values, tapped, in: page)
        }
        return .missing
    }

    private func open(_ request: Request) async -> Answer {
        let address = request.address
        if let referrer = request.headers["referer"].flatMap({ URL(string: $0)?.host }), originals.contains(referrer) {
            return .pass
        }
        guard !originals.contains(request.name), let url = Self.url(address) else { return .pass }
        if let expected, expected.until > Date(), Self.withoutQuery(expected.address) == Self.withoutQuery(address),
           let page = pages.first(where: { $0.id == expected.page }) {
            self.expected = nil
            return show(page)
        }
        let isReload = (request.headers["cache-control"] ?? "").contains("max-age=0")
            || (request.headers["cache-control"] ?? request.headers["pragma"] ?? "").contains("no-cache")
        if !isReload, let page = pages.first(where: { $0.address == address && $0.used.timeIntervalSinceNow > -Self.fresh }) {
            return show(page)
        }
        while pages.count >= Self.limit, let oldest = pages.min(by: { $0.used < $1.used }) {
            pages.removeAll { $0.id == oldest.id }
            await oldest.content.close()
        }
        let content = await makePage()
        guard await content.open(url), let map = await Self.look(content, script: script) else {
            await content.close()
            return .pass
        }
        count += 1
        let page = Page(id: count, content: content, map: map)
        pages.append(page)
        return page.address == address ? show(page) : lead(to: page)
    }

    /// Sends the browser to the address that the page has now.
    private func lead(to page: Page, at y: Int = 0) -> Answer {
        expected = (page.id, page.address, Date() + 20)
        return Self.lead(to: page.address + (y > 0 ? "#y\(y / 100 * 100)" : ""))
    }

    /// Some pages go on to another one by themselves, as Google's does at first. The script ends then, and has to look
    /// at the next one.
    private static func look(_ content: OpenPage, script: String) async -> Map? {
        let start = Date()
        repeat {
            if let map = await lookOnce(content, script: script) { return map }
        } while await content.arrive() && Date().timeIntervalSince(start) < 10
        return nil
    }

    private static func lookOnce(_ content: OpenPage, script: String) async -> Map? {
        guard (try? await content.run(script + "\nreturn '';")) != nil,
              (try? await content.run("await window.iosQEMU.settle(4000); return '';")) != nil,
              let text = try? await content.run("return JSON.stringify(window.iosQEMU.describe());") else { return nil }
        return try? JSONDecoder().decode(Map.self, from: Data(text.utf8))
    }

    /// One after the other in each page
    private func inTurn<T: Sendable>(_ page: Page, _ work: @escaping @Sendable () async -> T) async -> T {
        let before = page.last
        let task = Task { await before?.value; return await work() }
        page.last = Task { _ = await task.value }
        return await task.value
    }

    private func picture(_ index: Int, version: Int, of page: Page) async -> Data? {
        let tops = page.map.tops(screen)
        guard version == page.version, tops.indices.contains(index) else { return nil }
        if let picture = page.pictures[index] { return picture }
        let content = page.content
        let picture = await inTurn(page) { () -> Data? in
            // If the script is gone, the page went on to another one by itself. news tells the browser so in a moment.
            // Until then, this shows the beginning of that one.
            if (try? await content.run("return String(await window.iosQEMU.show(\(tops[index])));")) == nil,
               await content.arrive() == false { return nil }
            return await content.picture()
        }
        if version == page.version { page.pictures[index] = picture }
        return picture
    }

    /// Some pages only show what they are for after a while, or lead to another one by themselves. The browser asks
    /// whether this one has, and gets the answer then.
    private func news(_ version: Int, of page: Page) async -> Answer {
        let content = page.content, end = Date() + 25
        while version == page.version, page.changes < 4, Date() < end {
            // If the page goes away, so does the script. Then there is news.
            let answer = try? await content.run("return window.iosQEMU ? await window.iosQEMU.changed(5000) : 'yes';")
            guard version == page.version else { break }
            if answer == "no" { continue }
            guard await content.arrive(), version == page.version, let map = await inTurn(page, { [script] in
                await Self.look(content, script: script)
            }), version == page.version else { break }
            page.changes += 1
            update(page, map)
            expected = (page.id, page.address, Date() + 20)
            return .text(page.address)
        }
        return .text("")
    }

    /// Some things only a finger on the page itself can do, like telling a website that one is not a robot.
    private func direct(_ page: Page) -> Answer {
        if !page.isInFront {
            page.isInFront = true
            Task {
                await page.content.present()
                page.isInFront = false
            }
        }
        return .html("""
        <html><head><title>\(Self.escaped(page.map.title))</title><meta name="viewport" content="width=\(width)">
        <script type="text/javascript">
        function ask() {
            var request = new XMLHttpRequest();
            request.onreadystatechange = function () {
                if (request.readyState != 4) return;
                if (request.status == 200 && request.responseText) location.replace(request.responseText);
                else setTimeout(ask, 500);
            };
            request.open('GET', '\(Self.path)\(page.id)/done', true);
            request.send(null);
        }
        window.onload = function () { setTimeout(ask, 1000); };
        </script></head><body style="font: 16px Helvetica, sans-serif; text-align: center; padding: 40px 20px">
        <p>The page is open in front of the emulator.</p><p>Tap Done there to go on here.</p></body></html>
        """)
    }

    private func done(_ page: Page) async -> Answer {
        // An answer now and then, before the browser stops waiting for one
        let end = Date() + 25
        while page.isInFront {
            guard Date() < end else { return .text("") }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        let content = page.content
        if await content.arrive(), let map = await inTurn(page, { [script] in await Self.look(content, script: script) }) {
            page.changes = 0
            update(page, map)
        }
        expected = (page.id, page.address, Date() + 20)
        return .text(page.address)
    }

    private func update(_ page: Page, _ map: Map) {
        page.map = map
        page.version += 1
        page.pictures = [:]
    }

    private func act(_ values: [String: String], _ tapped: Int, in page: Page) async -> Answer {
        guard let data = try? JSONSerialization.data(withJSONObject: values), let text = String(data: data, encoding: .utf8)
        else { return .missing }
        let content = page.content, before = page.address, script = script
        let (y, isThere) = await inTurn(page) { () -> (Int, Bool) in
            // Going to another page ends the script before it can answer.
            let y = try? await content.run("return String(await window.iosQEMU.act(\(text), \(tapped)));")
            return (Int(y ?? "") ?? 0, await content.arrive())
        }
        page.changes = 0
        if let other = await content.refused() { return .redirect(other.absoluteString) }
        guard isThere, let map = await inTurn(page, { await Self.look(content, script: script) }) else { return Self.lead(to: before) }
        update(page, map)
        return lead(to: page, at: page.address == before ? y : 0)
    }

    // MARK: What the browser gets

    private func show(_ page: Page) -> Answer {
        page.used = Date()
        return .html(html(of: page))
    }

    /// For browsers from 2007 on: nothing newer than what they know.
    private func html(of page: Page) -> String {
        let map = page.map, base = Self.path + "\(page.id)"
        func place(_ box: Box) -> String { "left:\(box.x)px;top:\(box.y)px;width:\(box.w)px;height:\(box.h)px" }
        var links = "", forms: [Int: String] = [:], pictures = "", marks = ""
        let withFields = Set(map.areas.filter { $0.kind != .link && $0.kind != .tap }.map { $0.form ?? -1 - $0.id })
        for area in map.areas {
            guard let first = area.boxes.first else { continue }
            let form = area.form ?? -1 - area.id
            let title = area.label.isEmpty ? "" : " title=\"\(Self.escaped(area.label))\""
            switch area.kind {
            case .link:
                for box in area.boxes {
                    links += "<a href=\"\(Self.escaped(area.href ?? ""))\"\(title) style=\"\(place(box))\"></a>\n"
                }
            case .tap where withFields.contains(form):
                // This one has to take along what was typed.
                forms[form, default: ""] += "<input type=\"image\" name=\"t\(area.id)\" src=\"data:image/gif;base64,"
                    + "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7\"\(title) style=\"\(place(first))\">\n"
            case .tap:
                for box in area.boxes {
                    links += "<a href=\"\(base)/tap/\(area.id)\"\(title) style=\"\(place(box))\"></a>\n"
                }
            case .text, .password:
                // Old versions put the text at the top of a field.
                let height = min(first.h, (area.size ?? 16) * 3 / 2), left = min(area.left ?? 0, first.w / 3)
                forms[form, default: ""] += "<input type=\"\(area.kind == .text ? "text" : "password")\" name=\"f\(area.id)\""
                    + " value=\"\(Self.escaped(area.value ?? ""))\" placeholder=\"\(Self.escaped(area.placeholder ?? ""))\""
                    + " autocapitalize=\"off\" autocorrect=\"off\""
                    + " style=\"left:\(first.x + left)px;top:\(first.y + (first.h - height) / 2)px;"
                    + "width:\(max(first.w - left - 6, 20))px;height:\(max(height, 12))px;font-size:\(area.size ?? 16)px;"
                    + "color:\(area.color ?? "#000");background:\(area.background ?? "#fff")\">\n"
            case .select:
                let options = (area.options ?? []).enumerated().map { index, text in
                    "<option value=\"\(index)\"\(index == area.selected ? " selected" : "")>\(Self.escaped(text))</option>"
                }
                forms[form, default: ""] += "<select name=\"f\(area.id)\" onchange=\"this.form.chosen.value=1;this.form.submit()\" style=\"\(place(first));"
                    + "font-size:\(area.size ?? 16)px\">\(options.joined())</select>\n"
            }
        }
        for (index, top) in map.tops(screen).enumerated() {
            pictures += "<img src=\"\(base)/\(page.version)/\(index).jpg\" width=\"\(width)\" height=\"\(screen)\" alt=\"\""
                + " style=\"left:0;top:\(top)px\">\n"
        }
        for y in stride(from: 100, to: map.height, by: 100) { marks += "<a name=\"y\(y)\" style=\"left:0;top:\(y)px\"></a>" }
        let fields = forms.sorted { $0.key < $1.key }.map { form, content in
            // The return key uses the first button that there is. So the first one means that key.
            "<form method=\"post\" action=\"\(base)/form\"><input type=\"submit\" name=\"t\" value=\"\""
                + " style=\"left:-50px;top:0;width:10px;height:10px\">"
                + "<input type=\"hidden\" name=\"chosen\" value=\"0\">\n\(content)</form>\n"
        }
        let original = map.url.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return """
        <!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">
        <html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8">
        <title>\(Self.escaped(map.title))</title>
        <meta name="viewport" content="width=\(width)">
        <style type="text/css">
        body { margin: 0; background: \(map.background); font-family: Helvetica, sans-serif; -webkit-text-size-adjust: none }
        form { margin: 0 }
        #page { position: relative; overflow: hidden; width: \(width)px; height: \(map.height)px }
        #page a, #page img, #page input, #page select { position: absolute; display: block; margin: 0; padding: 0; border: 0 }
        #page input { -webkit-appearance: none; -webkit-border-radius: 0; outline: none }
        #note { background: #e8e8ec; color: #666; font-size: 11px; line-height: 16px; padding: 8px 10px; text-align: center }
        #note a { color: #36c }
        </style>
        <script type="text/javascript">
        function ask() {
            var request = new XMLHttpRequest();
            request.onreadystatechange = function () {
                if (request.readyState == 4 && request.status == 200 && request.responseText) location.replace(request.responseText);
            };
            request.open('GET', '\(base)/\(page.version)/news', true);
            request.send(null);
        }
        // Later, as it would count as a part of the page that is still missing
        window.onload = function () { setTimeout(ask, 1000); };
        </script></head><body>
        <div id="page">
        \(pictures)\(marks)
        \(links)\(fields.joined())</div>
        <div id="note">\(map.rest ? "This page goes on, but only its first part is shown.<br>" : "")Shown by iOS QEMU. \
        <a href="\(base)/direct">Use it directly</a> &middot; <a href="\(Self.path)original?\(original)">Original page</a></div>
        </body></html>
        """
    }

    /// Not a redirect: old versions ask for the page that one leads to as if it was a picture.
    private static func lead(to address: String) -> Answer {
        let script = address.replacingOccurrences(of: "\\", with: "%5C").replacingOccurrences(of: "'", with: "%27")
            .replacingOccurrences(of: "<", with: "%3C")
        return .html("<html><head><title></title><script type=\"text/javascript\">location.replace('\(script)')</script></head>"
            + "<body><a href=\"\(escaped(address))\">Continue</a></body></html>")
    }

    // MARK: Text

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func withoutFragment(_ address: String) -> String { String(address.prefix { $0 != "#" }) }
    private static func withoutQuery(_ address: String) -> String { String(address.prefix { $0 != "#" && $0 != "?" }) }

    /// Old browsers leave some characters as they are which an address can't have.
    static func url(_ address: String) -> URL? {
        var allowed = CharacterSet(charactersIn: "!#$%&'()*+,-./:;=?@[]_~")
        allowed.formUnion(CharacterSet(charactersIn: "0"..."9"))
        allowed.formUnion(CharacterSet(charactersIn: "A"..."Z"))
        allowed.formUnion(CharacterSet(charactersIn: "a"..."z"))
        return address.addingPercentEncoding(withAllowedCharacters: allowed).flatMap(URL.init(string:))
    }

    static func fields(_ body: Data) -> [(String, String)] {
        String(decoding: body, as: UTF8.self).split(separator: "&").map { field in
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
                $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0)
            }
            return (parts[0], parts.count > 1 ? parts[1] : "")
        }
    }
}

// MARK: - The engine's sockets

extension PageServer {
    /// Reads a request from the engine's socket, answers it, and closes the socket.
    nonisolated func serve(_ socket: Int32) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let request = Self.read(socket) else { Glue.close(socket); return }
            Task {
                let answer = await self.answer(request)
                DispatchQueue.global(qos: .userInitiated).async {
                    Self.write(Self.message(answer), to: socket)
                    Glue.close(socket)
                }
            }
        }
    }

    static func message(_ answer: Answer) -> Data {
        func with(_ status: String, _ type: String, _ body: Data, _ more: String = "") -> Data {
            Data(("THTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
                  + "Connection: keep-alive\r\n\(more)\r\n").utf8) + body
        }
        switch answer {
        case .pass: return Data("P".utf8)
        case .html(let text): return with("200 OK", "text/html; charset=utf-8", Data(text.utf8), "Cache-Control: no-store\r\n")
        case .text(let text): return with("200 OK", "text/plain", Data(text.utf8), "Cache-Control: no-store\r\n")
        // Each has a name of its own.
        case .jpeg(let data): return with("200 OK", "image/jpeg", data, "Cache-Control: max-age=600\r\n")
        case .redirect(let address):
            let safe = address.filter { !$0.isNewline }
            return with("302 Found", "text/html", Data(), "Location: \(safe)\r\nCache-Control: no-store\r\n")
        case .file(let data, let type, let range):
            guard let range, let part = Self.part(range, of: data.count) else {
                return with("200 OK", type, data, "Accept-Ranges: bytes\r\n")
            }
            return with("206 Partial Content", type, data.subdata(in: part),
                        "Accept-Ranges: bytes\r\nContent-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(data.count)\r\n")
        case .missing: return with("404 Not Found", "text/html", Data("<p>This page is not open any more.</p>".utf8))
        }
    }

    /// bytes=0-1
    private static func part(_ range: String, of size: Int) -> Range<Int>? {
        let ends = (range.split(separator: "=").last ?? "").split(separator: "-", omittingEmptySubsequences: false)
        guard range.hasPrefix("bytes="), ends.count == 2, let first = Int(ends[0]), first < size else { return nil }
        let last = min(Int(ends[1]) ?? size - 1, size - 1)
        return first <= last ? first..<last + 1 : nil
    }

    static func read(_ socket: Int32) -> Request? {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        func more() -> Bool {
            let size = Glue.read(socket, &buffer, buffer.count)
            if size > 0 { data.append(contentsOf: buffer[0..<size]) }
            return size > 0 && data.count < 4 << 20
        }
        let end = Data("\r\n\r\n".utf8)
        while data.range(of: end) == nil { if !more() { return nil } }
        guard let head = data.range(of: end), let text = String(data: data[..<head.lowerBound], encoding: .isoLatin1) else { return nil }
        let start = text.split(separator: "\n", maxSplits: 1)
        let origin = start[0].split(separator: " ")
        guard start.count == 2, origin.count == 3, let port = Int(origin[2]) else { return nil }
        let lines = start[1].components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
        guard first.count == 3 else { return nil }
        var request = Request(isSecure: origin[0] == "https", name: String(origin[1]), port: port,
                              method: String(first[0]), target: String(first[1]))
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // A proxy would get the whole address. This isn't one, but some ask like that.
        if let range = request.target.range(of: "://"), let slash = request.target[range.upperBound...].firstIndex(of: "/") {
            request.target = String(request.target[slash...])
        }
        let length = request.headers["content-length"].flatMap { Int($0) } ?? 0
        guard length >= 0, length < 1 << 20 else { return nil }
        while data.count - head.upperBound < length { if !more() { return nil } }
        request.body = Data(data[head.upperBound...].prefix(length))
        return request
    }

    static func write(_ data: Data, to socket: Int32) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let size = Glue.write(socket, bytes.baseAddress! + sent, bytes.count - sent)
                if size <= 0 { return }
                sent += size
            }
        }
    }
}

/// The functions of the system, whose names the server has for its own
private enum Glue {
    static func close(_ socket: Int32) {
        #if canImport(Darwin)
        _ = Darwin.close(socket)
        #else
        _ = Glibc.close(socket)
        #endif
    }
    static func read(_ socket: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int) -> Int {
        #if canImport(Darwin)
        Darwin.read(socket, buffer, size)
        #else
        Glibc.read(socket, buffer, size)
        #endif
    }
    static func write(_ socket: Int32, _ buffer: UnsafeRawPointer, _ size: Int) -> Int {
        #if canImport(Darwin)
        Darwin.write(socket, buffer, size)
        #else
        Glibc.send(socket, buffer, size, Int32(MSG_NOSIGNAL))
        #endif
    }
}
