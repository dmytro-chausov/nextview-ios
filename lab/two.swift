import AVFoundation
// A list of two kinds: even copies = the film's own picture cut at its keyframes, odd ones = a smaller H.264 one. A change is a jump.
setbuf(stdout, nil)
let here = CommandLine.arguments.last == "here"
let u = CommandLine.arguments[1], D = Double(CommandLine.arguments[2])!
let it = AVPlayerItem(url: URL(string: u)!)
if !here { it.seek(to: CMTime(seconds: CommandLine.arguments.last == "quit" ? 8 : (CommandLine.arguments.count > 3 ? 0 : D) + 30, preferredTimescale: 1000), completionHandler: nil) }
let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]); it.add(out)
let P = AVPlayer(playerItem: it); P.isMuted = true; P.play()
var asked = Date(), last = "", frames = 0
func jump(_ k: Double) { let at = P.currentTime().seconds.truncatingRemainder(dividingBy: D); asked = Date(); print(String(format: "APP jump to copy %.0f at %.2f, whole %.1f, frames so far %d", k, at, it.duration.seconds, frames)); frames = 0
    P.seek(to: CMTime(seconds: k * D + at, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { ok in print(String(format: "APP seek done %d after %.2f s", ok ? 1 : 0, Date().timeIntervalSince(asked))) } }
Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
    var at = CMTime.zero; let q = it.currentTime()
    if out.hasNewPixelBuffer(forItemTime: q), let b = out.copyPixelBuffer(forItemTime: q, itemTimeForDisplay: &at) {
        frames += 1
        let s = "\(CVPixelBufferGetWidth(b))x\(CVPixelBufferGetHeight(b)) copy \(Int(at.seconds / D))"
        if s != last { last = s; print(String(format: "APP picture %@ at film second %.2f, %.2f s after the order", s, at.seconds.truncatingRemainder(dividingBy: D), Date().timeIntervalSince(asked))) }
    }
    if it.status == .failed { print("APP failed", it.error!); exit(1) }
}
for (t, k) in here || CommandLine.arguments.last == "quit" ? [] : CommandLine.arguments.count > 3 ? [(6.0, 1.0), (11.0, 2.0)] : [(6.0, 2.0), (11.0, 3.0)] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { jump(k) } }
DispatchQueue.main.asyncAfter(deadline: .now() + (here || CommandLine.arguments.last == "quit" ? 9 : 16)) { print("APP end at", P.currentTime().seconds, P.rate, P.timeControlStatus.rawValue, "frames", frames); for e in it.errorLog()?.events ?? [] { print("APP log", e.errorStatusCode, e.errorComment ?? "") }; exit(0) }
RunLoop.main.run()
