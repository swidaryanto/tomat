import AppKit
import Observation
import WebKit

/// Plays the chosen lofi mix from YouTube in a hidden web view while the timer runs
/// and the Settings toggle is on. Pausing the timer pauses it. The notch pulse
/// follows that playback when the song is playing.
@MainActor
@Observable
final class FocusMusic {
    static let shared = FocusMusic()
    /// Focus tracks picked in Settings: (YouTube video ID, name).
    static let tracks: [(id: String, name: String)] = [
        ("hdQS3NJ5S4Q", "Morning frog"),
        ("lrt1ZQaSqTU", "Windy puppy"),
        ("Bsk2Ws48Ou8", "Frog therapy"),
        ("g8WJyTBPDYs", "Autumn kitty"),
        ("6WZn1tX-ZAU", "Autumn paws"),
    ]
    static var videoID: String {
        let saved = UserDefaults.standard.string(forKey: Pref.focusTrack) ?? ""
        return tracks.contains { $0.id == saved } ? saved : tracks[0].id
    }

    /// Track changed in Settings: load the new one, keeping play/pause as it was.
    func changeTrack() {
        guard let webView else { return }
        loaded = false
        levels = nil
        refreshStateScript()
        webView.load(URLRequest(url: URL(string: "https://www.youtube.com/watch?v=\(Self.videoID)")!))
    }

    /// Settings volume, 0…1. The page's ad loop keeps <video>.volume at this outside ads.
    static var volume: Double {
        min(1, max(0, UserDefaults.standard.object(forKey: Pref.musicVolume) as? Double ?? 0.6))
    }

    /// Sets the level on the page: our locked <video>.volume plus YouTube's own player volume, so the
    /// player's periodic resets land on the same value.
    private static var volumeJS: String {
        "window.__tomatVol=\(volume); if(window.__tomatSetVol){window.__tomatSetVol(window.__tomatVol);}else{var v=document.querySelector('video'); if(v){v.volume=window.__tomatVol;}}"
    }

    /// Document start, before YouTube's scripts. YouTube's player re-applies its own volume (100%) to the
    /// <video> every ~15s on a live stream, and on load, ads and quality changes. Our 300ms loop only put it
    /// back a second or more later (timers in a hidden page are throttled), so the music jumped to full
    /// volume again and again. Lock the setter instead: any write from the page lands on the Settings level.
    private static let volumeLockJS = """
    (function(){
      var d=Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype,'volume');
      if(!d||!d.set||window.__tomatSetVol) return;
      Object.defineProperty(HTMLMediaElement.prototype,'volume',{configurable:true,enumerable:d.enumerable,get:d.get,
        set:function(x){ var w=window.__tomatVol; d.set.call(this,(typeof w==='number')?w:x); }});
      window.__tomatSetVol=function(x){
        window.__tomatVol=x;
        document.querySelectorAll('video,audio').forEach(function(m){ d.set.call(m,x); });
        var mp=document.getElementById('movie_player');
        if(mp&&mp.setVolume){ try{ mp.setVolume(Math.round(x*100)); }catch(e){} }
      };
    })();
    """

    /// Volume slider moved: apply it to the playing page right away.
    func applyVolume() {
        refreshStateScript()
        webView?.evaluateJavaScript(Self.volumeJS)
    }

    private(set) var isPlaying = false
    /// 9 band levels (0…1, bass to treble) from the playing song. Nil while paused or not yet analysing.
    private(set) var levels: [Double]?
    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var host: NSWindow?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var signInWindow: NSWindow?
    @ObservationIgnored private lazy var tap = MusicTap { values in
        Task { @MainActor in FocusMusic.shared.tapLevels(values) }
    }
    @ObservationIgnored private var tapRetry: Timer?

    /// Real song levels from the audio tap. Retries until WebKit's audio process is playing.
    private func startTap() {
        tapRetry?.invalidate()
        if tap.start() { return }
        tapRetry = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            MainActor.assumeIsolated {
                guard FocusMusic.shared.isPlaying else { t.invalidate(); return }
                if FocusMusic.shared.tap.start() { t.invalidate() }
            }
        }
    }

    private func stopTap() {
        tapRetry?.invalidate()
        tapRetry = nil
        tap.stop()
    }

    fileprivate func tapLevels(_ values: [Double]) {
        guard isPlaying else { return }
        levels = values
    }

    private init() {
        if let dir = ProcessInfo.processInfo.environment["TOMAT_MUSIC_DEBUG"], !dir.isEmpty {
            Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                MainActor.assumeIsolated { FocusMusic.shared.debugDump(to: URL(fileURLWithPath: dir), tag: "tick") }
            }
        }
    }

    /// Writes the player page's state (and a snapshot) for `TOMAT_MUSIC_DEBUG` / `--music-debug`.
    func debugDump(to dir: URL, tag: String) {
        guard let webView else {
            let line = "\(Date()) [\(tag)] isPlaying=\(isPlaying) no web view\n"
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let log = dir.appendingPathComponent("music.log")
            if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
            else { try? line.write(to: log, atomically: true, encoding: .utf8) }
            return
        }
        MusicDebug.dump(webView, to: dir, tag: "\(tag) tap=\(tap.isRunning) levels=\(levels.map { String(format: "%.2f", $0.max() ?? 0) } ?? "nil")", isPlaying: isPlaying)
    }

    /// The song follows the timer from anywhere: notch, main window, mini strip, hotkey.
    /// Called from the app's timer observer. The notch view used to do this alone, so with the
    /// notch not refreshing, a stopped timer left the song playing.
    func followTimer(running: Bool) {
        let want = running && UserDefaults.standard.bool(forKey: Pref.focusMusic)
        if want && !isPlaying { play() } else if !want && isPlaying { pause() }
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        isPlaying = true
        startTap()
        if let webView {
            // Even while the page is still loading: the document-start script carries the wish into
            // the new page, and this reaches the page if it is already there.
            refreshStateScript()
            webView.evaluateJavaScript(Self.volumeJS + Self.playJS)
        } else {
            load()
        }
        startWatchdog()
    }

    func pause() {
        isPlaying = false
        stopTap()
        stopWatchdog()
        levels = nil
        refreshStateScript()
        webView?.evaluateJavaScript("window.__tomatWant=false; var v=document.querySelector('video'); if(v){v.pause();} if(window.__tomatCtx){window.__tomatCtx.suspend();}")
    }

    private static let playJS = "window.__tomatWant=true; (function(){var text=(document.body&&document.body.innerText||''); if(/Video unavailable|This video is private|This video isn't available/.test(text)) return 'unavailable'; var p=document.querySelector('.html5-video-player'); var v=document.querySelector('video'); if(window.__tomatCtx&&window.__tomatCtx.state!=='running'){window.__tomatCtx.resume();} if(!v) return 'none'; var ad=p&&(p.classList.contains('ad-showing')||p.classList.contains('ad-interrupting')); v.loop=true; if(!ad){ if(v.muted) v.muted=false; if(v.paused) v.play(); } return (ad?'ad ':'')+(v.paused?'paused ':'')+v.readyState+' '+v.currentTime;})()"

    // MARK: Watchdog

    /// While the timer runs, check the page every few seconds and nudge it back to playing.
    /// Why: the player window is hidden, so WebKit treats the page as background and suspends its
    /// process ~3s after the last script call unless it has already registered "View is playing audio".
    /// A live stream that is slow to start (or a muted ad) loses that race and stays frozen and silent.
    /// Each script call here wakes the process, so playback gets going and the audio keeps it awake.
    /// If the song has not moved for ~20s (stuck page, dead load, crashed web process), reload it.
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var lastProgress = ""
    @ObservationIgnored private var stuckChecks = 0
    @ObservationIgnored private var skippedTracks: Set<String> = []

    private func startWatchdog() {
        guard watchdog == nil else { return }
        #if DEV_TOOLS
        if ProcessInfo.processInfo.environment["TOMAT_MUSIC_NO_WATCHDOG"] == "1" { return }
        #endif
        stuckChecks = 0
        lastProgress = ""
        let t = Timer(timeInterval: 4, repeats: true) { _ in
            MainActor.assumeIsolated { FocusMusic.shared.checkPlayback() }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func checkPlayback() {
        guard isPlaying else { stopWatchdog(); return }
        guard let webView else { load(); return }
        webView.evaluateJavaScript(Self.volumeJS + Self.playJS) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                let state = result as? String ?? "error"
                if state == "unavailable" { self.advanceFromUnavailableTrack(); return }
                // Ads move too; only a frozen position (or no page at all) counts as stuck.
                if state == self.lastProgress || state == "none" || state == "error" || state.hasPrefix("paused") {
                    self.stuckChecks += 1
                } else {
                    self.stuckChecks = 0
                }
                self.lastProgress = state
                if self.stuckChecks >= 5 { self.reloadPlayer() }
            }
        }
    }

    func debugReload() { reloadPlayer() }

    /// The chosen mix is private or taken down: move to the next Focus track so the timer is not silent.
    private func advanceFromUnavailableTrack() {
        skippedTracks.insert(Self.videoID)
        guard let next = Self.tracks.first(where: { !skippedTracks.contains($0.id) }) else { return }
        stuckChecks = 0
        lastProgress = ""
        UserDefaults.standard.set(next.id, forKey: Pref.focusTrack)
        changeTrack()
    }

    /// Fresh page for the current track. Keeps play/pause.
    fileprivate func reloadPlayer() {
        stuckChecks = 0
        lastProgress = ""
        guard let webView else { if isPlaying { load() }; return }
        loaded = false
        refreshStateScript()
        webView.load(URLRequest(url: URL(string: "https://www.youtube.com/watch?v=\(Self.videoID)")!))
    }

    /// `window.__tomatWant` / `__tomatVol` as a document-start script, so a page that loads (or reloads)
    /// knows what it should do before YouTube's player starts, without waiting for didFinish.
    private func refreshStateScript() {
        guard let controller = webView?.configuration.userContentController else { return }
        controller.removeAllUserScripts()
        Self.installScripts(in: controller, want: isPlaying)
    }

    private static func installScripts(in controller: WKUserContentController, want: Bool) {
        controller.addUserScript(WKUserScript(source: "window.__tomatWant=\(want); window.__tomatVol=\(volume);" + volumeLockJS,
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if MusicDebug.enabled {
            controller.addUserScript(WKUserScript(source: MusicDebug.traceJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        controller.addUserScript(WKUserScript(source: adSkipJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: analyserJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    /// Toggle turned off in Settings: stop and drop the page.
    func stop() {
        isPlaying = false
        stopTap()
        stopWatchdog()
        levels = nil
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
        let levelsHandler = LevelsHandler(owner: self)
        config.userContentController.add(levelsHandler, name: "levels")
        Self.installScripts(in: config.userContentController, want: isPlaying)
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 270), configuration: config)
        view.customUserAgent = Self.userAgent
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
        checkAccount(in: webView)
        // The player appears a moment after load; retry briefly.
        let js = Self.volumeJS + (isPlaying
            ? "window.__tomatWant=true; (function t(n){var v=document.querySelector('video'); if(v){v.loop=true; v.muted=false; v.play();} else if(n>0){setTimeout(function(){t(n-1)},500);}})(20)"
            : "window.__tomatWant=false; var v=document.querySelector('video'); if(v){v.pause();} if(window.__tomatCtx){window.__tomatCtx.suspend();}")
        webView.evaluateJavaScript(js)
    }

    fileprivate func receive(_ value: Any) {
        guard isPlaying, let arr = value as? [Double], arr.count == 9 else { return }
        // WebKit hides YouTube's audio from Web Audio and reports silence. Fall back to the timer wave then.
        guard !tap.isRunning else { return }
        levels = (arr.max() ?? 0) > 0.01 ? arr : nil
    }

    /// Opens YouTube in a normal window so the user can sign in to Premium (no ads).
    /// Shares the same cookie store as the hidden player, which reloads afterwards.
    func showSignIn() {
        if let signInWindow { signInWindow.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 640), configuration: config)
        view.customUserAgent = Self.userAgent
        let watcher = AccountWatcher(owner: self)
        view.navigationDelegate = watcher
        objc_setAssociatedObject(view, &AccountWatcher.key, watcher, .OBJC_ASSOCIATION_RETAIN)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Sign in to YouTube"
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.center()
        let closer = SignInCloser(owner: self)
        window.delegate = closer
        objc_setAssociatedObject(window, &SignInCloser.key, closer, .OBJC_ASSOCIATION_RETAIN)
        signInWindow = window
        view.load(URLRequest(url: URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://www.youtube.com/")!))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    fileprivate func signInClosed() {
        signInWindow = nil
        // Reload the player so it picks up the new sign-in.
        let wasPlaying = isPlaying
        stop()
        if wasPlaying { play() }
    }

    /// Reads the signed-in YouTube handle from a loaded youtube.com page and saves it for Settings.
    /// "" means signed out.
    fileprivate func checkAccount(in view: WKWebView) {
        guard view.url?.host?.hasSuffix("youtube.com") == true else { return }
        view.callAsyncJavaScript(Self.accountJS, arguments: [:], in: nil, in: .page) { result in
            guard case .success(let value) = result, let handle = value as? String else { return }
            UserDefaults.standard.set(handle, forKey: Pref.youtubeHandle)
        }
    }

    /// Settings opened: re-check the account in a throwaway page so the handle stays current.
    @ObservationIgnored private var accountProbe: WKWebView?
    func refreshAccount() {
        guard accountProbe == nil else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        // Only reads the account. Never let YouTube's home page play anything.
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = Self.userAgent
        let watcher = AccountWatcher(owner: self, once: true)
        view.navigationDelegate = watcher
        objc_setAssociatedObject(view, &AccountWatcher.key, watcher, .OBJC_ASSOCIATION_RETAIN)
        accountProbe = view
        view.load(URLRequest(url: URL(string: "https://www.youtube.com/")!))
    }

    fileprivate func probeDone() { accountProbe = nil }

    private static let accountJS = """
    try {
      const r = await fetch('/getAccountSwitcherEndpoint', {credentials: 'include'});
      const t = await r.text();
      const m = t.match(/"channelHandle":\\{"simpleText":"(@[^"]+)"/) || t.match(/"(@[A-Za-z0-9._-]{3,})"/);
      if (m) return m[1];
    } catch (e) {}
    return document.cookie.indexOf('SAPISID') >= 0 ? 'your account' : '';
    """

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Without Premium, YouTube plays ads first. Mute them, skip them, and get back to the song.
    private static let adSkipJS = """
    (function(){
      var synced=-1;
      function tick(){
        var p=document.querySelector('.html5-video-player'); var v=document.querySelector('video');
        if(!p||!v) return;
        if(p.classList.contains('ad-showing')||p.classList.contains('ad-interrupting')){
          v.muted=true;
          if(isFinite(v.duration)&&v.duration>0){ try{ v.currentTime=v.duration; }catch(e){} }
          document.querySelectorAll('.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-ad-overlay-close-button').forEach(function(b){b.click();});
        } else {
          if(v.muted) v.muted=false;
          var w=window.__tomatVol;
          if(typeof w==='number'){
            if(Math.abs(v.volume-w)>0.001) v.volume=w;
            // Keep YouTube's own volume on the same level too (once per change; it's an API call).
            var mp=document.getElementById('movie_player');
            if(w!==synced&&mp&&mp.setVolume){ try{ mp.setVolume(Math.round(w*100)); if(mp.unMute) mp.unMute(); synced=w; }catch(e){} }
          }
          if(window.__tomatWant&&v.paused) v.play();
          if(!window.__tomatWant&&!v.paused) v.pause();
        }
      }
      setInterval(tick,300);
      // Media events aren't throttled like timers in a hidden page: catch ad starts and volume changes at once.
      ['playing','volumechange','loadedmetadata','timeupdate'].forEach(function(e){ document.addEventListener(e,tick,true); });
    })();
    """

    /// Taps the page's <video> with Web Audio and posts 9 band levels ~20 times a second.
    private static let analyserJS = """
    (function(){
      var bands=[[1,3],[3,5],[5,8],[8,12],[12,18],[18,27],[27,40],[40,60],[60,100]];
      function hook(){
        var v=document.querySelector('video');
        if(!v){ setTimeout(hook,500); return; }
        if(v.__tomat) return; v.__tomat=true;
        var C=window.AudioContext||window.webkitAudioContext; var c=new C(); window.__tomatCtx=c;
        var a=c.createAnalyser(); a.fftSize=256; a.smoothingTimeConstant=0.7;
        c.createMediaElementSource(v).connect(a); a.connect(c.destination);
        var d=new Uint8Array(a.frequencyBinCount);
        setInterval(function(){
          if(v.paused) return;
          if(c.state!=='running') c.resume();
          a.getByteFrequencyData(d);
          var out=bands.map(function(b){var m=0;for(var i=b[0];i<b[1];i++)m+=d[i];return m/(b[1]-b[0])/255;});
          window.webkit.messageHandlers.levels.postMessage(out);
        },50);
      }
      hook();
    })();
    """

    private final class LevelsHandler: NSObject, WKScriptMessageHandler {
        weak var owner: FocusMusic?
        init(owner: FocusMusic) { self.owner = owner }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { owner?.receive(message.body) }
        }
    }

    private final class SignInCloser: NSObject, NSWindowDelegate {
        nonisolated(unsafe) static var key: UInt8 = 0
        weak var owner: FocusMusic?
        init(owner: FocusMusic) { self.owner = owner }
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated { owner?.signInClosed() }
        }
    }

    private final class AccountWatcher: NSObject, WKNavigationDelegate {
        nonisolated(unsafe) static var key: UInt8 = 0
        weak var owner: FocusMusic?
        let once: Bool
        init(owner: FocusMusic, once: Bool = false) { self.owner = owner; self.once = once }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                owner?.checkAccount(in: webView)
                if once { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.owner?.probeDone() } }
            }
        }
    }

    private final class Loader: NSObject, WKNavigationDelegate {
        nonisolated(unsafe) static var key: UInt8 = 0
        weak var owner: FocusMusic?
        init(owner: FocusMusic) { self.owner = owner }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated { owner?.didLoad() }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            MainActor.assumeIsolated { owner?.loadFailed() }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            MainActor.assumeIsolated { owner?.loadFailed() }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated { owner?.loadFailed() }
        }
    }

    /// Load failed or WebKit dropped the page's process: try again in a few seconds while the timer runs.
    fileprivate func loadFailed() {
        loaded = false
        guard isPlaying else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.isPlaying else { return }
            self.reloadPlayer()
        }
    }
}
