import Foundation

/// Answers the YouTube app of iPhone OS 1 to iOS 5. The servers that it asks are gone since 2015. So its lists come from
/// the website of today, and a video plays in YouTube's player of today, on the screen of the emulated device.
///
/// The engine hands over the requests to these servers, see app_servers in net/guest-tls.c.
actor YouTube {
    struct Video: Codable, Equatable, Sendable {
        var id, title, author, channel, length, views, age: String
        var isShort: Bool
    }

    private static let shorts = "Shorts"
    /// Pages of the website that are in a list like videos
    private static let ownPages = [
        (video: own("ios-qemu-01", "Upload a Video or a Short"), path: "/upload", symbol: "plus.circle.fill"),
        (video: own("ios-qemu-02", "Your Account"), path: "/feed/you", symbol: "person.crop.circle.fill")
    ]
    private static func own(_ id: String, _ title: String) -> Video {
        Video(id: id, title: title, author: "YouTube", channel: "", length: "", views: "", age: "", isShort: false)
    }

    private static let server = "gdata.youtube.com", website = "https://www.youtube.com"
    private static let fresh = 900.0

    private let script: String
    /// The player of the app wants something from us too.
    private let clip: Data
    /// Gets a picture and cuts it to the shape of an old one, 4:3, as a JPEG. symbol:<name> is one of the system.
    private let getPicture: @Sendable (URL) async -> Data?
    private let makePage: @Sendable () async -> OpenPage
    /// Shows a video, and returns when that is done. page is where the website has it.
    private let show: @Sendable (_ id: String, _ title: String, _ page: URL) async -> Void
    private var lists: [URL: (videos: [Video], until: Date)] = [:]
    private var known: [String: Video] = [:]
    private var playing: String?
    private var stopped: (id: String, at: Date)?

    init(script: String, clip: Data, getPicture: @escaping @Sendable (URL) async -> Data?,
         makePage: @escaping @Sendable () async -> OpenPage,
         show: @escaping @Sendable (_ id: String, _ title: String, _ page: URL) async -> Void) {
        (self.script, self.clip, self.getPicture, self.makePage, self.show) = (script, clip, getPicture, makePage, show)
    }

    /// On iPhone OS 1, the app goes through a server of Apple that is gone as well. Other apps there did too.
    static func wants(_ request: PageServer.Request) -> Bool {
        [server, "iphone-wu.apple.com"].contains(request.name)
            || (["www.google.com", "dm5.google.com"].contains(request.name) && request.target.hasPrefix("/youtube/accounts/"))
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
            let id = path[1].dropLast(4), own = Self.ownPages.first { $0.video.id == id }
            let address = own.map { "symbol:\($0.symbol)" } ?? "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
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
        // The app has them as Create, Shorts and Home, see YouTubeTabs in the converter.
        case ("standardfeeds", 2...) where feed.last == "most_recent"
            || (feed.last == "top_rated" && request.headers["user-agent"]?.contains("iPad") == true):
            return Self.xml(Self.feed("Create", Self.ownPages.map(\.video)))
        case ("standardfeeds", 2...) where ["most_viewed", "most_popular"].contains(feed.last):
            return Self.xml(Self.feed("Shorts", await videos(Self.shorts(from: query("time")), areShorts: true)))
        case ("standardfeeds", 2...) where ["top_rated", "top_favorites"].contains(feed.last):
            return Self.xml(Self.feed("Top Rated", await videos([Self.search("best videos this week")])))
        case ("standardfeeds", 2...):
            // It is empty for somebody who isn't signed in. Then there are the music videos of its charts.
            return Self.xml(Self.feed("Home", await videos([
                Self.website("/"), Self.website("/playlist", ["list": "PL4fGSI1pDJn6O1LS0XSdF3RyO0Rq_LDeI"]),
                Self.search("trending videos today")
            ])))
        case ("videos", 1):
            // Without words, these are the newest videos of all. That is what the app asks for its tab Create.
            guard let text = query("vq", "q") else { return Self.xml(Self.feed("Create", Self.ownPages.map(\.video))) }
            return Self.xml(Self.feed(text, await videos([Self.search(text)])))
        case ("videos", 2):
            guard Self.isID(feed[1]) else { return .missing }
            if let own = Self.ownPages.first(where: { $0.video.id == feed[1] }) {
                return Self.xml(Self.start + Self.entry(own.video, isAlone: true))
            }
            if known[feed[1]] == nil {
                for video in await read(Self.search("\"\(feed[1])\"")) where known[video.id] == nil { known[video.id] = video }
            }
            // The app comes back to the video that it showed last, and says that YouTube isn't available without an answer.
            let video = known[feed[1]] ?? Self.own(feed[1], "YouTube Video")
            return Self.xml(Self.start + Self.entry(video, isAlone: true))
        case ("videos", 3) where feed[2] == "related" && Self.isID(feed[1]) && !Self.ownPages.contains { $0.video.id == feed[1] }:
            let all = await videos([Self.website("/watch", ["v": feed[1]])])
            return Self.xml(Self.feed("Related", all.filter { $0.id != feed[1] }))
        case ("users", 3) where feed[2] == "uploads" && feed[1] == Self.shorts:
            return Self.xml(Self.feed("Shorts", await videos(Self.shorts(from: nil), areShorts: true)))
        case ("users", 3) where feed[2] == "uploads":
            let channel = known.values.first { Self.name(of: $0) == feed[1] }?.channel ?? ""
            // Some channels only have Shorts. These pages don't repeat its name.
            let pages = channel.hasPrefix("/") ? ["/videos", "/shorts"].map { Self.website(channel + $0) } : [Self.search(feed[1])]
            return Self.xml(Self.feed(feed[1], await videos(pages, from: (feed[1], channel), areShorts: nil)))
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

    /// The website's own filters of a search, for Shorts from a time. The app can ask for one.
    private static func shorts(from time: String?) -> [URL] {
        let filters = ["today": "EgQIAhAJ", "this_week": "EgQIAxAJ", "this_month": "EgQIBBAJ"], all = "EgIQCQ=="
        return [filters[time ?? ""] ?? all, all].map { website("/results", ["search_query": "shorts", "sp": $0]) }
    }

    /// What there is on the first of the pages that has any
    private func videos(_ pages: [URL], from channel: (name: String, address: String)? = nil,
                        areShorts: Bool? = false) async -> [Video] {
        for url in pages {
            if let list = lists[url], list.until > Date() { return list.videos }
            var videos = await read(url).filter { areShorts == nil || $0.isShort == areShorts }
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
        let page = await makePage()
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
            if let own = Self.ownPages.first(where: { $0.video.id == id }) {
                // To sign in and to choose a file, the page needs the whole window.
                let page = await makePage()
                async let isThere = page.open(Self.website(own.path))
                await page.present()
                _ = await isThere
                await page.close()
                // Somebody else may be signed in now.
                lists = [:]
            } else {
                let video = known[id]
                let page = video?.isShort == true ? Self.website("/shorts/" + id) : Self.website("/watch", ["v": id])
                await show(id, video?.title ?? "YouTube", page)
            }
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
        // iPhone OS 1 makes one up without it, and for 0.
        let seconds = max(seconds(video.length), 1), date = date(published(video.age))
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
            + "<media:player url='\(there)'/></media:group>"
            + (video.views.isEmpty ? "" : "<yt:statistics viewCount='\(views(video.views))'/>") + "</entry>"
    }

    /// The app puts it into addresses. Some of the website's lists of Shorts don't say whose they are.
    private static func name(of video: Video) -> String {
        guard !video.isShort || !video.author.isEmpty else { return shorts }
        return video.author.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: "?", with: " ")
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
