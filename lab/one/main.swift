import UIKit
import AVFoundation
setbuf(stdout, nil)
let H = "http://127.0.0.1:8009/apps/nextview/api/cast/", T0 = Date()
func say(_ s: String) { print(String(format: "APP %5.1f ", Date().timeIntervalSince(T0)) + s) }
class D: UIResponder, UIApplicationDelegate {
    var window: UIWindow?; let film = Film(); var last = "", no = false, long = false, evs = 0
    func nap(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    func val(_ k: String) -> String { guard let r = last.range(of: k + ":") else { return "?" }; return String(last[r.upperBound...].prefix { $0 != "," }) }
    func look(_ n: String) { say("   \(n): pos \(val("position").prefix(6)) size \(val("width"))x\(val("height")) paused \(val("paused")) seeking \(val("seeking")) seen \(val("seen"))") }
    func play(_ u: String, _ at: Double, sid: Int = 0, paused: Bool = false) { film.play(["url": H + u, "start": at, "fileId": 77, "id": 1, "aid": 1, "sid": sid, "paused": paused]) }
    func watch(_ n: String, _ size: String) async { // how long until the new size runs, and does the place go on?
        let t = Date(), p = Double(val("position")) ?? 0; var far = 0.0
        while Date().timeIntervalSince(t) < 12 { await nap(0.1); if let q = Double(val("position")) { far = max(far, abs(q - p - Date().timeIntervalSince(t))) }; if val("height") == size && val("seeking") == "false" { break } }
        say("\(n): \(val("height")) after \(String(format: "%.1f", Date().timeIntervalSince(t))) s, clock off by at most \(String(format: "%.1f", far)) s")
    }
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds); let vc = UIViewController(); window!.rootViewController = vc; window!.makeKeyAndVisible(); vc.view.backgroundColor = .red
        film.view.frame = CGRect(x: 0, y: 200, width: vc.view.bounds.width, height: vc.view.bounds.width * 9 / 16); vc.view.addSubview(film.view)
        film.webWidth = { vc.view.bounds.width }; film.hostBounds = { vc.view.bounds }; film.onLook = {}
        film.js = { [weak self] s in if s.contains("__nvState") { self?.last = s } else { say("JS " + String(s.prefix(160))) } }
        film.signed = { [weak self] url, id, aid, at, asIs, so, size, all, burn, stage, done in
            let st = stage.split(separator: "/").map(String.init), own = url.contains("/file/"), no = self?.no ?? false
            var w = st[0] + "/index.m3u8", x = own ? "&orig=1" : "&two=1"
            if st.count > 2 { var k = Int(st[1])! + 1; if (k % 2 == 0) != own { k += 1 }; w = st[0] + "/\(k)/set"; x = own ? "&orig=1" : "" }
            if no { x = "&why=index" }
            if self?.long ?? false { done(H + "stage/LONG/\(st[0])/index.m3u8?film=long&orig=1"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { done(H + "stage/T/" + w + String(format: "?start=%.2f", at) + "&q=\(own ? "h1080" : "h480")&audio=\(aid - 1)" + x) }
        }
        film.rect("{\"x\":0,\"y\":200,\"w\":\(vc.view.bounds.width),\"h\":\(vc.view.bounds.width * 9 / 16),\"iw\":\(vc.view.bounds.width)}")
        Task { @MainActor in
            await nap(2); say("film itself, from 12 s"); play("file/T", 12); await watch("first picture", "2160"); await nap(3); look("runs")
            for r in 0..<2 {
                say("smaller"); play("hls/T/index.m3u8?q=h480", Double(val("position")) ?? 0); await watch("smaller \(r)", "480"); await nap(3); look("runs")
                say("Original"); play("file/T", Double(val("position")) ?? 0); await watch("Original \(r)", "2160"); await nap(3); look("runs")
            }
            say("jump to 40"); film.command(["seek", 40]); await nap(2); look("after the jump")
            say("sound 2"); film.command(["set_property", "aid", 2]); await nap(3); look("sound 2")
            say("pause, smaller, play"); film.command(["set_property", "pause", true]); await nap(0.5); play("hls/T/index.m3u8?q=h480", Double(val("position")) ?? 0, paused: true); await nap(3); look("paused"); film.command(["set_property", "pause", false]); await nap(2); look("runs")
            say("all copies used: Original"); play("file/T", Double(val("position")) ?? 0); await watch("new list", "2160"); await nap(2); look("runs")
            say("begins smaller"); film.stop(); await nap(1); play("hls/T/index.m3u8?q=h480", 5); await watch("first picture", "480"); await nap(2); play("file/T", Double(val("position")) ?? 0); await watch("to Original", "2160"); await nap(1); look("runs")
            say("film of 2 h 25 from 4465 s"); film.stop(); long = true; play("file/T", 4465.5); await watch("first picture", "2160"); await nap(4); look("runs")
            if let r = last.range(of: "ev:[") { say("events " + String(last[r.upperBound...].prefix(1600))) }
            long = false; film.stop(); await nap(1); play("file/T", 8); await nap(3)
            say("subtitle made of pictures"); film.command(["set_property", "sid", 1]); await nap(1)
            say("a film without an index"); film.stop(); no = true; play("file/T", 5); await nap(2)
            if let r = last.range(of: "ev:[") { say("events " + String(last[r.upperBound...].prefix(1200))) }
            say("END"); exit(0)
        }
        return true
    }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(D.self))
