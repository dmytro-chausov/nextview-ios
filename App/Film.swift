import UIKit
import MobileVLCKit
import MediaPlayer
import AVFoundation

/// The player of the app: the film is drawn by VLC in a layer UNDER the transparent page, and the page's own player
/// bar controls it (play / command / state), exactly as in the Android app (Film.java).
/// VLC's own log: the last important lines go into the statistics.
final class VLCLog: NSObject, VLCLogging {
    static let shared = VLCLog()
    var level: VLCLogLevel = VLCLogLevel(rawValue: 2)!
    private(set) var lines: [String] = []
    private let lock = NSLock()
    func handleMessage(_ message: String, logLevel: VLCLogLevel, context: VLCLogContext?) {
        let m = (context?.module ?? "") + ": " + message
        lock.lock(); lines.append(String(m.prefix(160))); if lines.count > 40 { lines.removeFirst(20) }; lock.unlock()
    }
    func clear() { lock.lock(); lines.removeAll(); lock.unlock() }
    /// The last few lines that look like a problem.
    func tail() -> String {
        lock.lock(); defer { lock.unlock() }
        let bad = lines.filter { l in ["error", "fail", "cannot", "unable", "refus", "http", "403", "401", "404", "tls", "ssl", "timeout"].contains { l.lowercased().contains($0) } }
        return bad.suffix(4).joined(separator: " | ")
    }
}

final class Film: NSObject, VLCMediaPlayerDelegate {
    let view = UIView()
    /// Runs JavaScript in the page.
    var js: (String) -> Void = { _ in }
    /// Called when the picture should be (re)placed or hidden, brightness changed, etc.
    var onLook: () -> Void = {}
    var onTitle: (String) -> Void = { _ in }
    var webWidth: () -> CGFloat = { 0 }
    var hostBounds: () -> CGRect = { .zero }
    var userAgent = ""

    private var player: VLCMediaPlayer?
    private var surface: UIView? // the running player's own picture inside `view`

    /// Where a player stands. VLC tells its time a few times a second; in between it is counted on.
    private struct Clock { var ms: Double; var stamp: Date; var live: Bool }
    private var clocks: [ObjectIdentifier: Clock] = [:]

    /// Another size or sound track being brought in beside the film that plays.
    private final class Next {
        let p: VLCMediaPlayer, surface: UIView, url: String, aid: Int, size: FilmSize
        var target: Double            // the second where it waits
        var lead: Double
        let began = Date()
        var pictureAt: Date?          // its picture is known since
        var runs = false
        var look = Date()             // not measured before this moment
        var fixing = false
        var rounds = 0, misses = 0
        init(p: VLCMediaPlayer, surface: UIView, url: String, aid: Int, size: FilmSize, target: Double, lead: Double) {
            self.p = p; self.surface = surface; self.url = url; self.aid = aid; self.size = size; self.target = target; self.lead = lead
        }
    }
    private var next: Next?
    private var nextTimer: Timer?
    private var nextBad = 0
    private var leaving: (p: VLCMediaPlayer, surface: UIView)?
    private var speed: Float = 1
    private var want = FilmSize(), cur = FilmSize() // the size asked by the page, the size that plays
    private var sizeWork: DispatchWorkItem?
    private var toldAt = Date(), healed = 0 // the last word about pause / play, and how often it had to be said again
    private var events: [String] = []
    private var timer: Timer?
    private var curUrl = "", title = ""
    private var playId = 0
    private var wantPlay = true, pauseSeq = 0, seekSeq = 0
    private var seen = false, seeking = false
    private var wantAid = 0, wantSid = 0, wantScount = 0, wantSlang = ""
    private var aidDone = false, sidDone = false
    private var volume = 100.0, muted = false
    private var opened = Date()
    private var noPictureAt = 20.0
    private var rx = 0.0, ry = 0.0, rw = 0.0, rh = 0.0, pageW = 0.0, placed = false
    private var hideWork: DispatchWorkItem?
    private var note = "opening"
    private var remoteSet = false
    var authFailed = false

    override init() {
        super.init()
        AuthProxy.shared.onAuthFailed = { [weak self] code, u in
            DispatchQueue.main.async {
                guard let self = self, self.player != nil, !self.authFailed else { return }
                self.authFailed = true
                self.end(true, "the server answered \(code): no signed-in session for \(URL(string: u)?.lastPathComponent ?? "")")
            }
        }
        VLCLibrary.shared().loggers = [VLCLog.shared]
        view.backgroundColor = .black
        view.isHidden = true
        view.clipsToBounds = true
    }

    var active: Bool { player != nil }

    /// For the self-test on the build machine: what VLC itself says.
    func debug() -> String {
        guard let p = player else { return "no player" }
        let a = p.audioTrackNames?.map { "\($0)" }.joined(separator: ",") ?? ""
        return "state=\(stateName(p)) playing=\(p.isPlaying) time=\(p.time.intValue)ms len=\(p.media?.length.intValue ?? 0)ms size=\(Int(p.videoSize.width))x\(Int(p.videoSize.height)) seen=\(seen) audio=[\(a)] log=\(VLCLog.shared.tail())"
    }

    // MARK: play

    func play(_ o: [String: Any]) {
        let url = (o["url"] as? String) ?? ""
        let start = max(0, (o["start"] as? NSNumber)?.doubleValue ?? 0)
        let paused = (o["paused"] as? Bool) ?? false
        let aid = (o["aid"] as? NSNumber)?.intValue ?? 0
        playId = (o["id"] as? NSNumber)?.intValue ?? 0
        title = (o["title"] as? String) ?? title
        wantSid = max(0, (o["sid"] as? NSNumber)?.intValue ?? 0)
        wantSlang = (o["slang"] as? String) ?? ""
        wantScount = (o["scount"] as? NSNumber)?.intValue ?? 0
        want = FilmSize(h: max(0, (o["vsize"] as? NSNumber)?.intValue ?? 0), kbps: max(0, (o["vkbps"] as? NSNumber)?.intValue ?? 0), top: max(0, (o["vmax"] as? NSNumber)?.intValue ?? 0))
        sizeWork?.cancel(); sizeWork = nil
        sidDone = false
        hideLater(false)
        nextDrop()
        guard let p = player else {
            pauseSeq = 0; seekSeq = 0; nextBad = 0; speed = 1; events = []
            open(url, aid, start, paused)
            return
        }
        // The page tells the place by its own clock; near enough means "go on from here".
        let now = position(p)
        let here = abs(start - now) < 4
        if wantPlay == paused { wantPlay = !paused; if paused { p.pause() } else { p.play() } }
        if here && url == curUrl && want == cur { track(aid); applyTracks(); tell(); return }
        if here && canNext() { nextOpen(url, aid) } else { open(url, aid, here ? now : start, paused) }
        tell()
    }

    private func make(_ u: URL, _ surface: UIView, start: Double, aid: Int, waiting: Bool) -> VLCMediaPlayer {
        let p = VLCMediaPlayer()
        p.delegate = self
        p.drawable = surface
        let m = VLCMedia(url: u)
        var opts: [String: Any] = ["network-caching": 3000, "http-reconnect": true]
        if !userAgent.isEmpty { opts["http-user-agent"] = userAgent }
        if start > 1 || (waiting && start > 0) { opts["start-time"] = start }
        if aid > 0 { opts["audio-track"] = aid - 1 }
        if waiting { opts["start-paused"] = true } // loads, shows its first picture and waits without a sound
        m.addOptions(opts)
        p.media = m
        clocks[ObjectIdentifier(p)] = Clock(ms: start * 1000, stamp: Date(), live: false)
        return p
    }

    private func newSurface() -> UIView {
        let v = UIView(frame: view.bounds)
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.backgroundColor = .black
        return v
    }

    private func address(_ url: String) -> URL? { URL(string: url.replacingOccurrences(of: "&amp;", with: "&")) }

    /// The plain way: the address is opened anew, with a short stop.
    private func open(_ url: String, _ aid: Int, _ start: Double, _ paused: Bool) {
        clear()
        curUrl = url
        cur = want
        wantAid = aid; aidDone = false; sidDone = false
        seen = false; seeking = false
        wantPlay = !paused
        note = "opening"
        opened = Date()
        VLCLog.shared.clear()
        noPictureAt = url.contains("/hls/") ? 45 : 20
        authFailed = false
        if view.frame.width < 2 { view.frame = hostBounds() }
        let v = newSurface()
        view.addSubview(v)
        // The person's own server wants the signed-in session: the player asks the app's little server, which adds it.
        let u = address(url).map { AuthProxy.shared.wrap($0, size: want) }
        let p = make(u ?? URL(string: "about:blank")!, v, start: start, aid: aid, waiting: false)
        player = p
        surface = v
        if u == nil { end(true, "bad address"); return }
        view.isHidden = false
        view.alpha = placed ? 1 : 0.01
        p.play()
        if paused { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak p] in
            guard let self = self, let p = p, self.player === p, !self.wantPlay else { return }
            p.pause()
        } }
        applyVolume()
        UIApplication.shared.isIdleTimerDisabled = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(timeInterval: 0.25, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        setupRemote()
        place()
    }

    // MARK: time

    /// Seconds. Before the player has told its own time: the place it was opened at or sent to.
    private func position(_ p: VLCMediaPlayer) -> Double {
        guard let c = clocks[ObjectIdentifier(p)] else { return Double(max(0, p.time.intValue)) / 1000 }
        var ms = c.ms
        if c.live && p.isPlaying { ms += min(0.6, Date().timeIntervalSince(c.stamp)) * 1000 * Double(p.rate) }
        return max(0, ms / 1000)
    }

    private func isLive(_ p: VLCMediaPlayer) -> Bool { clocks[ObjectIdentifier(p)]?.live ?? false }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        guard let p = aNotification.object as? VLCMediaPlayer else { return }
        let ms = Double(p.time.intValue), now = Date()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let c = self.clocks[ObjectIdentifier(p)] else { return }
            // Right after opening or a jump VLC may still tell an old place or 0: not believed for a moment.
            if !c.live && abs(ms - c.ms) > 15000 && now.timeIntervalSince(c.stamp) < 25 { return }
            if !c.live && ms <= 0 && c.ms > 2000 { return }
            self.clocks[ObjectIdentifier(p)] = Clock(ms: ms, stamp: now, live: true)
        }
    }

    // MARK: the next size or sound track, brought in beside the film

    private func ev(_ what: String) {
        let f = DateFormatter(); f.dateFormat = "mm:ss.S"
        events.append(f.string(from: Date()) + " " + what + (player.map { String(format: " @%.1f", position($0)) } ?? ""))
        if events.count > 10 { events.removeFirst() }
    }

    private func canNext() -> Bool {
        guard let p = player, seen, nextBad < 2, leaving == nil, shown, UIApplication.shared.applicationState == .active else { return false }
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        return dur <= 0 || dur - position(p) > 15
    }

    private func nextOpen(_ url: String, _ aid: Int) {
        guard let p = player, let a = address(url) else { return }
        let lead = wantPlay ? (url.contains("/hls/") || url.contains(".m3u8") ? 12.0 : 6.0) : 0
        let target = position(p) + lead * Double(speed)
        nextStart(a, url, aid, target, lead, misses: 0)
        ev("next: opening beside the film")
    }

    private func nextStart(_ a: URL, _ url: String, _ aid: Int, _ target: Double, _ lead: Double, misses: Int) {
        let v = newSurface()
        view.insertSubview(v, at: 0) // under the picture that is shown
        let q = make(AuthProxy.shared.wrap(a, size: want), v, start: target, aid: aid, waiting: true)
        let n = Next(p: q, surface: v, url: url, aid: aid, size: want, target: target, lead: lead)
        n.misses = misses
        next = n
        q.audio?.volume = 0
        q.play()
        nextTimer?.invalidate()
        nextTimer = Timer.scheduledTimer(timeInterval: 0.04, target: self, selector: #selector(step), userInfo: nil, repeats: true)
    }

    @objc private func step() {
        guard let n = next, let p = player else { nextDrop(); return }
        let now = Date()
        if now.timeIntervalSince(n.began) > 30 { nextFailed("not ready in 30 s"); return }
        if n.pictureAt == nil {
            if n.p.videoSize.width > 0 { n.pictureAt = now }
            return
        }
        let ready = now.timeIntervalSince(n.pictureAt!) > 2
        let pos = position(p)
        if !n.runs {
            guard ready else { return }
            if !wantPlay {
                // The film stands: the new one takes over when it waits at the same place, otherwise it is loaded there.
                if abs(n.target - pos) < 0.3 { cross(n, n.target - pos) } else { again(n, lead: 0) }
                return
            }
            let gap = n.target - pos
            if gap < -0.3 { again(n, lead: min(14, n.lead + 4)); return } // the film has gone past
            if gap > 0.15 * Double(speed) { return }                      // the film comes nearer
            Film.keepSound(6)
            n.p.audio?.volume = 0
            n.p.play()
            n.p.rate = speed
            n.runs = true
            n.look = now.addingTimeInterval(0.9) // the place is known only after it has run for a moment
            return
        }
        n.p.audio?.volume = 0
        if !wantPlay { again(n, lead: 0); return }
        if now < n.look { return }
        if n.fixing { n.fixing = false; n.p.rate = speed; n.look = now.addingTimeInterval(0.6); return }
        guard isLive(n.p), isLive(p) else {
            if now.timeIntervalSince(n.look) > 6 { nextFailed("tells no time") }
            return
        }
        let gap = position(n.p) - pos // over 0: the new one is ahead
        if abs(gap) <= 0.08 || (n.rounds >= 4 && abs(gap) <= 0.3) { cross(n, gap); return }
        if abs(gap) > 2.5 || n.rounds >= 7 { nextFailed(String(format: "does not keep up, off by %.1f s", gap)); return }
        // Nobody hears it yet: the difference is closed by its speed.
        n.rounds += 1
        let k = min(0.3, max(0.08, abs(gap) / 1.5))
        n.p.rate = speed * Float(gap > 0 ? 1 - k : 1 + k)
        n.fixing = true
        n.look = now.addingTimeInterval(abs(gap) / k / Double(speed))
        Film.keepSound(6)
    }

    /// The new one is loaded again, at a place that suits.
    private func again(_ n: Next, lead: Double) {
        guard let p = player, let a = address(n.url) else { return }
        if n.misses >= 3 { nextFailed("too slow for two at a time"); return }
        let url = n.url, aid = n.aid, misses = n.misses + 1
        nextDrop()
        nextStart(a, url, aid, position(p) + lead * Double(speed), lead, misses: misses)
    }

    /// They change places: the picture and the sound at the same moment.
    private func cross(_ n: Next, _ gap: Double) {
        guard let old = player, let oldSurface = surface else { return }
        nextTimer?.invalidate(); nextTimer = nil
        next = nil
        Film.keepSound(4)
        view.bringSubviewToFront(n.surface)
        old.delegate = nil
        old.audio?.volume = 0
        player = n.p
        surface = n.surface
        curUrl = n.url
        cur = n.size
        wantAid = n.aid; aidDone = false; sidDone = false
        seeking = false; note = "ready"
        applyVolume()
        leaving = (old, oldSurface)
        ev(String(format: "next: took over after %.1f s, off by %d ms", Date().timeIntervalSince(n.began), Int(gap * 1000)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.leave() }
        applyTracks()
        onLook()
        tell()
    }

    private func leave() {
        guard let l = leaving else { return }
        leaving = nil
        close(l.p, l.surface)
    }

    private func close(_ p: VLCMediaPlayer, _ v: UIView?) {
        p.delegate = nil
        clocks[ObjectIdentifier(p)] = nil
        p.stop()
        p.drawable = nil
        v?.removeFromSuperview()
    }

    private func nextDrop() {
        nextTimer?.invalidate(); nextTimer = nil
        guard let n = next else { return }
        next = nil
        if player != nil { Film.keepSound(2) }
        close(n.p, n.surface)
    }

    /// The new one could not wait beside the film: the plain way, with a short stop.
    private func nextFailed(_ why: String) {
        guard let p = player, next != nil else { return }
        nextBad += 1
        ev("next: " + why + ", the plain way")
        nextNow(position(p))
    }

    private func nextNow(_ at: Double) {
        guard let n = next else { return }
        let url = n.url, aid = n.aid
        nextDrop()
        open(url, aid, max(0, at), !wantPlay)
        tell()
    }

    /// Another sound track of what plays now.
    private func track(_ aid: Int) {
        guard let p = player, aid > 0 else { return }
        let ids = ((p.audioTrackIndexes as? [NSNumber]) ?? []).map { $0.int32Value }.filter { $0 >= 0 }
        if aid <= ids.count && p.currentAudioTrackIndex != ids[aid - 1] && canNext() { nextOpen(curUrl, aid); return }
        wantAid = aid; aidDone = false
        applyTracks()
    }

    // VLC switches the sound of the whole app off when one of its players stops. While two of them change places that would
    // silence the one that goes on, so for these few seconds such a request is answered "done" and nothing happens.
    private static var soundUntil = Date.distantPast
    private static let soundLock = NSLock()
    private static var hooked = false
    private static func keepSound(_ seconds: Double) {
        soundLock.lock(); soundUntil = max(soundUntil, Date().addingTimeInterval(seconds)); soundLock.unlock()
        if hooked { return }
        hooked = true
        let sel = NSSelectorFromString("setActive:withOptions:error:")
        guard let m = class_getInstanceMethod(AVAudioSession.self, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, ObjCBool, UInt, UnsafeMutableRawPointer?) -> ObjCBool
        let orig = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject, ObjCBool, UInt, UnsafeMutableRawPointer?) -> ObjCBool = { me, on, options, err in
            if !on.boolValue {
                soundLock.lock(); let keep = Date() < soundUntil; soundLock.unlock()
                if keep { return true }
            }
            return orig(me, sel, on, options, err)
        }
        method_setImplementation(m, imp_implementationWithBlock(block))
    }

    private func setPause(_ pause: Bool) {
        guard let p = player else { return }
        if wantPlay == pause { pauseSeq += 1 }
        wantPlay = !pause
        toldAt = Date(); healed = 0
        if pause { if p.state != .paused { p.pause() } } else { if !p.isPlaying { p.play() } }
    }

    // MARK: commands from the page

    func command(_ c: [Any]) {
        guard let p = player, let name = c.first as? String else { return }
        if name == "seek" {
            if c.count > 1, let t = (c[1] as? NSNumber)?.doubleValue, t >= 0 {
                seekSeq += 1
                if next != nil { nextNow(t); return } // a jump loads anew anyway: straight in the new size
                seeking = true
                clocks[ObjectIdentifier(p)] = Clock(ms: t * 1000, stamp: Date(), live: false)
                p.time = VLCTime(int: Int32(min(Double(Int32.max / 2), t * 1000)))
            }
            return
        }
        guard name == "set_property", c.count > 2, let prop = c[1] as? String else { return }
        let v = c[2]
        switch prop {
        case "pause": setPause((v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false))
        case "speed":
            if let s = (v as? NSNumber)?.doubleValue, s >= 0.25, s <= 4 { speed = Float(s); p.rate = speed }
        case "mute": muted = (v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false); applyVolume()
        case "volume":
            volume = max(0, min(300, (v as? NSNumber)?.doubleValue ?? 100)); applyVolume()
        case "aid":
            nextDropSameFilm((v as? NSNumber)?.intValue ?? 0)
        case "sid":
            wantSid = max(0, (v as? NSNumber)?.intValue ?? 0)
            wantSlang = c.count > 3 ? ((c[3] as? String) ?? "") : ""
            wantScount = c.count > 4 ? ((c[4] as? NSNumber)?.intValue ?? 0) : 0
            sidDone = false; applyTracks()
        case "brightness":
            // The page sends round((pct - 100) * 0.3), pct 60..160
            let d = (v as? NSNumber)?.doubleValue ?? 0
            let k = max(0.6, min(1.6, (100 + d / 0.3) / 100))
            DispatchQueue.main.async { self.brightness = CGFloat(k); self.onLook() }
        case "vsize", "vkbps", "vmax":
            // They come one after another: taken together a moment later.
            let n = max(0, (v as? NSNumber)?.intValue ?? 0)
            if prop == "vsize" { want.h = n } else if prop == "vkbps" { want.kbps = n } else { want.top = n }
            sizeWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.resize() }
            sizeWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: w)
        default: break
        }
    }

    /// Another size of the same stream was picked on the page.
    private func resize() {
        sizeWork = nil
        guard let p = player, want != (next?.size ?? cur) else { return }
        let url = next?.url ?? curUrl, aid = next?.aid ?? wantAid
        nextDrop()
        if url == curUrl && want == cur { track(aid); return }
        ev("page: size " + (want.h > 0 ? "\(want.h)p" : "auto"))
        if canNext() { nextOpen(url, aid) } else { open(url, aid, position(p), !wantPlay) }
        tell()
    }

    /// Another sound track while a new size is on its way: the new size is opened with that track.
    private func nextDropSameFilm(_ aid: Int) {
        if let n = next {
            if n.aid == aid { return }
            let url = n.url
            nextDrop()
            if url != curUrl || want != cur { if canNext() { nextOpen(url, aid) } else { open(url, aid, player.map { position($0) } ?? 0, !wantPlay) }; return }
        }
        track(aid)
    }

    /// 1.0 = as it is; below darkens, above brightens (drawn as layers over the picture).
    var brightness: CGFloat = 1

    private func applyVolume() {
        player?.audio?.volume = muted ? 0 : Int32(max(0, min(200, volume)))
    }

    private func applyTracks() {
        guard let p = player else { return }
        if !aidDone && wantAid > 0 {
            let ids = ((p.audioTrackIndexes as? [NSNumber]) ?? []).map { $0.int32Value }.filter { $0 >= 0 }
            if wantAid <= ids.count {
                let idx = ids[wantAid - 1]
                if p.currentAudioTrackIndex != idx { p.currentAudioTrackIndex = idx }
                aidDone = true
            }
        }
        if !sidDone {
            let ids = ((p.videoSubTitlesIndexes as? [NSNumber]) ?? []).map { $0.int32Value }.filter { $0 >= 0 }
            if wantSid <= 0 {
                if p.currentVideoSubTitleIndex != -1 { p.currentVideoSubTitleIndex = -1 }
                sidDone = true
            } else if !ids.isEmpty {
                let pick = (wantScount > 0 && ids.count == wantScount && wantSid <= ids.count) ? ids[wantSid - 1] : ids[0]
                if p.currentVideoSubTitleIndex != pick { p.currentVideoSubTitleIndex = pick }
                sidDone = true
            }
        }
    }

    // MARK: state to the page

    @objc private func tick() {
        guard let p = player else { return }
        let size = p.videoSize
        let pos = position(p)
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        if !seen {
            // The picture counts once the player stands at the place asked, not while it is still on its way there.
            if size.width > 0 && size.height > 0 && (isLive(p) || !wantPlay || Date().timeIntervalSince(opened) > 25) {
                seen = true; note = "ready"
                if speed != 1 { p.rate = speed }
                applyVolume()
                place(); onLook()
            } else if Date().timeIntervalSince(opened) > (size.width > 0 ? 45 : noPictureAt) {
                end(true, "no picture in \(Int(noPictureAt)) s, VLC: " + stateName(p) + " " + VLCLog.shared.tail().replacingOccurrences(of: "\"", with: "'"))
                return
            }
        }
        // VLC did not do what it was told (it was just loading, say): once more, a few times at most.
        if seen && healed < 3 && Date().timeIntervalSince(toldAt) > 2 && UIApplication.shared.applicationState == .active {
            if wantPlay && p.state == .paused { healed += 1; toldAt = Date(); ev("stood by itself, goes on"); p.play() }
            else if !wantPlay && p.isPlaying { healed += 1; toldAt = Date(); ev("went on by itself, paused"); p.pause() }
        }
        // A jump is over when the player tells its new place (standing still it tells none).
        if seeking, let c = clocks[ObjectIdentifier(p)], c.live || Date().timeIntervalSince(c.stamp) > (wantPlay ? 10 : 1.5) { seeking = false }
        applyTracks()
        tell()
        updateNowPlaying(pos, dur)
    }

    private func tell() {
        guard let p = player else { return }
        let pos = position(p)
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        let size = p.videoSize
        let at = Int(Date().timeIntervalSince1970 * 1000)
        let info = "\(note) · VLC in the app: \(stateName(p)) \(Int(Date().timeIntervalSince(opened)))s" + (VLCLog.shared.tail().isEmpty ? "" : " · log: " + VLCLog.shared.tail())
        let noteJs = (try? JSONSerialization.data(withJSONObject: [info])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let evJs = (try? JSONSerialization.data(withJSONObject: events)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let s = "window.__nvState&&window.__nvState({position:\(pos),at:\(at),paused:\(wantPlay ? "false" : "true"),speed:\(Double(speed)),duration:\(dur),pauseSeq:\(pauseSeq),seekSeq:\(seekSeq),seeking:\(seeking ? "true" : "false"),buffered:\(pos + 10),seen:\(seen ? "true" : "false"),width:\(Int(size.width)),height:\(Int(size.height)),frames:0,dropped:0,ev:\(evJs),note:\(noteJs)})"
        js(s)
    }

    // MARK: ending

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let from = aNotification.object as? VLCMediaPlayer else { return }
            if let n = self.next, n.p === from {
                if from.state == .error || from.state == .ended { self.nextFailed("VLC " + self.stateName(from)) }
                return
            }
            guard let p = self.player, p === from else { return }
            switch p.state {
            case .ended: self.end(false, "")
            case .error: self.end(true, "VLC error " + VLCLog.shared.tail().replacingOccurrences(of: "\"", with: "'"))
            default: break
            }
        }
    }

    /// The film is over, or the app cannot play it (then the page plays it its own way).
    private func end(_ failed: Bool, _ reason: String) {
        guard let p = player else { return }
        let pos = position(p)
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        let id = playId
        drop()
        let extra = failed ? ",failed:true,reason:\"\(reason)\"" : ""
        js("window.__nvDone&&window.__nvDone(\(id),{position:\(pos),duration:\(dur)\(extra)})")
    }

    /// The page ends the film itself, so it is not told.
    func stop() { drop() }

    func drop() {
        clear()
        view.isHidden = true
        UIApplication.shared.isIdleTimerDisabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        hideWork?.cancel()
    }

    /// Every player goes; the place on the screen stays.
    private func clear() {
        timer?.invalidate(); timer = nil
        nextDrop()
        leave()
        if let p = player { player = nil; close(p, surface) }
        surface = nil
        curUrl = ""
        seen = false
    }

    // MARK: place of the picture

    /// Where the picture is on the page ({x, y, w, h, iw} in the page's units), or nothing: not on the screen.
    func rect(_ json: String) {
        var ok = false
        if !json.isEmpty, let d = json.data(using: .utf8), let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            rx = (r["x"] as? NSNumber)?.doubleValue ?? 0
            ry = (r["y"] as? NSNumber)?.doubleValue ?? 0
            rw = (r["w"] as? NSNumber)?.doubleValue ?? 0
            rh = (r["h"] as? NSNumber)?.doubleValue ?? 0
            pageW = (r["iw"] as? NSNumber)?.doubleValue ?? 0
            ok = rw >= 8 && rh >= 8
        }
        if !ok && placed && player != nil { hideLater(true); return } // the page restarts its film: the place usually comes back at once
        hideLater(false)
        placed = ok
        place()
        onLook()
    }

    private func hideLater(_ on: Bool) {
        hideWork?.cancel()
        if on {
            let w = DispatchWorkItem { [weak self] in self?.placed = false; self?.place(); self?.onLook() }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
        }
    }

    func place() {
        guard player != nil else { view.isHidden = true; return }
        guard placed else { view.alpha = 0.01; return } // a hidden view would keep VLC from making its picture
        let w = webWidth()
        let k = pageW > 0 && w > 0 ? CGFloat(w) / CGFloat(pageW) : 1
        view.frame = CGRect(x: CGFloat(rx) * k, y: CGFloat(ry) * k, width: CGFloat(rw) * k, height: CGFloat(rh) * k)
        view.isHidden = false
        view.alpha = 1
    }

    var shown: Bool { player != nil && !view.isHidden && view.alpha > 0.5 }

    func stateName(_ p: VLCMediaPlayer) -> String {
        switch p.state {
        case .stopped: return "stopped"
        case .opening: return "opening"
        case .buffering: return "buffering"
        case .ended: return "ended"
        case .error: return "error"
        case .playing: return "playing"
        case .paused: return "paused"
        default: return "other"
        }
    }

    // MARK: lock screen, headphones

    private func setupRemote() {
        if remoteSet { return }
        remoteSet = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.setPause(false); self?.tell(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.setPause(true); self?.tell(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let s = self else { return .commandFailed }
            s.setPause(s.wantPlay); s.tell(); return .success
        }
        c.skipForwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.preferredIntervals = [15]
        c.skipForwardCommand.addTarget { [weak self] _ in self?.jump(15); return .success }
        c.skipBackwardCommand.addTarget { [weak self] _ in self?.jump(-15); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.command(["seek", e.positionTime]) }
            return .success
        }
    }

    private func jump(_ d: Double) {
        guard let p = player else { return }
        command(["seek", max(0, position(p) + d)])
    }

    private func updateNowPlaying(_ pos: Double, _ dur: Double) {
        var i: [String: Any] = [MPMediaItemPropertyTitle: title.isEmpty ? "NextView" : title,
                                MPNowPlayingInfoPropertyElapsedPlaybackTime: pos,
                                MPNowPlayingInfoPropertyPlaybackRate: wantPlay ? 1.0 : 0.0]
        if dur > 0 { i[MPMediaItemPropertyPlaybackDuration] = dur }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = i
    }
}
