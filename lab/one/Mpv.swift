import UIKit
let appVersion = "lab"
final class MpvView: UIView {}
final class MpvLog {
    static let shared = MpvLog()
    private var lines: [String] = []
    private let lock = NSLock()
    func add(_ s: String) {
        // Said for every list, means nothing.
        for w in ["Disabling http_", "duplicated MOOV", "UDTA parsing failed"] where s.contains(w) { return }
        let t = s.replacingOccurrences(of: "https?://[^ '\"]+", with: "<address>", options: .regularExpression)
        lock.lock(); lines.append(String(t.prefix(160))); if lines.count > 40 { lines.removeFirst(20) }; lock.unlock()
    }
    func clear() { lock.lock(); lines.removeAll(); lock.unlock() }
    func tail() -> String { lock.lock(); defer { lock.unlock() }; return lines.suffix(4).joined(separator: " | ") }
}

// A stand-in that keeps time like a player: which one the app takes and how they change places is what is looked at here.
final class Mpv: Engine {
    static var count = 0
    let url: URL, view: MpvView; let name = "mpv"; var onState: (Engine) -> Void = { _ in }
    private var at: Double, since = Date(), born = Date(), speed: Double, closed = false
    var paused: Bool
    private func settle() { at = position; since = Date() }
    var position: Double { paused || !ready ? at : at + Date().timeIntervalSince(max(since, born.addingTimeInterval(0.6))) * speed }
    var ready: Bool { Date().timeIntervalSince(born) > 0.6 }
    var moving = false, stands = 0.0, frames = (shown: 0, lost: 0), duration = 600.0
    var runs: Bool { ready && !paused }
    var loadedTo: Double { ready ? position + 60 : at }
    var size: CGSize { ready ? (url.absoluteString.contains("h480") ? CGSize(width: 854, height: 480) : CGSize(width: 3840, height: 2160)) : .zero }
    var state: PlayState { ready ? (paused ? .paused : .playing) : .opening }
    init(_ url: URL, view: MpvView, start: Double, aid: Int, sid: Int, paused: Bool, silent: Bool, speed: Double, volume: Double, agent: String) {
        self.url = url; self.view = view; at = start; self.paused = paused; self.speed = speed; Mpv.count += 1
        print("APP !! mpv opened at \(start) aid \(aid) sid \(sid) \(url.lastPathComponent) alive \(Mpv.count)")
    }
    func play() { settle(); paused = false }; func pause() { settle(); paused = true }; func rate(_ r: Double) { settle(); speed = r }
    func mute(_ on: Bool) {}; func volume(_ v: Double) {}; func sound(_ aid: Int) { print("APP !! mpv sound \(aid)") }; func subtitles(_ sid: Int) { print("APP !! mpv subtitle \(sid)") }
    func picture(_ on: Bool) {}; func hide() {}; func seek(_ t: Double) { at = t; since = Date() }; func facts() -> String { "" }
    func close() { if !closed { closed = true; Mpv.count -= 1; view.removeFromSuperview() } }
}
