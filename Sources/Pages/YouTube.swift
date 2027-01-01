import Foundation

/// Answers the YouTube app of iPhone OS 1 to iOS 5, whose servers are gone since 2015. It gets empty lists, as it only has to
/// stay open: what it asks for brings up the new YouTube app in front of it, see YouTubeApp.
///
/// The engine hands over the requests to these servers, see app_servers in net/guest-tls.c.
struct YouTube: Sendable {
    /// Shows the new app, if it isn't there.
    let open: @Sendable () async -> Void

    private static let server = "gdata.youtube.com"

    /// On iPhone OS 1, the app goes through a server of Apple that is gone as well. Other apps there did too.
    static func wants(_ request: PageServer.Request) -> Bool {
        [server, "iphone-wu.apple.com"].contains(request.name)
            || (["www.google.com", "dm5.google.com"].contains(request.name) && request.target.hasPrefix("/youtube/accounts/"))
    }

    func answer(_ request: PageServer.Request) async -> PageServer.Answer {
        let path = (URLComponents(string: request.target)?.path ?? "").split(separator: "/").map(String.init)
        guard path.first == "youtube" || request.headers["host"] == Self.server else { return .missing }
        await open()
        if path.first == "youtube" {
            // The app signs in with the certificate of the device. It takes any answer in this form.
            return .text("r2=QUJDREVGR0hJSktMTU5PUFFSU1Q=\nhmackr2=QUJDREVGR0hJSktMTU5PUFFSU1Q=\nAuth=ios-qemu\n")
        }
        guard request.method == "GET" else { return .missing }
        if path.last == "categories.cat" { return Self.xml(Self.categories) }
        return path.first == "feeds" ? Self.xml(Self.feed) : .missing
    }

    private static func xml(_ text: String) -> PageServer.Answer {
        .file(Data((start + text).utf8), type: "application/atom+xml; charset=UTF-8", range: nil)
    }

    private static let start = "<?xml version='1.0' encoding='UTF-8'?>"
    private static let categories = "<app:categories xmlns:app='http://purl.org/atom/app#' xmlns:atom='http://www.w3.org/2005/Atom'"
        + " fixed='yes' scheme='http://gdata.youtube.com/schemas/2007/categories.cat'></app:categories>"
    private static let feed = "<feed xmlns='http://www.w3.org/2005/Atom' xmlns:openSearch='http://a9.com/-/spec/opensearchrss/1.0/'>"
        + "<id>http://gdata.youtube.com/feeds/videos</id><updated>2012-01-01T00:00:00.000Z</updated><title type='text'>YouTube</title>"
        + "<openSearch:totalResults>0</openSearch:totalResults><openSearch:startIndex>1</openSearch:startIndex>"
        + "<openSearch:itemsPerPage>25</openSearch:itemsPerPage></feed>"
}
