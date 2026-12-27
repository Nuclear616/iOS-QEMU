import CoreMotion
import UIKit
import WebKit

/// YouTube's own player, where the old app has its: on the screen of the emulated device. It closes when the video ends.
@MainActor
final class VideoPlayer: UIView {
    private(set) static weak var current: VideoPlayer?
    /// What YouTube's player said last, for test/ui
    static var states: [String] = []
    /// Where YouTube has its player. YouTube doesn't play anything on GitHub's computers, so test/ui has another one, too.
    static var api = "https://www.youtube.com/iframe_api"

    private let id: String, page: URL
    private var done: (() -> Void)?
    private let content = UIView(), bar = UIView(), button = UIButton(type: .custom), name = UILabel()
    private let web: WKWebView
    private let motion = CMMotionManager()
    /// How far the phone is turned. The app itself stays upright on an iPhone, and the old player can lie on its side.
    private var angle: CGFloat = 0
    private var hasStarted = false

    /// Plays the video, and returns once it is over or the user has enough of it. page is the one that the website has
    /// for it, for videos which YouTube only shows there.
    static func play(_ id: String, title: String, page: URL) async {
        current?.close()
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let screen = GuestScreenView.current.flatMap { $0.window == nil ? nil : $0 }
        guard screen != nil || window != nil else { return }
        await withCheckedContinuation { done in
            let player = VideoPlayer(id, title: title, page: page) { done.resume() }
            current = player
            if let screen {
                screen.cover = player
            } else if let window {
                player.frame = window.bounds.inset(by: window.safeAreaInsets)
                window.addSubview(player)
            }
            player.start()
        }
    }

    private init(_ id: String, title: String, page: URL, done: @escaping () -> Void) {
        (self.id, self.page, self.done) = (id, page, done)
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // The user tapped the video in the old app.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.applicationNameForUserAgent = WebPage.applicationName
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        configuration.userContentController.add(Messages(self), name: "video")
        backgroundColor = .black
        isMultipleTouchEnabled = true
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.isScrollEnabled = false
        name.text = title
        name.font = .boldSystemFont(ofSize: 15)
        name.textColor = .white
        name.textAlignment = .center
        button.setTitle("Done", for: .normal)
        button.titleLabel?.font = .boldSystemFont(ofSize: 13)
        button.backgroundColor = UIColor(red: 0.18, green: 0.38, blue: 0.83, alpha: 1)
        button.layer.cornerRadius = 5
        button.layer.borderWidth = 1
        button.layer.borderColor = UIColor(white: 0, alpha: 0.5).cgColor
        button.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        bar.backgroundColor = UIColor(white: 0.11, alpha: 1)
        [name, button].forEach(bar.addSubview)
        [web, bar].forEach(content.addSubview)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func start() {
        // YouTube wants to know which app its player is in, see "API Client Identity" in its rules for the player.
        let app = URL(string: "https://" + (Bundle.main.bundleIdentifier ?? "ios-qemu").lowercased())
        web.loadHTMLString(Self.html.replacingOccurrences(of: "VIDEO", with: id).replacingOccurrences(of: "PLAYER", with: Self.api),
                           baseURL: app)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            if self?.hasStarted == false { self?.showPage() }
        }
        guard UIDevice.current.userInterfaceIdiom == .phone, motion.isAccelerometerAvailable else { return }
        motion.accelerometerUpdateInterval = 0.25
        motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let force = data?.acceleration else { return }
            MainActor.assumeIsolated { self?.turn(x: force.x, y: force.y) }
        }
    }

    private static let html = """
        <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html, body, #player { margin: 0; width: 100%; height: 100%; border: 0; background: #000; overflow: hidden }</style>
        </head><body><div id="player"></div><script>
        const tell = text => webkit.messageHandlers.video.postMessage(text);
        function onYouTubeIframeAPIReady() {
            new YT.Player('player', { width: '100%', height: '100%', videoId: 'VIDEO',
                playerVars: { autoplay: 1, playsinline: 1, rel: 0, origin: location.origin },
                events: { onReady: event => { tell('ready'); event.target.unMute(); event.target.playVideo(); },
                    onStateChange: event => { if (event.data === 0) tell('ended'); if (event.data === 1) tell('plays'); },
                    onError: event => tell('error ' + event.data) } });
        }
        </script><script src="PLAYER"></script></body></html>
        """

    fileprivate func hear(_ text: String) {
        print("YouTube's player: \(text)")
        Self.states = Self.states.suffix(20) + [text]
        switch text {
        case "ready", "plays": hasStarted = true
        case "ended": close()
        default: showPage()
        }
    }

    /// Some videos may only be watched on the website.
    private func showPage() {
        guard done != nil, web.url?.host?.hasSuffix("youtube.com") != true else { return }
        hasStarted = true
        web.scrollView.isScrollEnabled = true
        web.load(URLRequest(url: page))
    }

    func close() {
        guard let done else { return }
        self.done = nil
        motion.stopAccelerometerUpdates()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        if let screen = superview as? GuestScreenView { screen.cover = nil } else { removeFromSuperview() }
        done()
    }

    /// The device was stopped.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { close() }
    }

    // MARK: Layout

    /// x and y are which way is down, as the phone feels it.
    func turn(x: Double, y: Double) {
        // Nothing changes while the phone lies flat.
        let new: CGFloat = x < -0.75 ? .pi / 2 : x > 0.75 ? -.pi / 2 : y < -0.6 ? 0 : angle
        guard new != angle else { return }
        angle = new
        UIView.animate(withDuration: 0.3) {
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.transform = CGAffineTransform(rotationAngle: angle)
        content.bounds.size = angle == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let size = content.bounds.size, height: CGFloat = 40
        // Not on top of the player: YouTube doesn't want anything there.
        bar.frame = CGRect(x: 0, y: 0, width: size.width, height: height)
        button.frame = CGRect(x: 6, y: 5, width: 60, height: height - 10)
        name.frame = CGRect(x: 72, y: 0, width: max(size.width - 144, 0), height: height)
        web.frame = CGRect(x: 0, y: height, width: size.width, height: max(size.height - height, 0))
    }

    // The emulated device below must not get these.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}

/// The web view would keep the player.
private final class Messages: NSObject, WKScriptMessageHandler {
    private weak var player: VideoPlayer?
    init(_ player: VideoPlayer) { self.player = player }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let text = message.body as? String { player?.hear(text) }
    }
}

extension VideoPlayer: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Links to apps would leave this one.
        ["http", "https", "about", "data", "blob"].contains(navigationAction.request.url?.scheme?.lowercased() ?? "")
            ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // There is only this window.
        if navigationAction.request.url?.scheme?.hasPrefix("http") == true {
            webView.scrollView.isScrollEnabled = true
            webView.load(navigationAction.request)
        }
        return nil
    }
}
