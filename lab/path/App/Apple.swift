import AVKit

/// What Film needs of a player. Two of them: mpv for the films of the library, iOS' own one (Apple) for AirPlay, TV channels and
/// films cut into pieces beforehand (see Film.native).
protocol Engine: AnyObject {
    var url: URL { get }
    var name: String { get }
    var onState: (Engine) -> Void { get set }
    var position: Double { get }
    var ready: Bool { get }
    var moving: Bool { get }
    var paused: Bool { get }
    var runs: Bool { get }
    var duration: Double { get }
    var loadedTo: Double { get }
    var size: CGSize { get }
    var state: PlayState { get }
    var frames: (shown: Int, lost: Int) { get }
    var stands: Double { get }
    func play()
    func pause()
    func rate(_ r: Double)
    func mute(_ on: Bool)
    func volume(_ v: Double)
    func sound(_ aid: Int)
    func subtitles(_ sid: Int)
    func picture(_ on: Bool)
    func fill(_ k: Double)
    func hide()
    func seek(_ t: Double)
    func close()
    func facts() -> String
}

enum PlayState: String { case opening, buffering, playing, paused, ended, error, closed }

final class AppleView: UIView {
    /// "The film is on the TV", in the place of the picture.
    private var says: UILabel?
    func onTv(_ on: Bool) {
        if !on { says?.isHidden = true; return }
        if says == nil {
            let l = UILabel(frame: bounds)
            let t = ["ru": "Фильм идёт на телевизоре", "uk": "Відео йде на телевізорі"]
            l.text = t[String((Locale.preferredLanguages.first ?? "en").prefix(2)).lowercased()] ?? "Playing on the TV"
            l.textColor = UIColor(white: 1, alpha: 0.75)
            l.font = .systemFont(ofSize: 16, weight: .semibold)
            l.textAlignment = .center
            l.numberOfLines = 0
            l.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(l)
            says = l
        }
        says?.isHidden = false
    }
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var film: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// One film in the player of iOS. Everything here happens on the main thread.
final class Apple: NSObject, Engine, AVPictureInPictureControllerDelegate {
    let url: URL
    let view: AppleView
    let name = "iOS player"
    var onState: (Engine) -> Void = { _ in }
    /// The small window: open?, brought back into the page (not closed with its cross)?, why it did not open.
    var onWindow: (Bool, Bool, String) -> Void = { _, _, _ in }

    private let av: AVPlayer, item: AVPlayerItem
    private var pip: AVPictureInPictureController?
    private var obs: [NSKeyValueObservation] = []
    private var ends: [NSObjectProtocol] = []
    private var target: Double?, seekNo = 0, sent = Date()
    private var placed = false, seen = false, gone = false
    private var waitsSince: Date?
    private var speed: Double
    private var over: PlayState?
    private(set) var paused: Bool
    private(set) var why = ""
    private var asked = false, restored = false     // the small window: opened by the page's button; brought back
    private(set) var byItself = false               // it was opened by iOS, because the app went out of sight
    private var line = 0, lineNo = 0                // the subtitle a TV shows, by its place in the list (0 = none)
    private var shown = 0.0, countedAt = Date(), lost = 0, stalls = 0, logAt = Date.distantPast

    init(_ url: URL, view: AppleView, start: Double, paused: Bool, silent: Bool, speed: Double, volume: Double, tv: Bool = false, keep: Kept? = nil) {
        self.url = url; self.view = view; self.paused = paused; self.speed = speed
        item = AVPlayerItem(url: url)
        // For a TV the phone opens the film first: what it loads then is thrown away when the TV takes over, and it takes the line away
        // from the TV. So a little is enough, and much only when the film runs there (roomy()).
        item.preferredForwardBufferDuration = tv ? 6 : 120
        item.startsOnFirstEligibleVariant = true
        // For a TV the place is told before the film is handed over: else it shows the beginning first and jumps then.
        if tv && start > 1 { item.seek(to: CMTime(seconds: start, preferredTimescale: 1000), completionHandler: nil) }
        av = keep?.av ?? AVPlayer()
        // A TV fetches the film itself: only an address it can open without a login may go there, never the app's little server.
        av.allowsExternalPlayback = tv // (before it has the film: then that goes to the TV at once)
        av.replaceCurrentItem(with: item)
        super.init()
        target = start
        av.appliesMediaSelectionCriteriaAutomatically = false // the sound is chosen by the page
        av.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        av.isMuted = silent
        self.volume(volume)
        view.backgroundColor = .black
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.film.videoGravity = .resizeAspect
        view.film.player = av
        obs.append(item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in DispatchQueue.main.async { self?.look(start) } })
        obs.append(av.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.av.timeControlStatus != .waitingToPlayAtSpecifiedRate { self.waitsSince = nil }
                else if self.waitsSince == nil { self.waitsSince = Date() }
            }
        })
        let c = NotificationCenter.default
        ends.append(c.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in self?.finish(.ended, "") })
        ends.append(c.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] n in
            self?.finish(.error, (n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription ?? "stopped")
        })
        ends.append(c.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in self?.stalls += 1 })
    }

    /// A film on a TV gets another size or sound track: the player itself (and with it the connection to the TV) is handed on to the
    /// next one, only what it plays is replaced.
    struct Kept { let av: AVPlayer }
    func hand() -> Kept? {
        if gone || av.status == .failed { return nil }
        gone = true
        obs.forEach { $0.invalidate() }; obs = []
        ends.forEach { NotificationCenter.default.removeObserver($0) }; ends = []
        pip?.delegate = nil; pip = nil
        av.pause()
        view.film.player = nil
        view.removeFromSuperview()
        return Kept(av: av)
    }

    private func look(_ start: Double) {
        if gone || over != nil { return }
        if item.status == .failed {
            let e = item.error as NSError?
            let deep = (e?.userInfo[NSUnderlyingErrorKey] as? NSError).map { " < \($0.domain) \($0.code)" } ?? ""
            finish(.error, (e.map { "\($0.localizedDescription) (\($0.code))" } ?? "cannot play") + deep + (errors().isEmpty ? "" : ", " + errors().suffix(3).joined(separator: " | ")))
            return
        }
        guard item.status == .readyToPlay, !placed else { return }
        placed = true
        if av.allowsExternalPlayback && line > 0 { lines(line) }
        if let l = soundLater { soundLater = nil; sound(l.0, l.1) }
        // A jump may have been asked for while it was opening.
        let to = target ?? start
        if av.allowsExternalPlayback && copy == 0 && abs(item.currentTime().seconds - to) < 0.7 {
            // It stands there already: another jump would make the TV load the beginning twice.
            target = nil
            if !paused { play() }
            roomy()
            return
        }
        if av.allowsExternalPlayback && (to > 1 || copy > 0) {
            // On a TV it starts only when the place is reached (or after three seconds, whatever the TV says).
            holds = true
            seek(to) { [weak self] in self?.letGo() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.letGo() }
            return
        }
        seek(to)
        if !paused { play() }
    }

    /// The film waits for its place (TV).
    private var holds = false
    private func letGo() {
        if !holds || gone || over != nil { return }
        holds = false
        if !paused { play() }
        roomy()
    }
    /// The TV has the film: from now on as much in store as it can hold.
    private func roomy() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let s = self, !s.gone else { return }
            s.item.preferredForwardBufferDuration = 120
        }
    }

    private func finish(_ s: PlayState, _ w: String) {
        if gone || over != nil { return }
        over = s; why = w
        onState(self)
    }

    // MARK: orders

    func play() {
        paused = false
        av.defaultRate = Float(speed)
        if placed && !holds { av.play() }
    }
    func pause() { paused = true; av.pause() }
    func rate(_ r: Double) { speed = r; av.defaultRate = Float(r); if placed && !paused && !holds { av.rate = Float(r) } }
    func mute(_ on: Bool) { av.isMuted = on }
    func volume(_ v: Double) { av.volume = Float(max(0, min(100, v)) / 100) }
    func sound(_ aid: Int) { sound(aid) { _ in } }
    private var soundNo = 0, soundLater: (Int, (Bool) -> Void)?
    /// Another sound track of the running film, when the list has it (AuthProxy.allSounds: the names begin with their place). `done`: did it?
    func sound(_ aid: Int, _ done: @escaping (Bool) -> Void) {
        soundNo += 1
        let no = soundNo
        if gone || over != nil { done(false); return }
        if !placed { soundLater = (aid, done); return }
        item.asset.loadMediaSelectionGroup(for: .audible) { [weak self] g, _ in
            DispatchQueue.main.async {
                guard let s = self, !s.gone, s.soundNo == no else { return }
                guard let g = g, g.options.count > 1, let o = g.options.first(where: { Apple.name($0, begins: "\(aid). ") }) else { done(false); return }
                if s.item.currentMediaSelection.selectedMediaOption(in: g) != o { s.item.select(o, in: g) }
                done(true)
            }
        }
    }
    private static func name(_ o: AVMediaSelectionOption, begins: String) -> Bool {
        ([o.displayName] + AVMetadataItem.metadataItems(from: o.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).compactMap { $0.stringValue })
            .contains { $0.hasPrefix(begins) }
    }
    func subtitles(_ sid: Int) {}  // (the page draws them)
    // The list for a TV may hold the film several times, one after the other: a new size, sound or subtitle is a jump into the next copy.
    private var copies = 1
    private(set) var copy = 0
    /// The film is that many times in the list.
    func begin(copies n: Int) { copies = n }
    private var long: Double { let d = item.duration.seconds; return copies > 1 && d.isFinite && d > 0 ? d / Double(copies) : 0 }
    private var base: Double { Double(copy) * long }
    /// false: not possible now (the film is still loading)
    func jump(to k: Int) -> Bool {
        guard placed, !gone, over == nil, k > copy, k < copies, long > 0 else { return false }
        let at = position
        copy = k
        let t = Date()
        seek(at) { [weak self] in self?.goOn(k, t) }
        return true
    }
    /// The new copy is made while it is played, so iOS measures a slow line and waits long before it goes on: a few seconds are enough.
    private func goOn(_ k: Int, _ since: Date) {
        guard !gone, over == nil, copy == k, target == nil, !paused, av.timeControlStatus != .playing, Date().timeIntervalSince(since) < 20 else { return }
        if loadedTo - position >= 2.5 { av.playImmediately(atRate: Float(speed)); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.goOn(k, since) }
    }
    /// The end of the film inside such a list: iOS would go on with the next copy.
    func copyEnds() -> Bool {
        guard placed, target == nil, long > 1, av.currentTime().seconds - base >= long - 0.35 else { return false }
        av.pause(); finish(.ended, "")
        return true
    }
    /// The subtitles a TV shows (AirPlay): they are in the list itself, their names begin with their place ("2. English").
    func lines(_ n: Int) {
        line = n; lineNo += 1
        let no = lineNo
        guard placed, !gone else { return }
        item.asset.loadMediaSelectionGroup(for: .legible) { [weak self] g, _ in
            DispatchQueue.main.async {
                guard let s = self, let g = g, !s.gone, s.lineNo == no else { return }
                let all = AVMediaSelectionGroup.mediaSelectionOptions(from: g.options, withoutMediaCharacteristics: [.containsOnlyForcedSubtitles])
                let named = all.first { Apple.name($0, begins: "\(n). ") }
                s.item.select(n > 0 ? named ?? (n <= all.count ? all[n - 1] : nil) : nil, in: g)
            }
        }
    }
    /// Opened while the app is out of sight: without a picture from the start.
    func dark() { if !external { view.film.player = nil } }
    func fill(_ k: Double) { view.film.videoGravity = k > 0.99 ? .resizeAspectFill : .resizeAspect }
    func picture(_ on: Bool) { if on && !gone && view.film.player == nil { view.film.player = av } }
    /// The app goes out of sight: the sound goes on without a picture. (iOS stops a film whose picture still hangs on the
    /// screen's layer.) The small window, when it was opened with its button, stays.
    func hide() {
        if gone || windowOpen || external { return }
        view.film.player = nil
        for t in [0.1, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                guard let s = self, !s.gone, !s.paused, s.placed, s.over == nil, s.target == nil, s.view.film.player == nil, s.av.timeControlStatus == .paused else { return }
                s.av.play()
            }
        }
    }
    func seek(_ t: Double) { seek(t, {}) }
    private func seek(_ t: Double, _ done: @escaping () -> Void) {
        target = max(0, t); sent = Date()
        guard placed else { return }
        seekNo += 1
        let n = seekNo
        let to = long > 0 ? base + min(max(0, t), long - 0.5) : max(0, t)
        av.seek(to: CMTime(seconds: to, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { if let s = self, s.seekNo == n { s.target = nil; done() } }
        }
    }
    func close() {
        if gone { return }
        gone = true
        obs.forEach { $0.invalidate() }; obs = []
        ends.forEach { NotificationCenter.default.removeObserver($0) }; ends = []
        pip?.delegate = nil
        if windowOpen { pip?.stopPictureInPicture() }
        pip = nil
        av.pause()
        av.replaceCurrentItem(with: nil)
        av.allowsExternalPlayback = false // (the TV is let go)
        view.film.player = nil
        view.removeFromSuperview()
    }

    // MARK: what is known

    var position: Double {
        if let t = target { return t }
        let t = av.currentTime().seconds
        return t.isFinite ? max(0, long > 0 ? min(t - base, long) : t) : 0
    }
    var ready: Bool {
        if !seen && placed && target == nil && (view.film.isReadyForDisplay || (external && av.timeControlStatus != .waitingToPlayAtSpecifiedRate)) { seen = true }
        return seen
    }
    /// The picture goes to a TV now (AirPlay).
    var external: Bool { !gone && av.isExternalPlaybackActive }
    var moving: Bool { target != nil }
    var runs: Bool { target == nil && av.timeControlStatus == .playing }
    var duration: Double { if long > 0 { return long }; let d = item.duration.seconds; return d.isFinite ? max(0, d) : 0 }
    var loadedTo: Double {
        let p = position
        for v in item.loadedTimeRanges {
            let r = v.timeRangeValue
            if r.start.seconds - base <= p + 0.5 && r.end.seconds - base >= p { return long > 0 ? min(long, r.end.seconds - base) : r.end.seconds }
        }
        return p
    }
    var size: CGSize { item.presentationSize }
    var state: PlayState {
        if gone { return .closed }
        if let s = over { return s }
        if !ready { return .opening }
        return paused ? .paused : av.timeControlStatus == .waitingToPlayAtSpecifiedRate ? .buffering : .playing
    }
    /// It was stopped from outside: with the button of the small window, or because the headphones were pulled out.
    var stoppedOutside: Bool { ready && over == nil && target == nil && !paused && av.timeControlStatus == .paused }
    var startedOutside: Bool { ready && over == nil && target == nil && paused && av.timeControlStatus != .paused }

    var stands: Double {
        if paused || !seen || over != nil { return 0 }
        if target != nil { return max(0, Date().timeIntervalSince(sent) - 3) }
        return waitsSince.map { Date().timeIntervalSince($0) } ?? 0
    }

    private var fps: Double { Double(item.tracks.filter { $0.assetTrack?.mediaType == .video || $0.currentVideoFrameRate > 0 }.map { $0.currentVideoFrameRate }.max() ?? 0) }

    /// iOS tells how many pictures a second it shows; how many it lost stands in its log.
    var frames: (shown: Int, lost: Int) {
        let now = Date()
        if runs { shown += fps * min(1, now.timeIntervalSince(countedAt)) }
        countedAt = now
        if now.timeIntervalSince(logAt) > 2 {
            logAt = now
            lost = max(lost, item.accessLog()?.events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) } ?? 0)
        }
        return (Int(shown), lost)
    }

    func facts() -> String {
        let e = item.accessLog()?.events.last
        return String(format: "%.1f fps, lost %d, stalls %d", fps, lost, stalls) + (e.map { String(format: ", list %.1f of %.1f Mbit/s", max(0, $0.indicatedBitrate) / 1e6, max(0, $0.observedBitrate) / 1e6) } ?? "")
    }

    /// For the TV's log: what the connection brings and what the player waits for.
    func tvFacts() -> String {
        var out = "\(Int(size.width))x\(Int(size.height)), " + String(format: "%.0f s ahead", max(0, loadedTo - position))
        if let e = item.accessLog()?.events.last {
            out += String(format: ", needs %.1f, comes %.1f Mbit/s, stalls %d", max(0, e.indicatedBitrate) / 1e6, max(0, e.observedBitrate) / 1e6, max(0, e.numberOfStalls))
        }
        if let w = av.reasonForWaitingToPlay { out += ", waits: " + w.rawValue.replacingOccurrences(of: "AVPlayerWaiting", with: "") }
        return out
    }
    func errors() -> [String] {
        (item.errorLog()?.events ?? []).map { "\($0.errorStatusCode) \($0.errorDomain) \($0.errorComment ?? "")" }
    }

    // MARK: the small window

    /// It is the film that is seen now: only this one may have the small window. It opens with its button only; without it the sound goes on when the app is left.
    func front() {
        guard pip == nil, !gone, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        pip = AVPictureInPictureController(playerLayer: view.film)
        pip?.delegate = self
        pip?.canStartPictureInPictureAutomaticallyFromInline = false
    }
    /// It is not the one that is seen any more.
    func back() { pip?.delegate = nil; pip = nil }

    var windowOpen: Bool { pip?.isPictureInPictureActive ?? false }

    func window(_ show: Bool) {
        if !show { restored = true; pip?.stopPictureInPicture(); return }
        guard let p = pip else { onWindow(false, false, "not on this device"); return }
        asked = true
        start(p, 25)
    }

    private func start(_ p: AVPictureInPictureController, _ left: Int) {
        if gone || p !== pip || windowOpen { return }
        if p.isPictureInPicturePossible { p.startPictureInPicture(); return }
        if left == 0 { asked = false; onWindow(false, false, "iOS does not allow it now"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.start(p, left - 1) }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        byItself = !asked; asked = false; restored = false
        onWindow(true, false, "")
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        asked = false
        onWindow(false, true, error.localizedDescription)
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        restored = true; done(true)
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        let b = restored
        restored = false; byItself = false
        if !gone { onWindow(false, b, "") }
    }
}
