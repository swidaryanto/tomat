import AppKit
import WebKit

/// Player state for debugging Focus music: `--music-debug <dir>` (DEV_TOOLS) runs the player on its own,
/// and `TOMAT_MUSIC_DEBUG=<dir>` makes the running app log the same every 5 seconds while it plays.
@MainActor
enum MusicDebug {
    static let stateJS = """
    (function(){var v=document.querySelector('video');var p=document.querySelector('.html5-video-player');
    var t=(document.body&&document.body.innerText||'').replace(/\\s+/g,' ').slice(0,300);
    return JSON.stringify({url:location.href,title:document.title,video:!!v,paused:v?v.paused:null,ready:v?v.readyState:null,
    t:v?Math.round(v.currentTime):null,err:v&&v.error?v.error.code:null,muted:v?v.muted:null,vol:v?v.volume:null,
    src:v?(v.currentSrc||'').slice(0,40):null,player:p?p.className.split(' ').filter(function(c){return /ad-|playing|paused|unstarted|ended|buffering|error/.test(c)}).join(' '):null,
    ctx:window.__tomatCtx?window.__tomatCtx.state:null,want:window.__tomatWant,vis:document.visibilityState,text:t});})()
    """

    static func dump(_ view: WKWebView, to dir: URL, tag: String, isPlaying: Bool, snapshot: Bool = true) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("music.log")
        let win = view.window
        let head = "\(Date()) [\(tag)] isPlaying=\(isPlaying) loading=\(view.isLoading) url=\(view.url?.absoluteString ?? "nil") "
            + "window(visible=\(win?.isVisible ?? false) occlusionVisible=\(win?.occlusionState.contains(.visible) ?? false) alpha=\(win?.alphaValue ?? -1) frame=\(win.map { NSStringFromRect($0.frame) } ?? "nil"))"
        view.evaluateJavaScript(stateJS) { result, error in
            let line = head + " js=" + ((result as? String) ?? "error: \(error.map { "\($0)" } ?? "nil")") + "\n"
            if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
            else { try? line.write(to: log, atomically: true, encoding: .utf8) }
        }
        guard snapshot else { return }
        view.takeSnapshot(with: nil) { image, _ in
            guard let image, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: dir.appendingPathComponent("music-\(tag).png"))
        }
    }
}
