import Foundation

/// How fast the line brings the film, all pieces together: the player often fetches two or three at a time, and each of them alone
/// only shows its share. Only time in which something really comes in counts, not the wait for the server's first word.
struct Meter {
    private var slices: [(at: Double, bytes: Int, secs: Double)] = []
    private var last = 0.0, bytes = 0, secs = 0.0, before: Double?

    /// `goes`: this request had brought something before (then the time since the last bytes was the line's, however long).
    mutating func came(_ n: Int, goes: Bool, at now: Double) {
        let gap = now - last
        last = now
        if gap < 0 || (!goes && gap > 0.15) { return } // the first bytes after a rest: nobody knows how long they took
        bytes += n; secs += gap
        if secs < 0.4 { return }
        slices.append((now, bytes, secs))
        if slices.count > 60 { slices.removeFirst() }
        bytes = 0; secs = 0
    }

    /// kbit/s over the last eight seconds of loading (of the last minute and a half), without the slowest quarter: that is where a connection
    /// gets going again after each rest. nil = nothing measured.
    func kbps(at now: Double) -> Double? {
        var l: [(at: Double, bytes: Int, secs: Double)] = [], t = 0.0
        for s in slices.reversed() where now - s.at < 90 {
            if t >= 8 { break }
            l.append(s); t += s.secs
        }
        // The first moments after a rest or a change of size are a connection getting going, not its speed: what was known counts on.
        if t < 1.5, let b = before { return b }
        if l.isEmpty { return nil }
        l.sort { Double($0.bytes) / $0.secs < Double($1.bytes) / $1.secs }
        l.removeFirst(l.count / 4)
        return Double(l.reduce(0) { $0 + $1.bytes }) * 8 / 1000 / l.reduce(0) { $0 + $1.secs }
    }

    mutating func clear(at now: Double) { before = kbps(at: now); slices = []; bytes = 0; secs = 0 }
}
