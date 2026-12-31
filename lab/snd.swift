import AVFoundation
func say(_ s: String) { print(String(format: "APP %.2f ", Date().timeIntervalSince1970) + s); fflush(stdout) }
func nap(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
func name(_ o: AVMediaSelectionOption, begins: String) -> Bool {
    ([o.displayName] + AVMetadataItem.metadataItems(from: o.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).compactMap { $0.stringValue }).contains { $0.hasPrefix(begins) }
}
Task { @MainActor in
    let item = AVPlayerItem(url: URL(string: "http://127.0.0.1:8098/m.m3u8")!)
    item.preferredForwardBufferDuration = 120
    let av = AVPlayer(playerItem: item)
    av.appliesMediaSelectionCriteriaAutomatically = false
    av.play(); await nap(8)
    guard let g = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { say("no group \(item.status.rawValue) \(String(describing: item.error))"); exit(1) }
    say("options \(g.options.map { $0.displayName }) titles \(g.options.map { AVMetadataItem.metadataItems(from: $0.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).compactMap { $0.stringValue } }) begins with \(item.currentMediaSelection.selectedMediaOption(in: g)?.displayName ?? "-")")
    for n in [1, 3, 2] {
        guard let o = g.options.first(where: { name($0, begins: "\(n). ") }) else { say("no \(n)"); continue }
        let t0 = Date(), p0 = av.currentTime().seconds
        var wait = 0
        say("choose \(n) at \(p0)"); item.select(o, in: g)
        for _ in 0..<250 { await nap(0.02); if av.timeControlStatus != .playing { wait += 1 } }
        say(String(format: "after %.2f s the film went on by %.2f s, waiting %d of 250, now ", Date().timeIntervalSince(t0), av.currentTime().seconds - p0, wait) + (item.currentMediaSelection.selectedMediaOption(in: g)?.displayName ?? "-"))
    }
    say("END"); exit(0)
}
RunLoop.main.run()
