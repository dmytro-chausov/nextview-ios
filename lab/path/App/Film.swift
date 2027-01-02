import UIKit
import MediaPlayer
import AVFoundation

/// The player of the app: the film is drawn by iOS' own player or by mpv in a layer UNDER the transparent page, and the page's own player
/// bar controls it (play / command / state), exactly as in the Android app (Film.java).
final class Film: NSObject {
    let view = UIView()
    /// Runs JavaScript in the page.
    var js: (String) -> Void = { _ in }
    /// Called when the picture should be (re)placed or hidden, brightness changed, etc.
    var onLook: () -> Void = {}
    var webWidth: () -> CGFloat = { 0 }
    var hostBounds: () -> CGRect = { .zero }
    var inRoom: () -> Bool = { false } // (watched together: the film is not paused for the others)
    var userAgent = ""

    private var player: Engine?
    private var surface: UIView? // the running player's own picture inside `view`

    /// Another size or sound track being brought in beside the film that plays.
    private final class Next {
        let p: Engine, surface: UIView, url: String, aid: Int, size: FilmSize
        var target: Double            // the second it was asked to wait at
        var lead: Double
        let began = Date()
        var pictureAt: Date?          // its picture is known since
        var runs = false
        var look = Date()             // not measured before this moment
        var fixing = false
        var rounds = 0, misses = 0
        var small = false             // the film on its way into the small window, in iOS' own player
        init(p: Engine, surface: UIView, url: String, aid: Int, size: FilmSize, target: Double, lead: Double) {
            self.p = p; self.surface = surface; self.url = url; self.aid = aid; self.size = size; self.target = target; self.lead = lead
        }
    }
    private var next: Next?
    private var refused = Set<String>() // lists that iOS' own player would not play: they go to mpv
    private var steer = false           // on Auto: iOS' player could not keep up by itself, so the app picks the size
    private var aheads: [Double] = []   // the seconds loaded ahead, once a second
    private var outside = 0
    private var windowOpen: Bool { (player as? Apple)?.windowOpen ?? false }
    private var nextTimer: Timer?
    private var nextBad = 0
    private var leaving: (p: Engine, surface: UIView)?
    private var speed: Float = 1
    private var asked = FilmSize(), pageAuto = false // the page's size (on Auto: the highest one) and whether it stands on Auto
    private var level: FilmSize?                     // on Auto: the size the app has taken for this connection
    private var changedAt = Date(), downAt = Date.distantPast, reopened: [Date] = [], asleepAt: Date?, leftAt: Date?, ticks = 0, facts = "", tickedAt = Date(), slept = false, interrupted = false, resumeAfter = false, resumeBack = false
    private var want = FilmSize(), cur = FilmSize() // the size asked by the page, the size that plays
    private var sizeWork: DispatchWorkItem?
    private var toldAt = Date() // the last word about pause / play, and how often it had to be said again
    private var events: [String] = []
    private var timer: Timer?
    private var curUrl = "", title = ""
    private var playId = 0
    private var wantPlay = true, pauseSeq = 0, seekSeq = 0
    private var seen = false, seeking = false
    private var wantAid = 0, wantSid = 0
    private var volume = 100.0, muted = false
    private var opened = Date()
    private var noPictureAt = 20.0
    private var rx = 0.0, ry = 0.0, rw = 0.0, rh = 0.0, pageW = 0.0, placed = false
    private var hideWork: DispatchWorkItem?
    private var note = "opening"
    private var remoteSet = false
    // AirPlay to a TV: the film goes there by a signed address, in iOS' own player.
    private var fileId = 0, tvRoute = false, tvBad = false, tvPlain = false, tvBare = false, tvNo = 0, tvAlone: Date?
    private var tvOneSound = false // this film's list for a TV holds one sound track only
    /// The TV has shown the film since AirPlay came on: only then is anything more tried there than the plainest way.
    private var tvGood = false, tvGoodAt: Date?
    private var tvSub = (n: 0, of: 0, shift: 0.0)     // the subtitle the page shows: its place in the list, how many, moved by seconds
    private struct TvAsk: Equatable { var url = "", aid = 0, h = 0, kbps = 0, top = 0, subs = false, of = 0, shift = 0, all = false, burn = "" }
    private var tvMade = TvAsk(), tvWork: DispatchWorkItem? // what the TV's address was made with; a change on its way
    private var tvAt = 0.0
    // The film several times in one list: every change is a jump of the running player, so the TV stays connected (server 0.0.96).
    private var tvStage: (id: String, k: Int, sig: String, two: Bool)?, tvNoStage = false, tvNoOrig = false, tvUps = 0, tvCalm = Date(), tvBusy = false, tvLow = 0, tvLowAt = Date.distantPast
    private var tvTook = 6.0, tvLeapt = Date.distantPast // how long the server needed for the last copy; when the TV went over to it
    private static var tvNoOwn = Int.max // pictures this wide were refused by the TV as they are: not tried again until the app is opened anew
    private var srcW = 0 // the widest picture of this film the phone showed: 4K goes to the TV smaller
    private var tvKeep: Apple.Kept?                         // the player that is connected to the TV, between two streams
    private var art: MPMediaItemArtwork?, artOf = ""
    /// The film's poster, fetched by the page (it is signed in).
    var poster: (String, @escaping (UIImage?) -> Void) -> Void = { _, done in done(nil) }
    private var tv = false // what plays now is the TV's own address
    /// (address the page gave, the film's number, sound track, second, HEVC and HDR as they are?, subtitles in it, moved by tenths of a second (nil = none), size: height, kbit/s, the largest height on Auto; every sound track in it?, the subtitle to draw into the picture) -> an address a TV can open without a login, or nil.
    var signed: (String, Int, Int, Double, Bool, Int?, [Int], Bool, String, String, @escaping (String?) -> Void) -> Void = { _, _, _, _, _, _, _, _, _, _, done in done(nil) }
    var authFailed = false

    override init() {
        super.init()
        AuthProxy.shared.onAuthFailed = { [weak self] code, u, owner, own in
            DispatchQueue.main.async {
                guard let self = self, let p = self.player else { return }
                let what = "the server answered \(code) for \(URL(string: u)?.lastPathComponent ?? "")" + (own ? "" : " (not Nextcloud itself: something in front of it)")
                // Only the film that is seen counts: a player that is just leaving, or the next size being brought in, does not end it.
                if let n = self.next, AuthProxy.shared.owned(n.p.url, by: owner) { self.nextFailed(what); return }
                guard AuthProxy.shared.owned(p.url, by: owner), !self.authFailed else { return }
                self.authFailed = true
                if self.once(what) { return }
                self.end(true, what)
            }
        }
        let c = NotificationCenter.default
        c.addObserver(self, selector: #selector(asleep), name: UIApplication.didEnterBackgroundNotification, object: nil)
        c.addObserver(self, selector: #selector(awake), name: UIApplication.didBecomeActiveNotification, object: nil)
        c.addObserver(self, selector: #selector(interruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        c.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
        c.addObserver(self, selector: #selector(routeChanged), name: UIScreen.capturedDidChangeNotification, object: nil)
        view.backgroundColor = .black
        view.isHidden = true
        view.clipsToBounds = true
    }

    var active: Bool { player != nil }

    /// For the self-test on the build machine: what mpv itself says.
    func debug() -> String {
        guard let p = player else { return "no player" }
        return "state=\(p.state.rawValue) runs=\(p.runs) time=\(p.position) len=\(p.duration) size=\(Int(p.size.width))x\(Int(p.size.height)) seen=\(seen) frames=\(p.frames) log=\(MpvLog.shared.tail())"
    }

    // MARK: play

    func play(_ o: [String: Any]) {
        offWork?.cancel(); offWork = nil
        let url = (o["url"] as? String) ?? ""
        let start = max(0, (o["start"] as? NSNumber)?.doubleValue ?? 0)
        let paused = (o["paused"] as? Bool) ?? false
        let aid = (o["aid"] as? NSNumber)?.intValue ?? 0
        playId = (o["id"] as? NSNumber)?.intValue ?? 0
        title = (o["title"] as? String) ?? title
        let film = (o["fileId"] as? NSNumber)?.intValue ?? 0
        if film != fileId { byHand = nil; looks = 0; lookAt = .distantPast; tvHold = nil; tvBad = false; tvPlain = false; tvBare = false; tvOneSound = false; tvMade = TvAsk(); srcW = 0; tvNoStage = false; tvNoOrig = false; tvLow = 0; tvUps = 0 } // (what a TV refused was the film before)
        fileId = film
        wantSid = max(0, (o["sid"] as? NSNumber)?.intValue ?? 0)
        setTvSub(o["tvsub"] as? [Any] ?? [])
        setArt((o["art"] as? String) ?? "")
        asked = FilmSize(h: max(0, (o["vsize"] as? NSNumber)?.intValue ?? 0), kbps: max(0, (o["vkbps"] as? NSNumber)?.intValue ?? 0), top: max(0, (o["vmax"] as? NSNumber)?.intValue ?? 0))
        if url != curUrl { level = nil; steer = false }
        want = wish(url)
        sizeWork?.cancel(); sizeWork = nil
        hideLater(false)
        nextDrop()
        guard let p = player else {
            pauseSeq = 0; seekSeq = 0; nextBad = 0; speed = 1; events = []; reopened = []; asleepAt = nil
            if tvRoute && !tvBad && tvGood { tvFirst(url, aid, start, paused) } else { open(url, aid, start, paused) }
            return
        }
        // The page tells the place by its own clock; near enough means "go on from here".
        let now = position(p)
        let here = abs(start - now) < 4
        if wantPlay == paused { wantPlay = !paused; toldAt = Date(); if paused { p.pause() } else { p.play() } }
        if tv {
            // The film stays on the TV: only what is new is asked for.
            if !here { tvKeep = (p as? Apple)?.hand(); clear(); tvFirst(url, aid, start, paused); return }
            curUrl = url; cur = want; wantAid = aid
            tvLines(); tell()
            return
        }
        if here && url == curUrl && want == cur { track(aid); if inFile(p.url) { p.subtitles(wantSid) }; tell(); return }
        if here && canNext() { nextOpen(url, aid) } else { open(url, aid, here ? now : start, paused) }
        tell()
    }

    private func isList(_ url: String) -> Bool { let l = url.lowercased(); return l.contains(".m3u8") || l.contains("/hls/") }

    // Which player, one rule: on a TV (AirPlay) iOS' own one, mpv cannot send a picture there. On the phone a film from the library is
    // played by mpv from its beginning to its end, in every size: the file itself, and what the server converts from it. What has no
    // such file (TV channels) or was cut into pieces beforehand goes to iOS' player, which changes between the sizes by itself.
    private var inMpv = 0 // the film that mpv has begun: it stays there until it is closed
    private func converted(_ url: String) -> Bool { url.contains("/api/hls/") || url.contains("/api/cast/hls/") }
    private func native(_ url: String) -> Bool {
        isList(url) && !converted(url) && !refused.contains(url) && (fileId == 0 || inMpv != fileId)
    }

    private func make(_ u: URL, _ url: String, start: Double, aid: Int, waiting: Bool, silent: Bool, tv: Bool = false, keep: Apple.Kept? = nil) -> (Engine, UIView) {
        if tv || native(url) {
            let v = AppleView(frame: view.bounds)
            let p = Apple(u, view: v, start: start, paused: waiting, silent: silent, speed: Double(speed), volume: volume, tv: tv, keep: keep)
            if keep != nil { v.onTv(true) }
            wire(p)
            return (p, v)
        }
        inMpv = fileId
        let v = MpvView(frame: view.bounds)
        let p = Mpv(u, view: v, start: start, aid: aid, sid: inFile(u) ? wantSid : 0, paused: waiting, silent: silent, speed: Double(speed), volume: volume, agent: userAgent)
        p.onState = { [weak self] m in self?.changed(m) }
        return (p, v)
    }
    private func wire(_ p: Apple) {
            p.onState = { [weak self] m in self?.changed(m) }
            p.onWindow = { [weak self, weak p] open, back, why in
                guard let self = self, let p = p, self.player === p else { return }
                self.ev("small window " + (why.isEmpty ? (open ? "opened" + (p.byItself ? " by itself" : "") : "closed") : "not opened: " + why))
                self.smallTold(open, why)
                if !open && !back && why.isEmpty { self.setPause(true) } // closed with its cross: the film stands
                self.tell()
            }
    }

    /// The film's own file (not a list): only that holds subtitles for mpv.
    private func inFile(_ u: URL) -> Bool { !isList(u.absoluteString) }

    private func address(_ url: String) -> URL? { URL(string: url.replacingOccurrences(of: "&amp;", with: "&")) }

    /// The plain way: the address is opened anew, with a short stop.
    private func open(_ url: String, _ aid: Int, _ start: Double, _ paused: Bool, onTv: URL? = nil) {
        if onTv != nil && tv && tvGood, let k = (player as? Apple)?.hand() { tvKeep = k }
        let keep = onTv == nil ? nil : tvKeep
        if keep == nil { tvKeep?.av.replaceCurrentItem(with: nil) }
        tvKeep = nil
        clear()
        tvBusy = false
        tv = onTv != nil; if tv { wasTv = true }; tvAlone = nil; tvGoodAt = nil; tvNo += 1
        curUrl = url
        cur = want
        wantAid = aid; seen = false; seeking = false
        wantPlay = !paused
        note = "opening"; facts = ""
        opened = Date()
        MpvLog.shared.clear()
        noPictureAt = tv && (tvMade.subs || tvMade.all) ? 20 : tv || url.contains("/hls/") ? 45 : 20
        authFailed = false
        if view.frame.width < 2 { view.frame = hostBounds() }
        // The person's own server wants the signed-in session: the player asks the app's little server, which adds it.
        // On Auto the first size is the one the connection carried a moment ago.
        aheads = []; outside = 0
        if (tv && keep == nil) || (!tv && native(url)) { Sound.film() } // (the sound of a film that stays on the TV is not touched: that can break the connection)
        let budget = auto && level == nil ? Int((AuthProxy.shared.speed() ?? 0) / 1.4) : 0
        changedAt = Date()
        let u = onTv ?? address(url).map { AuthProxy.shared.wrap($0, size: want, aid: isList(url) ? aid : 0, sounds: native(url), budget: budget) }
        let (p, v) = make(u ?? URL(string: "about:blank")!, url, start: start, aid: isList(url) ? 0 : aid, waiting: paused, silent: muted, tv: tv, keep: keep)
        view.addSubview(v)
        player = p
        surface = v
        if !tv { (p as? Apple)?.front() }
        if asleepAt != nil && !tv { (p as? Apple)?.dark(); (p as? Mpv)?.picture(false) } // out of sight: sound only, iOS lets nobody draw
        if u == nil { end(true, "bad address"); return }
        view.isHidden = false
        view.alpha = placed ? 1 : 0.01
        UIApplication.shared.isIdleTimerDisabled = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(timeInterval: 0.25, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        setupRemote()
        place()
        if !tv && tvRoute { toTv() }
    }

    // MARK: AirPlay to a TV

    /// AirPlay is on or off. (While the whole screen is mirrored the TV shows everything anyway: nothing to do then.)
    @objc private func routeChanged() {
        DispatchQueue.main.async {
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(self.routeLook), object: nil)
            self.perform(#selector(self.routeLook), with: nil, afterDelay: 0.3)
        }
    }

    private var tvHold: Date?, tvRan = 0 // the film is on its way to the TV and will be paused there
    private var routeGone: Date? // the connection to the TV broke off a moment ago
    @objc private func routeLook() {
        let on = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay } && !UIScreen.main.isCaptured
        // It often comes back by itself within a moment: the film is not taken off the TV for that.
        if !on && tvRoute && tv, player != nil {
            if routeGone == nil { routeGone = Date(); ev("AirPlay: the connection is gone") }
            if Date().timeIntervalSince(routeGone!) < 4 { perform(#selector(routeLook), with: nil, afterDelay: 1); return }
        } else if on && tvRoute, let t = routeGone {
            routeGone = nil
            ev(String(format: "AirPlay: the connection is back after %.0f s", Date().timeIntervalSince(t)))
            if tv && wantPlay { toldAt = Date(); player?.play() }
        }
        routeGone = nil
        if on == tvRoute { return }
        if !on || player == nil { tvSay(on ? "AirPlay is on, no film" : "AirPlay is off, the sound goes to: " + AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ", ")) }
        tvRoute = on; tvNoStage = false; tvNoOrig = false; tvLow = 0; tvUps = 0; tvBad = false; tvPlain = false; tvBare = false; tvGood = false; tvGoodAt = nil
        guard let p = player else {
            if !on && !curUrl.isEmpty { open(curUrl, wantAid, tvAt, !wantPlay); tell() } // (it was on its way to the TV)
            return
        }
        ev(on ? "AirPlay is on" : "AirPlay is off")
        tvHold = nil
        if on, wantPlay, fileId > 0, p.duration > 0, !inRoom() {
            // His wish: AirPlay switched on = the film waits. It stands on the phone at once; the TV begins it (only a film that runs is
            // sure to come up there), and as soon as it is there it is paused until "play" is pressed.
            tvHold = Date(); tvRan = 0
            p.pause()
        }
        if on { toTv() } else if tv { open(curUrl, wantAid, position(p), !wantPlay || ((p as? Apple)?.stoppedOutside ?? false)); tell() }
    }

    /// The TV gets only the sound of what the app draws, and it cannot open the page's addresses: the film is opened anew
    /// by a signed one, in iOS' own player, which hands it over to the TV.
    private func toTv(at start: Double? = nil) {
        guard tvRoute, !tvBad, player != nil || start != nil, !curUrl.isEmpty else { return }
        tvWork?.cancel(); tvWork = nil
        tvNo += 1
        let no = tvNo, url = curUrl
        if !tv, let p = player { srcW = max(srcW, Int(p.size.width)) }
        if srcW >= Film.tvNoOwn { tvNoOrig = true }
        let asIs = !tvPlain, ask = tvAsk(new: true)
        let name = String(UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(16))
        var answered = false
        let go: (String?) -> Void = { [weak self] s in
            guard let self = self, !answered, self.tvNo == no, self.tvRoute, self.curUrl == url else { return }
            answered = true
            let at = start ?? self.player.map { self.position($0) } ?? 0
            guard let s = s, let u = URL(string: s), u.host != nil else {
                self.tvBad = true; self.ev("AirPlay: no address for the TV")
                let held = self.tvHold != nil
                self.tvHold = nil
                if self.tv || self.player == nil { self.open(url, self.wantAid, at, !self.wantPlay); self.tell() }
                else if held && self.wantPlay { self.toldAt = Date(); self.player?.play() }
                return
            }
            let how = asIs ? "" : ", made into H.264", lines = ask.burn.isEmpty ? (ask.subs ? ", with subtitles" : "") : ", subtitles in the picture"
            self.ev("AirPlay: the film goes to the TV" + how + lines)
            // Asked for every sound track, but this film (or an older server) gives one: it is not asked for again.
            var made = ask
            if ask.all && !s.contains("&num=") { made.all = false; self.tvOneSound = true }
            self.tvMade = made
            self.tvSay("asked for: " + self.tvKind(u))
            self.tvWas = ""; self.tvStood = nil; self.tvErrs = 0; self.tvSaid = Date()
            self.open(url, self.wantAid, at, !self.wantPlay, onTv: u)
            if s.contains("/cast/stage/"), let a = self.player as? Apple {
                a.begin(copies: 8)
                self.tvStage = (name, 0, Film.sig(s), s.contains("&orig=1"))
                if s.contains("&orig=1") { self.noPictureAt = 35 } // (nothing to convert: a TV that takes it shows it soon)
                self.ev(s.contains("&orig=1") ? "AirPlay: the film's own picture, nothing is converted" : "AirPlay: converted by the server")
            }
            self.tvLines()
            if made.all, let a = self.player as? Apple { self.tvSound(a) }
            self.tell()
        }
        let later: Int? = ask.subs || !ask.burn.isEmpty ? ask.shift : nil
        signed(url, fileId, wantAid, start ?? player.map { position($0) } ?? 0, asIs, later, [ask.h, ask.kbps, ask.top, srcW, tvLow], ask.all, ask.burn, tvNoStage ? "" : name + "/0" + (tvNoOrig ? "/x" : "/t"), go)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { go(nil) }
    }

    /// What an address asks for, without its place in the film and its copy.
    private static func sig(_ s: String) -> String {
        let q = URLComponents(string: s)?.queryItems ?? []
        return q.filter { ["q", "audio", "burn", "so", "orig"].contains($0.name) }.map { $0.name + "=" + ($0.value ?? "") }.sorted().joined(separator: "&")
    }

    /// The next copy of the film in the list is made the way it is asked for now; when its first piece is ready the player jumps there.
    private func tvNext(_ ask: TvAsk) {
        guard let st = tvStage, let p = player as? Apple, st.k < 7 else { toTv(); return }
        tvBusy = true
        let t0 = Date()
        let still: () -> Bool = { [weak self] in self?.tvStage?.id == st.id && self?.player === p }
        let miss: (String) -> Void = { [weak self] why in
            guard let s = self, still() else { return }
            s.tvBusy = false
            s.ev("no next copy (" + why + "), opened anew")
            s.toTv()
        }
        let later: Int? = ask.burn.isEmpty ? nil : ask.shift
        signed(curUrl, fileId, wantAid, position(p), true, later, [ask.h, ask.kbps, ask.top, srcW, tvLow], false, ask.burn, st.id + "/\(st.k)/" + (st.two ? "two" : "one")) { [weak self] s in
            guard let me = self, still() else { return }
            guard let s = s, s.contains("/set?"), var c = URLComponents(string: s), let k = Int(c.path.split(separator: "/").dropLast().last ?? "") else { miss("no address"); return }
            if k > 7 { miss("all copies used"); return }
            let sig = Film.sig(s)
            if sig == st.sig { me.tvMade = ask; me.tvBusy = false; me.tvLines(); return } // (the same in other words)
            // A place a little ahead: the TV goes over when the film gets there, and by then the server has made more than one piece.
            let runs = me.wantPlay && me.seen && me.stands(p) < 1
            let at = me.position(p) + (runs ? min(18, max(10, me.tvTook + 7)) : 0)
            // After a jump iOS asks for one or two pieces before that place first: the server begins there, else it would have to begin twice.
            c.queryItems = c.queryItems?.map { $0.name == "start" ? URLQueryItem(name: "start", value: String(format: "%.2f", max(0, at - 8.05))) : $0 }
            guard let u = c.url else { miss("bad address"); return }
            var r = URLRequest(url: u, timeoutInterval: 30)
            r.httpShouldHandleCookies = false
            URLSession.shared.dataTask(with: r) { _, res, e in
                let code = (res as? HTTPURLResponse)?.statusCode ?? 0
                DispatchQueue.main.async {
                    guard let me = self, still() else { return }
                    guard code == 200 else { miss(code > 0 ? "\(code)" : e?.localizedDescription ?? "no answer"); return }
                    me.tvTook = Date().timeIntervalSince(t0)
                    me.tvLeap(p, at, still) {
                    guard p.jump(to: k) else { miss("the film is still loading"); return }
                    me.tvLeapt = Date()
                    me.tvBusy = false
                    me.tvStage = (st.id, k, sig, st.two)
                    me.tvCalm = Date()
                    me.tvMade = ask
                    me.ev(String(format: "AirPlay: copy %d after %.1f s: ", k, Date().timeIntervalSince(t0)) + sig)
                    me.tvLines() // (something else may have been asked for meanwhile)
                    }
                }
            }.resume()
        }
    }

    /// Waits until the film is at the place the new copy was made for. Not when it is paused, stands, or was moved elsewhere meanwhile.
    private func tvLeap(_ p: Apple, _ at: Double, _ still: @escaping () -> Bool, _ go: @escaping () -> Void) {
        guard still() else { return }
        let left = at - position(p)
        if left < 0.15 || left > 19 || !wantPlay || stands(p) > 1 { go(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + min(0.25, left)) { [weak self] in self?.tvLeap(p, at, still, go) }
    }

    /// A film that begins while AirPlay is on goes straight to the TV.
    private func tvFirst(_ url: String, _ aid: Int, _ start: Double, _ paused: Bool) {
        curUrl = url; cur = want; wantAid = aid; wantPlay = !paused; toldAt = Date(); tvAt = start
        toTv(at: start)
    }

    /// What the TV should get now. On Auto it chooses among all sizes itself. The subtitles go into the stream when one is on (and stay
    /// there when it is switched off).
    private func tvAsk(new: Bool = false) -> TvAsk {
        let on = tvSub.n > 0 && !tvBare && tvGood
        var a = TvAsk(url: curUrl, aid: wantAid)
        if tvStage != nil {
            if !tvBurn.isEmpty { a.burn = tvBurn; a.shift = Int((tvSub.shift * 10).rounded()) }
            if !pageAuto { a.h = asked.h; a.kbps = asked.kbps; a.top = asked.top }
            return a
        }
        // Drawn into the picture by the server: for the TV it is an ordinary film, so it goes there from the start.
        if !tvBurn.isEmpty && !tvBare {
            a.burn = tvBurn; a.shift = Int((tvSub.shift * 10).rounded())
            if !pageAuto { a.h = asked.h; a.kbps = asked.kbps; a.top = asked.top }
            return a
        }
        if on { a.subs = true; a.of = tvSub.of; a.shift = Int((tvSub.shift * 10).rounded()) }
        else if !new && !tvBare { a.subs = tvMade.subs; a.of = tvMade.of; a.shift = tvMade.shift }
        // Every sound track in the list, so that the next change needs no new address: from the first change on (or when the address is
        // a new one anyway). The film begins with one: that every TV takes.
        a.all = tvGood && !tvBare && !tvOneSound && (tvMade.all || a.subs || (tvMade.aid > 0 && wantAid != tvMade.aid))
        if !pageAuto { a.h = asked.h; a.kbps = asked.kbps; a.top = asked.top }
        return a
    }

    private var tvBurn = "" // the subtitle's name for the server, which draws it into the picture (server 0.0.95): every TV shows that
    private func setTvSub(_ a: [Any]) {
        let name = a.count > 3 ? (a[3] as? String) ?? "" : ""
        let fine = name.range(of: "^(emb|side)-[0-9]+$", options: .regularExpression) != nil ? name : ""
        if fine != tvBurn { tvBurn = fine; if !fine.isEmpty { tvBare = false } } // (picked anew: it is tried again)
        let d = a.map { ($0 as? NSNumber)?.doubleValue ?? 0 }
        tvSub = d.count > 2 ? (max(0, Int(d[0])), max(0, Int(d[1])), max(-3600, min(3600, d[2]))) : (0, 0, 0)
    }

    /// The TV shows what the page asks for. Another subtitle is switched on in the running film; another size or sound track needs
    /// a new address, subtitles moved in time or added to the list too: a moment later, so that several presses are one.
    /// Subtitles switched off stay in the same list (converted, up to 1440p): the film's own size would need a new connection,
    /// and a TV that refuses it drops AirPlay altogether. It is tried when a showing begins without subtitles.
    private func tvLines() {
        tvWork?.cancel(); tvWork = nil
        guard tv, let a = player as? Apple else { return }
        a.lines(tvBurn.isEmpty ? tvSub.n : 0)
        if tvBusy { return } // (looked at again when the copy is ready)
        let ask = tvAsk()
        if ask == tvMade { return }
        var but = tvMade
        but.aid = ask.aid
        if tvMade.all && ask == but {
            // Only the sound is another one, and the list has it.
            tvMade = but
            ev("AirPlay: sound \(ask.aid)")
            tvSound(a)
            return
        }
        let w = DispatchWorkItem { [weak self] in if let s = self, s.tv, !s.tvBusy { if s.tvStage != nil { s.tvNext(s.tvAsk()) } else { s.toTv() } } }
        tvWork = w
        // (subtitles moved in time: several presses; switched off: perhaps only because another language is being picked)
        let moved = ask.shift != tvMade.shift && ((ask.subs && tvMade.subs) || (!ask.burn.isEmpty && ask.burn == tvMade.burn))
        let off = ask.burn.isEmpty && !tvMade.burn.isEmpty
        let wait: Double = moved ? 1.5 : off ? 0.8 : 0.15
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    /// The sound track the page asks for, in a list that has them all. It is not in it (an older server): an address with this one alone.
    private func tvSound(_ a: Apple) {
        let aid = wantAid
        a.sound(aid) { [weak self] ok in
            guard let s = self, s.player === a, s.tv, s.wantAid == aid, !ok else { return }
            s.ev("AirPlay: the list has one sound track")
            s.tvOneSound = true; s.tvMade.all = false
            s.toTv()
        }
    }

    /// It does not work there: back to the usual way (the sound still goes where iOS sends it).
    /// First it is tried with the picture as it is in the film (HEVC, HDR: no work for the server) and with the subtitles; a TV that
    /// shows no picture then gets it without subtitles, then made into H.264.
    private func tvFailed(_ why: String, speaker: Bool = false) {
        guard let p = player else { return }
        ev("AirPlay: " + why)
        let was = tvGood
        if tvMade.all { tvOneSound = true }
        if let t = tvStage, t.two, !was, !tvNoOrig { ev("AirPlay: converted now"); tvNoOrig = true; if srcW > 2600 && t.k % 2 == 0 { Film.tvNoOwn = min(Film.tvNoOwn, srcW) }; opened = Date(); toTv(at: position(p)); return }
        if tvStage != nil && !was { ev("AirPlay: without the copies now"); tvNoStage = true; opened = Date(); toTv(at: position(p)); return }
        tvGood = false // the next try is made from scratch, with a player of its own
        if !tvMade.burn.isEmpty && !was && !tvBare { ev("AirPlay: without subtitles now"); tvBare = true; opened = Date(); toTv(at: position(p)); return }
        if tvMade.subs && !tvBare { tvBare = true; opened = Date(); toTv(at: position(p)); return }
        if was { opened = Date(); toTv(at: position(p)); return }
        if !speaker && !tvPlain { tvPlain = true; opened = Date(); toTv(at: position(p)); return }
        tvBad = true
        open(curUrl, wantAid, position(p), !wantPlay)
        tell()
    }

    /// Four times a second. A loudspeaker takes AirPlay too, but no picture: then the film stays on the phone.
    private func tvLook(_ a: Apple) -> Bool {
        a.view.onTv(a.external)
        // First the film alone, the way every TV took it so far. Once it has run there for some seconds the subtitles come too.
        if a.external && seen && a.position > 0 {
            if tvGoodAt == nil { tvGoodAt = Date() }
            if !tvGood && Date().timeIntervalSince(tvGoodAt!) > 4 { tvGood = true; ev("AirPlay: the TV shows the film"); tvLines() }
        } else { tvGoodAt = nil }
        if a.external || !seen { tvAlone = nil; return true }
        if tvAlone == nil { tvAlone = Date() }
        if Date().timeIntervalSince(tvAlone!) > 12 { tvFailed("it takes only the sound", speaker: true); return false }
        return true
    }

    // MARK: time

    /// The second the film is at.
    private func position(_ p: Engine) -> Double {
        max(0, p.position)
    }

    // MARK: the next size or sound track, brought in beside the film

    private func ev(_ what: String) {
        let f = DateFormatter(); f.dateFormat = "mm:ss.S"
        events.append(f.string(from: Date()) + " " + what + (player.map { String(format: " @%.1f", position($0)) } ?? ""))
        if events.count > 10 { events.removeFirst() }
        if tvRoute || tv { tvSay(what) }
    }

    // What happened with the TV, for "Copy" in the statistics: kept until the next films too, and after a restart of the app. No addresses.
    private var tvLog: [String] = UserDefaults.standard.stringArray(forKey: "tvLog") ?? []
    private var tvWas = "", tvStood: Date?, tvErrs = 0, tvSaid = Date.distantPast
    private func tvSay(_ what: String) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "dd.MM HH:mm:ss"
        let clean = what.replacingOccurrences(of: #"\w+://\S+"#, with: "(address)", options: .regularExpression)
        tvLog.append(f.string(from: Date()) + " " + String(clean.prefix(260)) + (player.map { String(format: " @%.0f s", position($0)) } ?? ""))
        if tvLog.count > 60 { tvLog.removeFirst(tvLog.count - 60) }
        UserDefaults.standard.set(tvLog, forKey: "tvLog")
    }

    /// What was asked for, without the address itself.
    private func tvKind(_ u: URL) -> String {
        let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let kind = u.pathComponents.drop { $0 != "cast" }.dropFirst().first ?? "other"
        let names: Set<String> = ["q", "only", "max", "a", "audio", "all", "num", "caps", "no", "subs", "burn", "so", "orig", "why"]
        let parts: [String] = q.filter { names.contains($0.name) }.map { "\($0.name)=\($0.value ?? "")" }
        return "\(kind) \(parts.joined(separator: " ")) (phone showed \(srcW) wide)"
    }

    /// Four times a second while the film is for the TV: only changes are written down, and a line on the connection now and then.
    private func tvWatch(_ a: Apple) {
        let now = (a.external ? "the picture is on the TV" : "no picture on the TV") + ", " + a.state.rawValue
        if now != tvWas { tvWas = now; tvSay(now + (seen ? "" : ", not ready yet") + " · " + a.tvFacts()) }
        let still = stands(a)
        if still > 1.5 && tvStood == nil { tvStood = Date().addingTimeInterval(-still); tvSay("the film stands · " + a.tvFacts()) }
        // On Auto a TV that stands gets a smaller size (its list has one size at a time).
        if still > 1 { tvCalm = Date() }
        // (right after a change it only loads the new copy: that says nothing about the line)
        // ("Original" with subtitles is converted too: there it may get smaller as well, rather than stand)
        let mayLower = pageAuto || (asked.h == 0 && !tvMade.burn.isEmpty)
        if still > 6 && Date().timeIntervalSince(tvLeapt) > 18 && tvStage != nil && !tvBusy && mayLower && tvLow != 480 && Date().timeIntervalSince(tvLowAt) > 30 {
            tvLowAt = Date(); tvLow = tvLow == 0 ? (tvStage?.two == true && (srcW > 2000 || !tvMade.burn.isEmpty) ? 1080 : 720) : tvLow == 1080 ? 720 : 480
            ev("AirPlay: the line is slow, \(tvLow)p now")
            tvNext(tvAsk())
        }
        // Calm for minutes, with plenty loaded: the full size gets another try (twice in a film at most, every change costs a copy of the list).
        if tvLow > 0, let st = tvStage, st.k < 5, !tvBusy, mayLower, tvUps < 2, wantPlay, seen,
           Date().timeIntervalSince(tvCalm) > 150, Date().timeIntervalSince(tvLowAt) > 150, a.loadedTo - a.position > 25 {
            tvUps += 1; tvLow = 0; tvCalm = Date()
            ev("AirPlay: the line is calm, the full size again")
            tvNext(tvAsk())
        }
        if still == 0, let t = tvStood { tvStood = nil; if wantPlay && a.runs { tvSay(String(format: "goes on after %.0f s", Date().timeIntervalSince(t))) } }
        let e = a.errors()
        if e.count < tvErrs { tvErrs = 0 }
        if e.count > tvErrs { e.suffix(min(3, e.count - tvErrs)).forEach { tvSay("error: " + $0) }; tvErrs = e.count }
        if Date().timeIntervalSince(tvSaid) > 300 { tvSaid = Date(); if a.external && a.runs { tvSay("runs · " + a.tvFacts()) } }
    }

    private func canNext() -> Bool {
        guard let p = player, seen, !tv, !windowOpen, nextBad < 2, leaving == nil, shown, UIApplication.shared.applicationState == .active else { return false }
        // Standing or nearly so: two at a time would only take the little there is from each other.
        if wantPlay && (stands(p) > 0.7 || p.loadedTo - position(p) < 5) { return false }
        let dur = p.duration
        return dur <= 0 || dur - position(p) > 15
    }

    private func nextOpen(_ url: String, _ aid: Int) {
        guard let p = player, let a = address(url) else { return }
        // A big size takes the server about ten seconds from a 4K film: with too short a lead it was begun twice.
        let lead = !wantPlay ? 0 : converted(url) ? (want.h > 1080 ? 10.0 : 7.0) : 5.0
        nextStart(a, url, aid, position(p) + lead * Double(speed), lead, misses: 0)
        ev("next: opening beside the film")
    }

    private func nextStart(_ page: URL, _ url: String, _ aid: Int, _ target: Double, _ lead: Double, misses: Int) {
        // The server begins with the piece the new one waits at, not with the one on the screen now: that one is never shown.
        let a = !converted(url) ? page : URL(string: page.absoluteString.replacingOccurrences(of: "([?&]start=)[0-9.]+", with: String(format: "$1%.2f", max(0, target)), options: .regularExpression)) ?? page
        // It loads, makes the picture of exactly that second and waits there without a sound.
        let (q, v) = make(AuthProxy.shared.wrap(a, size: want, aid: isList(url) ? aid : 0, sounds: native(url)), url, start: target, aid: isList(url) ? 0 : aid, waiting: true, silent: true)
        view.insertSubview(v, at: 0) // under the picture that is shown
        let n = Next(p: q, surface: v, url: url, aid: aid, size: want, target: target, lead: lead)
        n.misses = misses
        next = n
        nextRun()
    }
    private func nextRun() {
        nextTimer?.invalidate()
        let t = Timer(timeInterval: 0.01, target: self, selector: #selector(step), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        nextTimer = t
    }

    @objc private func step() {
        guard let n = next, let p = player else { nextDrop(); return }
        let now = Date()
        if now.timeIntervalSince(n.began) > (n.runs ? 40 : 35) { nextFailed("not ready in time"); return }
        guard n.p.ready else { return }
        if n.pictureAt == nil { n.pictureAt = now }
        let gap = n.p.position - position(p) // over 0: the new one is ahead
        if !n.runs {
            if !wantPlay {
                // The film stands: the new one waits at the same picture.
                if p.moving { return }
                if abs(gap) < 0.06 { if now.timeIntervalSince(n.pictureAt!) > 0.15 { cross(n, gap) } } else { again(n, lead: 0) }
                return
            }
            if p.stands > 2 { ev("next: the film stands, straight to the new one"); nextNow(position(p)); return }
            if p.stands > 1 || p.moving { return }           // the film itself is loading
            // Enough has to be there, or it would stop right after.
            if n.p.loadedTo - n.p.position < 2 && now.timeIntervalSince(n.pictureAt!) < 12 && gap > 0 { return }
            if gap > 0.03 * Double(speed) { return }         // the film comes nearer
            if gap < -4 { again(n, lead: min(16, n.lead + 5)); return }
            Sound.keep(6)
            n.p.play()
            n.runs = true
            n.look = now.addingTimeInterval(0.7)
            return
        }
        if !wantPlay { again(n, lead: 0); return }
        if now < n.look { return }
        if n.fixing { n.fixing = false; n.p.rate(Double(speed)); n.look = now.addingTimeInterval(0.6); return }
        guard n.p.runs, p.runs else {
            if now.timeIntervalSince(n.look) > 8 { nextFailed("does not run") }
            return
        }
        if abs(gap) <= 0.045 || (n.rounds >= 3 && abs(gap) <= 0.12) { cross(n, gap); return }
        if abs(gap) > 9 || n.rounds >= 7 { nextFailed(String(format: "does not keep up, off by %.1f s", gap)); return }
        // Nobody hears or sees it yet: the difference is closed by its speed.
        n.rounds += 1
        let k = min(gap > 0 ? 0.5 : 1, max(0.06, abs(gap) / 1.2))
        n.p.rate(Double(speed) * (gap > 0 ? 1 - k : 1 + k))
        n.fixing = true
        n.look = now.addingTimeInterval(abs(gap) / k / Double(speed))
    }

    /// The new one is loaded again, at a place that suits.
    private func again(_ n: Next, lead: Double) {
        guard let p = player, let a = address(n.url) else { return }
        if n.misses >= 3 { nextFailed("too slow for two at a time"); return }
        let url = n.url, aid = n.aid, misses = n.misses + 1
        if n.small { n.small = false; nextDrop(); smallOpen(misses); return }
        nextDrop()
        nextStart(a, url, aid, position(p) + lead * Double(speed), lead, misses: misses)
    }

    /// They change places: the picture and the sound at the same moment.
    private func cross(_ n: Next, _ gap: Double) {
        guard let old = player, let oldSurface = surface else { return }
        nextTimer?.invalidate(); nextTimer = nil
        next = nil
        Sound.keep(4)
        view.bringSubviewToFront(n.surface)
        old.onState = { _ in }
        old.mute(true)
        player = n.p
        surface = n.surface
        (old as? Apple)?.back()
        (n.p as? Apple)?.front()
        aheads = []; outside = 0
        curUrl = n.url
        cur = n.size
        wantAid = n.aid
        seeking = false; note = "ready"
        applyVolume()
        leaving = (old, oldSurface)
        changedAt = Date()
        AuthProxy.shared.forgetSpeed() // two were loading: what was measured was half of it
        if n.small { smallBack = nil; (n.p as? Apple)?.window(true) }
        ev(String(format: "next: took over after %.1f s, off by %d ms", Date().timeIntervalSince(n.began), Int(gap * 1000)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.leave() }
        onLook()
        tell()
    }

    // MARK: the small window

    /// The page's button. `on` false: back into the page. (iOS gives it only to its own player, not to mpv.)
    func smallWindow(_ on: Bool) {
        if !on { (player as? Apple)?.window(false); return }
        if next?.small == true || smallAsks { return }
        guard let p = player, seen, !tv else { smallTold(false, "not now"); return }
        nextDrop()
        if let a = p as? Apple { a.window(true); return }
        smallOpen(0)
    }

    // A film mpv plays goes into the small window like this: iOS' own player opens it beside mpv (the same list a TV gets), takes over
    // without a stop and opens the window. When the window is closed mpv takes over again.
    private var smallAsks = false, smallBack: Date?
    /// iOS' player holds a film that belongs to mpv.
    private var borrowed: Bool { !tv && player is Apple && !native(curUrl) && !curUrl.isEmpty }
    private func smallOpen(_ misses: Int) {
        guard let p = player, fileId > 0, leaving == nil, UIApplication.shared.applicationState == .active else { smallTold(false, "not now"); return }
        let url = curUrl, lead = wantPlay ? 8.0 + Double(misses) * 5 : 0, target = position(p) + lead * Double(speed)
        if p.duration > 0 && p.duration - target < 20 { smallTold(false, "the film is nearly over"); return }
        smallAsks = true
        ev("small window: iOS' player opens the film beside")
        let name = String(UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(16))
        var answered = false
        let go: (String?) -> Void = { [weak self] s in
            guard let self = self, !answered else { return }
            answered = true; self.smallAsks = false
            guard self.player === p, self.curUrl == url, self.next == nil, !self.tv else { self.smallTold(false, "the film has changed"); return }
            guard let s = s, let u = URL(string: s), u.host != nil else { self.ev("small window: no address"); self.smallTold(false, "no address"); return }
            let v = AppleView(frame: self.view.bounds)
            let a = Apple(u, view: v, start: target, paused: true, silent: true, speed: Double(self.speed), volume: self.volume)
            if s.contains("/cast/stage/") { a.begin(copies: 8) }
            self.wire(a)
            self.view.insertSubview(v, at: 0)
            let n = Next(p: a, surface: v, url: url, aid: self.wantAid, size: self.cur, target: target, lead: lead)
            n.small = true; n.misses = misses
            self.next = n
            self.nextRun()
        }
        signed(url, fileId, wantAid, target, true, nil, [cur.h, cur.kbps, cur.top, Int(p.size.width), 0], false, "", name + "/0/t", go)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { go(nil) }
    }
    /// The window is closed (or did not open): mpv goes on with the film.
    private func smallEnds() {
        guard borrowed, !windowOpen, next == nil, leaving == nil, asleepAt == nil, UIApplication.shared.applicationState == .active else { smallBack = nil; return }
        guard let b = smallBack else { smallBack = Date(); return }
        if Date().timeIntervalSince(b) < 4 { return } // (it may be on its way to open)
        smallBack = nil
        ev("small window: mpv goes on")
        if canNext() { nextOpen(curUrl, wantAid) } else { open(curUrl, wantAid, player.map { position($0) } ?? 0, !wantPlay) }
        tell()
    }

    private func smallTold(_ on: Bool, _ why: String) {
        js("window.__nvPip&&window.__nvPip(\(on ? "true" : "false"),\(why.isEmpty ? "false" : "true"))")
    }

    private func leave() {
        guard let l = leaving else { return }
        leaving = nil
        close(l.p, l.surface)
    }

    private func close(_ p: Engine, _ v: UIView?) {
        p.onState = { _ in }
        v?.isHidden = true // mpv takes its view away itself, when it has let go of it
        p.close()
        AuthProxy.shared.forget(p.url)
    }

    private func nextDrop() {
        nextTimer?.invalidate(); nextTimer = nil
        guard let n = next else { return }
        next = nil
        if n.small { smallTold(false, "given up") }
        if player != nil { Sound.keep(2) }
        close(n.p, n.surface)
    }

    /// The new one could not wait beside the film: the plain way, with a short stop.
    private func nextFailed(_ why: String) {
        guard let p = player, let n = next else { return }
        // It runs, only not exactly beside: a small jump is better than a black picture.
        if n.runs && wantPlay && n.p.runs && abs(position(n.p) - position(p)) < 12 { ev("next: " + why); cross(n, position(n.p) - position(p)); return }
        if n.small { ev("small window: " + why); nextDrop(); return } // (mpv plays on)
        nextBad += 1
        ev("next: " + why + ", the plain way")
        nextNow(position(p))
    }

    private func nextNow(_ at: Double) {
        guard let n = next else { return }
        if n.small { nextDrop(); if let p = player, abs(position(p) - at) > 0.5 { p.seek(at) }; return }
        let url = n.url, aid = n.aid
        nextDrop()
        open(url, aid, max(0, at), !wantPlay)
        tell()
    }

    /// Another sound track of what plays now.
    private func track(_ aid: Int) {
        guard let p = player, aid > 0 else { return }
        if tv { wantAid = aid; tvLines(); return }
        if aid == wantAid { return }
        ev("page: sound \(aid)")
        // The sound changes in the running player. Only a list that has one sound track is opened anew, beside the film.
        if let a = p as? Apple {
            let from = wantAid
            wantAid = aid
            let size = next != nil // a new size was on its way with the old sound
            nextDrop()
            a.sound(aid) { [weak self] ok in
                guard let s = self, s.player === a, s.wantAid == aid else { return }
                if ok { s.ev("sound \(aid), was \(from)"); if size { s.resize() }; return }
                if s.canNext() { s.nextOpen(s.curUrl, aid) } else { s.open(s.curUrl, aid, s.position(a), !s.wantPlay) }
            }
            return
        }
        if isList(curUrl) { // (mpv: its list holds one sound track)
            if canNext() { nextOpen(curUrl, aid) } else { open(curUrl, aid, position(p), !wantPlay) }
            return
        }
        let size = next != nil
        nextDrop()
        wantAid = aid
        p.sound(aid)
        if size { resize() }
    }

    private func setPause(_ pause: Bool) {
        guard let p = player else { return }
        if wantPlay == pause { pauseSeq += 1 }
        wantPlay = !pause
        resumeAfter = false; resumeBack = false // (the last word counts)
        toldAt = Date(); tvHold = nil
        if pause { p.pause() } else {
            if interrupted { interrupted = false; try? AVAudioSession.sharedInstance().setActive(true) }
            p.play()
        }
    }

    /// A call or an alarm takes the sound: the film stands until it is over.
    @objc private func interruption(_ n: Notification) {
        guard let k = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue else { return }
        let resume = ((n.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0) & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
        DispatchQueue.main.async {
            guard self.player != nil else { return }
            if k == AVAudioSession.InterruptionType.began.rawValue {
                self.interrupted = true
                if self.wantPlay { self.setPause(true); self.resumeAfter = true }
                self.ev("the sound was taken by another app")
            } else if self.resumeAfter {
                self.resumeAfter = false
                if resume && !self.wantPlay { self.setPause(false) } else { self.resumeBack = !self.wantPlay }
            }
            self.tell()
        }
    }

    // MARK: commands from the page

    func command(_ c: [Any]) {
        guard let name = c.first as? String else { return }
        guard let p = player else { return }
        if name == "seek" {
            if c.count > 1, let t = (c[1] as? NSNumber)?.doubleValue, t >= 0 {
                seekSeq += 1
                if next != nil { nextNow(t); return } // a jump loads anew anyway: straight in the new size
                seeking = true
                p.seek(t)
            }
            return
        }
        if name == "tvsub" { setTvSub(Array(c.dropFirst())); tvLines(); return }
        guard name == "set_property", c.count > 2, let prop = c[1] as? String else { return }
        let v = c[2]
        switch prop {
        case "pause": setPause((v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false))
        case "speed":
            if let s = (v as? NSNumber)?.doubleValue, s >= 0.25, s <= 4 { speed = Float(s); p.rate(Double(speed)) }
        case "mute": muted = (v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false); applyVolume()
        case "volume":
            volume = max(0, min(300, (v as? NSNumber)?.doubleValue ?? 100)); applyVolume()
        case "aid":
            nextDropSameFilm((v as? NSNumber)?.intValue ?? 0)
        case "sid":
            wantSid = max(0, (v as? NSNumber)?.intValue ?? 0)
            if inFile(p.url) { p.subtitles(wantSid) }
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
    private var auto: Bool { isAuto(curUrl) }
    private func isAuto(_ url: String) -> Bool { pageAuto || (asked.h == 0 && isList(url)) }
    /// iOS' own player changes between the sizes by itself.
    private var free: Bool { auto && native(curUrl) && !steer }

    func setAuto(_ on: Bool) {
        if pageAuto == on { return }
        pageAuto = on
        if !on { level = nil; steer = false }
        // "Original" by hand with the film on the TV: what a slow line or a refusal had changed is forgotten, the film itself gets another try.
        // (A moment later: a smaller size picked by hand leaves Auto first and names itself only then.)
        if !on && tv && (asked.h == 0 || asked.h > 1440) && (tvLow > 0 || tvNoOrig || tvNoStage) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.tvOriginal() }
            return
        }
        if player != nil { resize() }
    }

    private func tvOriginal() {
        guard !pageAuto, tv, player != nil else { return }
        let small = (URLComponents(string: curUrl)?.queryItems ?? []).contains { $0.name == "q" && (Int(($0.value ?? "").dropFirst()) ?? 9999) <= 1440 }
        if !small && (asked.h == 0 || asked.h > 1440) && (tvLow > 0 || tvNoOrig || tvNoStage) {
            tvLow = 0; tvNoOrig = false; tvNoStage = false; Film.tvNoOwn = .max
            ev("AirPlay: Original picked, the film's own picture again")
            tvWork?.cancel(); tvWork = nil
            if let st = tvStage, st.two, !tvBusy { tvNext(tvAsk()) } else { tvBusy = false; toTv() }
            return
        }
        resize()
    }

    private func wish(_ url: String) -> FilmSize {
        if isAuto(url), native(url), !steer { var a = asked; a.any = true; return a }
        if isAuto(url), let l = level, asked.h == 0 || l.h <= asked.h { return l }
        return asked
    }

    /// Once a second: is the size right for this connection? Down before the film has to stop, up only with much to spare.
    private func autoStep(_ p: Engine, _ stands: Double) {
        guard auto, isList(curUrl), UIApplication.shared.applicationState == .active, seen, wantPlay, !windowOpen, next == nil, leaving == nil, !seeking, 
              let ladder = AuthProxy.shared.ladder(of: p.url), ladder.all.count > 1 else { return }
        let ahead = p.loadedTo - position(p)
        aheads.append(ahead); if aheads.count > 5 { aheads.removeFirst() }
        if free {
            // iOS changes the size itself, but late or not at all: what the size on the screen needs is compared with what comes in.
            let h = Double(p.size.height), f = AuthProxy.shared.speed() ?? 0
            let mine = ladder.all.min { abs(Double($0.h) - h) < abs(Double($1.h) - h) } ?? ladder.chosen
            let grows = aheads.count >= 4 && ahead > aheads[0] + 0.5
            let less = ladder.all.filter { $0.kbps < mine.kbps && $0.h <= mine.h }.sorted { $0.kbps < $1.kbps }
            let since = Date().timeIntervalSince(changedAt)
            if f > 0, f < Double(mine.kbps) * 1.05, stands > 3 || (since > 8 && ahead < 12 && !grows),
               let t = less.last(where: { Double($0.kbps) * 1.1 <= f }) ?? less.first {
                ev(String(format: "auto: %.1f Mbit/s, %.0f s ahead, needs %.1f: %dp to %dp", f / 1000, ahead, Double(mine.kbps) / 1000, mine.h, t.h))
                steer = true; level = FilmSize(h: t.h, kbps: t.kbps, top: 0); want = wish(curUrl); downAt = Date(); changedAt = Date()
                if canNext() { nextOpen(curUrl, wantAid) } else { open(curUrl, wantAid, position(p), false) }
                return
            }
            // iOS stays on a size that looks good enough to it (after a call, say), although the connection carries more: the app takes the best one.
            let top = asked.h > 0 ? asked.h : asked.top
            let more = ladder.all.filter { (top <= 0 || $0.h <= top + 8) && $0.h > mine.h + 8 && Double($0.kbps) * 1.7 <= f }
            if h > 0, stands < 1, since > 10, ahead > 15, Date().timeIntervalSince(downAt) > 40, canNext(),
               let t = more.max(by: { ($0.h, -$0.kbps) < ($1.h, -$1.kbps) }) {
                ev(String(format: "auto: %.1f Mbit/s, %.0f s ahead, iOS stays on %dp: up to %dp", f / 1000, ahead, mine.h, t.h))
                steer = true; level = FilmSize(h: t.h, kbps: t.kbps, top: 0); want = wish(curUrl); changedAt = Date()
                nextOpen(curUrl, wantAid)
            }
            return
        }
        if level == nil { level = FilmSize(h: ladder.chosen.h, kbps: ladder.chosen.kbps, top: 0); want = wish(curUrl); cur = want }
        let now = ladder.chosen, top = asked.h > 0 ? asked.h : asked.top
        let may = ladder.all.filter { top <= 0 || $0.h <= top + 8 }
        // A size that is smaller and yet heavier than another one is of no use here.
        let useful = may.filter { a in !may.contains { $0 != a && $0.h >= a.h && $0.kbps <= a.kbps } }.sorted { $0.kbps < $1.kbps }
        let since = Date().timeIntervalSince(changedAt), fast = AuthProxy.shared.speed()
        let need = Double(now.kbps)
        var to: AuthProxy.Level?
        // Right after the start little is loaded and the speed is hardly known: as long as more and more is there, all is well.
        let grows = aheads.count >= 4 && ahead > aheads[0] + 0.5
        let slow = fast.map { $0 < need * 1.15 && ahead < 14 } ?? (stands > 5)
        if (since > 12 || (since > 5 && stands > 2)) && slow && !grows {
            let less = useful.filter { $0.kbps < now.kbps }
            to = less.last { Double($0.kbps) * 1.4 <= (fast ?? need * 0.5) } ?? less.first
            if to != nil { downAt = Date() }
        } else if let f = fast, stands < 1, since > 20, Date().timeIntervalSince(downAt) > 40, ahead > 8, nextBad < 2 {
            to = useful.last { $0.h > now.h && Double($0.kbps) * 1.7 <= f }
        }
        guard let t = to else { return }
        ev(String(format: "auto: %.1f Mbit/s, %.0f s ahead: %dp to %dp", (fast ?? 0) / 1000, ahead, now.h, t.h))
        level = FilmSize(h: t.h, kbps: t.kbps, top: 0)
        want = wish(curUrl)
        changedAt = Date()
        if canNext() && ahead > 5 { nextOpen(curUrl, wantAid) } else { open(curUrl, wantAid, position(p), false) }
    }

    /// The film does not even begin because the size is too heavy for the connection: straight to one it carries.
    private func lighter(_ p: Engine) -> Bool {
        guard auto, !free, isList(curUrl), let ladder = AuthProxy.shared.ladder(of: p.url), let f = AuthProxy.shared.speed(),
              f < Double(ladder.chosen.kbps) * 1.15 else { return false }
        let less = ladder.all.filter { $0.kbps < ladder.chosen.kbps && $0.h <= ladder.chosen.h }.sorted { $0.kbps < $1.kbps }
        guard let t = less.last(where: { Double($0.kbps) * 1.4 <= f }) ?? less.first else { return false }
        ev(String(format: "auto: %.1f Mbit/s, too slow to begin: %dp to %dp", f / 1000, ladder.chosen.h, t.h))
        level = FilmSize(h: t.h, kbps: t.kbps, top: 0)
        want = wish(curUrl); downAt = Date()
        open(curUrl, wantAid, position(p), !wantPlay)
        return true
    }

    /// How long the film has been standing although it should run.
    private func stands(_ p: Engine) -> Double {
        guard seen, wantPlay else { return 0 }
        return max(0, min(p.stands, Date().timeIntervalSince(toldAt), Date().timeIntervalSince(changedAt)) - 0.4)
    }

    /// A film that hangs for good (after a sleep of the app, a broken connection): it is opened anew at its place.
    private func rescue(_ p: Engine, _ stands: Double) -> Bool {
        guard stands > (tv ? 25 : 6), next == nil, !windowOpen, UIApplication.shared.applicationState == .active || asleepAt != nil else { return false }
        if stands < 22 && AuthProxy.shared.moving() { return false } // the connection is slow, but pieces are coming
        reopened = reopened.filter { Date().timeIntervalSince($0) < 120 }
        if reopened.count >= 4 { return false }
        reopened.append(Date())
        ev(String(format: "stands for %.0f s, opened again", stands))
        open(curUrl, wantAid, position(p), false)
        return true
    }

    /// The connection failed, not the film: it is opened again in the same player (a few times in two minutes at most).
    private func once(_ why: String) -> Bool {
        guard let p = player, !tv, !windowOpen else { return false }
        reopened = reopened.filter { Date().timeIntervalSince($0) < 120 }
        if reopened.count >= 3 { return false }
        reopened.append(Date())
        ev(why + ", opened again")
        open(curUrl, wantAid, position(p), !wantPlay)
        tell()
        return true
    }

    // MARK: the app goes to sleep and comes back

    /// While the app is out of sight iOS lets it go on only as long as something sounds. A film that is just loading, or waits for
    /// the network, gets the time iOS grants for that (about half a minute).
    private var grace = UIBackgroundTaskIdentifier.invalid
    private func graceEnd() {
        if grace == .invalid { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }

    @objc private func asleep() {
        leftAt = Date()
        guard let p = player else { return }
        asleepAt = Date(); tickedAt = Date(); slept = false
        if wantPlay && grace == .invalid { grace = UIApplication.shared.beginBackgroundTask { [weak self] in self?.graceEnd() } }
        nextDrop()
        leave()
        p.hide() // the sound goes on (mpv: iOS lets nobody draw now)
        ev("app out of sight")
    }

    /// Back: when the app slept meanwhile, its connections are dead and the film is opened anew; else only the picture returns.
    @objc private func awake() {
        // No film was on: iOS may have taken the little server's socket away meanwhile, the next film gets a new one.
        graceEnd()
        // Another app had taken the sound (a voice message, say) and did not give it back in so many words: the film goes on now.
        if (resumeAfter || resumeBack) && player != nil && !wantPlay {
            resumeAfter = false; resumeBack = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let s = self, s.player != nil, !s.wantPlay else { return }
                s.setPause(false); s.ev("the film goes on"); s.tell()
            }
        }
        if player == nil, let l = leftAt, Date().timeIntervalSince(l) > 3 { AuthProxy.shared.restart(); AuthProxy.shared.forgetSpeed() }
        leftAt = nil
        guard let t = asleepAt else { return }
        asleepAt = nil
        guard let p = player else { return }
        let away = Date().timeIntervalSince(t), at = position(p)
        if Date().timeIntervalSince(tickedAt) > 3 { slept = true }
        if tv, let a = p as? Apple, a.external { a.picture(true); return } // the TV went on by itself
        guard slept || want != cur || !seen else {
            p.picture(true)
            if let a = p as? Apple, a.windowOpen, a.byItself { a.window(false) } // the page is seen again
            return
        }
        if away > 15 { AuthProxy.shared.restart() }
        AuthProxy.shared.forgetSpeed()
        ev(String(format: "back after %.0f s, opened again", away))
        open(curUrl, wantAid, at, !wantPlay)
        tell()
    }

    /// Another size of the same stream was picked on the page.
    private func resize() {
        sizeWork = nil
        want = wish(curUrl)
        if tv { cur = want; tvLines(); return }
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
        player?.volume(volume)
        player?.mute(muted)
    }

    // MARK: state to the page

    @objc private func tick() {
        guard let p = player else { return }
        // The screen stays lit while the film runs; paused for a minute, the phone may switch it off again.
        let lit = asleepAt == nil && (wantPlay || Date().timeIntervalSince(max(toldAt, opened)) < 60)
        if UIApplication.shared.isIdleTimerDisabled != lit { UIApplication.shared.isIdleTimerDisabled = lit }
        if asleepAt != nil {
            if Date().timeIntervalSince(tickedAt) > 3 { slept = true } // iOS had stopped the app: awake() opens the film anew
            tickedAt = Date()
            if slept { return }
            ticks += 1
            if ticks % 4 != 0 { return } // nobody looks: once a second is enough
        }
        let size = p.size
        let pos = position(p)
        let dur = p.duration
        if !seen {
            if tv, let a = p as? Apple { tvWatch(a) }
            if p.ready {
                seen = true; note = "ready"
                applyVolume()
                place(); onLook()
            } else if Date().timeIntervalSince(opened) > 5 && reopened.count < 4 && AuthProxy.shared.deaf(p.url) {
                reopened.append(Date())
                ev("the app's own server is silent: started anew")
                AuthProxy.shared.restart()
                open(curUrl, wantAid, pos, !wantPlay)
                tell(); return
            } else if asleepAt != nil { // out of sight there is no picture to wait for
            } else if Date().timeIntervalSince(opened) > 9 && lighter(p) { tell(); return
            } else if Date().timeIntervalSince(opened) > (AuthProxy.shared.moving() ? 60 : noPictureAt) {
                if tv { tvFailed("no picture in time"); return }
                if p is Apple { toMpv("no picture in time"); return }
                end(true, "no picture in \(Int(noPictureAt)) s, mpv: " + p.state.rawValue + " " + MpvLog.shared.tail().replacingOccurrences(of: "\"", with: "'"))
                return
            }
        }
        if borrowed { if (p as? Apple)?.copyEnds() == true { return }; if ticks % 4 == 0 { smallEnds() } }
        if tv, let a = p as? Apple { if a.copyEnds() { return }; tvWatch(a); if !tvLook(a) { return } }
        if let a = p as? Apple { // paused or started without the page: the small window's own button, headphones pulled out
            if Date().timeIntervalSince(toldAt) > 1 && !interrupted && routeGone == nil && (a.stoppedOutside || a.startedOutside) { outside += 1 } else { outside = 0 }
            if outside >= 3 { outside = 0; setPause(a.stoppedOutside) }
        }
        if let t = tvHold {
            if let a = p as? Apple, tv {
                tvRan = a.external && a.runs ? tvRan + 1 : 0
                if tvRan >= 3 { setPause(true); ev("AirPlay: the film is on the TV and waits for play") }
            }
            if tvBad || Date().timeIntervalSince(t) > 90 { tvHold = nil }
        }
        seeking = p.moving
        let still = stands(p)
        if rescue(p, still) { tell(); return }
        ticks += 1
        tickedAt = Date()
        fillLook()
        if ticks % 4 == 0 { autoStep(p, still) }
        if ticks % 20 == 0 { // every five seconds
            let i = ProcessInfo.processInfo
            facts = p.facts() + ["", ", phone warm", ", phone hot", ", phone too hot"][min(3, max(0, i.thermalState.rawValue))] + (i.isLowPowerModeEnabled ? ", low power mode" : "")
        }
        tell()
        updateNowPlaying(pos, dur)
    }

    /// Pictures shown and lost since the film was opened (each new player counts from 0 again).
    private var frames = (shown: 0, lost: 0, p: 0, l: 0, id: ObjectIdentifier?.none)
    private func count(_ p: Engine) {
        let id = ObjectIdentifier(p as AnyObject), (s, l) = p.frames
        if frames.id != id { frames.id = id; frames.p = player === p && frames.shown == 0 ? 0 : s; frames.l = l }
        frames.shown += max(0, s - frames.p); frames.p = s
        frames.lost += max(0, l - frames.l); frames.l = l
    }

    private func tell() {
        guard let p = player else { return }
        count(p)
        let pos = position(p)
        let dur = p.duration
        let size = p.size
        let at = Int(Date().timeIntervalSince1970 * 1000)
        let waits = seeking || stands(p) > 0.7 // the page shows its wheel and holds its clock
        let have = p.loadedTo
        let net = AuthProxy.shared.speed().map { String(format: " · %.1f Mbit/s, %.0f s ahead", $0 / 1000, max(0, have - pos)) } ?? ""
        var info = "\(note) · \(p.name) in the app: \(p.state.rawValue) \(Int(Date().timeIntervalSince(opened)))s" + (facts.isEmpty ? "" : " · " + facts) + " · " + (free ? "auto" : auto ? "auto by the app" : "fixed") + " \(want.h)p" + (AuthProxy.shared.ladder(of: p.url).map { " of " + $0.all.map { "\($0.h)p " + String(format: "%.1f", Double($0.kbps) / 1000) }.joined(separator: ", ") } ?? "") + net + AuthProxy.shared.status() + " · app \(appVersion)" + (p is Apple || MpvLog.shared.tail().isEmpty ? "" : " · log: " + MpvLog.shared.tail())
        if !tvLog.isEmpty { info += " · TV log:\n" + tvLog.joined(separator: "\n") }
        let noteJs = (try? JSONSerialization.data(withJSONObject: [info])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let evJs = (try? JSONSerialization.data(withJSONObject: events)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let s = "window.__nvState&&window.__nvState({position:\(pos),at:\(at),paused:\(wantPlay ? "false" : "true"),speed:\(Double(speed)),duration:\(dur),pauseSeq:\(pauseSeq),seekSeq:\(seekSeq),seeking:\(waits ? "true" : "false"),buffered:\(max(pos, have)),seen:\(seen ? "true" : "false"),tv:\(tv ? "true" : "false"),width:\(Int(size.width)),height:\(Int(size.height)),frames:\(frames.shown),dropped:\(frames.lost),ev:\(evJs),note:\(noteJs)})"
        js(s)
    }

    // MARK: ending

    private func changed(_ from: Engine) {
        if let n = next, n.p === from { nextFailed(from.name + " " + from.state.rawValue); return }
        guard let p = player, p === from else { return }
        if p.state == .ended { end(false, "") }
        else if p.state == .error && tv { tvFailed((p as? Apple)?.why ?? "error") }
        else if p.state == .error && unreachable(p) { return }
        else if let a = p as? Apple { if a.state == .error { toMpv(a.why) } }
        else if p.state == .error { end(true, "mpv: " + MpvLog.shared.tail().replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "/")) }
    }

    /// The player did not even reach the app's own little server (iOS took its socket away while the app slept): that says
    /// nothing about the film. The server is started anew and the film opened again, in the same player.
    private func unreachable(_ p: Engine) -> Bool {
        let why = (p as? Apple)?.why ?? MpvLog.shared.tail()
        guard AuthProxy.shared.deaf(p.url) || why.contains("(-1004)") || why.contains("Connection refused") else { return false }
        reopened = reopened.filter { Date().timeIntervalSince($0) < 120 }
        if reopened.count >= 4 { return false }
        reopened.append(Date())
        ev("the app's own server was gone: started anew")
        AuthProxy.shared.restart()
        open(curUrl, wantAid, position(p), !wantPlay)
        tell()
        return true
    }

    /// iOS' own player cannot play this list: mpv tries it.
    private func toMpv(_ why: String) {
        guard let p = player else { return }
        let got = AuthProxy.shared.answers(p.url)
        if !got.isEmpty { ev("it had asked for: " + got) }
        ev("iOS player: " + why + ", mpv goes on")
        refused.insert(curUrl)
        level = nil; want = wish(curUrl)
        open(curUrl, wantAid, position(p), !wantPlay)
        tell()
    }

    /// The film is over, or the app cannot play it (then the page plays it its own way).
    private func end(_ failed: Bool, _ reason: String) {
        guard let p = player else { return }
        let pos = position(p)
        let dur = p.duration
        let id = playId
        drop()
        if !failed { tvLeave(after: 25) } // (the next episode may follow)
        let extra = failed ? ",failed:true,reason:\"\(reason)\"" : ""
        js("window.__nvDone&&window.__nvDone(\(id),{position:\(pos),duration:\(dur)\(extra)})")
    }

    /// The page ends the film itself, so it is not told.
    func stop() { drop(); tvLeave(after: 5) }

    private var offWork: DispatchWorkItem?, wasTv = false
    /// The film was closed and none follows: the phone lets go of the TV. iOS has no sure way for that (Apple: only the person can,
    /// in the Control Centre), this is a try. Not in a talk: that has its own sound.
    private func tvLeave(after: Double) {
        offWork?.cancel(); offWork = nil
        if wasTv { tvSay("the film is closed") }
        if !wasTv || !tvRoute { return }
        let w = DispatchWorkItem { [weak self] in
            guard let s = self, s.player == nil, s.tvRoute else { return }
            s.offWork = nil; s.wasTv = false
            s.tvSay("the phone lets go of the TV")
            Sound.letGo { [weak self] in self?.player == nil }
        }
        offWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: w)
    }

    func drop() {
        clear()
        inMpv = 0
        tvKeep?.av.replaceCurrentItem(with: nil); tvKeep = nil
        view.isHidden = true
        UIApplication.shared.isIdleTimerDisabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        hideWork?.cancel()
    }

    /// Every player goes; the place on the screen stays.
    private func clear() {
        timer?.invalidate(); timer = nil
        if windowOpen { smallTold(false, "") }
        nextDrop()
        leave()
        if let p = player { player = nil; close(p, surface) }
        surface = nil
        tvStage = nil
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
        guard placed else { view.alpha = 0.01; return } // a hidden view would keep mpv from making its picture
        let w = webWidth()
        // (Just after the phone was turned the page may still name its old width: that is the screen's other side then, not a scale.)
        let b = hostBounds(), stale = abs(CGFloat(pageW) - b.height) < 2 && abs(b.width - b.height) > 2
        let k = pageW > 0 && w > 0 && !stale ? CGFloat(w) / CGFloat(pageW) : 1
        view.frame = CGRect(x: CGFloat(rx) * k, y: CGFloat(ry) * k, width: CGFloat(rw) * k, height: CGFloat(rh) * k)
        view.isHidden = false
        view.alpha = 1
        fillLook()
    }

    // The phone's screen is wider than 16:9. Many wide films have their black bars in the file itself and would get bars on all four
    // sides: such a picture grows until only the bars are gone. Two fingers apart: it fills the screen whatever is cut off, together:
    // the whole picture; that counts for this film. Only lying down, with the film over the whole screen.
    private var byHand: Bool?, grown: (id: ObjectIdentifier, k: Double)?, lookAt = Date.distantPast, looks = 0
    var wide: Bool {
        let b = hostBounds(), f = view.frame
        return player != nil && !tv && !view.isHidden && b.width > b.height && f.width > b.width - 3 && f.height > b.height - 3
    }
    func fill(_ on: Bool) {
        if byHand == on || !wide { return }
        byHand = on
        ev(on ? "the picture fills the screen" : "the whole picture")
        fillLook()
    }
    private func fillLook() {
        guard let p = player else { return }
        var k = 0.0
        if wide { k = byHand.map { $0 ? 1 : 0 } ?? barsGone(p) }
        let id = ObjectIdentifier(p as AnyObject)
        if let g = grown, g.id == id, abs(g.k - k) < 0.002 { return }
        let fresh = grown?.id != id
        grown = (id, k)
        if fresh && k == 0 { return }
        p.fill(k)
    }
    /// How far the picture can grow (1 = the whole screen) before anything but its black bars is cut off.
    private func barsGone(_ p: Engine) -> Double {
        let s = p.size, b = hostBounds()
        guard fileId > 0, s.height > 0, b.height > 0 else { return 0 }
        let cut = (1 - (s.width / s.height) / (b.width / b.height)) / 2 // cut off above (and below) when the screen is full
        guard cut > 0.005 else { return 0 }
        let key = "\(fileId)"
        var known = UserDefaults.standard.dictionary(forKey: "bars") as? [String: Double] ?? [:]
        if let m = p as? Mpv {
            if seen && wantPlay && asleepAt == nil && !p.moving && Date() > lookAt {
                looks += 1
                lookAt = Date().addingTimeInterval(looks < 6 ? 3 : 30)
                m.look()
            }
            // (one look that finds the picture higher counts at once)
            let most = m.barMost.flatMap { l in (known[key] ?? 0) - l > 0.004 ? l : nil }
            if let now = m.bar ?? most, abs((known[key] ?? -1) - now) > 0.002 {
                if known.count > 300 { known = [:] }
                known[key] = now
                UserDefaults.standard.set(known, forKey: "bars")
                ev(String(format: "black bars in the film: %.1f %%", now * 100))
            }
        }
        return max(0, min(1, (known[key] ?? 0) / cut))
    }

    var shown: Bool { player != nil && !view.isHidden && view.alpha > 0.5 }

    // MARK: lock screen, headphones

    private func setupRemote() {
        if remoteSet { return }
        remoteSet = true
        remote(MPRemoteCommandCenter.shared())
    }

    /// The buttons of the locked screen and the Control Centre.
    private func remote(_ c: MPRemoteCommandCenter) {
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

    /// The poster for the AirPlay window, the locked screen and the Control Centre.
    private func setArt(_ url: String) {
        if url == artOf { return }
        artOf = url; art = nil
        if url.isEmpty { return }
        poster(url) { [weak self] i in
            guard let s = self, s.artOf == url else { return }
            guard let i = i, i.size.width > 0, i.size.height > 0 else { s.artOf = ""; return }
            s.art = MPMediaItemArtwork(boundsSize: i.size) { _ in i }
        }
    }

    private var cardKey = "", cardPos = 0.0, cardAt = Date()
    private func updateNowPlaying(_ pos: Double, _ dur: Double) {
        var i: [String: Any] = [MPMediaItemPropertyTitle: title.isEmpty ? "NextView" : title,
                                MPNowPlayingInfoPropertyElapsedPlaybackTime: pos,
                                MPNowPlayingInfoPropertyPlaybackRate: wantPlay ? Double(speed) : 0.0]
        if dur > 0 { i[MPMediaItemPropertyPlaybackDuration] = dur }
        // (a TV that gets the picture of a poster shows that instead of the film: only once the film is there)
        let there = !tvRoute || ((player as? Apple)?.external ?? false)
        if there, let a = art { i[MPMediaItemPropertyArtwork] = a }
        i[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        // Told only when something changed (iOS counts the time on by itself): told all the time it may drop the buttons.
        let key = "\(title)|\(Int(dur))|\(wantPlay)|\(there && art != nil)|\(speed)"
        let due = cardPos + (wantPlay ? Date().timeIntervalSince(cardAt) * Double(speed) : 0)
        if key == cardKey && abs(due - pos) < 1.5 && MPNowPlayingInfoCenter.default().nowPlayingInfo != nil { return }
        cardKey = key; cardPos = pos; cardAt = Date()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = i
    }
}
