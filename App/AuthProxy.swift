import Foundation
import Network

/// A tiny web server inside the app (127.0.0.1) that hands the player the film of OUR OWN server with the person's session:
/// the player asks here, this adds the Cookie of the signed-in page and fetches from the server. Playlists (.m3u8) are
/// rewritten so that the pieces come through here too. Other hosts (a CDN, say) get no cookie and are not touched.
/// The first answer 401/403 is passed on at once and reported (no endless retries against the server's protection).
/// The size of the picture picked on the page: height and kbit/s (0 = the player chooses, not above `top`).
struct FilmSize: Equatable { var h = 0, kbps = 0, top = 0 }

final class AuthProxy: NSObject {
    static let shared = AuthProxy()

    var cookie = ""                    // the Cookie header of the signed-in page
    var hosts = Set<String>()          // hosts that get the cookie (the person's own server)
    var userAgent = ""
    var onAuthFailed: (Int, String) -> Void = { _, _ in }

    private let q = DispatchQueue(label: "nv.proxy")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private struct Entry { let url: URL, size: FilmSize?, aid: Int, root: String }
    private var map: [String: Entry] = [:]
    private var starts: [String: [Double]] = [:] // the seconds where the pieces of the picture begin, by the id of the film's list
    private var counter = 0
    private var jobs: [ObjectIdentifier: Job] = [:]
    // One session for every request: the connection to the server stays open, a piece does not wait for a new one.
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 30
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: router, delegateQueue: nil)
    }()
    private let router = Router()

    /// Hands what comes from the network to the request it belongs to.
    private final class Router: NSObject, URLSessionDataDelegate {
        private let lock = NSLock()
        private var jobs: [Int: Job] = [:]
        func add(_ t: URLSessionTask, _ j: Job) { lock.lock(); jobs[t.taskIdentifier] = j; lock.unlock() }
        private func job(_ t: URLSessionTask) -> Job? { lock.lock(); defer { lock.unlock() }; return jobs[t.taskIdentifier] }
        func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let j = job(t) else { completionHandler(.cancel); return }
            j.urlSession(s, dataTask: t, didReceive: r, completionHandler: completionHandler)
        }
        func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive data: Data) { job(t)?.urlSession(s, dataTask: t, didReceive: data) }
        func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
            job(t)?.urlSession(s, task: t, didCompleteWithError: error)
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
                l?.cancel(); self?.port = 0; self?.listener = nil; sem.signal()
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener = l
        l.start(queue: q)
        _ = sem.wait(timeout: .now() + 2)
    }

    func reset() { q.sync { map.removeAll(); starts.removeAll(); counter = 0 } }

    /// The address the player should use for `url` (the url itself when it is not ours or the proxy is not running).
    /// `aid`: which sound track of a list with several (1 = the first, 0 = as it is); `root`: the film's list this one belongs to.
    func wrap(_ url: URL, size: FilmSize? = nil, aid: Int = 0, root: String? = nil) -> URL {
        start()
        guard port != 0, let h = url.host?.lowercased(), hosts.contains(h), ["http", "https"].contains(url.scheme ?? "") else { return url }
        return q.sync {
            counter += 1
            let id = String(counter)
            map[id] = Entry(url: url, size: size, aid: aid, root: root ?? id)
            let name = url.lastPathComponent.isEmpty ? "x" : url.lastPathComponent
            return URL(string: "http://127.0.0.1:\(port)/u/\(id)/\(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "x")") ?? url
        }
    }

    /// Where the pieces of the picture begin (the player starts a list only at the beginning of a piece); empty = not known.
    func pieces(of wrapped: URL) -> [Double] {
        let c = wrapped.pathComponents
        guard wrapped.host == "127.0.0.1", c.count > 2, c[1] == "u" else { return [] }
        return q.sync { starts[c[2]] ?? [] }
    }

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
        guard comps.count >= 2, comps[0] == "u", let entry = map[String(comps[1])] else { fail(c, 404); return }
        let url = entry.url
        var range: String?
        for l in lines.dropFirst() where l.lowercased().hasPrefix("range:") { range = l.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        var req = URLRequest(url: url)
        req.httpMethod = String(parts[0])
        req.httpShouldHandleCookies = false
        if let h = url.host?.lowercased(), hosts.contains(h), !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if !userAgent.isEmpty { req.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        // A playlist is rewritten, so it is always fetched whole and answered 200 (a range of it would be wrong).
        if let r = range, !url.path.lowercased().hasSuffix(".m3u8") { req.setValue(r, forHTTPHeaderField: "Range") }
        let job = Job(proxy: self, conn: c, url: url, size: entry.size, aid: entry.aid, root: entry.root, head: parts[0] == "HEAD")
        jobs[ObjectIdentifier(job)] = job
        let task = session.dataTask(with: req)
        router.add(task, job)
        job.start(task)
        c.stateUpdateHandler = { [weak job] st in
            switch st { case .failed, .cancelled: job?.cancel(); default: break }
        }
    }

    fileprivate func finished(_ j: Job) { q.async { self.jobs[ObjectIdentifier(j)] = nil } }

    private func fail(_ c: NWConnection, _ code: Int) {
        c.send(content: Data("HTTP/1.1 \(code) x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
    }

    /// Playlist: every address of our own host goes through here, the others stay as they are.
    fileprivate func rewrite(_ body: Data, base: URL, size: FilmSize?, aid: Int, root: String) -> Data {
        guard var text = String(data: body, encoding: .utf8) else { return body }
        if let z = size { text = AuthProxy.only(z, of: text) }
        text = AuthProxy.onlySound(aid, of: text)
        if text.contains("#EXTINF:") && !root.isEmpty {
            var at = 0.0, l: [Double] = []
            for line in text.components(separatedBy: "\n") where line.hasPrefix("#EXTINF:") {
                l.append(at)
                at += Double(line.dropFirst(8).prefix { $0.isNumber || $0 == "." }) ?? 0
            }
            q.sync { starts[root] = l }
        }
        func conv(_ s: String, _ root: String) -> String {
            let t = s.replacingOccurrences(of: "&amp;", with: "&")
            guard let u = URL(string: t, relativeTo: base)?.absoluteURL else { return s }
            return wrap(u, root: root).absoluteString
        }
        var out: [String] = []
        let uriRe = try? NSRegularExpression(pattern: "URI=\"([^\"]*)\"")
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
                out.append(conv(line, picture ? root : ""))
                picture = false
            }
        }
        return Data(out.joined(separator: "\n").utf8)
    }

    /// A list of several sizes: only the one picked on the page stays (or, on Auto, those up to the top), so the player
    /// cannot take another one by itself.
    static func only(_ z: FilmSize, of text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        func number(_ l: String, _ pattern: String) -> Int? {
            guard let m = l.range(of: pattern, options: .regularExpression) else { return nil }
            return Int(l[m].reversed().prefix { $0.isNumber }.reversed().map(String.init).joined())
        }
        var found: [(inf: Int, uri: Int, h: Int, kbps: Int)] = []
        for (i, l) in lines.enumerated() where l.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let u = lines.indices.first(where: { $0 > i && !lines[$0].isEmpty && !lines[$0].hasPrefix("#") }) else { continue }
            let bits = number(l, "AVERAGE-BANDWIDTH=[0-9]+") ?? number(l, "BANDWIDTH=[0-9]+") ?? 0
            found.append((i, u, number(l, "RESOLUTION=[0-9]+x[0-9]+") ?? 0, bits / 1000))
        }
        guard found.count > 1 else { return text }
        var keep = found
        if z.h > 0 {
            if let best = found.min(by: { a, b in
                let da = abs(a.h - z.h), db = abs(b.h - z.h)
                return da != db ? da < db : z.kbps > 0 && abs(a.kbps - z.kbps) < abs(b.kbps - z.kbps)
            }) { keep = [best] }
        } else if z.top > 0 {
            let low = found.filter { $0.h <= z.top + 8 }
            if !low.isEmpty { keep = low }
        }
        let stay = Set(keep.map { $0.inf })
        let gone = Set(found.filter { !stay.contains($0.inf) }.flatMap { [$0.inf, $0.uri] })
        return lines.enumerated().filter { !gone.contains($0.offset) }.map { $0.element }.joined(separator: "\n")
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

    fileprivate final class Job {
        let proxy: AuthProxy, conn: NWConnection, url: URL, size: FilmSize?, aid: Int, root: String, headOnly: Bool
        var task: URLSessionDataTask?
        var isList = false, body = Data(), type = "", status = 200, closed = false
        // The player reads slower than the network brings: at most a few megabytes wait in memory, then the server waits.
        private let lock = NSLock()
        private var waiting = 0, held = false
        init(proxy: AuthProxy, conn: NWConnection, url: URL, size: FilmSize?, aid: Int, root: String, head: Bool) { self.proxy = proxy; self.conn = conn; self.url = url; self.size = size; self.aid = aid; self.root = root; headOnly = head }

        func start(_ t: URLSessionDataTask) { task = t; t.resume() }

        func cancel() { closed = true; task?.cancel() }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let h = response as? HTTPURLResponse else { completionHandler(.cancel); return }
            status = h.statusCode
            type = h.value(forHTTPHeaderField: "Content-Type") ?? ""
            if status == 401 || status == 403 { proxy.onAuthFailed(status, url.absoluteString) }
            isList = type.lowercased().contains("mpegurl") || url.path.lowercased().hasSuffix(".m3u8")
            if !isList {
                var head = "HTTP/1.1 \(status) x\r\nConnection: close\r\n"
                for k in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
                    if let v = h.value(forHTTPHeaderField: k) { head += "\(k): \(v)\r\n" }
                }
                head += "\r\n"
                conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                if headOnly { completionHandler(.cancel); end(); return }
            }
            completionHandler(.allow)
        }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if closed { return }
            if isList { body.append(data) } else { 
                let n = data.count
                lock.lock(); waiting += n; if waiting > 6_000_000 && !held { held = true; dataTask.suspend() }; lock.unlock()
                conn.send(content: data, completion: .contentProcessed { [weak self] e in
                    guard let self = self else { return }
                    self.lock.lock(); self.waiting -= n
                    if self.held && self.waiting < 2_000_000 { self.held = false; dataTask.resume() }
                    self.lock.unlock()
                    if e != nil { self.cancel() }
                })
            }
        }

        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if isList && !closed {
                let out = (status == 200 || status == 206) ? proxy.rewrite(body, base: url, size: size, aid: aid, root: root) : body
                let head = "HTTP/1.1 \(status == 206 ? 200 : status) x\r\nContent-Type: \(type.isEmpty ? "application/vnd.apple.mpegurl" : type)\r\nContent-Length: \(out.count)\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(head.utf8) + out, completion: .contentProcessed { _ in })
            } else if !isList && !headOnly && error != nil && status == 200 && !closed {
                // upstream broke in the middle: close, the player asks again
            }
            end()
        }

        private func end() {
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [conn] _ in conn.cancel() })
            proxy.finished(self)
        }
    }
}
