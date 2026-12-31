import AVFoundation
// One list holds the film several times: a change of subtitles is a jump of the running player into the next copy.
setbuf(stdout, nil)
let it = AVPlayerItem(url: URL(string: "http://127.0.0.1:8009/st/all.m3u8")!), D = 62.0
it.seek(to: CMTime(seconds: 30, preferredTimescale: 1000), completionHandler: nil)
it.preferredForwardBufferDuration = 120
let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]); it.add(out)
let P = AVPlayer(playerItem: it); P.isMuted = true; P.play()
var last = "", asked = Date(), step = 0
func jump(_ k: Double) { let at = P.currentTime().seconds.truncatingRemainder(dividingBy: D); asked = Date(); print(String(format: "APP jump to copy %.0f at %.2f, whole %.1f", k, at, it.duration.seconds)); P.seek(to: CMTime(seconds: k * D + at, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { ok in print(String(format: "APP seek done %d after %.2f s", ok ? 1 : 0, Date().timeIntervalSince(asked))) } }
Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
    var at = CMTime.zero; let q = it.currentTime()
    if out.hasNewPixelBuffer(forItemTime: q), let b = out.copyPixelBuffer(forItemTime: q, itemTimeForDisplay: &at) {
        CVPixelBufferLockBaseAddress(b, .readOnly); let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
        let c = p[2] > 128 ? "red" : p[1] > 80 ? "green" : p[0] > 128 ? "blue" : "?"; CVPixelBufferUnlockBaseAddress(b, .readOnly)
        if c != last { last = c; print(String(format: "APP picture %@ at film second %.2f (copy %d), %.2f s after the order", c, at.seconds.truncatingRemainder(dividingBy: D), Int(at.seconds / D), Date().timeIntervalSince(asked))) }
    }
    if it.status == .failed { print("APP failed", it.error!); exit(1) }
}
for (t, k) in [(4.0, 1.0), (8.0, 2.0), (12.0, 3.0), (16.0, 5.0)] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { jump(k) } }
DispatchQueue.main.asyncAfter(deadline: .now() + 20) { print("APP end at", P.currentTime().seconds, P.rate, P.timeControlStatus.rawValue); exit(0) }
RunLoop.main.run()
