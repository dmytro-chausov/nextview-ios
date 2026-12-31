import AVFoundation
// which second does a new item show first? plain | the place told before (seek with no handler) | EXT-X-START in the list
setbuf(stdout, nil)
func one(_ name: String, _ url: String, pre: Bool, next: @escaping () -> Void) {
    let it = AVPlayerItem(url: URL(string: url)!)
    if pre { it.seek(to: CMTime(seconds: 30, preferredTimescale: 1000), completionHandler: nil) }
    P.replaceCurrentItem(with: it)
    P.isMuted = true
    var said: [String] = [], n = 0, waited = 0
    let out = AVPlayerItemVideoOutput(pixelBufferAttributes: nil); it.add(out)
    P.play()
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
        waited += 1
        var at = CMTime.zero
        let q = it.currentTime()
        if out.hasNewPixelBuffer(forItemTime: q), out.copyPixelBuffer(forItemTime: q, itemTimeForDisplay: &at) != nil { n += 1; said.append(String(format: "%.1f", at.seconds)) }
        if n >= 6 || waited > 240 || it.status == .failed { t.invalidate(); print("APP", name, said.joined(separator: " "), it.error?.localizedDescription ?? ""); next() }
    }
}
let P = AVPlayer()
let B = "http://127.0.0.1:8009/media/"
one("plain", B + "cutts/master.m3u8", pre: false) {
 one("told before", B + "cutts/master.m3u8", pre: true) {
  one("list says", B + "cutts/start.m3u8", pre: false) {
   one("both", B + "cutts/start.m3u8", pre: true) {
    one("copy, both", B + "copy/start.m3u8", pre: true) { exit(0) } } } } }
RunLoop.main.run(until: Date(timeIntervalSinceNow: 90))
