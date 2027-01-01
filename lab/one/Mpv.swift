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

final class Mpv: Engine {
    let url: URL, view: MpvView; let name = "mpv"; var onState: (Engine) -> Void = { _ in }
    var position = 0.0, ready = false, moving = false, paused = false, runs = false, duration = 0.0, loadedTo = 0.0, size = CGSize.zero, state = PlayState.opening, frames = (shown: 0, lost: 0), stands = 0.0
    init(_ url: URL, view: MpvView, start: Double, aid: Int, sid: Int, paused: Bool, silent: Bool, speed: Double, volume: Double, agent: String) { self.url = url; self.view = view; position = start; print("APP !! mpv opened at \(start) sid \(sid) \(url.lastPathComponent)") }
    func play() {}; func pause() {}; func rate(_ r: Double) {}; func mute(_ on: Bool) {}; func volume(_ v: Double) {}; func sound(_ aid: Int) {}; func subtitles(_ sid: Int) {}; func picture(_ on: Bool) {}; func hide() {}; func seek(_ t: Double) {}; func close() {}; func facts() -> String { "" }
}
