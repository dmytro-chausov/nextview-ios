import Foundation
final class D: NSObject, URLSessionDataDelegate {
    var m = Meter(), first: [Int: Double] = [:], bytes: [Int: Int] = [:], asked: [Int: Double] = [:], old: [Double] = [], done = 0
    let want: Int; let sem = DispatchSemaphore(value: 0)
    init(_ w: Int) { want = w }
    var s: URLSession!, url: URL!, left = 0
    func ask() { if left == 0 { return }; left -= 1; let t = s.dataTask(with: url); asked[t.taskIdentifier] = now(); t.resume() }
    func now() -> Double { ProcessInfo.processInfo.systemUptime }
    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive d: Data) {
        let i = t.taskIdentifier; m.came(d.count, goes: first[i] != nil, at: now()); if first[i] == nil { first[i] = now() }; bytes[i, default: 0] += d.count
    }
    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        let i = t.taskIdentifier, f = first[i] ?? now(); old.append(Double(bytes[i] ?? 0) * 8 / 1000 / max(0.1, now() - f + min(0.3, (f - asked[i]!) / 2)))
        done += 1; if done == want { sem.signal() } else { ask() }
    }
}
for (mbit, par, kb) in [(45, 1, 6000), (45, 2, 6000), (45, 3, 6000), (45, 2, 1500), (6, 2, 1500)] {
    let n = 6, d = D(n), q = OperationQueue(); q.maxConcurrentOperationCount = 1
    d.s = URLSession(configuration: .ephemeral, delegate: d, delegateQueue: q); d.left = n
    d.url = URL(string: "http://127.0.0.1:8010/piece?mbit=\(mbit)&kb=\(kb)")!
    q.addOperation { for _ in 0..<par { d.ask() } }
    _ = d.sem.wait(timeout: .now() + 40)
    let o = d.old.suffix(5).sorted()
    print("RESULT line \(mbit) Mbit/s, \(par) at a time, \(kb) kB: old", String(format: "%.1f", o.isEmpty ? 0 : o[(o.count - 1) / 2] / 1000), "new", String(format: "%.1f", (d.m.kbps(at: d.now()) ?? 0) / 1000))
}
