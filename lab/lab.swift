import AVFoundation
// Plays the lists the server makes for a TV, switches subtitles on in the running film and compares their times with the film's clock.
final class Out: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    var got: [(Double, Double, String)] = []; weak var item: AVPlayerItem?
    func legibleOutput(_ o: AVPlayerItemLegibleOutput, didOutputAttributedStrings s: [NSAttributedString], nativeSampleBuffers: [Any], forItemTime t: CMTime) {
        got.append((t.seconds, item?.currentTime().seconds ?? -1, s.map { $0.string }.joined(separator: "|")))
    }
}
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
for k in ["copy", "ts", "cutts", "cuthevc"] {
    print("=== \(k)")
    let item = AVPlayerItem(url: URL(string: "http://127.0.0.1:8099/\(k)/master.m3u8")!), av = AVPlayer(playerItem: item), out = Out()
    av.appliesMediaSelectionCriteriaAutomatically = false; av.isMuted = true
    let lo = AVPlayerItemLegibleOutput(); lo.suppressesPlayerRendering = true; lo.setDelegate(out, queue: .main); lo.advanceIntervalForDelegateInvocation = 0; out.item = item; item.add(lo)
    var n = 0; while item.status == .unknown && n < 60 { wait(0.25); n += 1 }
    if item.status != .readyToPlay { print("FAILED", item.error ?? "not ready"); continue }
    var g: AVMediaSelectionGroup?; var done = false
    item.asset.loadMediaSelectionGroup(for: .legible) { x, e in g = x; done = true; if let e = e { print(e) } }
    n = 0; while !done && n < 40 { wait(0.25); n += 1 }
    guard let g = g else { print("NO GROUP"); continue }
    let all = AVMediaSelectionGroup.mediaSelectionOptions(from: g.options, withoutMediaCharacteristics: [.containsOnlyForcedSubtitles])
    func title(_ o: AVMediaSelectionOption) -> [String] { AVMetadataItem.metadataItems(from: o.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).compactMap { $0.stringValue } }
    for o in g.options { print("option display=\(o.displayName) title=\(title(o)) lang=\(o.extendedLanguageTag ?? "-")") }
    func pick(_ i: Int) -> AVMediaSelectionOption? { all.first { o in ([o.displayName] + title(o)).contains { $0.hasPrefix("\(i). ") } } }
    print("found by number:", (1...all.count).map { pick($0) != nil })
    av.play(); wait(3)
    print("before: \(out.got.count) lines, selected \(item.currentMediaSelection.selectedMediaOption(in: g)?.displayName ?? "none")")
    item.select(pick(1) ?? all[0], in: g); wait(9); let a = out.got; out.got = []
    print("first:", a.map { String(format: "%.2f/%.2f %@", $0.0, $0.1, $0.2) })
    av.seek(to: CMTime(seconds: 60.5, preferredTimescale: 1000)); wait(1); item.select(pick(2) ?? all[1], in: g); wait(8)
    print("second after a jump:", out.got.map { String(format: "%.2f/%.2f %@", $0.0, $0.1, $0.2) }); out.got = []
    item.select(nil, in: g); wait(4); print("off:", out.got.map { $0.2 })
    av.pause()
}
