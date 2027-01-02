import UIKit
import AVFoundation
var labTv = false
let appVersion = "lab"
setbuf(stdout, nil)
let H = "http://127.0.0.1:8009/apps/nextview/api/cast/", T0 = Date(), H2 = H + "file/B"
func say(_ s: String) { print(String(format: "APP %6.1f ", Date().timeIntervalSince(T0)) + s) }
class D: UIResponder, UIApplicationDelegate {
    var window: UIWindow?; let film = Film(); var last = "", bad = 0, q = "film", stands = 0.0, jumps = 0, watching = false, lastPos = -1.0, lastAt = Date()
    func nap(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    func val(_ k: String) -> String { guard let r = last.range(of: k + ":") else { return "?" }; return String(last[r.upperBound...].prefix { $0 != "," }) }
    var pos: Double { Double(val("position")) ?? 0 }
    var ahead: Double { (Double(val("buffered")) ?? 0) - pos }
    var speed: String { last.range(of: "[0-9.]+ Mbit.{1,3}s, [0-9]+ s ahead", options: .regularExpression).map { String(last[$0]) } ?? "no speed yet" }
    func check(_ ok: Bool, _ s: String) { say((ok ? "OK   " : "FAIL ") + s); if !ok { bad += 1 } }
    func play(_ size: String) {
        q = size
        film.play(["url": H + (size == "film" ? "file/T" : "hls/T/index.m3u8?q=\(size)&start=" + String(format: "%.2f", pos)), "start": pos == 0 ? 20.0 : pos, "fileId": 77, "id": 1, "aid": 1, "sid": 0, "paused": false, "vsize": size == "film" ? 0 : Int(size.dropFirst())!])
    }
    /// Until the asked size is on the screen: seconds, how far the place jumped, how long the film stood.
    func change(_ n: String, _ size: String, _ h: String, within: Double) async {
        let t = Date(); stands = 0; jumps = 0; watching = true; play(size)
        while Date().timeIntervalSince(t) < 50 { await nap(0.1); if val("height") == h && val("seeking") == "false" && val("seen") == "true" { break } }
        let s = Date().timeIntervalSince(t)
        check(val("height") == h && s < within, String(format: "%@: new picture after %.1f s", n, s))
        say("     right after: \(speed)")
    }
    func watch(_ n: String, _ secs: Int, _ h: String) async {
        for i in 1...secs { await nap(1); if i % 2 == 0 { say("NOTE \(q) \(val("seeking") == "true" ? 1 : 0) \(val("height")) \(String(format: "%.1f", ahead)) \(speed)") } }
        check(val("height") == h && stands < 1 && jumps == 0, String(format: "%@: %d s watched, stood %.1f s, %d jumps, size %@, pos %.1f", n, secs, stands, jumps, val("height"), pos))
        stands = 0; jumps = 0
    }
    func told() {
        guard watching else { return }
        let p = pos, now = Date(), dt = now.timeIntervalSince(lastAt)
        if val("paused") == "false" && lastPos >= 0 && dt < 3 {
            if p - lastPos < dt * 0.3 { stands += dt }
            if abs(p - lastPos - dt) > 1.5 { jumps += 1; say("     jump \(String(format: "%.1f", lastPos)) -> \(String(format: "%.1f", p)) in \(String(format: "%.1f", dt)) s") }
        }
        if dt > 0.2 || lastPos < 0 { lastPos = p; lastAt = now }
    }
    /// The film on the TV (the simulator has none: the app is told it is there): subtitles on, off and on again in ONE connection.
    var opened = 0
    func sub(_ n: String, _ on: Bool, _ h: String) async {
        let was = opened, t = Date(); film.command(["tvsub", on ? 1 : 0, 2, 0, on ? "emb-\(n.contains("other") ? 1 : 0)" : ""])
        var got = -1.0, lp = pos, stood = 0.0, lt = Date(), moved = Date()
        while Date().timeIntervalSince(t) < 24 {
            await nap(0.1); let p = pos, now = Date()
            if abs(p - lp) > 0.05 { moved = now } else if now.timeIntervalSince(moved) > 0.8 { stood += now.timeIntervalSince(lt) }
            lp = p; lt = now
            if got < 0 && val("height") == h && val("seeking") == "false" { got = now.timeIntervalSince(t) }
        }
        check((got >= 0 || n.contains("other")) && stood < 5 && opened == was, String(format: "TV, %@: new picture after %.1f s, stood %.1f s, size %@, %d new connections, pos %.1f", n, got, stood, val("height"), opened - was, pos))
    }
    func tv() async {
        film.signed = { [weak self] _, _, _, at, _, so, _, _, burn, stage, done in
            let p = stage.split(separator: "/").map(String.init), subs = burn.isEmpty ? "" : "&burn=\(burn)&so=\(so ?? 0)"
            if p.count < 2 { done(nil); return }
            let first = p[1] == "0" && (p.count < 3 || p[2] == "t" || p[2] == "x")
            if first { self?.opened += 1; say("     the TV is connected anew (\(p[2]))") }
            let orig = first && burn.isEmpty && p[2] != "x" ? "&orig=1" : ""
            done(H + "stage/T/\(p[0])/" + (first ? "index.m3u8" : "\(Int(p[1])! + 1)/set") + String(format: "?start=%.2f", at) + "&q=h1440&audio=0" + subs + orig)
        }
        film.command(["seek", 2]); await nap(2)
        film.command(["tvsub", 1, 2, 0, "emb-0"]); labTv = true
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
        let on = Date(), at0 = pos
        for _ in 0..<250 { await nap(0.1); if val("tv") == "true" && val("height") == "360" && val("seen") == "true" && val("paused") == "true" { break } }
        check(val("paused") == "true" && abs(pos - at0) < 4, String(format: "TV: the film paused itself there after %.1f s, %.1f -> %.1f", Date().timeIntervalSince(on), at0, pos))
        let stood = pos; await nap(5)
        check(val("paused") == "true" && abs(pos - stood) < 0.3, String(format: "TV: it waits, %.1f -> %.1f, %.0f s loaded", stood, pos, ahead))
        film.command(["set_property", "pause", false]); await nap(3)
        check(val("paused") == "false" && pos > stood + 1, String(format: "TV: play goes on, pos %.1f", pos))
        check(val("height") == "360" && opened == 1, "TV: the film with subtitles, size \(val("height")), \(opened) connection"); await nap(4)
        await sub("subtitles off", false, "240"); await sub("subtitles on", true, "360"); await sub("other subtitles", true, "360"); await sub("off again", false, "240")
        film.command(["seek", 30]); let t = Date(); var ok = false; while Date().timeIntervalSince(t) < 25 { await nap(0.1); if pos > 31.5 && val("seeking") == "false" { ok = true; break } }
        check(ok, String(format: "TV: a jump back to 30: went on after %.1f s, pos %.1f", Date().timeIntervalSince(t), pos)); await sub("subtitles on after the jump", true, "360")
        if let r = last.range(of: "ev:[") { say("events " + String(last[r.upperBound...].prefix(2500))) }
    }
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds); let vc = UIViewController(); window!.rootViewController = vc; window!.makeKeyAndVisible()
        film.view.frame = CGRect(x: 0, y: 200, width: vc.view.bounds.width, height: vc.view.bounds.width * 9 / 16); vc.view.addSubview(film.view)
        film.webWidth = { vc.view.bounds.width }; film.hostBounds = { vc.view.bounds }
        film.js = { [weak self] s in if s.contains("__nvState") { self?.last = s; self?.told() } else { say("JS " + String(s.prefix(200))) } }
        film.rect("{\"x\":0,\"y\":200,\"w\":\(vc.view.bounds.width),\"h\":\(vc.view.bounds.width * 9 / 16),\"iw\":\(vc.view.bounds.width)}")
        Task { @MainActor in
            await nap(2)
            await change("film opens", "film", "720", within: 12); await nap(8); stands = 0; jumps = 0
            if CommandLine.arguments.contains("fill") {
                let vc = window!.rootViewController!, W = vc.view.bounds.width, H = (W * 375 / 812).rounded()
                watching = false; film.hostBounds = { CGRect(x: 0, y: 200, width: W, height: H) }
                film.rect("{\"x\":0,\"y\":200,\"w\":\(W),\"h\":\(H),\"iw\":\(W)}")
                await nap(1); check(film.wide, "the film is over the whole screen"); await nap(13)
                check(!last.contains("black bars in the film: 1"), "a film without bars stays as it is"); say("SHOT1"); await nap(4)
                film.fill(true); await nap(1); say("SHOT2"); await nap(4); film.fill(false)
                film.play(["url": H2, "start": 20.0, "fileId": 78, "id": 2, "aid": 1, "sid": 0, "paused": false, "vsize": 0])
                await nap(16); say("SHOT3"); await nap(4)
                check(last.contains("black bars in the film: 12"), "the bars are found"); film.fill(false); await nap(1); say("SHOT4"); await nap(5)
                if let r = last.range(of: "ev:[") { say("events " + String(last[r.upperBound...].prefix(1500))) }
                say("RESULT \(bad == 0 ? "all good" : "\(bad) failed")"); exit(0)
            }
            if CommandLine.arguments.contains("small") {
                film.signed = { _, _, _, at, _, _, _, _, _, stage, done in done(H + "stage/T/" + String(stage.prefix(16)) + String(format: "/index.m3u8?start=%.2f&q=h1440&audio=0", at)) }
                let t = Date(); stands = 0; jumps = 0; lastPos = -1; watching = true; film.smallWindow(true)
                for _ in 0..<300 { await nap(0.1); if val("height") == "240" && val("seen") == "true" { break } }
                check(val("height") == "240" && stands < 1 && jumps == 0, String(format: "iOS' player has the film after %.1f s, stood %.1f s, %d jumps, pos %.1f", Date().timeIntervalSince(t), stands, jumps, pos))
                let b = Date(); stands = 0; jumps = 0
                for _ in 0..<300 { await nap(0.1); if val("height") == "720" { break } }
                check(val("height") == "720" && stands < 1 && jumps == 0, String(format: "mpv has it back after %.1f s, stood %.1f s, %d jumps, pos %.1f", Date().timeIntervalSince(b), stands, jumps, pos))
                await watch("after the small window", 8, "720")
                watching = false; film.command(["set_property", "pause", true]); await nap(1); let p0 = pos; film.smallWindow(true)
                for _ in 0..<200 { await nap(0.1); if val("height") == "240" { break } }
                check(val("height") == "240" && abs(pos - p0) < 0.3, "paused: iOS' player has it, \(p0) -> \(pos)")
                for _ in 0..<200 { await nap(0.1); if val("height") == "720" { break } }
                check(val("height") == "720" && abs(pos - p0) < 0.3 && val("paused") == "true", "paused: mpv has it back, \(p0) -> \(pos)")
                if let r = last.range(of: "ev:[") { say("events " + String(last[r.upperBound...].prefix(1800))) }
                say("RESULT \(bad == 0 ? "all good" : "\(bad) failed")"); exit(0)
            }
            if CommandLine.arguments.contains("tv") { watching = false; await tv(); say("RESULT \(bad == 0 ? "all good" : "\(bad) failed")"); exit(0) }
            await change("to 2K", "h1440", "360", within: 22); await watch("2K", 40, "360")
            await change("back to the film", "film", "720", within: 15); await watch("film", 8, "720")
            watching = false; film.command(["seek", 30]); await nap(4); check(abs(pos - 34) < 2.5 && val("seeking") == "false", "jump back to 30: pos \(val("position"))"); lastPos = -1; watching = true
            await change("to SD", "h480", "240", within: 15); await watch("SD", 8, "240")
            watching = false; say("BACKGROUND"); let p0 = pos, t0 = Date(); await nap(14)
            check(abs(pos - p0 - Date().timeIntervalSince(t0)) < 3, String(format: "away and back: went on by %.1f s in %.1f s", pos - p0, Date().timeIntervalSince(t0)))
            await nap(2); lastPos = -1; stands = 0; jumps = 0; watching = true; await watch("after coming back", 6, "240")
            if let r = last.range(of: "ev:[") { say("events " + String(last[r.upperBound...].prefix(1800))) }
            say("RESULT \(bad == 0 ? "all good" : "\(bad) failed")"); exit(0)
        }
        return true
    }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(D.self))
