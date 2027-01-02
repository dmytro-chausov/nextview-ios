import Foundation
import Network

/// A tiny web server inside the app (127.0.0.1) that hands the player the film of OUR OWN server with the person's session:
/// the player asks here, this adds the Cookie of the signed-in page and fetches from the server. Playlists (.m3u8) are
/// rewritten so that the pieces come through here too. Other hosts (a CDN, say) come through here too, without the cookie:
/// iOS checks their certificates, mpv would not.
/// 401/403: once more with the page's cookies as they are now (Nextcloud changes them), then it is passed on and reported (no
/// endless retries against the server's protection). 502/503/504: the piece is still being made, or the server starts anew: asked again.
/// The size of the picture picked on the page: height and kbit/s (0 = the player chooses, not above `top`).
/// `any`: every size up to that one stays in the list, iOS' own player changes between them by itself.
struct FilmSize: Equatable { var h = 0, kbps = 0, top = 0, any = false }

final class AuthProxy: NSObject {
    static let shared = AuthProxy()

    var cookie = ""                    // the Cookie header of the signed-in page
    /// The same as cookies, for the player that gives a film to a TV.
    var cookies: [HTTPCookie] = []
    var hosts = Set<String>()          // hosts that get the cookie (the person's own server)
    var userAgent = ""
    /// (code, address, asked for by this player, the answer came from Nextcloud itself?)
    var onAuthFailed: (Int, String, String, Bool) -> Void = { _, _, _, _ in }
    /// Take the page's cookies anew, then go on.
    var freshCookies: (@escaping () -> Void) -> Void = { $0() }
    /// Does this address belong to that player?
    func owned(_ wrapped: URL?, by o: String) -> Bool { wrapped.map { root($0) == o } ?? false }
    fileprivate func ours(_ u: URL) -> Bool { q.sync { u.host.map { hosts.contains($0.lowercased()) } ?? false } }
    fileprivate func cookieFor(_ u: URL) -> String? {
        q.sync { u.host.map { hosts.contains($0.lowercased()) } == true && !cookie.isEmpty ? cookie : nil }
    }

    private let q = DispatchQueue(label: "nv.proxy")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    fileprivate struct Entry { let url: URL, size: FilmSize?, aid: Int, sounds: Bool, root: String, budget: Int, until: Double, owner: String }
    private var map: [String: Entry] = [:]
    private var ladders: [String: Ladder] = [:]
    private let meter = NSLock()
    private var meterOf = Meter()
    private var counter = 0

    struct Level: Equatable { let h: Int, kbps: Int }
    struct Ladder { let all: [Level], chosen: Level }
    private var jobs: [ObjectIdentifier: Job] = [:]
    /// Everything of the network happens here, one after another (never wait for this queue from `q`).
    private let net = DispatchQueue(label: "nv.net")
    private lazy var netOps: OperationQueue = { let o = OperationQueue(); o.maxConcurrentOperationCount = 1; o.underlyingQueue = net; return o }()
    // Each player has connections of its own to the server (`owner` = the id of the address it was given): one that hangs or
    // reads slowly does not hold up the others, and when the player goes, all it had asked for goes too.
    private var lines: [String: Line] = [:]
    private var owners = Set<String>(), heard = Set<String>()
    private var repeats = 0, why = ""

    private final class Line {
        let session: URLSession, router = Router(), born = Date()
        init(_ ops: OperationQueue) {
            let c = URLSessionConfiguration.ephemeral
            c.httpCookieStorage = nil
            c.httpShouldSetCookies = false
            c.timeoutIntervalForRequest = 30
            c.waitsForConnectivity = false
            session = URLSession(configuration: c, delegate: router, delegateQueue: ops)
        }
    }

    /// The connections of this player; `after`: those made before that moment are given up. nil = the player is gone.
    fileprivate func line(_ owner: String, after: Date?) -> (URLSession, (URLSessionTask, Job) -> Void)? {
        q.sync {
            guard owners.contains(owner) else { return nil }
            if let l = lines[owner], after == nil || l.born > after! { return (l.session, l.router.add) }
            lines[owner]?.session.finishTasksAndInvalidate()
            let l = Line(netOps)
            lines[owner] = l
            return (l.session, l.router.add)
        }
    }

    fileprivate func repeated(_ w: String) { q.async { self.repeats += 1; self.why = w } }

    /// A player is gone: what it had asked for is dropped.
    func forget(_ wrapped: URL?) {
        guard let u = wrapped else { return }
        let o = root(u)
        if o.isEmpty { return }
        q.async {
            self.owners.remove(o); self.heard.remove(o)
            self.lines.removeValue(forKey: o)?.session.invalidateAndCancel()
            self.map = self.map.filter { $0.value.owner != o }
            self.ladders[o] = nil
            for j in self.jobs.values where j.entry.owner == o { j.cancel() }
        }
    }

    /// The player was given an address of ours, but not one request of it has come in: the little server is dead.
    func deaf(_ wrapped: URL?) -> Bool {
        guard let u = wrapped else { return false }
        let o = root(u)
        return !o.isEmpty && q.sync { !heard.contains(o) }
    }

    /// What a player asked for last and what it got: for the log when it gives up. Names and numbers only, no address.
    private var told: [String: [String]] = [:]
    fileprivate func note(_ owner: String, _ u: URL, _ what: String) {
        let c = u.pathComponents.suffix(2).filter { $0.count < 12 }
        meter.lock(); defer { meter.unlock() }
        if told.count > 12 { told.removeAll() }
        told[owner, default: []].append(c.joined(separator: "/") + " " + what)
        if told[owner]!.count > 8 { told[owner]!.removeFirst() }
    }
    func answers(_ wrapped: URL) -> String { let r = root(wrapped); meter.lock(); defer { meter.unlock() }; return (told[r] ?? []).joined(separator: ", ") }

    /// For the statistics: requests on their way, the longest wait for an answer, how many had to be asked again.
    func status() -> String {
        let (n, wait, r, w) = q.sync { (jobs.count, jobs.values.map { $0.waits() }.max() ?? 0, repeats, why) }
        return " · requests \(n)" + (wait > 2 ? String(format: ", no answer for %.0f s", wait) : "") + (r > 0 ? ", repeated \(r) (\(w))" : "")
    }

    /// Hands what comes from the network to the request it belongs to.
    private final class Router: NSObject, URLSessionDataDelegate {
        private let lock = NSLock()
        private var jobs: [Int: Job] = [:]
        func add(_ t: URLSessionTask, _ j: Job) { lock.lock(); jobs[t.taskIdentifier] = j; lock.unlock() }
        private func job(_ t: URLSessionTask) -> Job? { lock.lock(); defer { lock.unlock() }; return jobs[t.taskIdentifier] }
        func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let j = job(t) else { completionHandler(.cancel); return }
            completionHandler(j.answer(t, r) ? .allow : .cancel)
        }
        func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive data: Data) { job(t)?.data(t, data) }
        func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
            job(t)?.over(t, error)
            lock.lock(); jobs[t.taskIdentifier] = nil; lock.unlock()
        }
    }

    func start() {
        if listener != nil { return }
        guard let l = try? NWListener(using: .tcp, on: .any) else { return }
        let sem = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { [weak self, weak l] st in
            if case .ready = st, let p = l?.port?.rawValue { self?.port = p; sem.signal() }
            if case .failed = st { // iOS takes the socket away from a sleeping app: a new one is made for the next film
                l?.cancel(); sem.signal()
                if let s = self, s.listener === l { s.port = 0; s.listener = nil }
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener = l
        l.start(queue: q)
        _ = sem.wait(timeout: .now() + 2)
    }

    /// The address the player should use for `url` (the url itself when the proxy is not running).
    /// `aid`: which sound track of a list with several (1 = the first, 0 = as it is); `root`: the film's list this one belongs to.
    func wrap(_ url: URL, size: FilmSize? = nil, aid: Int = 0, sounds: Bool = false, root: String? = nil, budget: Int = 0, until: Double = 0, owner: String? = nil) -> URL {
        start()
        guard port != 0, url.host != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return url }
        return q.sync {
            counter += 1
            let id = String(counter)
            map[id] = Entry(url: url, size: size, aid: aid, sounds: sounds, root: root ?? id, budget: budget, until: until, owner: owner ?? id)
            if owner == nil { owners.insert(id) }
            let name = url.lastPathComponent.isEmpty ? "x" : url.lastPathComponent
            return URL(string: "http://127.0.0.1:\(port)/u/\(id)/\(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "x")") ?? url
        }
    }


    private func root(_ u: URL) -> String { let c = u.pathComponents; return u.host == "127.0.0.1" && c.count > 2 && c[1] == "u" ? c[2] : "" }

    /// The sizes the film's list offered and the one that was left in it.
    func ladder(of wrapped: URL) -> Ladder? { let r = root(wrapped); return q.sync { ladders[r] } }

    /// Is something of this film on its way right now, with bytes in the last seconds?
    func moving() -> Bool { q.sync { jobs.values.contains { $0.entry.until > 0 && $0.fresh() } } }

    /// Speed of the connection, kbit/s, from the last pieces; one that is taking long counts at once. nil = nothing measured.
    func speed() -> Double? {
        let slow = q.sync { jobs.values.compactMap { $0.running() }.min() }
        meter.lock(); defer { meter.unlock() }
        guard let k = meterOf.kbps(at: ProcessInfo.processInfo.systemUptime) else { return slow }
        return min(k, slow ?? .infinity)
    }

    fileprivate func came(_ n: Int, goes: Bool) {
        meter.lock(); meterOf.came(n, goes: goes, at: ProcessInfo.processInfo.systemUptime); meter.unlock()
    }

    func forgetSpeed() { meter.lock(); meterOf.clear(at: ProcessInfo.processInfo.systemUptime); meter.unlock() }

    /// After a longer sleep of the app iOS may have taken the socket away without a word: a new one for the next film.
    func restart() { listener?.cancel(); listener = nil; port = 0 }

    /// The server makes it while the film plays: it may take its time.
    fileprivate static func made(_ u: URL) -> Bool { u.path.contains("/hls/") || u.path.contains("/cast/stage/") }

    // MARK: connections

    private func accept(_ c: NWConnection) {
        c.start(queue: q)
        var buf = Data()
        func more() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, err in
                guard let self = self else { c.cancel(); return }
                if let d = data { buf.append(d) }
                if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                    self.request(c, head: String(data: buf.subdata(in: 0..<r.lowerBound), encoding: .utf8) ?? "")
                } else if done || err != nil || buf.count > 65536 {
                    c.cancel()
                } else { more() }
            }
        }
        more()
    }

    private func request(_ c: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else { fail(c, 405); return }
        let comps = parts[1].split(separator: "/", omittingEmptySubsequences: true)
        guard comps.count >= 2, comps[0] == "u", var entry = map[String(comps[1])] else { fail(c, 404); return }
        if entry.url.path.contains("/cast/stage/") && entry.url.absoluteString.hasSuffix("/") {
            // The folder of a list with thousands of pieces: what is asked for stands behind its number.
            let rest = comps.dropFirst(2).map(String.init).joined(separator: "/")
            guard rest.range(of: "^[0-9]/(s[0-9]{5}\\.(ts|m4s)|init\\.mp4)$", options: .regularExpression) != nil, let u = URL(string: entry.url.absoluteString + rest) else { fail(c, 404); return }
            entry = Entry(url: u, size: nil, aid: 0, sounds: false, root: entry.root, budget: 0, until: rest.hasSuffix("init.mp4") ? 0 : 1, owner: entry.owner)
        }
        heard.insert(entry.owner)
        let url = entry.url
        var range: String?
        for l in lines.dropFirst() where l.lowercased().hasPrefix("range:") { range = l.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        var req = URLRequest(url: url)
        req.httpMethod = String(parts[0])
        req.httpShouldHandleCookies = false
        if let h = url.host?.lowercased(), hosts.contains(h), !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if !userAgent.isEmpty { req.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        // A playlist is rewritten, so it is always fetched whole and answered 200 (a range of it would be wrong).
        if url.path.lowercased().hasSuffix(".m3u8") { range = nil }
        let job = Job(proxy: self, net: net, conn: c, entry: entry, req: req, range: range)
        jobs[ObjectIdentifier(job)] = job
        job.start()
        c.stateUpdateHandler = { [weak job] st in
            switch st { case .failed, .cancelled: job?.cancel(); default: break }
        }
        gone(c, job)
    }

    /// The player hung up (it was closed, say): what it had asked for is not fetched any further.
    private func gone(_ c: NWConnection, _ job: Job) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak job] _, _, done, err in
            guard let job = job else { return }
            if done || err != nil { job.cancel() } else { self?.gone(c, job) }
        }
    }

    fileprivate func finished(_ j: Job) { q.async { self.jobs[ObjectIdentifier(j)] = nil } }

    private func fail(_ c: NWConnection, _ code: Int) {
        c.send(content: Data("HTTP/1.1 \(code) x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
    }

    /// Playlist: every address in it goes through here.
    fileprivate func rewrite(_ body: Data, base: URL, size: FilmSize?, aid: Int, sounds: Bool, root: String, budget: Int, owner: String) -> Data {
        guard var text = String(data: body, encoding: .utf8) else { return body }
        if let z = size {
            let all = AuthProxy.levels(text)
            text = AuthProxy.only(z, of: text, budget: budget)
            if let c = AuthProxy.levels(text).first, !root.isEmpty { q.sync { ladders[root] = Ladder(all: all, chosen: c) } }
        }
        if base.path.contains("/cast/stage/"), let dir = URL(string: "./", relativeTo: base)?.absoluteURL, var c = URLComponents(url: dir, resolvingAgainstBaseURL: false) {
            // Thousands of pieces, several times over: one entry for their folder, not one for each.
            c.query = nil
            let to = wrap(c.url ?? dir, root: root, owner: owner).deletingLastPathComponent().absoluteString
            let out = text.components(separatedBy: "\n").map { l -> String in
                if l.hasPrefix("#EXT-X-MAP:") { return l.replacingOccurrences(of: "URI=\"", with: "URI=\"" + to) }
                return l.isEmpty || l.hasPrefix("#") ? l : to + l
            }
            return Data(out.joined(separator: "\n").utf8)
        }
        var ends: [Double] = []
        text = sounds ? AuthProxy.allSounds(aid, of: text) : AuthProxy.onlySound(aid, of: text)
        if text.contains("#EXTINF:") && !root.isEmpty {
            var at = 0.0, l: [Double] = []
            for line in text.components(separatedBy: "\n") where line.hasPrefix("#EXTINF:") {
                l.append(at)
                at += Double(line.dropFirst(8).prefix { $0.isNumber || $0 == "." }) ?? 0
            }
            ends = Array(l.dropFirst()) + [at]
        }
        func conv(_ s: String, _ root: String, _ until: Double = 0) -> String {
            let t = s.replacingOccurrences(of: "&amp;", with: "&")
            guard let u = URL(string: t, relativeTo: base)?.absoluteURL else { return s }
            return wrap(u, root: root, until: until, owner: owner).absoluteString
        }
        var out: [String] = []
        let uriRe = try? NSRegularExpression(pattern: "URI=\"([^\"]*)\"")
        var piece = 0
        var picture = false // the next address is a list of the picture's pieces
        for raw in text.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if line.isEmpty { out.append(line); continue }
            if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-STREAM-INF:") { picture = true }
                var l = line
                if let re = uriRe {
                    let ns = l as NSString
                    for m in re.matches(in: l, range: NSRange(location: 0, length: ns.length)).reversed() {
                        let orig = ns.substring(with: m.range(at: 1))
                        l = (l as NSString).replacingCharacters(in: m.range(at: 1), with: conv(orig, ""))
                    }
                }
                out.append(l)
            } else {
                if !ends.isEmpty { out.append(conv(line, root, root.isEmpty ? 0 : ends[min(piece, ends.count - 1)])); piece += 1 }
                else { out.append(conv(line, picture ? root : "")) }
                picture = false
            }
        }
        return Data(out.joined(separator: "\n").utf8)
    }

    private static func variants(_ lines: [String]) -> [(inf: Int, uri: Int, h: Int, kbps: Int)] {
        func number(_ l: String, _ pattern: String) -> Int? {
            guard let m = l.range(of: pattern, options: .regularExpression) else { return nil }
            return Int(String(l[m].reversed().prefix { $0.isNumber }.reversed()))
        }
        var found: [(inf: Int, uri: Int, h: Int, kbps: Int)] = []
        for (i, l) in lines.enumerated() where l.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let u = lines.indices.first(where: { $0 > i && !lines[$0].isEmpty && !lines[$0].hasPrefix("#") }) else { continue }
            let bits = number(l, "AVERAGE-BANDWIDTH=[0-9]+") ?? number(l, "BANDWIDTH=[0-9]+") ?? 0
            found.append((i, u, number(l, "RESOLUTION=[0-9]+x[0-9]+") ?? 0, bits / 1000))
        }
        return found
    }

    static func levels(_ text: String) -> [Level] {
        variants(text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")).map { Level(h: $0.h, kbps: $0.kbps) }
    }

    /// A list of several sizes: only the one picked on the page stays (or, on Auto, those up to the top), so the player
    /// cannot take another one by itself.
    static func only(_ z: FilmSize, of text: String, budget: Int = 0) -> String {
        let lines = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        let found = variants(lines)
        guard found.count > 1 else { return text }
        if z.any {
            let top = z.h > 0 ? z.h : z.top
            let low = top > 0 ? found.filter { $0.h <= top + 8 } : found
            let may = (low.isEmpty ? found : low).sorted { ($0.h, -$0.kbps) > ($1.h, -$1.kbps) }
            // It begins with the first one of the list: the best one the connection carried a moment ago.
            let first = budget > 0 ? (may.first { $0.kbps <= budget } ?? may.min { $0.kbps < $1.kbps }) : may.first
            let order = may.filter { $0.inf == first?.inf } + may.filter { $0.inf != first?.inf }
            let theirs = Set(found.flatMap { [$0.inf, $0.uri] })
            let rest = lines.enumerated().filter { !theirs.contains($0.offset) }.map { $0.element }
            return (rest.filter { !$0.isEmpty } + order.flatMap { [lines[$0.inf], lines[$0.uri]] }).joined(separator: "\n") + "\n"
        }
        var keep = found
        if z.h > 0 && budget <= 0 {
            if let best = found.min(by: { a, b in
                let da = abs(a.h - z.h), db = abs(b.h - z.h)
                return da != db ? da < db : z.kbps > 0 && abs(a.kbps - z.kbps) < abs(b.kbps - z.kbps)
            }) { keep = [best] }
        } else {
            // Auto: one size at a time (the app itself changes it): the best one the connection carries.
            let top = z.h > 0 ? z.h : z.top
            let low = top > 0 ? found.filter { $0.h <= top + 8 } : found
            let may = low.isEmpty ? found : low
            let fits = budget > 0 ? may.filter { $0.kbps <= budget } : may
            if let best = fits.max(by: { ($0.h, -$0.kbps) < ($1.h, -$1.kbps) }) ?? may.min(by: { $0.kbps < $1.kbps }) { keep = [best] }
        }
        let stay = Set(keep.map { $0.inf })
        let gone = Set(found.filter { !stay.contains($0.inf) }.flatMap { [$0.inf, $0.uri] })
        return lines.enumerated().filter { !gone.contains($0.offset) }.map { $0.element }.joined(separator: "\n")
    }

    /// The same for iOS' own player: every sound track stays, so that it can change the sound by itself in the running film. The names begin
    /// with their place in the list ("2. English"): by that the asked one is found again. The asked one is the one it begins with.
    static func allSounds(_ aid: Int, of text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        let at = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-MEDIA:") && lines[$0].contains("TYPE=AUDIO") }
        guard at.count > 1 else { return text }
        let first = aid > 0 && aid <= at.count ? at[aid - 1] : (at.first { lines[$0].contains("DEFAULT=YES") } ?? at[0])
        for (n, i) in at.enumerated() {
            var l = lines[i].replacingOccurrences(of: ",DEFAULT=YES", with: "").replacingOccurrences(of: ",DEFAULT=NO", with: "")
                .replacingOccurrences(of: ",AUTOSELECT=YES", with: "").replacingOccurrences(of: ",AUTOSELECT=NO", with: "")
            l = l.replacingOccurrences(of: "NAME=\"", with: "NAME=\"\(n + 1). ")
            lines[i] = l + (i == first ? ",DEFAULT=YES,AUTOSELECT=YES" : ",DEFAULT=NO,AUTOSELECT=YES")
        }
        return lines.joined(separator: "\n")
    }

    /// A list with several sound tracks: only the asked one stays. The player keeps them in an order of its own (by name),
    /// so asking it for "the first" could give another language.
    static func onlySound(_ aid: Int, of text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        let at = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-MEDIA:") && lines[$0].contains("TYPE=AUDIO") }
        guard at.count > 1 else { return text }
        let stay = aid > 0 && aid <= at.count ? at[aid - 1] : (at.first { lines[$0].contains("DEFAULT=YES") } ?? at[0])
        lines[stay] = lines[stay].replacingOccurrences(of: "DEFAULT=NO", with: "DEFAULT=YES")
        let gone = Set(at.filter { $0 != stay })
        return lines.enumerated().filter { !gone.contains($0.offset) }.map { $0.element }.joined(separator: "\n")
    }

    // MARK: one request

    /// One request of the player. The server does not answer, or stops in the middle: it is asked again over a new
    /// connection, from the byte the player already has. (On a mobile network a connection can die without a word.)
    fileprivate final class Job {
        let proxy: AuthProxy, net: DispatchQueue, conn: NWConnection, entry: Entry, req: URLRequest, range: String?
        private var headOnly: Bool { req.httpMethod == "HEAD" }
        // Only on `net`:
        private var task: URLSessionDataTask?
        private var isList = false, body = Data(), type = "", status = 200, done = false
        private var headSent = false, refused = 0, busy = 0, tries = 0, got = 0, skip = 0, askedAt = Date()
        // The player reads slower than the network brings: at most a few megabytes wait in memory, then the server waits.
        private let lock = NSLock()
        private var waiting = 0, held = false, answered = false
        private var bytes = 0, first: Date?, last = Date(), wasHeld = false
        private let asked = Date()

        init(proxy: AuthProxy, net: DispatchQueue, conn: NWConnection, entry: Entry, req: URLRequest, range: String?) {
            self.proxy = proxy; self.net = net; self.conn = conn; self.entry = entry; self.req = req; self.range = range
        }

        private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

        /// Bytes came within the last seconds (or it was asked for just now).
        func fresh() -> Bool { locked { Date().timeIntervalSince(last) < 4 } }
        /// kbit/s of a piece that is stuck: nothing has come for a while. (No first word yet: only where the piece lies ready; a size
        /// the server makes while the film plays may take its time, that says nothing about the line.)
        func running() -> Double? {
            locked {
                if wasHeld { return nil }
                guard let f = first else { return entry.until > 0 && Date().timeIntervalSince(asked) > 3 && !AuthProxy.made(entry.url) ? 0 : nil }
                return Date().timeIntervalSince(last) > 2 ? Double(bytes) * 8 / 1000 / Date().timeIntervalSince(f) : nil
            }
        }
        /// Seconds without the first word of the server.
        func waits() -> Double { locked { answered ? 0 : Date().timeIntervalSince(asked) } }

        func start() { net.async { self.ask(after: nil); self.look() } }

        func cancel() {
            net.async {
                if self.done { return }
                self.done = true
                self.task?.cancel()
                self.conn.cancel()
                self.proxy.finished(self)
            }
        }

        private func ask(after: Date?) {
            if done { return }
            guard let (session, add) = proxy.line(entry.owner, after: after) else { cancel(); return }
            askedAt = Date(); body = Data(); skip = 0
            locked { answered = false; last = askedAt }
            var r = req
            if refused > 0, let c = proxy.cookieFor(entry.url) { r.setValue(c, forHTTPHeaderField: "Cookie") }
            if got > 0 {
                // "bytes=a-b" of the player, moved on by what it already has
                let p = (range ?? "bytes=0-").replacingOccurrences(of: "bytes=", with: "").components(separatedBy: "-")
                r.setValue("bytes=\((Int(p.first ?? "") ?? 0) + got)-\(p.count > 1 ? p[1] : "")", forHTTPHeaderField: "Range")
            } else if let g = range { r.setValue(g, forHTTPHeaderField: "Range") }
            let t = session.dataTask(with: r)
            add(t, self)
            task = t
            t.resume()
        }

        /// Every second: has it been silent for too long?
        private func look() {
            net.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self = self, !self.done else { return }
                let (ans, idle, held) = self.locked { (self.answered, Date().timeIntervalSince(self.last), self.held) }
                // A size the server makes while the film plays may take its time; everything else is ready there.
                let slow = AuthProxy.made(self.entry.url)
                if !ans { if Date().timeIntervalSince(self.askedAt) > (slow ? 25 : 5 + 3 * Double(self.tries)) { self.again("no answer") } }
                else if !held && idle > (slow ? 15 : 8) { self.again("stopped") }
                self.look()
            }
        }

        private func canAgain() -> Bool {
            // From the middle only where the place is clear: one plain range or none.
            tries < 4 && !headOnly && (got == 0 || range == nil || range!.range(of: "^bytes=[0-9]+-[0-9]*$", options: .regularExpression) != nil)
        }

        private func again(_ why: String) {
            guard canAgain() else { return }
            tries += 1
            proxy.repeated(why)
            locked { wasHeld = true; held = false } // no measure of the speed any more
            let old = task
            task = nil
            old?.cancel()
            ask(after: askedAt)
        }

        /// The same request again after a moment; the player only sees that it takes longer.
        private func later(_ s: Double, _ why: String, fresh: Bool) {
            proxy.repeated(why)
            locked { wasHeld = true; answered = false; last = Date() }
            askedAt = Date()
            task = nil
            net.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let self = self, !self.done else { return }
                if !fresh { self.ask(after: nil); return }
                self.proxy.freshCookies { [weak self] in
                    guard let self = self else { return }
                    self.net.async { if !self.done && self.task == nil { self.ask(after: nil) } }
                }
            }
        }

        /// The server's first word. false = nothing more is wanted.
        func answer(_ t: URLSessionTask, _ response: URLResponse) -> Bool {
            guard !done, t === task, let h = response as? HTTPURLResponse else { return false }
            locked { answered = true; last = Date() }
            if headSent { // going on in the middle
                if h.statusCode == 206 { return true }
                if h.statusCode == 200 && range == nil { skip = got; return true }
                end(); return false
            }
            status = h.statusCode
            proxy.note(entry.owner, entry.url, "\(status)" + (h.expectedContentLength >= 0 ? " \(h.expectedContentLength)" : ""))
            type = h.value(forHTTPHeaderField: "Content-Type") ?? ""
            let mine = status >= 400 && proxy.ours(entry.url)
            if mine && (status == 401 || status == 403) {
                if refused < 1 { refused += 1; later(1, "refused with \(status)", fresh: true); return false }
                proxy.onAuthFailed(status, entry.url.absoluteString, entry.owner, type.lowercased().contains("json"))
            }
            if mine && [502, 503, 504].contains(status) && busy < 8 { busy += 1; later(2, "server busy \(status)", fresh: false); return false }
            isList = type.lowercased().contains("mpegurl") || entry.url.path.lowercased().hasSuffix(".m3u8")
            if !isList {
                var head = "HTTP/1.1 \(status) x\r\nConnection: close\r\n"
                for k in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
                    if let v = h.value(forHTTPHeaderField: k) { head += "\(k): \(v)\r\n" }
                }
                head += "\r\n"
                conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                headSent = true
                if headOnly { end(); return false }
            }
            return true
        }

        func data(_ t: URLSessionTask, _ all: Data) {
            guard !done, t === task else { return }
            if isList { body.append(all); locked { last = Date() }; return }
            var data = all
            if skip > 0 { let k = min(skip, data.count); skip -= k; data = Data(data.dropFirst(k)) }
            let n = data.count
            got += n
            let (free, goes) = locked { (!wasHeld, first != nil) }
            if free && n > 0 { proxy.came(n, goes: goes) }
            let stop: Bool = locked {
                last = Date(); waiting += n; bytes += n
                if first == nil { first = last }
                if waiting > 6_000_000 && !held { held = true; wasHeld = true; return true }
                return false
            }
            if stop { t.suspend() }
            if n == 0 { return }
            conn.send(content: data, completion: .contentProcessed { [weak self] e in
                guard let self = self else { return }
                let go: Bool = self.locked {
                    self.waiting -= n
                    if self.held && self.waiting < 2_000_000 { self.held = false; self.last = Date(); return true }
                    return false
                }
                if go { self.net.async { self.task?.resume() } }
                if e != nil { self.cancel() }
            })
        }

        func over(_ t: URLSessionTask, _ error: Error?) {
            guard !done, t === task else { return }
            if error != nil {
                if canAgain() && (!headSent || status == 200 || status == 206) {
                    // Broken off: again in a moment (no network at all: a few times, further and further apart).
                    let wait = tries == 0 ? 0.2 : Double(tries) * 1.5
                    net.asyncAfter(deadline: .now() + wait) { [weak self] in
                        guard let self = self, !self.done, self.task === t else { return }
                        self.again("broken off")
                    }
                    return
                }
                if !headSent { conn.send(content: Data("HTTP/1.1 504 x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in }) }
                end(); return
            }
            if isList {
                let out = (status == 200 || status == 206) ? proxy.rewrite(body, base: entry.url, size: entry.size, aid: entry.aid, sounds: entry.sounds, root: entry.root, budget: entry.budget, owner: entry.owner) : body
                let head = "HTTP/1.1 \(status == 206 ? 200 : status) x\r\nContent-Type: \(type.isEmpty ? "application/vnd.apple.mpegurl" : type)\r\nContent-Length: \(out.count)\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(head.utf8) + out, completion: .contentProcessed { _ in })
            }
            end()
        }

        private func end() {
            done = true
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [conn] _ in conn.cancel() })
            proxy.finished(self)
        }
    }
}
