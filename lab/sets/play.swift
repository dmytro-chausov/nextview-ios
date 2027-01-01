import AVFoundation
setbuf(stdout, nil)
let P = AVPlayer(); P.isMuted = true
func one(_ name: String, next: @escaping () -> Void) {
    let it = AVPlayerItem(url: URL(string: "http://127.0.0.1:8009/lab/sets/\(name).m3u8")!), out = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    it.add(out); P.replaceCurrentItem(with: it); P.play(); var n = 0, w = 0
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
        w += 1; var at = CMTime.zero; let q = it.currentTime()
        if out.hasNewPixelBuffer(forItemTime: q), out.copyPixelBuffer(forItemTime: q, itemTimeForDisplay: &at) != nil { n += 1 }
        if n >= 20 || w > 300 || it.status == .failed {
            t.invalidate(); let e = it.error as NSError?, u = e?.userInfo[NSUnderlyingErrorKey] as? NSError
            print("APP", name, "pictures", n, "size", it.presentationSize, "status", it.status.rawValue, e.map { "\($0.domain) \($0.code)" } ?? "no error", u.map { "\($0.domain) \($0.code)" } ?? "")
            for l in it.errorLog()?.events ?? [] { print("APP log", l.errorDomain, l.errorStatusCode, l.errorComment ?? "") }
            next() }
    }
}
one("empty") { one("full") { one("empty") { exit(0) } } }
RunLoop.main.run(until: Date(timeIntervalSinceNow: 60))
