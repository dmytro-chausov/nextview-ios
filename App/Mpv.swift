import UIKit
import Libmpv

/// Where mpv draws. The layer keeps one size (that of the film, as sharp as the screen can show) and is only scaled into its
/// place: turning the phone or full screen needs nothing from mpv.
final class MpvLayer: CAMetalLayer {
    // MoltenVK sets 1x1 for a moment to push a picture out: that would flicker and may stay so.
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1 && newValue.height > 1 { super.drawableSize = newValue } }
    }
    // iOS takes this only on the main thread; nobody waits for it (the main thread may be busy).
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue } else { DispatchQueue.main.async { super.wantsExtendedDynamicRangeContent = newValue } }
        }
    }
}

final class MpvView: UIView {
    let film = MpvLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        film.contentsScale = 1
        film.framebufferOnly = true
        film.isOpaque = true
        film.backgroundColor = UIColor.black.cgColor
        film.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.addSublayer(film)
        canvas(1920, 1080)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Before mpv makes its picture: the shape of the film, in the points of the screen's long side.
    func canvas(_ w: Double, _ h: Double) {
        guard w > 0, h > 0 else { return }
        let b = UIScreen.main.nativeBounds, long = max(b.width, b.height)
        let k = long / max(w, h)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        film.bounds = CGRect(x: 0, y: 0, width: max(2, (w * k / 2).rounded() * 2), height: max(2, (h * k / 2).rounded() * 2))
        film.drawableSize = film.bounds.size
        fit()
        CATransaction.commit()
    }

    override func layoutSubviews() { super.layoutSubviews(); CATransaction.begin(); CATransaction.setDisableActions(true); fit(); CATransaction.commit() }

    /// The page's button: the picture covers the whole place, what stands over is cut off.
    var filled = false { didSet { if filled != oldValue { CATransaction.begin(); CATransaction.setDisableActions(true); fit(); CATransaction.commit() } } }
    /// How much of the picture's height is cut off below (and above) then, in per cent: the subtitles mpv draws must stay above it.
    var onCut: (Int) -> Void = { _ in }
    private var cut = 0

    private func fit() {
        let s = film.bounds.size
        guard s.width > 0, s.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let a = bounds.width / s.width, b = bounds.height / s.height, k = filled ? max(a, b) : min(a, b)
        let c = filled && a > b ? Int(((1 - b / a) * 50).rounded(.up)) : 0
        if c != cut { cut = c; onCut(c) }
        film.position = CGPoint(x: bounds.midX, y: bounds.midY)
        film.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
    }
}

/// One film in mpv. The main thread never waits for mpv: orders go out without waiting, what mpv says is read by a thread of
/// its own and kept here.
final class Mpv: Engine {
    typealias State = PlayState
    let name = "mpv"

    let url: URL
    let view: MpvView
    /// On the main thread: its state changed (ended, error).
    var onState: (Engine) -> Void = { _ in }

    private var h: OpaquePointer?
    private let lock = NSLock()
    // Under `lock`:
    private var at = 0.0, stamp = Date(), moved = Date()   // the second told last and when; when it last went on
    private var target: Double?                            // on its way there (opened or sent)
    private var sent = Date()
    private var _ready = false, _paused: Bool, waitsForData = false, idle = true
    private var _speed = 1.0, _duration = 0.0, _cached = 0.0
    private var w = 0.0, ht = 0.0
    private var _state = State.opening
    private var shown = 0, lost = 0, seen = true           // pictures; seen: a picture is asked for at all
    private var _facts = "", longest = 0.0                 // for the statistics; the longest wait for the next picture
    private var asked = Date.distantPast                   // (only the thread of mpv) when the lost ones were read last
    private var closed = false
    private var hidden: DispatchSemaphore?

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    /// `aid`, `sid`: the number of the track in the file, 0 = mpv chooses / none.
    init(_ url: URL, view: MpvView, start: Double, aid: Int, sid: Int, paused: Bool, silent: Bool, speed: Double, volume: Double, agent: String) {
        self.url = url; self.view = view
        _paused = paused; _speed = speed; at = start; target = start
        guard let m = mpv_create() else { _state = .error; return }
        h = m
        var o: [String: String] = [
            "config": "no", "load-scripts": "no", "idle": "yes", "osd-level": "0", "input-default-bindings": "no", "keep-open": "no",
            "profile": "fast",
            "vo": "gpu-next", "gpu-api": "vulkan", "gpu-context": "moltenvk", "hwdec": "videotoolbox,videotoolbox-copy", "hwdec-threads": "2",
            "ao": "audiounit,avfoundation", "audio-exclusive": "yes",
            "target-colorspace-hint": "no", "video-rotate": "no",
            "hr-seek": "yes", "start": String(format: "%.3f", max(0, start)),
            "cache": "yes", "cache-secs": "240", "demuxer-max-bytes": "250MiB", "demuxer-max-back-bytes": "20MiB", "cache-pause-wait": "1.5",
            "network-timeout": "60", "volume-max": "300",
            "demuxer-lavf-o": "allowed_extensions=ALL,extension_picky=0",
            "aid": aid > 0 ? String(aid) : "auto", "sid": sid > 0 ? String(sid) : "no", "sub-auto": "no",
            "pause": paused ? "yes" : "no", "mute": silent ? "yes" : "no", "speed": String(speed), "volume": String(volume),
            "wid": String(Int(bitPattern: Unmanaged.passUnretained(view.film).toOpaque()))
        ]
        if !agent.isEmpty { o["user-agent"] = agent }
        // The profile first: it must not change what stands below.
        for (k, v) in o.sorted(by: { ($0.key == "profile" ? 0 : 1, $0.key) < ($1.key == "profile" ? 0 : 1, $1.key) }) {
            let r = mpv_set_option_string(m, k, v)
            if r < 0 { MpvLog.shared.add("option \(k): \(String(cString: mpv_error_string(r)))") }
        }
        mpv_request_log_messages(m, "warn")
        let r = mpv_initialize(m)
        if r < 0 { MpvLog.shared.add("start failed: \(String(cString: mpv_error_string(r)))"); _state = .error }
        for (n, f) in [("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("demuxer-cache-time", MPV_FORMAT_DOUBLE), ("speed", MPV_FORMAT_DOUBLE),
                       ("dwidth", MPV_FORMAT_DOUBLE), ("dheight", MPV_FORMAT_DOUBLE),
                       ("pause", MPV_FORMAT_FLAG), ("paused-for-cache", MPV_FORMAT_FLAG), ("core-idle", MPV_FORMAT_FLAG)] {
            mpv_observe_property(m, 0, n, f)
        }
        mpv_hook_add(m, 1, "on_preloaded", 0)
        // The thread keeps this object until mpv has gone.
        let t = Thread { self.listen(m) }
        t.name = "mpv"; t.qualityOfService = .userInitiated
        t.start()
        order(["loadfile", url.absoluteString])
        view.onCut = { [weak self] c in self?.put("sub-pos", String(100 - c)) }
    }

    // MARK: orders

    private func order(_ a: [String]) {
        guard let m = locked({ closed ? nil : h }) else { return }
        var c: [UnsafePointer<CChar>?] = a.map { UnsafePointer(strdup($0)) } + [nil]
        mpv_command_async(m, 0, &c)
        c.forEach { if let p = $0 { free(UnsafeMutablePointer(mutating: p)) } }
    }
    private func put(_ k: String, _ v: String) { order(["set", k, v]) }

    func play() { settle(); locked { _paused = false; moved = Date() }; put("pause", "no") }
    func pause() { settle(); locked { _paused = true }; put("pause", "yes") }
    func rate(_ r: Double) { settle(); locked { _speed = r }; put("speed", String(format: "%.4f", r)) }
    func mute(_ on: Bool) { put("mute", on ? "yes" : "no") }
    func volume(_ v: Double) { put("volume", String(v)) }
    /// The new track is not in memory yet: mpv reads the file again from here and stands for a moment. It goes on as soon as a little is there.
    func sound(_ aid: Int) {
        soundNo += 1
        let no = soundNo
        put("cache-pause-wait", "0.2")
        put("aid", aid > 0 ? String(aid) : "auto")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if let s = self, s.soundNo == no { s.put("cache-pause-wait", "1.5") } }
    }
    private var soundNo = 0
    func subtitles(_ sid: Int) { put("sid", sid > 0 ? String(sid) : "no") }
    /// The picture fills the view, what stands over is cut off.
    func fill(_ on: Bool) { view.filled = on }
    /// Without a picture (the app is not seen: iOS lets nobody draw then) or with it again.
    func picture(_ on: Bool) { locked { seen = on }; put("vid", on ? "auto" : "no") }
    /// The app goes out of sight: whoever still draws after this is stopped by iOS, and the sound with it. So the main thread
    /// waits here (for a moment at most) until mpv has let go of the picture.
    func hide() {
        guard let m = locked({ closed ? nil : h }) else { return }
        locked { seen = false }
        let s = DispatchSemaphore(value: 0)
        locked { hidden = s }
        let words: [String] = ["set", "vid", "no"]
        var c: [UnsafePointer<CChar>?] = words.map { UnsafePointer(strdup($0)) } + [nil]
        mpv_command_async(m, 7, &c)
        c.forEach { if let p = $0 { free(UnsafeMutablePointer(mutating: p)) } }
        let ok = s.wait(timeout: .now() + 1.5) == .success
        if !ok { MpvLog.shared.add("the picture was not let go in time") }
    }
    func seek(_ t: Double) {
        locked { at = t; stamp = Date(); moved = Date(); target = t; sent = Date() }
        order(["seek", String(format: "%.3f", max(0, t)), "absolute+exact"])
    }
    func close() {
        order(["quit"])
        locked { closed = true; _state = .closed }
    }

    // MARK: what is known

    private func settle() { let p = position; locked { at = p; stamp = Date() } }

    /// The second that is seen now. mpv tells it with every picture; between two of them it is counted on.
    var position: Double {
        locked {
            if let t = target { return t }
            if _paused || idle || waitsForData { return at }
            return at + min(0.5, Date().timeIntervalSince(stamp)) * _speed
        }
    }
    var ready: Bool { locked { _ready } }                    // its first picture is there
    var moving: Bool { locked { target != nil } }            // on its way to a place
    var paused: Bool { locked { _paused } }
    var runs: Bool { locked { !_paused && !idle && target == nil } }
    var duration: Double { locked { _duration } }
    /// The film is loaded up to this second.
    var loadedTo: Double { locked { max(_cached, at) } }
    var size: CGSize { locked { CGSize(width: w, height: ht) } }
    var state: State { locked { _state == .opening && _ready ? (_paused ? .paused : waitsForData ? .buffering : .playing) : _state } }
    var frames: (shown: Int, lost: Int) { locked { (shown, lost) } }
    /// How it plays, for the statistics; the longest gap between two pictures is counted anew after each look.
    func facts() -> String { locked { defer { longest = 0 }; return _facts + String(format: ", longest gap %.0f ms", longest * 1000) } }
    /// For how many seconds it has not gone on although it should.
    var stands: Double { locked { _paused || target != nil || !_ready ? 0 : Date().timeIntervalSince(moved) } }

    // MARK: mpv speaks

    private func number(_ m: OpaquePointer, _ n: String) -> Double? {
        var d = 0.0
        return mpv_get_property(m, n, MPV_FORMAT_DOUBLE, &d) >= 0 ? d : nil
    }
    private func text(_ m: OpaquePointer, _ n: String) -> String? {
        guard let c = mpv_get_property_string(m, n) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    private func listen(_ m: OpaquePointer) {
        while true {
            guard let e = mpv_wait_event(m, -1) else { continue }
            switch e.pointee.event_id {
            case MPV_EVENT_SHUTDOWN:
                locked { closed = true; h = nil }
                mpv_terminate_destroy(m)
                let v = view
                DispatchQueue.main.async { v.removeFromSuperview() } // the last to hold the layer
                return
            case MPV_EVENT_HOOK:
                if let d = e.pointee.data {
                    let id = d.assumingMemoryBound(to: mpv_event_hook.self).pointee.id
                    shape(m)
                    mpv_hook_continue(m, id)
                }
            case MPV_EVENT_PLAYBACK_RESTART:
                let t = number(m, "time-pos")
                locked {
                    // An answer to an older jump does not count.
                    if let a = t, let g = target, abs(a - g) > 3, Date().timeIntervalSince(sent) < 8 { return }
                    target = nil; _ready = true
                    if let a = t { at = a }
                    stamp = Date(); moved = Date()
                }
            case MPV_EVENT_END_FILE:
                guard let d = e.pointee.data else { break }
                let f = d.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if f.reason == MPV_END_FILE_REASON_EOF { over(.ended) }
                else if f.reason == MPV_END_FILE_REASON_ERROR {
                    MpvLog.shared.add("failed: \(String(cString: mpv_error_string(f.error)))")
                    over(.error)
                }
            case MPV_EVENT_COMMAND_REPLY where e.pointee.reply_userdata == 7:
                let end = Date().addingTimeInterval(1.4)
                while text(m, "current-vo") != nil && Date() < end { usleep(3000) }
                let s: DispatchSemaphore? = locked { defer { hidden = nil }; return hidden }
                s?.signal()
            case MPV_EVENT_LOG_MESSAGE:
                // (one that is being closed gets nothing any more and says so: no fault of the film)
                if let d = e.pointee.data, !locked({ closed }) {
                    let l = d.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                    MpvLog.shared.add(String(cString: l.prefix) + ": " + String(cString: l.text).trimmingCharacters(in: .whitespacesAndNewlines))
                }
            case MPV_EVENT_PROPERTY_CHANGE:
                if let d = e.pointee.data { told(m, d.assumingMemoryBound(to: mpv_event_property.self).pointee) }
            default: break
            }
        }
    }

    private func over(_ s: State) {
        locked { _state = s }
        DispatchQueue.main.async { self.onState(self) }
    }

    /// The file is known, its picture is not made yet: the layer gets the film's shape.
    private func shape(_ m: OpaquePointer) {
        for i in 0..<Int(number(m, "track-list/count") ?? 0) where text(m, "track-list/\(i)/type") == "video" && text(m, "track-list/\(i)/albumart") != "yes" {
            guard let a = number(m, "track-list/\(i)/demux-w"), let b = number(m, "track-list/\(i)/demux-h"), a > 0, b > 0 else { continue }
            let par = number(m, "track-list/\(i)/demux-par") ?? 1
            let turned = Int(number(m, "track-list/\(i)/demux-rotation") ?? 0) % 180 != 0
            let wide = a * (par > 0 ? par : 1)
            // (the main thread never waits for mpv, so waiting for it here is safe)
            DispatchQueue.main.sync { turned ? view.canvas(b, wide) : view.canvas(wide, b) }
            return
        }
    }

    private func told(_ m: OpaquePointer, _ p: mpv_event_property) {
        let n = String(cString: p.name)
        guard let d = p.data else { return }
        if p.format == MPV_FORMAT_FLAG {
            let on = d.assumingMemoryBound(to: Int32.self).pointee != 0
            locked {
                switch n {
                case "paused-for-cache": waitsForData = on; stamp = Date()
                case "core-idle": idle = on; stamp = Date()
                default: break // "pause" is what we said ourselves
                }
            }
            return
        }
        guard p.format == MPV_FORMAT_DOUBLE else { return }
        // mpv does not tell by itself how many pictures were lost: it is asked once a second.
        var gone: Int?
        if n == "time-pos" && Date().timeIntervalSince(asked) > 1 {
            asked = Date()
            let a = Int(number(m, "decoder-frame-drop-count") ?? 0), b = Int(number(m, "frame-drop-count") ?? 0)
            gone = a + b
            let hw = text(m, "hwdec-current") ?? "?"
            let t = "decoder \(hw == "no" ? "processor" : hw) \(text(m, "video-params/hw-pixelformat") ?? text(m, "video-params/pixelformat") ?? "") \(text(m, "video-params/gamma") ?? "")"
                + ", lost \(a)+\(b), late \(Int(number(m, "vo-delayed-frame-count") ?? 0))"
                + String(format: ", %.1f of %.1f fps, sound off by %.0f ms", number(m, "estimated-vf-fps") ?? 0, number(m, "container-fps") ?? 0, (number(m, "avsync") ?? 0) * 1000)
            locked { _facts = t }
        }
        let v = d.assumingMemoryBound(to: Double.self).pointee
        locked {
            switch n {
            case "time-pos":
                if let g = gone { lost = max(lost, g) }
                if target != nil {
                    // It plays on although the jump was not confirmed: then it is where it says.
                    if !_ready || Date().timeIntervalSince(sent) < 8 { return }
                    target = nil
                }
                // The second is told anew with every picture.
                if abs(v - at) > 0.001 { if seen && !_paused && !waitsForData && shown > 0 { longest = max(longest, Date().timeIntervalSince(moved)) }; moved = Date(); if seen { shown += 1 } }
                at = v; stamp = Date()
            case "duration": _duration = v
            case "demuxer-cache-time": _cached = v
            case "dwidth": w = v
            case "dheight": ht = v
            default: break
            }
        }
    }
}

/// mpv's own warnings: the last ones go into the statistics (without addresses).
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
