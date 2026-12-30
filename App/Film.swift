import UIKit
import MobileVLCKit
import MediaPlayer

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
        let a = (p.audioTrackNames as? [Any])?.map { "\($0)" }.joined(separator: ",") ?? ""
        return "state=\(stateName(p)) playing=\(p.isPlaying) time=\(p.time.intValue)ms len=\(p.media?.length.intValue ?? 0)ms size=\(Int(p.videoSize.width))x\(Int(p.videoSize.height)) seen=\(seen) audio=[\(a)] log=\(VLCLog.shared.tail())"
    }

    // MARK: play

    func play(_ o: [String: Any]) {
        let url = (o["url"] as? String) ?? ""
        let id = (o["id"] as? NSNumber)?.intValue ?? 0
        let start = (o["start"] as? NSNumber)?.doubleValue ?? 0
        let paused = (o["paused"] as? Bool) ?? false
        let aid = (o["aid"] as? NSNumber)?.intValue ?? 0
        playId = id
        title = (o["title"] as? String) ?? title
        wantSid = max(0, (o["sid"] as? NSNumber)?.intValue ?? 0)
        wantSlang = (o["slang"] as? String) ?? ""
        wantScount = (o["scount"] as? NSNumber)?.intValue ?? 0
        hideLater(false)
        if let p = player, url == curUrl {
            // The very same stream goes on: only the settings change.
            let here = abs(start - Double(p.time.intValue) / 1000) < 4
            if here {
                wantAid = aid; aidDone = false; sidDone = false
                setPause(paused)
                applyTracks()
                tell()
                return
            }
        }
        drop()
        curUrl = url
        wantAid = aid; aidDone = false; sidDone = false
        seen = false; seeking = false; pauseSeq = 0; seekSeq = 0
        wantPlay = !paused
        note = "opening"
        opened = Date()
        VLCLog.shared.clear()
        noPictureAt = url.contains("/hls/") ? 45 : 20
        guard let u0 = URL(string: url.replacingOccurrences(of: "&amp;", with: "&")) else { end(true, "bad address"); return }
        // The person's own server wants the signed-in session: the player asks the app's little server, which adds it.
        authFailed = false
        let u = AuthProxy.shared.wrap(u0)
        let p = VLCMediaPlayer()
        p.delegate = self
        p.drawable = view
        let m = VLCMedia(url: u)
        var opts: [String: Any] = ["network-caching": 3000, "http-reconnect": true]
        if !userAgent.isEmpty { opts["http-user-agent"] = userAgent }
        if start > 1 { opts["start-time"] = start }
        m.addOptions(opts)
        p.media = m
        player = p
        if view.frame.width < 2 { view.frame = hostBounds() }
        view.isHidden = false
        view.alpha = placed ? 1 : 0.01
        p.play()
        if paused { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.setPause(true) } }
        applyVolume()
        UIApplication.shared.isIdleTimerDisabled = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(timeInterval: 0.25, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        setupRemote()
        place()
    }

    private func setPause(_ pause: Bool) {
        guard let p = player else { return }
        if wantPlay == pause { pauseSeq += 1 }
        wantPlay = !pause
        if pause { if p.isPlaying { p.pause() } } else { if !p.isPlaying { p.play() } }
    }

    // MARK: commands from the page

    func command(_ c: [Any]) {
        guard let p = player, let name = c.first as? String else { return }
        if name == "seek" {
            if c.count > 1, let t = (c[1] as? NSNumber)?.doubleValue, t >= 0 {
                seekSeq += 1; seeking = true
                p.time = VLCTime(int: Int32(min(Double(Int32.max / 2), t * 1000)))
            }
            return
        }
        guard name == "set_property", c.count > 2, let prop = c[1] as? String else { return }
        let v = c[2]
        switch prop {
        case "pause": setPause((v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false))
        case "speed":
            if let s = (v as? NSNumber)?.doubleValue, s >= 0.25, s <= 4 { p.rate = Float(s) }
        case "mute": muted = (v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false); applyVolume()
        case "volume":
            volume = max(0, min(300, (v as? NSNumber)?.doubleValue ?? 100)); applyVolume()
        case "aid":
            wantAid = (v as? NSNumber)?.intValue ?? 0; aidDone = false; applyTracks()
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
        default: break // vsize / vkbps / vmax: the page picks the address of the size itself
        }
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
        let pos = Double(max(0, p.time.intValue)) / 1000
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        if !seen {
            if size.width > 0 && size.height > 0 && (p.isPlaying || pos > 0) {
                seen = true; note = "ready"
                place(); onLook()
            } else if Date().timeIntervalSince(opened) > noPictureAt {
                end(true, "no picture in \(Int(noPictureAt)) s, VLC: " + stateName(p) + " " + VLCLog.shared.tail().replacingOccurrences(of: "\"", with: "'"))
                return
            }
        }
        if p.isPlaying { seeking = false }
        applyTracks()
        tell()
        updateNowPlaying(pos, dur)
    }

    private func tell() {
        guard let p = player else { return }
        let pos = Double(max(0, p.time.intValue)) / 1000
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        let size = p.videoSize
        let at = Int(Date().timeIntervalSince1970 * 1000)
        let info = "\(note) · VLC in the app: \(stateName(p)) \(Int(Date().timeIntervalSince(opened)))s" + (VLCLog.shared.tail().isEmpty ? "" : " · log: " + VLCLog.shared.tail())
        let noteJs = (try? JSONSerialization.data(withJSONObject: [info])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let s = "window.__nvState&&window.__nvState({position:\(pos),at:\(at),paused:\(wantPlay ? "false" : "true"),speed:\(Double(p.rate)),duration:\(dur),pauseSeq:\(pauseSeq),seekSeq:\(seekSeq),seeking:\(seeking ? "true" : "false"),buffered:\(pos + 10),seen:\(seen ? "true" : "false"),width:\(Int(size.width)),height:\(Int(size.height)),frames:0,dropped:0,ev:[],note:\(noteJs)})"
        js(s)
    }

    // MARK: ending

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let p = self.player else { return }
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
        let pos = Double(max(0, p.time.intValue)) / 1000
        let dur = Double(p.media?.length.intValue ?? 0) / 1000
        let id = playId
        drop()
        let extra = failed ? ",failed:true,reason:\"\(reason)\"" : ""
        js("window.__nvDone&&window.__nvDone(\(id),{position:\(pos),duration:\(dur)\(extra)})")
    }

    /// The page ends the film itself, so it is not told.
    func stop() { drop() }

    func drop() {
        timer?.invalidate(); timer = nil
        if let p = player {
            p.delegate = nil
            p.stop()
            p.drawable = nil
        }
        player = nil
        curUrl = ""
        seen = false
        view.isHidden = true
        UIApplication.shared.isIdleTimerDisabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        hideWork?.cancel()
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
        command(["seek", Double(p.time.intValue) / 1000 + d])
    }

    private func updateNowPlaying(_ pos: Double, _ dur: Double) {
        var i: [String: Any] = [MPMediaItemPropertyTitle: title.isEmpty ? "NextView" : title,
                                MPNowPlayingInfoPropertyElapsedPlaybackTime: pos,
                                MPNowPlayingInfoPropertyPlaybackRate: wantPlay ? 1.0 : 0.0]
        if dur > 0 { i[MPMediaItemPropertyPlaybackDuration] = dur }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = i
    }
}
