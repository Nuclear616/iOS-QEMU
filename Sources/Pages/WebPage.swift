import WebKit

/// A page in this iPhone's own browser engine, behind what the app shows
@MainActor
final class WebPage: NSObject, OpenPage, WKNavigationDelegate, WKUIDelegate {
    private static let longest = 20.0

    private let view: WKWebView
    private let size: CGSize, scale: CGFloat, quality: Double
    private var isLoading = false
    private var isUsable = true
    /// Whether a page has begun to arrive since the last time that one was asked for
    private var hasPage = false
    private var refusedURL: URL?

    /// scale: how many pixels the device has for a point. quality: that of the pictures, up to 1. plays: whether videos
    /// may start by themselves
    init(size: CGSize, scale: CGFloat, quality: Double, plays: Bool = false) {
        let configuration = WKWebViewConfiguration()
        configuration.applicationNameForUserAgent = Self.applicationName
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = plays ? [] : .all
        self.scale = scale
        self.size = size
        self.quality = quality
        view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.scrollView.contentInsetAdjustmentBehavior = .never
        hide()
    }

    private static var window: UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    /// Behind everything else. A page without a window would get no time to do its work.
    private func hide() {
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.scrollView.showsVerticalScrollIndicator = false
        view.scrollView.showsHorizontalScrollIndicator = false
        view.removeFromSuperview()
        view.autoresizingMask = []
        view.frame = CGRect(origin: .zero, size: size)
        Self.window?.insertSubview(view, at: 0)
    }

    func present() async {
        guard isUsable, var top = Self.window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        view.isUserInteractionEnabled = true
        view.accessibilityElementsHidden = false
        view.scrollView.showsVerticalScrollIndicator = true
        await withCheckedContinuation { done in
            let controller = DirectPage(view) { done.resume() }
            let navigation = UINavigationController(rootViewController: controller)
            // The emulator goes on below it.
            navigation.modalPresentationStyle = .overFullScreen
            top.present(navigation, animated: true)
        }
        hide()
    }

    /// Without it, some websites take the page for one in an app, and leave out what is for browsers.
    private static let applicationName: String = {
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        return "Version/\(version) Mobile/15E148 Safari/604.1"
    }()

    func open(_ url: URL) async -> Bool {
        (isLoading, hasPage, refusedURL) = (true, false, nil)
        view.load(URLRequest(url: url, timeoutInterval: Self.longest))
        await wait()
        return isUsable && hasPage && refusedURL == nil
    }

    func arrive() async -> Bool {
        // What was tapped can take a moment before it leads to somewhere else.
        try? await Task.sleep(nanoseconds: 100_000_000)
        await wait()
        return isUsable
    }

    func refused() async -> URL? {
        defer { refusedURL = nil }
        return refusedURL
    }

    func run(_ script: String) async throws -> String {
        try await limited { finish in
            view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { result in
                finish(result.map { $0 as? String ?? "" })
            }
        }
    }

    private struct NoAnswer: Error {}

    /// WebKit doesn't always answer, for example when a page is left meanwhile, or is busy for good.
    private func limited<T>(_ ask: (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<T, Error>? = continuation
            let finish: (Result<T, Error>) -> Void = { result in
                waiting?.resume(with: result)
                waiting = nil
            }
            ask(finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.longest) { finish(.failure(NoAnswer())) }
        }
    }

    func picture() async -> Data? {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = view.bounds
        configuration.afterScreenUpdates = true
        let screen = view.window?.screen.scale ?? view.traitCollection.displayScale
        configuration.snapshotWidth = NSNumber(value: Double(view.bounds.width * scale / max(screen, 1)))
        let image: UIImage? = try? await limited { finish in
            view.takeSnapshot(with: configuration) { image, error in
                finish(image.map(Result.success) ?? .failure(error ?? NoAnswer()))
            }
        }
        guard let image else { return nil }
        return await Task.detached(priority: .userInitiated) { [quality] in image.jpegData(compressionQuality: quality) }.value
    }

    func close() async {
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeFromSuperview()
        isUsable = false
    }

    /// Until the page is there. Some never finish, but can be looked at long before that.
    private func wait() async {
        let start = Date()
        while isUsable, isLoading || view.isLoading, Date().timeIntervalSince(start) < Self.longest {
            if hasPage, view.estimatedProgress > 0.8, Date().timeIntervalSince(start) > 8 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { isLoading = true }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { hasPage = true }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { isLoading = false }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { isLoading = false }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { (isLoading, isUsable) = (false, false) }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Links to apps would leave this one.
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        return ["http", "https", "about", "data", "blob"].contains(scheme) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard navigationResponse.isForMainFrame else { return .allow }
        let type = navigationResponse.response.mimeType?.lowercased() ?? ""
        if type == "text/html" || type == "application/xhtml+xml" { return .allow }
        // A picture, a document or a download: the device can have it as it is.
        refusedURL = navigationResponse.response.url
        isLoading = false
        return .cancel
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // There is only this window.
        if navigationAction.request.url?.scheme?.hasPrefix("http") == true { webView.load(navigationAction.request) }
        return nil
    }
}

/// A page in front of the emulator, for what can't be done through the pictures of it
private final class DirectPage: UIViewController {
    private let page: WKWebView
    private var done: (() -> Void)?

    init(_ page: WKWebView, done: @escaping () -> Void) {
        (self.page, self.done) = (page, done)
        super.init(nibName: nil, bundle: nil)
        title = page.url?.host
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        page.removeFromSuperview()
        page.frame = view.safeAreaLayoutGuide.layoutFrame
        view.addSubview(page)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if page.superview === view { page.frame = view.safeAreaLayoutGuide.layoutFrame }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        done?()
        done = nil
    }
}
