import Foundation

/// Answers the YouTube app of iPhone OS 1 to iOS 5. The servers that it asks are gone since 2015. So its lists come from
/// the website of today, and a video plays on that website, in front of the emulator.
///
/// The engine hands over the requests to these servers, see app_servers in net/guest-tls.c.
actor YouTube {
    struct Video: Codable, Equatable, Sendable {
        var id, title, author, channel, length, views, age: String
    }

    private static let server = "gdata.youtube.com", website = "https://www.youtube.com"
    private static let fresh = 900.0

    private let script: String
    /// The player of the app wants something from us too.
    private let clip: Data
    /// Gets a picture and cuts it to the shape of an old one, 4:3, as a JPEG.
    private let getPicture: @Sendable (URL) async -> Data?
    private let makePage: @Sendable (_ forVideo: Bool) async -> OpenPage
    private var lists: [URL: (videos: [Video], until: Date)] = [:]
    private var known: [String: Video] = [:]
    private var playing: String?
    private var stopped: (id: String, at: Date)?

    init(script: String, clip: Data, getPicture: @escaping @Sendable (URL) async -> Data?,
         makePage: @escaping @Sendable (_ forVideo: Bool) async -> OpenPage) {
        (self.script, self.clip, self.getPicture, self.makePage) = (script, clip, getPicture, makePage)
    }

    /// On iPhone OS 1, the app goes through a server of Apple that is gone as well. Other apps there did too.
    static func wants(_ request: PageServer.Request) -> Bool {
        [server, "iphone-wu.apple.com"].contains(request.name)
            || (request.name == "www.google.com" && request.target.hasPrefix("/youtube/accounts/"))
    }

    func answer(_ request: PageServer.Request) async -> PageServer.Answer {
        let address = URLComponents(string: request.target), path = (address?.path ?? "").split(separator: "/").map(String.init)
        if path.first == "youtube" {
            // The app signs in with the certificate of the device. It takes any answer in this form.
            return .text("r2=QUJDREVGR0hJSktMTU5PUFFSU1Q=\nhmackr2=QUJDREVGR0hJSktMTU5PUFFSU1Q=\nAuth=ios-qemu\n")
        }
        guard request.method == "GET", request.headers["host"] == Self.server, path.count > 1 else { return .missing }
        if path[0] == "ios-qemu", path[1].hasSuffix(".mp4") {
            play(String(path[1].dropLast(4)))
            return .file(clip, type: "video/mp4", range: request.headers["range"])
        }
        if path[0] == "ios-qemu", path[1].hasSuffix(".jpg"), Self.isID(String(path[1].dropLast(4))) {
            let address = "https://i.ytimg.com/vi/\(path[1].dropLast(4))/hqdefault.jpg"
            return await getPicture(URL(string: address)!).map { .jpeg($0) } ?? .missing
        }
        if path.last == "categories.cat" { return Self.xml(Self.categories) }
        guard path[0] == "feeds" else { return .missing }
        let feed = Array(path.dropFirst(path[1] == "api" ? 2 : 1))
        func query(_ names: String...) -> String? {
            address?.queryItems?.first { names.contains($0.name) && $0.value?.isEmpty == false }?.value?
                .replacingOccurrences(of: "+", with: " ")
        }
        // Everything there is comes at once.
        guard query("start-index").flatMap({ Int($0) }) ?? 1 == 1 else { return Self.xml(Self.feed("", [])) }
        switch (feed.first, feed.count) {
        case ("standardfeeds", 2...):
            return Self.xml(Self.feed(feed.last!, await videos(Self.pages(for: feed.last!, time: query("time")))))
        case ("videos", 1):
            guard let text = query("vq", "q") else { return Self.xml(Self.feed("", [])) }
            return Self.xml(Self.feed(text, await videos([Self.search(text)])))
        case ("videos", 2):
            guard Self.isID(feed[1]) else { return .missing }
            if known[feed[1]] == nil { _ = await videos([Self.search("\"\(feed[1])\"")]) }
            return known[feed[1]].map { Self.xml(Self.start + Self.entry($0, isAlone: true)) } ?? .missing
        case ("videos", 3) where feed[2] == "related" && Self.isID(feed[1]):
            let all = await videos([Self.website("/watch", ["v": feed[1]])])
            return Self.xml(Self.feed("Related", all.filter { $0.id != feed[1] }))
        case ("users", 3) where feed[2] == "uploads":
            let channel = known.values.first { Self.name(of: $0) == feed[1] }?.channel ?? ""
            let page = channel.hasPrefix("/") ? Self.website(channel + "/videos") : Self.search(feed[1])
            // The page of a channel doesn't repeat its name.
            return Self.xml(Self.feed(feed[1], await videos([page], from: (feed[1], channel))))
        default:
            // No comments, for example
            return Self.xml(Self.feed("", []))
        }
    }

    // MARK: The website

    private static func website(_ path: String, _ query: [String: String] = [:]) -> URL {
        var address = URLComponents(string: website)!
        address.path = path
        address.queryItems = (query.map { URLQueryItem(name: $0.key, value: $0.value) } + [URLQueryItem(name: "hl", value: "en")])
            .sorted { $0.name < $1.name }
        // The website takes a + for a space.
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return address.url!
    }

    static func search(_ text: String) -> URL { website("/results", ["search_query": text]) }

    /// There are no such lists any more. These come close.
    static func pages(for list: String, time: String?) -> [URL] {
        switch list {
        case "most_viewed", "most_popular":
            // A search has filters: sorted by the views, only videos, and from when they are.
            let filter = ["today": "CAMSBAgCEAE=", "this_month": "CAMSBAgEEAE=", "all_time": "CAMSAhAB"]
            return [website("/results", ["search_query": "video", "sp": filter[time ?? ""] ?? "CAMSBAgDEAE="]),
                    search("most viewed videos this week")]
        case "top_rated", "top_favorites":
            return [search("best videos this week")]
        default:
            // The music videos that YouTube has in its charts
            return [website("/playlist", ["list": "PL4fGSI1pDJn6O1LS0XSdF3RyO0Rq_LDeI"]), search("trending videos today")]
        }
    }

    /// What there is on the first of the pages that has any
    private func videos(_ pages: [URL], from channel: (name: String, address: String)? = nil) async -> [Video] {
        for url in pages {
            if let list = lists[url], list.until > Date() { return list.videos }
            var videos = await read(url)
            guard !videos.isEmpty else { continue }
            if let channel {
                for index in videos.indices where videos[index].author.isEmpty {
                    (videos[index].author, videos[index].channel) = channel
                }
            }
            if lists.count > 50 { lists = [:] }
            lists[url] = (videos, Date() + Self.fresh)
            for video in videos { known[video.id] = video }
            return videos
        }
        return []
    }

    func read(_ url: URL) async -> [Video] {
        let page = await makePage(false)
        var videos: [Video] = []
        for attempt in 0..<2 {
            guard await page.open(url), let answer = try? await page.run(script) else { break }
            // Some countries want YouTube to ask before it shows anything. Only the user can answer that.
            if answer == "asks", attempt == 0 {
                await page.present()
                continue
            }
            videos = (try? JSONDecoder().decode([Video].self, from: Data(answer.utf8))) ?? []
            break
        }
        await page.close()
        return videos.filter { Self.isID($0.id) }
    }

    /// The player of the old app asks for the same video several times.
    private func play(_ id: String) {
        guard Self.isID(id), playing == nil, stopped.map({ $0.id != id || $0.at.timeIntervalSinceNow < -3 }) ?? true else { return }
        playing = id
        Task {
            let page = await makePage(true)
            async let isThere = page.open(Self.website("/watch", ["v": id]))
            await page.present()
            _ = await isThere
            await page.close()
            stopped = (id, Date())
            playing = nil
        }
    }

    // MARK: What the app reads

    private static func isID(_ text: String) -> Bool {
        text.count == 11 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func xml(_ text: String) -> PageServer.Answer {
        .file(Data(text.utf8), type: "application/atom+xml; charset=UTF-8", range: nil)
    }

    private static let start = "<?xml version='1.0' encoding='UTF-8'?>"
    private static let spaces = "xmlns='http://www.w3.org/2005/Atom' xmlns:openSearch='http://a9.com/-/spec/opensearchrss/1.0/'"
        + " xmlns:gd='http://schemas.google.com/g/2005' xmlns:media='http://search.yahoo.com/mrss/'"
        + " xmlns:yt='http://gdata.youtube.com/schemas/2007'"
    private static let kinds = "http://gdata.youtube.com/schemas/2007/categories.cat"
    private static let categories = start + "<app:categories xmlns:app='http://purl.org/atom/app#'"
        + " xmlns:atom='http://www.w3.org/2005/Atom' fixed='yes' scheme='\(kinds)'></app:categories>"

    static func feed(_ title: String, _ videos: [Video]) -> String {
        start + "<feed \(spaces)><id>http://\(server)/feeds/videos</id><updated>\(date(Date()))</updated>"
            + "<title type='text'>\(PageServer.escaped(title))</title>"
            + "<openSearch:totalResults>\(videos.count)</openSearch:totalResults><openSearch:startIndex>1</openSearch:startIndex>"
            + "<openSearch:itemsPerPage>\(max(videos.count, 25))</openSearch:itemsPerPage>"
            + videos.map { entry($0, isAlone: false) }.joined() + "</feed>"
    }

    private static func entry(_ video: Video, isAlone: Bool) -> String {
        let title = PageServer.escaped(video.title), author = PageServer.escaped(name(of: video))
        let seconds = seconds(video.length), date = date(published(video.age))
        let here = "http://\(server)/feeds/videos/\(video.id)", there = "http://www.youtube.com/watch?v=\(video.id)"
        func content(_ format: Int, _ kind: String, _ more: String) -> String {
            "<media:content url='http://\(server)/ios-qemu/\(video.id).mp4' type='\(kind)' medium='video'\(more)"
                + " expression='full' duration='\(seconds)' yt:format='\(format)'/>"
        }
        return "<entry\(isAlone ? " " + spaces : "")><id>\(here)</id><published>\(date)</published><updated>\(date)</updated>"
            + "<category scheme='http://schemas.google.com/g/2005#kind' term='http://gdata.youtube.com/schemas/2007#video'/>"
            + "<title type='text'>\(title)</title><content type='text'></content>"
            + "<link rel='alternate' type='text/html' href='\(there)'/><link rel='self' type='application/atom+xml' href='\(here)'/>"
            + "<author><name>\(author)</name></author><media:group>"
            + "<media:credit role='uploader' scheme='urn:youtube'>\(author)</media:credit><media:title type='plain'>\(title)</media:title><media:description type='plain'></media:description>"
            + "<media:keywords></media:keywords><yt:duration seconds='\(seconds)'/>"
            + content(3, "video/mp4", " isDefault='true'") + content(2, "video/3gpp", "") + content(8, "video/mp4", "")
            + "<media:thumbnail url='http://\(server)/ios-qemu/\(video.id).jpg' height='270' width='360' time='00:00:01'/>"
            + "<media:player url='\(there)'/></media:group><yt:statistics viewCount='\(views(video.views))'/></entry>"
    }

    /// The app puts it into addresses.
    private static func name(of video: Video) -> String {
        video.author.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: "?", with: " ")
    }

    /// 1:02:03
    static func seconds(_ length: String) -> Int {
        length.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }

    /// 1,234,567 views or 1.2M views
    static func views(_ text: String) -> Int {
        let digits = text.prefix { $0.isNumber || $0 == "," || $0 == "." }
        let factors: [Character: Double] = ["K": 1e3, "M": 1e6, "B": 1e9]
        let factor = text.dropFirst(digits.count).first.flatMap { factors[$0] } ?? 1
        return Int((Double(digits.replacingOccurrences(of: ",", with: "")) ?? 0) * factor)
    }

    /// 3 years ago, or 3y ago
    static func published(_ age: String) -> Date {
        let text = age.lowercased().drop { !$0.isNumber }, digits = text.prefix { $0.isNumber }
        let unit = text.dropFirst(digits.count).drop { $0 == " " }
        // A month comes before a minute.
        let units = [("mo", 2_629_800.0), ("m", 60), ("h", 3600), ("d", 86400), ("w", 604_800), ("y", 31_557_600)]
        return Date() - (Double(digits) ?? 0) * (units.first { unit.hasPrefix($0.0) }?.1 ?? 1)
    }

    private static func date(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return format.string(from: date)
    }
}
