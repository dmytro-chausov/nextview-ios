import UIKit
import AVFoundation
let appVersion = "lab"
setbuf(stdout, nil)
let H = "http://127.0.0.1:8009/apps/nextview/api/cast/", T0 = Date()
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
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds); let vc = UIViewController(); window!.rootViewController = vc; window!.makeKeyAndVisible()
        film.view.frame = CGRect(x: 0, y: 200, width: vc.view.bounds.width, height: vc.view.bounds.width * 9 / 16); vc.view.addSubview(film.view)
        film.webWidth = { vc.view.bounds.width }; film.hostBounds = { vc.view.bounds }
        film.js = { [weak self] s in if s.contains("__nvState") { self?.last = s; self?.told() } else { say("JS " + String(s.prefix(200))) } }
        film.rect("{\"x\":0,\"y\":200,\"w\":\(vc.view.bounds.width),\"h\":\(vc.view.bounds.width * 9 / 16),\"iw\":\(vc.view.bounds.width)}")
        Task { @MainActor in
            await nap(2)
            await change("film opens", "film", "720", within: 8); await nap(8); stands = 0; jumps = 0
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
