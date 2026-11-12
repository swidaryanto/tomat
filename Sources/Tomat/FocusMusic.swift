import AppKit
import Observation
import WebKit

/// Plays mocha.'s "morning frog." lofi mix from YouTube in a hidden web view.
/// Shown in the notch only when the Settings toggle is on.
@MainActor
@Observable
final class FocusMusic {
    static let shared = FocusMusic()
    static let videoID = "hdQS3NJ5S4Q"

    private(set) var isPlaying = false
    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var host: NSWindow?
    @ObservationIgnored private var loaded = false

    private init() {}

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        isPlaying = true
        if let webView, loaded {
            webView.evaluateJavaScript("var v=document.querySelector('video'); if(v){v.loop=true; v.play();}")
        } else if webView == nil {
            load()
        }
    }

    func pause() {
        isPlaying = false
        webView?.evaluateJavaScript("var v=document.querySelector('video'); if(v){v.pause();}")
    }

    /// Toggle turned off in Settings: stop and drop the page.
    func stop() {
        isPlaying = false
        webView?.stopLoading()
        webView?.loadHTMLString("", baseURL: nil)
        webView = nil
        host?.orderOut(nil)
        host = nil
        loaded = false
    }

    private func load() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 270), configuration: config)
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        let delegate = Loader(owner: self)
        view.navigationDelegate = delegate
        objc_setAssociatedObject(view, &Loader.key, delegate, .OBJC_ASSOCIATION_RETAIN)
        // Offscreen, invisible window so WebKit keeps playing audio.
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 270),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        host = window
        webView = view
        view.load(URLRequest(url: URL(string: "https://www.youtube.com/watch?v=\(Self.videoID)")!))
    }

    fileprivate func didLoad() {
        loaded = true
        guard let webView else { return }
        // The player appears a moment after load; retry briefly.
        let js = isPlaying
            ? "(function t(n){var v=document.querySelector('video'); if(v){v.loop=true; v.muted=false; v.play();} else if(n>0){setTimeout(function(){t(n-1)},500);}})(20)"
            : "var v=document.querySelector('video'); if(v){v.pause();}"
        webView.evaluateJavaScript(js)
    }

    private final class Loader: NSObject, WKNavigationDelegate {
        nonisolated(unsafe) static var key: UInt8 = 0
        weak var owner: FocusMusic?
        init(owner: FocusMusic) { self.owner = owner }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated { owner?.didLoad() }
        }
    }
}
