import UIKit
import WebKit
import AVFoundation
let B = "http://127.0.0.1:8099"
class D: UIResponder, UIApplicationDelegate {
    var window: UIWindow?, web: WKWebView!, av: AVPlayer?
    func say(_ s: String) { print("APP " + s); fflush(stdout) }
    func all() async -> [HTTPCookie] { await WKWebsiteDataStore.default().httpCookieStore.allCookies() }
    func nap(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    func mark(_ n: String) async {
        func list(_ c: [HTTPCookie]) -> String { let a: [String] = c.map { $0.name + "=" + $0.value }; return a.sorted().joined(separator: " ") }
        let w: String = list(await all()), h: String = list(HTTPCookieStorage.shared.cookies ?? [])
        say("--- \(n) | web: \(w) | shared: \(h)")
        _ = try? await web.callAsyncJavaScript("const r=await fetch('/check?'+n);return r.status", arguments: ["n": n.prefix(1) + ""], in: nil, contentWorld: .page)
    }
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds); let vc = UIViewController(); window!.rootViewController = vc; window!.makeKeyAndVisible()
        web = WKWebView(frame: vc.view.bounds); vc.view.addSubview(web)
        Task { @MainActor in
            for (k, name) in ["plain", "with the page's cookies", "own Cookie header", "empty cookie list"].enumerated() {
                for c in await all() { await WKWebsiteDataStore.default().httpCookieStore.deleteCookie(c) }
                HTTPCookieStorage.shared.cookies?.forEach { HTTPCookieStorage.shared.deleteCookie($0) }
                await nap(1)
                web.load(URLRequest(url: URL(string: B + "/page")!)); await nap(3)
                await mark("\(k) before: " + name)
                var opt: [String: Any] = [:]
                if k == 1 { opt[AVURLAssetHTTPCookiesKey] = await all() }
                if k == 2 { opt["AVURLAssetHTTPHeaderFieldsKey"] = ["Cookie": "none=1"] }
                if k == 3 { opt[AVURLAssetHTTPCookiesKey] = [HTTPCookie]() }
                av = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: URL(string: B + "/master.m3u8?k=\(k)")!, options: opt))); av!.isMuted = true; av!.play()
                await nap(6); say("status \(av!.currentItem!.status.rawValue) at \(av!.currentTime().seconds)"); av!.replaceCurrentItem(with: nil); await nap(1)
                await mark("\(k) after: " + name)
            }
            say("END"); exit(0)
        }
        return true
    }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(D.self))
