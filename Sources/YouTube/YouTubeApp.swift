import Observation
import SafariServices
import SwiftUI
import WebKit

/// The YouTube app of iPhone OS 1 to iOS 5, made anew. The servers that the old one needs are gone since 2015, so this one
/// lies over it on the screen of the emulated device. It shows YouTube's own pages, with their player, and has its own tabs,
/// a bar for the video that is open, and a page for the account.
@MainActor @Observable
final class YouTubeApp {
    enum Tab: Int, CaseIterable {
        case home, shorts, search, create, you

        var title: String { ["Home", "Shorts", "Search", "Create", "You"][rawValue] }
        var symbol: String { ["house.fill", "play.rectangle.on.rectangle.fill", "magnifyingglass", "plus.circle.fill", "person.crop.circle.fill"][rawValue] }
        var page: URL? {
            switch self {
            case .home: URL(string: "https://m.youtube.com/")
            case .shorts: URL(string: "https://m.youtube.com/shorts")
            case .search: URL(string: "https://m.youtube.com/results?search_query=")
            case .create, .you: nil
            }
        }
    }

    static let shared = YouTubeApp()

    private(set) var tab = Tab.home
    /// The pages that were opened stay as they are while another tab is shown.
    private(set) var pages: [Tab: YouTubePage] = [:]
    @ObservationIgnored private var cover: YouTubeCover?
    @ObservationIgnored private var closed = Date.distantPast

    var page: YouTubePage? { pages[tab] }
    /// The video that is open
    var video: String? { page?.video }
    /// The video that a comment is being written for
    var commented: String?

    // MARK: On the screen of the device

    /// The old app was opened: it asks its servers for something then.
    func open() {
        // What it asked for before the Home button was pressed can arrive late.
        guard cover?.superview == nil, closed.timeIntervalSinceNow < -1.5, let screen = GuestScreenView.current else { return }
        let cover = cover ?? YouTubeCover()
        self.cover = cover
        screen.cover = cover
        for page in pages.values { page.restyle() }
        select(tab)
    }

    /// The old app is left, or the device sleeps.
    func close() {
        guard let cover, let screen = cover.superview as? GuestScreenView else { return }
        closed = Date()
        commented = nil
        OldKeyboard.shared.close()
        for page in pages.values { page.setPlaying(false) }
        screen.cover = nil
    }

    /// The device was stopped.
    func end() {
        close()
        (cover, tab) = (nil, .home)
        pages = [:]
    }

    // MARK: Pages

    func select(_ new: Tab) {
        if new == tab, let page { return page.isPlaying ? page.restart() : page.setPlaying(true) }
        page?.setPlaying(false)
        OldKeyboard.shared.close()
        commented = nil
        tab = new
        if let url = new.page, pages[new] == nil { pages[new] = YouTubePage(url) }
        page?.setPlaying(true)
    }

    /// Shows a page of YouTube that the account led to.
    func show(_ path: String) {
        guard let url = URL(string: "https://m.youtube.com" + path) else { return }
        if pages[.home] == nil { pages[.home] = YouTubePage(url) } else { pages[.home]?.load(url) }
        page?.setPlaying(false)
        tab = .home
        page?.setPlaying(true)
    }
}

/// YouTube's pages in one of the tabs
@MainActor @Observable
final class YouTubePage: NSObject {
    private(set) var url: URL?
    private(set) var isLoading = true
    private(set) var canGoBack = false
    private(set) var problem: String?
    private(set) var isPlaying = true
    @ObservationIgnored let view: WKWebView
    @ObservationIgnored private let start: URL
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []

    init(_ start: URL) {
        self.start = start
        let configuration = WKWebViewConfiguration()
        configuration.applicationNameForUserAgent = WebPage.applicationName
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.allowsInlineMediaPlayback = true
        // Shorts go on by themselves.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // This app has its own bars.
        configuration.userContentController.addUserScript(
            WKUserScript(source: YouTubeLook.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 400), configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.overrideUserInterfaceStyle = .light
        view.scrollView.contentInsetAdjustmentBehavior = .never
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self, weak refresh] _ in
            self?.view.reload()
            refresh?.endRefreshing()
        }, for: .valueChanged)
        // Pulling down goes back to the Short before.
        if start.path != "/shorts" { view.scrollView.refreshControl = refresh }
        watches = [
            view.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated { self?.url = view.url } },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            view.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } }
        ]
        load(start)
    }

    /// The video that is open, from addresses like /watch?v=… and /shorts/…
    var video: String? { url.flatMap(Self.video) }

    static func video(in url: URL) -> String? {
        guard let host = url.host, host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        let path = url.path.split(separator: "/")
        let id: String? = switch path.first {
        case "watch": URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
        case "shorts" where path.count == 2: String(path[1])
        default: nil
        }
        return id.flatMap { $0.count == 11 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } ? $0 : nil }
    }

    func load(_ url: URL) {
        problem = nil
        view.load(URLRequest(url: url))
    }

    func restart() { load(start) }

    func search(_ words: String) {
        var address = URLComponents(string: "https://m.youtube.com/results")!
        address.queryItems = [URLQueryItem(name: "search_query", value: words)]
        // The website takes a + for a space.
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        if !words.isEmpty, let url = address.url { load(url) }
    }

    /// The theme has changed.
    func restyle() { view.evaluateJavaScript(YouTubeLook.script, in: nil, in: .defaultClient) }

    /// Nothing plays behind another tab.
    func setPlaying(_ plays: Bool) {
        isPlaying = plays
        view.setAllMediaPlaybackSuspended(!plays)
    }
}

extension YouTubePage: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
        // Links to apps would leave this one.
        guard ["http", "https", "about", "data", "blob"].contains(scheme) else { return .cancel }
        guard action.targetFrame?.isMainFrame != false, scheme.hasPrefix("http"), let host = url.host?.lowercased() else { return .allow }
        func isOn(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if host == "accounts.google.com" {
            // Google lets nobody sign in on a page inside of an app. The tab for the account does it in the way for apps.
            YouTubeApp.shared.select(.you)
            return .cancel
        }
        if isOn("youtube.com") || isOn("youtu.be") || host.hasPrefix("consent.google.") { return .allow }
        Self.present(SFSafariViewController(url: url))
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // There is only this window.
        if action.request.url?.scheme?.hasPrefix("http") == true { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Another page was asked for meanwhile, or the one above was refused.
        let code = (error as NSError).code
        if code != NSURLErrorCancelled, code != 102 { problem = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    static func present(_ controller: UIViewController) {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        guard var top = windows.first?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        // The iPad wants to know where it points to.
        controller.popoverPresentationController?.sourceView = top.view
        controller.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 120, width: 0, height: 0)
        top.present(controller, animated: true)
    }
}

/// The new app's place on the emulated screen. The bar with the time above it stays the one of the device.
final class YouTubeCover: UIView {
    private let host = UIHostingController(rootView: YouTubeScreen())

    init() {
        super.init(frame: .zero)
        host.safeAreaRegions = []
        host.view.backgroundColor = .black
        addSubview(host.view)
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(fieldBegan), name: name, object: nil)
        }
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(fieldEnded), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// What is typed here comes from a keyboard inside of this screen.
    @objc private func fieldBegan(_ note: Notification) {
        guard let field = note.object as? UIView & UITextInput, field.isDescendant(of: self) else { return }
        OldKeyboard.shared.begin(field)
    }

    @objc private func fieldEnded(_ note: Notification) { OldKeyboard.shared.end() }

    override func layoutSubviews() {
        super.layoutSubviews()
        OldKeyboard.shared.shape = bounds.height < bounds.width * 1.4 ? 768 / 264 : 320 / 216
        host.view.frame = place
    }

    /// The time has 20 points of the 480, 568 or, on an iPad, 1024 that a screen is high.
    private var place: CGRect {
        let ratio = bounds.height / max(bounds.width, 1)
        let points: CGFloat = ratio < 1.4 ? 1024 : ratio < 1.6 ? 480 : 568
        return bounds.divided(atDistance: bounds.height * 20 / points, from: .minYEdge).remainder
    }

    /// The device gets the touches on its own bar.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { place.contains(point) }
}
