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

    /// Where a player stands. VLC repeats an old time and then steps on (by up to a second in a list of pieces): only the
    /// moment of a step is exact. `steps` = what the last steps say (time told minus time of day); the middle one counts.
    private struct Clock {
        var ms: Double, stamp: Date, live: Bool, rate = 1.0
        var last = 0.0, steps: [Double] = []
    }
    private var clocks: [ObjectIdentifier: Clock] = [:]

    /// Another size or sound track being brought in beside the film that plays.
    private final class Next {
        let p: VLCMediaPlayer, surface: UIView, url: String, aid: Int, size: FilmSize
        var target: Double            // the second it was asked to wait at
        var place: Double?            // the second where it really waits (the beginning of a piece)
        var walk = false              // the film stands: the new one goes silently to the same picture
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
    private var small: Small? // the small window: loading, or playing the film instead of VLC
    private var smallOn: Bool { small?.on ?? false }
    private var nextTimer: Timer?
    private var nextBad = 0
    private var leaving: (p: VLCMediaPlayer, surface: UIView)?
    private var speed: Float = 1
    private var asked = FilmSize(), pageAuto = false // the page's size (on Auto: the highest one) and whether it stands on Auto
    private var level: FilmSize?                     // on Auto: the size the app has taken for this connection
    private var changedAt = Date(), downAt = Date.distantPast, reopened: [Date] = [], asleepAt: Date?, ticks = 0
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
        let c = NotificationCenter.default
        c.addObserver(self, selector: #selector(asleep), name: UIApplication.didEnterBackgroundNotification, object: nil)
        c.addObserver(self, selector: #selector(awake), name: UIApplication.didBecomeActiveNotification, object: nil)
        VLCLibrary.shared().loggers = [VLCLog.shared]
        view.backgroundColor = .black
        view.isHidden = true
        view.clipsToBounds = true
    }

    var active: Bool { player != nil }

    /// For the self-test on the build machine: what VLC itself says.
    func debug() -> String {
        guard let p = player else { return "no player" }
        let a = p.audioTrackNames.map { "\($0)" }.joined(separator: ",")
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
        asked = FilmSize(h: max(0, (o["vsize"] as? NSNumber)?.intValue ?? 0), kbps: max(0, (o["vkbps"] as? NSNumber)?.intValue ?? 0), top: max(0, (o["vmax"] as? NSNumber)?.intValue ?? 0))
        if url != curUrl { level = nil }
        want = wish()
        sizeWork?.cancel(); sizeWork = nil
        sidDone = false
        hideLater(false)
        nextDrop()
        guard let p = player else {
            pauseSeq = 0; seekSeq = 0; nextBad = 0; speed = 1; events = []; reopened = []; asleepAt = nil
            open(url, aid, start, paused)
            return
        }
        if small != nil && !smallOn { smallDrop() }
        // The page tells the place by its own clock; near enough means "go on from here".
        let now = position(p)
        let here = abs(start - now) < 4
        if wantPlay == paused { if smallOn { setPause(paused) } else { wantPlay = !paused; rebase(p); if paused { p.pause() } else { p.play() } } }
        if here && url == curUrl && want == cur { track(aid); applyTracks(); tell(); return }
        if here && canNext() { nextOpen(url, aid) } else { open(url, aid, here ? now : start, paused) }
        tell()
    }

    private func isList(_ url: String) -> Bool { let l = url.lowercased(); return l.contains(".m3u8") || l.contains("/hls/") }

    private func make(_ u: URL, _ surface: UIView, start: Double, aid: Int, waiting: Bool) -> VLCMediaPlayer {
        let p = VLCMediaPlayer()
        p.delegate = self
        p.drawable = surface
        let m = VLCMedia(url: u)
        var opts: [String: Any] = ["network-caching": 3000, "http-reconnect": true]
        if !userAgent.isEmpty { opts["http-user-agent"] = userAgent }
        if start > 1 || (waiting && start > 0) { opts["start-time"] = start }
        if aid > 0 { opts["audio-track"] = aid - 1 } // 0 for a list: it holds only the asked track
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
        wantAid = aid; aidDone = isList(url); sidDone = false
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
        // On Auto the first size is the one the connection carried a moment ago.
        let budget = auto && level == nil ? Int((AuthProxy.shared.speed() ?? 0) / 1.4) : 0
        changedAt = Date()
        let u = address(url).map { AuthProxy.shared.wrap($0, size: want, aid: isList(url) ? aid : 0, budget: budget) }
        let p = make(u ?? URL(string: "about:blank")!, v, start: start, aid: isList(url) ? 0 : aid, waiting: paused)
        player = p
        surface = v
        if u == nil { end(true, "bad address"); return }
        view.isHidden = false
        view.alpha = placed ? 1 : 0.01
        p.play()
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
        if let s = small, s.on, p === player { return s.pos }
        guard let c = clocks[ObjectIdentifier(p)] else { return Double(max(0, p.time.intValue)) / 1000 }
        guard c.live && p.isPlaying else { return max(0, c.ms / 1000) }
        let now = Date(), since = now.timeIntervalSince(c.stamp) * 1000 * c.rate
        guard !c.steps.isEmpty else { return max(0, (c.ms + min(1300, since)) / 1000) }
        let ms = c.steps.sorted()[c.steps.count / 2] + now.timeIntervalSince1970 * 1000 * c.rate
        return max(0, min(ms, c.last + 1600) / 1000) // it stands (nothing comes): not counted on for long
    }

    /// Before a change of speed, a pause or a start: counted anew from here.
    private func rebase(_ p: VLCMediaPlayer, rate: Double? = nil) {
        let id = ObjectIdentifier(p)
        guard var c = clocks[id] else { return }
        c.ms = position(p) * 1000; c.stamp = Date(); c.steps = [] // `last` stays: VLC may repeat it, that is no step
        if let r = rate { c.rate = r }
        clocks[id] = c
    }

    private func setRate(_ p: VLCMediaPlayer, _ r: Float) { rebase(p, rate: Double(r)); p.rate = r }

    private func isLive(_ p: VLCMediaPlayer) -> Bool { clocks[ObjectIdentifier(p)]?.live ?? false }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        guard let p = aNotification.object as? VLCMediaPlayer else { return }
        let ms = Double(p.time.intValue), now = Date()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, var c = self.clocks[ObjectIdentifier(p)] else { return }
            if self.smallOn { return }
            // Right after opening or a jump VLC may still tell an old place or 0: not believed for a moment.
            if !c.live && abs(ms - c.ms) > 15000 && now.timeIntervalSince(c.stamp) < 25 { return }
            if !c.live && ms <= 0 && c.ms > 2000 { return }
            if !c.live {
                c.ms = ms; c.last = ms; c.stamp = now; c.live = true; c.steps = []
            } else if abs(ms - c.last) > 150 {
                let step = ms - now.timeIntervalSince1970 * 1000 * c.rate
                if let l = c.steps.last, abs(step - l) > 3000 { c.steps = [] }
                c.steps.append(step)
                if c.steps.count > 3 { c.steps.removeFirst() }
                c.ms = ms; c.last = ms; c.stamp = now
            } else { return }
            self.clocks[ObjectIdentifier(p)] = c
        }
    }

    // MARK: the next size or sound track, brought in beside the film

    private func ev(_ what: String) {
        let f = DateFormatter(); f.dateFormat = "mm:ss.S"
        events.append(f.string(from: Date()) + " " + what + (player.map { String(format: " @%.1f", position($0)) } ?? ""))
        if events.count > 10 { events.removeFirst() }
    }

    private func canNext() -> Bool {
        guard let p = player, seen, small == nil, nextBad < 2, leaving == nil, shown, UIApplication.shared.applicationState == .active else { return false }
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        return dur <= 0 || dur - position(p) > 15
    }

    private func nextOpen(_ url: String, _ aid: Int) {
        guard let p = player, let a = address(url) else { return }
        let lead = !wantPlay ? 0 : 5.0
        nextStart(a, url, aid, spot(p, url, lead), lead, misses: 0)
        ev("next: opening beside the film")
    }

    /// A place for the new one, `lead` seconds ahead. A list starts only where a piece begins, so such a place is taken.
    private func spot(_ p: VLCMediaPlayer, _ url: String, _ lead: Double) -> Double {
        let at = position(p) + lead * Double(speed)
        if lead > 0 && isList(url), let b = AuthProxy.shared.pieces(of: p.media?.url ?? URL(fileURLWithPath: "/")).first(where: { $0 >= at }), b - at < 15 { return b + 0.2 }
        return at
    }

    private func nextStart(_ a: URL, _ url: String, _ aid: Int, _ target: Double, _ lead: Double, misses: Int) {
        let v = newSurface()
        view.insertSubview(v, at: 0) // under the picture that is shown
        let q = make(AuthProxy.shared.wrap(a, size: want, aid: isList(url) ? aid : 0), v, start: target, aid: isList(url) ? 0 : aid, waiting: true)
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
        if now.timeIntervalSince(n.began) > (n.runs ? 60 : 35) { nextFailed("not ready in time"); return }
        if n.pictureAt == nil {
            if n.p.videoSize.width > 0 { n.pictureAt = now }
            return
        }
        let ready = now.timeIntervalSince(n.pictureAt!) > 2
        let pos = position(p)
        if !n.runs && !n.walk {
            guard ready else { return }
            if n.place == nil {
                // A list was opened at the beginning of the piece that holds the asked second.
                let at = isList(n.url) ? AuthProxy.shared.pieces(of: n.p.media?.url ?? URL(fileURLWithPath: "/")).last { $0 <= n.target } ?? n.target : n.target
                n.place = at
                clocks[ObjectIdentifier(n.p)] = Clock(ms: at * 1000, stamp: now, live: false, rate: Double(speed))
            }
            let gap = n.place! - pos
            if !wantPlay {
                // The film stands: the new one takes over at the same picture; from earlier it goes there silently first.
                if abs(gap) < 0.15 { cross(n, gap); return }
                if gap > 0 || gap < -16 { again(n, lead: 0); return }
                n.walk = true
                Sound.keep(8)
                n.p.audio?.volume = 0
                n.p.play()
                setRate(n.p, 2)
                n.look = now.addingTimeInterval(20)
                return
            }
            if gap < -8 { again(n, lead: min(16, n.lead + 6)); return } // the film has gone far past (a little is made up by speed)
            if gap > 0.1 * Double(speed) { return }                      // the film comes nearer
            Sound.keep(6)
            n.p.audio?.volume = 0
            n.p.play()
            setRate(n.p, speed)
            n.runs = true
            n.look = now.addingTimeInterval(2.6) // the place is known only after it has run for a moment
            return
        }
        n.p.audio?.volume = 0
        if n.walk {
            if wantPlay { // the film was started meanwhile: they go on together
                n.walk = false; n.runs = true; n.fixing = false
                n.p.play(); setRate(n.p, speed)
                n.look = now.addingTimeInterval(2.6)
                return
            }
            let there = isLive(n.p) && position(n.p) >= pos - 0.05
            if there && !n.fixing { n.fixing = true; rebase(n.p); n.p.pause(); n.look = now.addingTimeInterval(0.4); return }
            if n.fixing { if now >= n.look { setRate(n.p, speed); cross(n, position(n.p) - pos) }; return }
            if now > n.look { nextFailed("does not reach the place") }
            return
        }
        if !wantPlay { again(n, lead: 0); return }
        if now < n.look { return }
        if n.fixing { n.fixing = false; setRate(n.p, speed); n.look = now.addingTimeInterval(2.4); return }
        guard isLive(n.p), isLive(p) else {
            if now.timeIntervalSince(n.look) > 6 { nextFailed("tells no time") }
            return
        }
        let gap = position(n.p) - pos // over 0: the new one is ahead
        // The time told is exact to about 0.2 s; two that started together are closer than that.
        if abs(gap) <= (n.rounds == 0 ? 0.25 : 0.15) || (n.rounds >= 2 && abs(gap) <= 0.3) { cross(n, gap); return }
        if abs(gap) > 9 || n.rounds >= 6 { nextFailed(String(format: "does not keep up, off by %.1f s", gap)); return }
        // Nobody hears or sees it yet: the difference is closed by its speed.
        n.rounds += 1
        let k = min(gap > 0 ? 0.5 : 1, max(0.08, abs(gap) / 1.5))
        setRate(n.p, speed * Float(gap > 0 ? 1 - k : 1 + k))
        n.fixing = true
        n.look = now.addingTimeInterval(abs(gap) / k / Double(speed))
        Sound.keep(8)
    }

    /// The new one is loaded again, at a place that suits.
    private func again(_ n: Next, lead: Double) {
        guard let p = player, let a = address(n.url) else { return }
        if n.misses >= 3 { nextFailed("too slow for two at a time"); return }
        let url = n.url, aid = n.aid, misses = n.misses + 1
        nextDrop()
        nextStart(a, url, aid, spot(p, url, lead), lead, misses: misses)
    }

    /// They change places: the picture and the sound at the same moment.
    private func cross(_ n: Next, _ gap: Double) {
        guard let old = player, let oldSurface = surface else { return }
        nextTimer?.invalidate(); nextTimer = nil
        next = nil
        Sound.keep(4)
        view.bringSubviewToFront(n.surface)
        old.delegate = nil
        old.audio?.volume = 0
        player = n.p
        surface = n.surface
        curUrl = n.url
        cur = n.size
        wantAid = n.aid; aidDone = isList(n.url); sidDone = false
        seeking = false; note = "ready"
        applyVolume()
        leaving = (old, oldSurface)
        changedAt = Date()
        AuthProxy.shared.forgetSpeed() // two were loading: what was measured was half of it
        ev(String(format: "next: took over after %.1f s, off by %d ms", Date().timeIntervalSince(n.began), Int(gap * 1000)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.leave() }
        applyTracks()
        onLook()
        tell()
    }

    // MARK: the small window

    /// The page's button. `on` false: back into the page.
    func smallWindow(_ on: Bool) {
        guard let p = player, let a = address(curUrl) else { smallTold(false, "no film"); return }
        if let s = small { if s.on { s.window(on) }; return }
        guard on else { return }
        guard seen, isList(curUrl), next == nil else { smallTold(false, "only for a film the server has prepared"); return }
        let s = Small(AuthProxy.shared.wrap(a, size: cur, aid: wantAid))
        small = s
        s.speed = speed
        s.surface.frame = view.bounds
        s.surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(s.surface, at: 0) // under VLC's picture until they change places
        s.onFail = { [weak self, weak s] why in
            guard let self = self, let s = s, self.small === s else { return }
            self.ev("small window: " + why)
            self.smallTold(false, why)
            if s.on { let at = s.pos; self.open(self.curUrl, self.wantAid, at, !self.wantPlay); self.tell() } else { self.smallDrop() }
        }
        s.onReady = { [weak self, weak s] in if let s = s { self?.smallCross(s) } }
        s.onEnd = { [weak self] in self?.end(false, "") }
        s.onWindow = { [weak self, weak s] open, back in
            guard let self = self, let s = s, self.small === s else { return }
            self.smallTold(open, "")
            if !open && !back { self.setPause(true) } // closed with its cross: the film stands
            self.tell()
        }
        s.wait(at: position(p) + (wantPlay ? 3 * Double(speed) : 0))
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak s] in
            guard let self = self, let s = s, self.small === s, !s.on else { return }
            s.onFail("not ready in 15 s")
        }
    }

    /// The new player stands at its second: when the film comes there, they change places.
    private func smallCross(_ s: Small) {
        guard small === s, !s.on, let p = player else { return }
        let gap = s.target - position(p)
        if wantPlay && gap < -0.5 { // loading took longer
            s.seek(position(p) + 2 * Double(speed)) { [weak self, weak s] in if let s = s { self?.smallCross(s) } }
            return
        }
        if (wantPlay && gap > 0.06) || !s.possible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self, weak s] in if let s = s { self?.smallCross(s) } }
            return
        }
        Sound.keep(8)
        s.take(play: wantPlay)
        toldAt = Date()
        applyVolume()
        p.pause()
        surface?.isHidden = true
        ev("small window: iOS player took over")
        s.window(true)
        tell()
    }

    private func smallDrop() { small?.drop(); small = nil }

    private func smallTold(_ on: Bool, _ why: String) {
        js("window.__nvPip&&window.__nvPip(\(on ? "true" : "false"),\(why.isEmpty ? "false" : "true"))")
    }

    private func leave() {
        guard let l = leaving else { return }
        leaving = nil
        close(l.p, l.surface)
    }

    private func close(_ p: VLCMediaPlayer, _ v: UIView?) {
        p.delegate = nil
        clocks[ObjectIdentifier(p)] = nil
        let u = p.media?.url
        p.stop()
        AuthProxy.shared.forget(u)
        p.drawable = nil
        v?.removeFromSuperview()
    }

    private func nextDrop() {
        nextTimer?.invalidate(); nextTimer = nil
        guard let n = next else { return }
        next = nil
        if player != nil { Sound.keep(2) }
        close(n.p, n.surface)
    }

    /// The new one could not wait beside the film: the plain way, with a short stop.
    private func nextFailed(_ why: String) {
        guard let p = player, let n = next else { return }
        // It runs, only not exactly beside: a small jump is better than a black picture.
        if n.runs && wantPlay && isLive(n.p) && n.p.isPlaying && abs(position(n.p) - position(p)) < 12 { ev("next: " + why); cross(n, position(n.p) - position(p)); return }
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
        if isList(curUrl) { // the list the player has holds one sound track only
            if aid == wantAid { return }
            ev("page: sound \(aid)")
            if canNext() { nextOpen(curUrl, aid) } else { open(curUrl, aid, position(p), !wantPlay) }
            return
        }
        let ids = ((p.audioTrackIndexes as? [NSNumber]) ?? []).map { $0.int32Value }.filter { $0 >= 0 }
        if aid <= ids.count && p.currentAudioTrackIndex != ids[aid - 1] && canNext() { nextOpen(curUrl, aid); return }
        wantAid = aid; aidDone = false
        applyTracks()
    }

    private func setPause(_ pause: Bool) {
        guard let p = player else { return }
        if wantPlay == pause { pauseSeq += 1 }
        wantPlay = !pause
        toldAt = Date(); healed = 0
        if let s = small, s.on { if pause { s.stand() } else { s.go() }; return }
        rebase(p)
        if pause { if p.state != .paused { p.pause() } } else { if !p.isPlaying { p.play() } }
    }

    // MARK: commands from the page

    func command(_ c: [Any]) {
        guard let p = player, let name = c.first as? String else { return }
        if name == "seek" {
            if c.count > 1, let t = (c[1] as? NSNumber)?.doubleValue, t >= 0 {
                seekSeq += 1
                if let s = small {
                    if s.on { seeking = true; s.seek(t) { [weak self] in self?.seeking = false; self?.tell() }; return }
                    smallDrop(); smallTold(false, "the film was moved")
                }
                if next != nil { nextNow(t); return } // a jump loads anew anyway: straight in the new size
                seeking = true
                if let u = p.media?.url { AuthProxy.shared.moved(u) }
                clocks[ObjectIdentifier(p)] = Clock(ms: t * 1000, stamp: Date(), live: false, rate: Double(speed))
                p.time = VLCTime(int: Int32(min(Double(Int32.max / 2), t * 1000)))
            }
            return
        }
        guard name == "set_property", c.count > 2, let prop = c[1] as? String else { return }
        let v = c[2]
        switch prop {
        case "pause": setPause((v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false))
        case "speed":
            if let s = (v as? NSNumber)?.doubleValue, s >= 0.25, s <= 4 { speed = Float(s); if let w = small { w.speed = speed; if w.on { if wantPlay { w.go() }; return } }; setRate(p, speed) }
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
            if prop == "vsize" { asked.h = n } else if prop == "vkbps" { asked.kbps = n } else { asked.top = n }
            sizeWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.resize() }
            sizeWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: w)
        default: break
        }
    }

    // MARK: Auto

    /// The page stands on Auto: in a room it asks for no size at all, in the library the app is told (Shims.page).
    private var auto: Bool { pageAuto || (asked.h == 0 && isList(curUrl)) }

    func setAuto(_ on: Bool) {
        if pageAuto == on { return }
        pageAuto = on
        if !on { level = nil }
        if player != nil { resize() }
    }

    private func wish() -> FilmSize {
        if auto, let l = level, asked.h == 0 || l.h <= asked.h { return l }
        return asked
    }

    /// Once a second: is the size right for this connection? Down before the film has to stop, up only with much to spare.
    private func autoStep(_ p: VLCMediaPlayer, _ stands: Double) {
        guard auto, isList(curUrl), UIApplication.shared.applicationState == .active, seen, wantPlay, small == nil, next == nil, leaving == nil, !seeking, let u = p.media?.url,
              let ladder = AuthProxy.shared.ladder(of: u), ladder.all.count > 1 else { return }
        if level == nil { level = FilmSize(h: ladder.chosen.h, kbps: ladder.chosen.kbps, top: 0); want = wish(); cur = want }
        let now = ladder.chosen, top = asked.h > 0 ? asked.h : asked.top
        let may = ladder.all.filter { top <= 0 || $0.h <= top + 8 }
        // A size that is smaller and yet heavier than another one is of no use here.
        let useful = may.filter { a in !may.contains { $0 != a && $0.h >= a.h && $0.kbps <= a.kbps } }.sorted { $0.kbps < $1.kbps }
        let since = Date().timeIntervalSince(changedAt), fast = AuthProxy.shared.speed()
        let ahead = (AuthProxy.shared.have(of: u) ?? 0) - position(p)
        let need = Double(now.kbps)
        var to: AuthProxy.Level?
        let slow = fast.map { $0 < need * 1.15 && ahead < 14 } ?? (stands > 5)
        if since > 6 && slow {
            let less = useful.filter { $0.kbps < now.kbps }
            to = less.last { Double($0.kbps) * 1.4 <= (fast ?? need * 0.5) } ?? less.first
            if to != nil { downAt = Date() }
        } else if let f = fast, stands < 1, since > 20, Date().timeIntervalSince(downAt) > 40, ahead > 8, nextBad < 2 {
            to = useful.last { $0.h > now.h && Double($0.kbps) * 1.7 <= f }
        }
        guard let t = to else { return }
        ev(String(format: "auto: %.1f Mbit/s, %.0f s ahead: %dp to %dp", (fast ?? 0) / 1000, ahead, now.h, t.h))
        level = FilmSize(h: t.h, kbps: t.kbps, top: 0)
        want = wish()
        changedAt = Date()
        if canNext() && ahead > 5 { nextOpen(curUrl, wantAid) } else { open(curUrl, wantAid, position(p), false) }
    }

    /// The film does not even begin because the size is too heavy for the connection: straight to one it carries.
    private func lighter(_ p: VLCMediaPlayer) -> Bool {
        guard auto, isList(curUrl), let u = p.media?.url, let ladder = AuthProxy.shared.ladder(of: u), let f = AuthProxy.shared.speed(),
              f < Double(ladder.chosen.kbps) * 1.15 else { return false }
        let less = ladder.all.filter { $0.kbps < ladder.chosen.kbps && $0.h <= ladder.chosen.h }.sorted { $0.kbps < $1.kbps }
        guard let t = less.last(where: { Double($0.kbps) * 1.4 <= f }) ?? less.first else { return false }
        ev(String(format: "auto: %.1f Mbit/s, too slow to begin: %dp to %dp", f / 1000, ladder.chosen.h, t.h))
        level = FilmSize(h: t.h, kbps: t.kbps, top: 0)
        want = wish(); downAt = Date()
        open(curUrl, wantAid, position(p), !wantPlay)
        return true
    }

    /// How long the film has been standing although it should run.
    private func stands(_ p: VLCMediaPlayer) -> Double {
        guard seen, wantPlay, !seeking, !smallOn, let c = clocks[ObjectIdentifier(p)] else { return 0 }
        return max(0, min(Date().timeIntervalSince(c.stamp), Date().timeIntervalSince(toldAt), Date().timeIntervalSince(changedAt)) - 1.8)
    }

    /// VLC sometimes hangs for good (after a sleep of the app, a broken connection): then the film is opened anew at its place.
    private func rescue(_ p: VLCMediaPlayer, _ stands: Double) -> Bool {
        guard stands > 6, next == nil, UIApplication.shared.applicationState == .active else { return false }
        if stands < 22 && AuthProxy.shared.moving() { return false } // the connection is slow, but pieces are coming
        reopened = reopened.filter { Date().timeIntervalSince($0) < 120 }
        if reopened.count >= 4 { return false }
        reopened.append(Date())
        ev(String(format: "stands for %.0f s, opened again", stands))
        open(curUrl, wantAid, position(p), false)
        return true
    }

    // MARK: the app goes to sleep and comes back

    @objc private func asleep() {
        guard player != nil, !smallOn else { return }
        asleepAt = Date()
        nextDrop()
    }

    /// iOS takes the picture's decoder (and often the connections) from an app that is not seen: the film is opened anew.
    @objc private func awake() {
        guard let t = asleepAt else { return }
        asleepAt = nil
        guard let p = player, !smallOn else { return }
        let away = Date().timeIntervalSince(t), at = position(p)
        guard away > 1.5 || want != cur else { return }
        if away > 15 { AuthProxy.shared.restart() }
        AuthProxy.shared.forgetSpeed()
        ev(String(format: "back after %.0f s, opened again", away))
        open(curUrl, wantAid, at, !wantPlay)
        tell()
    }

    /// Another size of the same stream was picked on the page.
    private func resize() {
        sizeWork = nil
        want = wish()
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
        if let s = small { s.av.isMuted = muted; s.av.volume = Float(max(0, min(100, volume)) / 100) }
        if smallOn { player?.audio?.volume = 0; return }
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
                if speed != 1 { setRate(p, speed) }
                applyVolume()
                place(); onLook()
            } else if Date().timeIntervalSince(opened) > 5 && reopened.count < 4 && AuthProxy.shared.deaf(p.media?.url) {
                reopened.append(Date())
                ev("the app's own server is silent: started anew")
                AuthProxy.shared.restart()
                open(curUrl, wantAid, pos, !wantPlay)
                tell(); return
            } else if Date().timeIntervalSince(opened) > 9 && lighter(p) { tell(); return
            } else if Date().timeIntervalSince(opened) > (size.width > 0 ? 45 : AuthProxy.shared.moving() ? 60 : noPictureAt) {
                end(true, "no picture in \(Int(noPictureAt)) s, VLC: " + stateName(p) + " " + VLCLog.shared.tail().replacingOccurrences(of: "\"", with: "'"))
                return
            }
        }
        // VLC did not do what it was told (it was just loading, say): once more, a few times at most.
        if let s = small, s.on { // the window has a pause button of its own
            if Date().timeIntervalSince(toldAt) > 1 && !seeking && (s.av.timeControlStatus == .paused) == wantPlay { pauseSeq += 1; wantPlay.toggle(); toldAt = Date() }
        } else if seen && healed < 3 && Date().timeIntervalSince(toldAt) > 2 && UIApplication.shared.applicationState == .active {
            if wantPlay && p.state == .paused { healed += 1; toldAt = Date(); ev("stood by itself, goes on"); p.play() }
            else if !wantPlay && p.isPlaying { healed += 1; toldAt = Date(); ev("went on by itself, paused"); p.pause() }
        }
        // A jump is over when the player tells its new place (standing still it tells none).
        if !smallOn, seeking, let c = clocks[ObjectIdentifier(p)], c.live || Date().timeIntervalSince(c.stamp) > (wantPlay ? 10 : 1.5) { seeking = false }
        applyTracks()
        let still = stands(p)
        if rescue(p, still) { tell(); return }
        ticks += 1
        if ticks % 4 == 0 { autoStep(p, still) }
        tell()
        updateNowPlaying(pos, dur)
    }

    /// Pictures shown and lost since the film was opened (each new player counts from 0 again).
    private var frames = (shown: 0, lost: 0, p: 0, l: 0, id: ObjectIdentifier?.none)
    private func count(_ p: VLCMediaPlayer) {
        guard let m = p.media else { return }
        let id = ObjectIdentifier(p), s = m.numberOfDisplayedPictures, l = m.numberOfLostPictures
        if frames.id != id { frames.id = id; frames.p = player === p && frames.shown == 0 ? 0 : s; frames.l = l }
        frames.shown += max(0, s - frames.p); frames.p = s
        frames.lost += max(0, l - frames.l); frames.l = l
    }

    private func tell() {
        guard let p = player else { return }
        count(p)
        let pos = position(p)
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        let size = p.videoSize
        let at = Int(Date().timeIntervalSince1970 * 1000)
        let waits = seeking || stands(p) > 0.7 // the page shows its wheel and holds its clock
        let have = p.media?.url.flatMap { AuthProxy.shared.have(of: $0) } ?? pos + 10
        let net = AuthProxy.shared.speed().map { String(format: " · %.1f Mbit/s, %.0f s ahead", $0 / 1000, max(0, have - pos)) } ?? ""
        let info = "\(note) · \(smallOn ? "iOS player" : "VLC") in the app: \(stateName(p)) \(Int(Date().timeIntervalSince(opened)))s" + net + AuthProxy.shared.status() + " · app \(appVersion)" + (VLCLog.shared.tail().isEmpty ? "" : " · log: " + VLCLog.shared.tail())
        let noteJs = (try? JSONSerialization.data(withJSONObject: [info])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let evJs = (try? JSONSerialization.data(withJSONObject: events)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let s = "window.__nvState&&window.__nvState({position:\(pos),at:\(at),paused:\(wantPlay ? "false" : "true"),speed:\(Double(speed)),duration:\(dur),pauseSeq:\(pauseSeq),seekSeq:\(seekSeq),seeking:\(waits ? "true" : "false"),buffered:\(max(pos, have)),seen:\(seen ? "true" : "false"),width:\(Int(size.width)),height:\(Int(size.height)),frames:\(frames.shown),dropped:\(frames.lost),ev:\(evJs),note:\(noteJs)})"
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
        if small != nil { smallDrop(); smallTold(false, "") }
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
