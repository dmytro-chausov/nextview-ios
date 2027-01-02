import UIKit
import WebKit
import AVFoundation
import AVKit
import MediaPlayer

let appVersion = "0.7.8"
/// The TV's name for the server while the app runs: what it converts for a TV is one film, whoever fetches it (phone or TV).
private let tvName = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Sound.hook()
        // Sound with the silent switch on, and keeps playing with the screen off.
        // Beside the first screen, not before it: iOS takes its time to answer.
        DispatchQueue.global(qos: .userInitiated).async {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        let w = UIWindow(frame: UIScreen.main.bounds)
        if let i = CommandLine.arguments.firstIndex(of: "-nvselftest"), i + 1 < CommandLine.arguments.count {
            w.rootViewController = SelfTestVC(url: CommandLine.arguments[i + 1])
            w.makeKeyAndVisible(); window = w
            return true
        }
        w.rootViewController = MainVC()
        w.makeKeyAndVisible()
        window = w
        return true
    }
}

private let roomRegex = try! NSRegularExpression(pattern: "^(https?://[^/]+(?:/[^?#]*?)?)/(?:index\\.php/)?apps/nextview/party/([A-Za-z0-9_-]+)", options: [.caseInsensitive])

private func hostOf(_ s: String) -> String { (URL(string: s)?.host ?? "").lowercased() }
private func roomKey(_ link: String) -> String {
    let r = NSRange(link.startIndex..., in: link)
    guard let m = roomRegex.firstMatch(in: link, options: [], range: r), let g = Range(m.range(at: 2), in: link) else { return "" }
    return hostOf(link) + "/" + String(link[g])
}

final class MainVC: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    private let d = UserDefaults.standard
    private var web: WKWebView!
    private var micObs: NSKeyValueObservation?
    private var setup: WKWebView!
    private let filmHost = UIView()
    private let dim = UIView()
    private let glow = UIView()
    private let film = Film()
    /// Sets the phone's volume for the page's slider. As long as it stands in the window iOS hides its own volume bar,
    /// so it is put there only for the moment of setting.
    private let volumeView = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 10, height: 10))
    private var volWant: Float = 1, volAway: DispatchWorkItem?
    private let strip = TopStrip()
    private let cover = Pulse()
    private var coverNo = 0
    private var stripShown: NSLayoutConstraint!, stripGone: NSLayoutConstraint!
    private var filmSeen = Date.distantPast
    private var inside: [NSLayoutConstraint] = [], edges: [NSLayoutConstraint] = [] // the pages' place: usual, full screen
    private let routePicker = AVRoutePickerView(frame: CGRect(x: -100, y: -100, width: 10, height: 10))
    private var lastAuto: [String: Date] = [:]
    private var pageFull = false
    private var showingSetup = true
    private var extraHost = ""
    private var savedBright: CGFloat = -1
    private var volObs: NSKeyValueObservation?
    private var roomTimer: Timer?
    private var continueJson = "", continueFor = ""

    // MARK: settings

    private var server: String { get { d.string(forKey: "server") ?? "" } set { d.set(newValue, forKey: "server") } }
    private var ownPlayer: Bool { get { d.object(forKey: "ownPlayer") as? Bool ?? true } set { d.set(newValue, forKey: "ownPlayer") } }
    private var rooms: [[String: Any]] {
        get {
            guard let s = d.string(forKey: "rooms"), let x = s.data(using: .utf8), let a = try? JSONSerialization.jsonObject(with: x) as? [[String: Any]] else { return [] }
            return a
        }
        set {
            if let x = try? JSONSerialization.data(withJSONObject: newValue), let s = String(data: x, encoding: .utf8) { d.set(s, forKey: "rooms") }
        }
    }

    private var lang: String {
        let l = String((Locale.preferredLanguages.first ?? "en").prefix(2)).lowercased()
        return l == "uk" || l == "ru" ? l : "en"
    }
    private func tr(_ k: String) -> String {
        let t: [String: [String: String]] = [
            "home": ["en": "Start screen", "ru": "Стартовый экран", "uk": "Стартовий екран"],
            "library": ["en": "Library", "ru": "Библиотека", "uk": "Бібліотека"],
            "room": ["en": "Room by link", "ru": "Комната по ссылке", "uk": "Кімната за посиланням"],
            "reload": ["en": "Reload", "ru": "Обновить", "uk": "Оновити"],
            "server": ["en": "Change server", "ru": "Сменить сервер", "uk": "Змінити сервер"],
            "cancel": ["en": "Cancel", "ru": "Отмена", "uk": "Скасувати"],
            "failed": ["en": "Could not open the page", "ru": "Не удалось открыть страницу", "uk": "Не вдалося відкрити сторінку"],
            "retry": ["en": "Try again", "ru": "Повторить", "uk": "Повторити"],
        ]
        return t[k]?[lang] ?? t[k]?["en"] ?? k
    }

    // MARK: setup of the screen

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.043, green: 0.043, blue: 0.063, alpha: 1)

        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.websiteDataStore = WKWebsiteDataStore.default()
        cfg.userContentController.add(WeakHandler(self), name: "nv")
        web = WKWebView(frame: .zero, configuration: cfg)
        style(web, clear: true)

        let cfg2 = WKWebViewConfiguration()
        cfg2.userContentController.add(WeakHandler(self), name: "nv")
        setup = WKWebView(frame: .zero, configuration: cfg2)
        style(setup, clear: false)

        // The strip on top: home, logo and name, more. Every page and the film start under it.
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.isHidden = true
        view.addSubview(strip)
        stripShown = strip.heightAnchor.constraint(equalToConstant: TopStrip.height)
        stripGone = strip.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            strip.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stripGone,
        ])
        for v in [filmHost, dim, glow, web!, setup!] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
            inside += [
                v.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                v.topAnchor.constraint(equalTo: strip.bottomAnchor),
                v.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            ]
            edges += [
                v.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                v.topAnchor.constraint(equalTo: view.topAnchor),
                v.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ]
        }
        NSLayoutConstraint.activate(inside)
        filmHost.clipsToBounds = true
        filmHost.addSubview(film.view)
        dim.backgroundColor = .black; dim.alpha = 0; dim.isUserInteractionEnabled = false
        glow.backgroundColor = .white; glow.alpha = 0; glow.isUserInteractionEnabled = false
        filmHost.isUserInteractionEnabled = false
        // dim and glow only cover the film's place, not the page
        dim.isHidden = true; glow.isHidden = true

        film.js = { [weak self] s in self?.js(s) }
        AuthProxy.shared.freshCookies = { [weak self] go in
            DispatchQueue.main.async { if let s = self { s.takeCookies { _ in go() } } else { go() } }
        }
        film.signed = { [weak self] url, id, aid, at, asIs, so, size, all, burn, stage, done in
            guard let w = self?.web, let s = self, s.allowed(w.url) else { done(nil); return }
            // (the plain call: the Swift one needs a library that iOS 18 and older do not have, and the app would not even start there)
            w.__callAsyncJavaScript(Shims.signed, arguments: ["url": url, "id": id, "aid": aid, "at": at, "asIs": asIs, "so": so.map { $0 as Any } ?? NSNull(), "size": size, "all": all, "burn": burn, "stage": stage, "tv": tvName], inFrame: nil, in: .page) { v, _ in
                guard let a = v as? String, !a.isEmpty else { done(nil); return }
                self?.takeCookies { _ in
                    // iOS' player sends the cookies it finds in the app's own store: only those that outlive the app are there, and with
                    // such a part Nextcloud signs in anew by itself and throws the page out. So the store gets all of them.
                    AuthProxy.shared.cookies.forEach { HTTPCookieStorage.shared.setCookie($0) }
                    done(a)
                }
            }
        }
        film.poster = { [weak self] url, done in
            guard let w = self?.web, let s = self, s.allowed(w.url) else { done(nil); return }
            w.__callAsyncJavaScript(Shims.poster, arguments: ["url": url], inFrame: nil, in: .page) { v, _ in
                guard let a = v as? String, let d = Data(base64Encoded: a) else { done(nil); return }
                done(UIImage(data: d))
            }
        }
        film.webWidth = { [weak self] in self?.web.bounds.width ?? 0 }
        film.onLook = { [weak self] in self?.look() }
        film.hostBounds = { [weak self] in self?.filmHost.bounds ?? .zero }
        film.inRoom = { [weak self] in roomKey(self?.web?.url?.absoluteString ?? "") != "" }

        // The microphone of a room is on or off: the film's sound makes room for it.
        micObs = web.observe(\.microphoneCaptureState, options: [.new]) { w, _ in
            let on = w.microphoneCaptureState != .none
            DispatchQueue.main.async { Sound.room(mic: on) }
        }

        volumeView.alpha = 0.01
        routePicker.alpha = 0.01
        routePicker.prioritizesVideoDevices = true
        view.addSubview(routePicker)
        volObs = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, ch in
            let v = Int(((ch.newValue ?? 0) * 100).rounded())
            self?.js("window.__nvSetVol&&window.__nvSetVol(\(v))")
        }

        // From the right edge: the menu (the Back button of the Android app does that there).
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeMenu(_:)))
        edge.edges = .right
        view.addGestureRecognizer(edge)

        strip.more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            guard let self = self else { done([]); return }
            var l: [UIMenuElement] = []
            if !self.server.isEmpty { l.append(UIAction(title: self.tr("library"), image: UIImage(systemName: "play.rectangle.on.rectangle")) { _ in self.openLibrary() }) }
            l.append(UIAction(title: self.tr("reload"), image: UIImage(systemName: "arrow.clockwise")) { _ in self.web.reload() })
            // The app's own first screen: link of a room, last rooms, server.
            l.append(UIAction(title: self.tr("home"), image: UIImage(systemName: "house")) { _ in self.showSetup() })
            done(l)
        }])
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.stripLook() }
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)

        if server.isEmpty || CommandLine.arguments.contains("-nvhome") { showSetup() }
        else if CommandLine.arguments.contains("-nvlibrary") { openLibrary() }
        else {
            // Signed in: the library first. Not signed in: our own home screen (link field, rooms), never the login page by itself.
            // Signed in the last time: the page is asked for at once, the cookies are looked at meanwhile.
            let known = d.bool(forKey: "signedIn")
            if known { openLibrary() }
            hasSession { [weak self] ok in
                guard let self = self else { return }
                if !ok { self.showSetup() } else if !known { self.openLibrary() }
            }
        }
    }

    /// Is there a signed-in Nextcloud session in the page's cookies?
    private func hasSession(_ done: @escaping (Bool) -> Void) {
        guard let host = URL(string: server)?.host?.lowercased() else { done(false); return }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { all in
            let ok = all.contains { c in
                let dom = (c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain).lowercased()
                return (host == dom || host.hasSuffix("." + dom)) && ["nc_username", "nc_token", "oc_sessionPassphrase"].contains(c.name)
            }
            DispatchQueue.main.async { UserDefaults.standard.set(ok, forKey: "signedIn"); done(ok) }
        }
    }

    /// The play sign that is drawn again and again while the library is on its way. Over the whole screen, the strip too.
    private func coverUp() {
        if cover.superview == nil {
            cover.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(cover)
            NSLayoutConstraint.activate([
                cover.topAnchor.constraint(equalTo: view.topAnchor), cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                cover.leadingAnchor.constraint(equalTo: view.leadingAnchor), cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        cover.start()
        cover.layer.removeAllAnimations()
        cover.alpha = 1; cover.isHidden = false
        coverNo += 1
        let no = coverNo
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in if self?.coverNo == no { self?.uncover() } }
    }

    private func uncover() {
        if cover.isHidden || cover.superview == nil { return }
        coverNo += 1
        let no = coverNo
        UIView.animate(withDuration: 0.15, animations: { self.cover.alpha = 0 }) { _ in if self.coverNo == no { self.cover.isHidden = true; self.cover.stop() } }
    }

    /// The strip stands over the server's pages only; it goes away for a film and comes back a little after it,
    /// so that a short change of the player does not move the page.
    private func stripLook() {
        if film.shown { filmSeen = Date() }
        let on = !(showingSetup || pageFull || Date().timeIntervalSince(filmSeen) < 1.5)
        if on == !strip.isHidden { return }
        strip.isHidden = !on
        if on { stripGone.isActive = false; stripShown.isActive = true } else { stripShown.isActive = false; stripGone.isActive = true }
    }

    private func style(_ w: WKWebView, clear: Bool) {
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = false
        w.scrollView.contentInsetAdjustmentBehavior = .never
        w.isOpaque = false
        w.backgroundColor = clear ? .clear : UIColor(red: 0.043, green: 0.043, blue: 0.063, alpha: 1)
        w.scrollView.backgroundColor = .clear
        if #available(iOS 16.4, *) { w.isInspectable = true }
    }

    @objc private func becameActive() {
        DispatchQueue.global(qos: .userInitiated).async { try? AVAudioSession.sharedInstance().setActive(true) }
        if showingSetup { loadContinue() }
    }

    // MARK: status bar, rotation

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent } // the place around the pages is always dark
    override var prefersStatusBarHidden: Bool { pageFull }
    override var prefersHomeIndicatorAutoHidden: Bool { pageFull }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { pageFull ? .landscape : .allButUpsideDown }

    private func setFull(_ on: Bool) {
        if pageFull == on { return }
        pageFull = on
        // Full screen: the film takes the whole glass, the buttons keep clear of the notch (see the page's --nv-sl / --nv-sr).
        NSLayoutConstraint.deactivate(on ? inside : edges)
        NSLayoutConstraint.activate(on ? edges : inside)
        view.backgroundColor = on ? .black : UIColor(red: 0.043, green: 0.043, blue: 0.063, alpha: 1)
        tellInsets()
        stripLook()
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfSupportedInterfaceOrientations()
        if let scene = view.window?.windowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscape : .allButUpsideDown)) { _ in }
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        tellInsets()
    }

    private func tellInsets() {
        guard web != nil else { return }
        let i = pageFull ? view.safeAreaInsets : .zero
        js("(function(s){s.setProperty('--nv-sl','\(Int(i.left))px');s.setProperty('--nv-sr','\(Int(i.right))px')})(document.documentElement.style)")
    }

    // MARK: showing the two pages

    private func showSetup() {
        showingSetup = true
        uncover()
        film.drop(); film.rect("")
        setFull(false); resetBright()
        stripLook()
        setup.isHidden = false
        web.isHidden = true
        web.load(URLRequest(url: URL(string: "about:blank")!))
        let data: [String: Any] = [
            "server": server, "rooms": rooms, "player": ownPlayer, "night": false, "direct": true, "notes": false,
            "downloads": [Any](), "lang": lang, "wv": 0, "version": appVersion,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: data)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let uc = setup.configuration.userContentController
        uc.removeAllUserScripts()
        uc.addUserScript(WKUserScript(source: Shims.home.replacingOccurrences(of: "__NV_DATA__", with: json), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if let u = Bundle.main.url(forResource: "home", withExtension: "html") {
            setup.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent())
        }
        loadContinue()
    }

    private func showWeb() {
        showingSetup = false
        filmSeen = .distantPast
        stripLook()
        setup.isHidden = true
        web.isHidden = false
    }

    /// The server's address was typed without "https://", and no page of it has come yet.
    private var bareServer = false

    /// An address inside one's own four walls: nothing of it goes over the internet.
    static func atHome(_ host: String) -> Bool {
        let h = host.lowercased(), n = h.split(separator: ".").map { Int($0) ?? -1 }
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".lan") || h.hasSuffix(".home.arpa") || (!h.isEmpty && !h.contains(".") && !h.contains(":")) { return true }
        return n.count == 4 && !n.contains { $0 < 0 || $0 > 255 } && (n[0] == 10 || n[0] == 127 || (n[0] == 192 && n[1] == 168) || (n[0] == 172 && (16...31).contains(n[1])))
    }

    private func openLibrary() {
        guard !server.isEmpty, let u = URL(string: server + "/index.php/apps/nextview/") else { showSetup(); return }
        prepareWeb()
        showWeb()
        coverUp()
        web.load(URLRequest(url: u))
    }

    private func openRoom(_ link: String) {
        guard roomKey(link) != "", let u = URL(string: link) else { return }
        extraHost = hostOf(link)
        d.set(extraHost, forKey: "extraHost")
        rememberRoom(link, "", "")
        prepareWeb()
        showWeb()
        web.load(URLRequest(url: u))
    }

    /// The door must be in the page before its own scripts run.
    private func prepareWeb() {
        extraHost = d.string(forKey: "extraHost") ?? extraHost
        let ses = AVAudioSession.sharedInstance()
        let initJson = "{\"bright\":\(brightPct()),\"vol\":\(Int((ses.outputVolume * 100).rounded())),\"version\":\"\(appVersion)\",\"player\":\(ownPlayer ? "true" : "false")}"
        let uc = web.configuration.userContentController
        uc.removeAllUserScripts()
        // The door is always there (home, brightness, AirPlay button); the app's own player (mpv) only when it is switched on.
        uc.addUserScript(WKUserScript(source: Shims.page.replacingOccurrences(of: "__NV_INIT__", with: initJson), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        uc.addUserScript(WKUserScript(source: Shims.voice, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if ownPlayer { uc.addUserScript(WKUserScript(source: Shims.clock, injectionTime: .atDocumentStart, forMainFrameOnly: true)) }
        uc.addUserScript(WKUserScript(source: Shims.cred, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    /// Where a remembered password belongs: this server's sign-in, or one room. Only https pages of our own server.
    /// The page's cookies for the person's own server, as they are now, for the app's players.
    private func takeCookies(_ then: @escaping (MainVC) -> Void) {
        let hs = Set([hostOf(server), extraHost].filter { !$0.isEmpty })
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] all in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let mine = all.filter { c in
                    let dom = (c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain).lowercased()
                    return hs.contains { $0 == dom || $0.hasSuffix("." + dom) }
                }
                AuthProxy.shared.cookie = HTTPCookie.requestHeaderFields(with: mine)["Cookie"] ?? ""
                AuthProxy.shared.cookies = mine
                AuthProxy.shared.hosts = hs
                then(self)
            }
        }
    }

    private func credKey(_ url: String) -> String? {
        guard let u = URL(string: url), u.scheme?.lowercased() == "https", allowed(u), let h = u.host?.lowercased() else { return nil }
        let r = roomKey(url)
        return r.isEmpty ? "login:" + h : "room:" + r
    }

    private func allowed(_ u: URL?) -> Bool {
        guard let u = u else { return false }
        let sch = (u.scheme ?? "").lowercased()
        if sch == "about" || sch == "blob" || sch == "data" { return true }
        let h = (u.host ?? "").lowercased()
        if h.isEmpty { return false }
        return h == hostOf(server) || h == extraHost
    }

    // MARK: rooms of the first screen

    private func rememberRoom(_ link: String, _ title: String, _ poster: String) {
        let key = roomKey(link)
        if key.isEmpty { return }
        var keepTitle = title, pic = poster
        let old = rooms
        for r in old where roomKey((r["link"] as? String) ?? "") == key {
            if keepTitle.isEmpty { keepTitle = (r["title"] as? String) ?? "" }
            if pic.isEmpty { pic = (r["poster"] as? String) ?? "" }
        }
        var out: [[String: Any]] = [["link": link, "title": keepTitle, "poster": pic, "at": Int(Date().timeIntervalSince1970 * 1000)]]
        for r in old where roomKey((r["link"] as? String) ?? "") != key && out.count < 12 { out.append(r) }
        rooms = out
    }

    private func forgetRoom(_ link: String) {
        let key = roomKey(link)
        Vault.delete(key: "room:" + key)
        rooms = rooms.filter { roomKey(($0["link"] as? String) ?? "") != key }
    }

    @objc private func readRoomName() {
        guard let u = web.url?.absoluteString, roomKey(u) != "" else { return }
        let code = "(function(){var e=document.querySelector('.vr-party-title'),p='';"
            + "try{p=document.documentElement.getAttribute('data-nv-poster')||'';if(!p){var i=document.querySelector('img.vr-party-poster');if(i&&i.naturalWidth)p=i.getAttribute('src')||''}"
            + "if(p)p=new URL(p,location.href).href}catch(x){p=''}"
            + "return (e?e.textContent.trim().slice(0,120):'')+'\\n'+p})()"
        web.evaluateJavaScript(code) { [weak self] r, _ in
            guard let self = self, let s = r as? String else { return }
            let parts = s.components(separatedBy: "\n")
            let title = parts.first ?? ""
            var poster = parts.count > 1 ? parts[1] : ""
            if !(poster.hasPrefix("https://") && hostOf(poster) == hostOf(u)) { poster = "" }
            if !title.isEmpty || !poster.isEmpty { self.rememberRoom(u, title, poster) }
        }
    }

    // MARK: continue watching (first screen)

    private func loadContinue() {
        let srv = server
        guard !srv.isEmpty, let host = URL(string: srv)?.host else { continueJson = ""; continueFor = ""; return }
        if srv == continueFor && !continueJson.isEmpty { js("window.nvContinue&&nvContinue(\(continueJson))", on: setup) }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] all in
            let mine = all.filter { c in
                let dom = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
                return host == dom || host.hasSuffix("." + dom)
            }
            guard !mine.isEmpty, let cookie = HTTPCookie.requestHeaderFields(with: mine)["Cookie"] else { return }
            Task { [weak self] in
                func get(_ s: String, _ max: Int) async -> Data? {
                    guard let u = URL(string: s) else { return nil }
                    var r = URLRequest(url: u, timeoutInterval: 12)
                    r.setValue(cookie, forHTTPHeaderField: "Cookie")
                    r.httpShouldHandleCookies = false
                    guard let (data, resp) = try? await URLSession.shared.data(for: r),
                          (resp as? HTTPURLResponse)?.statusCode == 200, data.count <= max else { return nil }
                    return data
                }
                guard let b = await get(srv + "/index.php/apps/nextview/api/continue", 200000),
                      let top = try? JSONSerialization.jsonObject(with: b) as? [String: Any],
                      let items = top["items"] as? [[String: Any]] else { return }
                var out: [[String: Any]] = []
                for it in items.prefix(10) {
                    let id = (it["id"] as? NSNumber)?.int64Value ?? 0
                    var o: [String: Any] = ["id": id, "name": (it["name"] as? String) ?? "",
                                            "position": (it["position"] as? NSNumber)?.doubleValue ?? 0,
                                            "duration": (it["duration"] as? NSNumber)?.doubleValue ?? 0]
                    if let pic = await get(srv + "/index.php/core/preview?fileId=\(id)&x=320&y=180&a=0", 300000), pic.count > 100 {
                        o["pic"] = "data:image/jpeg;base64," + pic.base64EncodedString()
                    }
                    out.append(o)
                }
                guard let jd = try? JSONSerialization.data(withJSONObject: out), let js = String(data: jd, encoding: .utf8) else { return }
                await MainActor.run {
                    guard let self = self, srv == self.server else { return }
                    self.continueJson = js; self.continueFor = srv
                    self.js("window.nvContinue&&nvContinue(\(js))", on: self.setup)
                }
            }
        }
    }

    // MARK: brightness, volume

    private func brightPct() -> Int { Int((UIScreen.main.brightness * 100).rounded()) }
    private func resetBright() {
        if savedBright >= 0 { UIScreen.main.brightness = savedBright; savedBright = -1 }
    }
    private func setBright(_ pct: Int) {
        if pct == -2 { resetBright(); return }
        if savedBright < 0 { savedBright = UIScreen.main.brightness }
        UIScreen.main.brightness = CGFloat(max(2, min(100, pct))) / 100
    }
    private func setSysVol(_ pct: Double) {
        let v = Float(max(0, min(100, pct)) / 100)
        // The page repeats what the phone's own buttons did: nothing to do.
        if volumeView.superview == nil, abs(AVAudioSession.sharedInstance().outputVolume - v) < 0.006 { return }
        volWant = v
        if volumeView.superview == nil {
            view.addSubview(volumeView)
            // A slider just put there comes a moment later and takes the phone's own value first.
            for t in [0.15, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in self?.putSysVol() } }
        } else { putSysVol() }
        volAway?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.volumeView.removeFromSuperview() }
        volAway = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }
    private func putSysVol() {
        for s in volumeView.subviews { if let sl = s as? UISlider { sl.value = volWant; sl.sendActions(for: .touchUpInside) } }
    }

    /// Brightness of the picture: darker with a black layer, brighter with a white one, only over the film's place.
    private func look() {
        let k = film.brightness
        let shown = film.shown && abs(k - 1) > 0.004
        dim.isHidden = !(shown && k < 1)
        glow.isHidden = !(shown && k > 1)
        dim.alpha = max(0, min(0.7, 1 - k))
        glow.alpha = max(0, min(0.5, (k - 1) * 0.6))
    }

    // MARK: JS

    func js(_ s: String, on w: WKWebView? = nil) {
        (w ?? web)?.evaluateJavaScript(s, completionHandler: nil)
    }

    // MARK: messages from the pages

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let body = m.body as? [String: Any], let name = body["m"] as? String else { return }
        let arg = body["d"]
        let fromSetup = (m.webView === setup)
        if fromSetup { homeMessage(name, arg); return }
        guard m.webView === web else { return }
        switch name {
        case "play":
            guard let s = arg as? String, let dta = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: dta) as? [String: Any] else { return }
            let id = (o["id"] as? NSNumber)?.intValue ?? 0
            let url = (o["url"] as? String) ?? ""
            let under = (o["under"] as? Bool) ?? false
            if !ownPlayer || !under || !url.lowercased().hasPrefix("http") || !allowed(URL(string: url)) || !allowed(web.url) {
                js("window.__nvDone&&window.__nvDone(\(id),{failed:true,reason:'\(under ? "refused" : "old-page")'})")
                return
            }
            // The signed-in session of the page goes along (own server only), then the film starts.
            takeCookies { me in
                // Asked here and not at the start: the answer waits for the page's own process.
                if me.film.userAgent.isEmpty { me.film.userAgent = (me.web.value(forKey: "userAgent") as? String) ?? "" }
                AuthProxy.shared.userAgent = me.film.userAgent
                me.film.play(o)
            }
        case "command":
            guard let s = arg as? String, let dta = s.data(using: .utf8), let c = try? JSONSerialization.jsonObject(with: dta) as? [Any] else { return }
            if (c.first as? String) == "sysvol" { setSysVol((c.count > 1 ? (c[1] as? NSNumber)?.doubleValue : nil) ?? 100); return }
            film.command(c)
        case "credSave":
            if let o = arg as? [String: Any], let u = o["u"] as? String, let p = o["p"] as? String, let key = credKey((o["url"] as? String) ?? "") {
                Vault.save(key: key, user: u, pass: p)
                d.set(false, forKey: "noAutoLogin") // typed by hand: automatic sign-in is allowed again
            }
        case "credAsk":
            if let o = arg as? [String: Any], let url = o["url"] as? String, let key = credKey(url), let c = Vault.load(key: key) {
                // Fill in always; send only when this is not after a sign-out, not after a refusal and not twice within 90 s.
                let wrong = (o["error"] as? Bool) ?? false
                let recent = Date().timeIntervalSince(lastAuto[key] ?? .distantPast) < 90
                let go = !wrong && !recent && !d.bool(forKey: "noAutoLogin")
                if go { lastAuto[key] = Date() }
                if let j = try? JSONSerialization.data(withJSONObject: [c.user, c.pass, go] as [Any]), let js = String(data: j, encoding: .utf8) {
                    self.js("(function(a){window.__nvFill&&window.__nvFill(a[0],a[1],a[2])})(\(js))")
                }
            }
        case "drawn": uncover()
        case "voice": Sound.room(voice: (arg as? Bool) ?? false)
        case "stop": film.stop()
        case "auto": film.setAuto((arg as? Bool) ?? false)
        case "pip": film.smallWindow((arg as? Bool) ?? true)
        case "rect": film.rect((arg as? String) ?? "")
        case "full": setFull((arg as? Bool) ?? false)
        case "home":
            if server.isEmpty { showSetup() } else { hasSession { [weak self] ok in if ok { self?.openLibrary() } else { self?.showSetup() } } }
        case "bright": setBright((arg as? NSNumber)?.intValue ?? -2)
        case "cast":
            for s in routePicker.subviews { if let b = s as? UIButton { b.sendActions(for: .touchUpInside) } }
        default: break
        }
    }

    private func homeMessage(_ name: String, _ arg: Any?) {
        switch name {
        case "library":
            if let s = arg as? String { bareServer = false; server = s; openLibrary() }
        case "libraryBare":
            if let s = arg as? String { bareServer = true; server = s; openLibrary() }
        case "signOut":
            d.set(false, forKey: "signedIn")
            server = ""; continueJson = ""; continueFor = ""
            Vault.deleteAll(); d.set(false, forKey: "noAutoLogin")
            let ds = WKWebsiteDataStore.default()
            ds.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { recs in
                ds.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: recs) {}
            }
        case "watch":
            if let id = arg as? String, !server.isEmpty, id.range(of: "^[0-9]{1,18}$", options: .regularExpression) != nil,
               let u = URL(string: server + "/index.php/apps/nextview/?nv=\(Int(Date().timeIntervalSince1970 * 1000))#watch/\(id)") {
                prepareWeb(); showWeb(); web.load(URLRequest(url: u))
            }
        case "room": if let s = arg as? String { openRoom(s) }
        case "forget": if let s = arg as? String { forgetRoom(s) }
        case "remember":
            if let s = arg as? String, let dta = s.data(using: .utf8), let r = try? JSONSerialization.jsonObject(with: dta) as? [String: Any],
               roomKey((r["link"] as? String) ?? "") != "" {
                var l = rooms
                l.append(r)
                rooms = l.sorted { ((($0["at"] as? NSNumber)?.int64Value ?? 0) > (($1["at"] as? NSNumber)?.int64Value ?? 0)) }
            }
        case "player": ownPlayer = (arg as? Bool) ?? true
        case "paste":
            let s = UIPasteboard.general.string ?? ""
            if !s.isEmpty, let dta = try? JSONSerialization.data(withJSONObject: [s], options: []), let j = String(data: dta, encoding: .utf8) {
                js("(function(){var v=\(j)[0],i=document.getElementById('link');if(!i)return;i.value=v.trim();i.dispatchEvent(new Event('input'));var f=document.getElementById('roomForm');if(f&&f.requestSubmit)f.requestSubmit()})()", on: setup)
            }
        default: break
        }
    }

    // MARK: menu from the right edge

    @objc private func edgeMenu(_ g: UIScreenEdgePanGestureRecognizer) {
        guard g.state == .began else { return }
        showMenu()
    }

    @objc private func showMenu() {
        guard presentedViewController == nil else { return }
        let a = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        if !showingSetup { a.addAction(UIAlertAction(title: "🏠 " + tr("home"), style: .default) { _ in self.showSetup() }) }
        if !server.isEmpty { a.addAction(UIAlertAction(title: tr("library"), style: .default) { _ in self.openLibrary() }) }
        if !showingSetup { a.addAction(UIAlertAction(title: tr("reload"), style: .default) { _ in self.web.reload() }) }
        a.addAction(UIAlertAction(title: tr("cancel"), style: .cancel))
        a.popoverPresentationController?.sourceView = view
        a.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.maxX - 1, y: view.bounds.midY, width: 1, height: 1)
        present(a, animated: true)
    }

    // MARK: navigation

    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url else { decisionHandler(.cancel); return }
        if w === setup {
            // The first screen is the file of the app; links go to the browser.
            if u.isFileURL || u.scheme == "about" { decisionHandler(.allow); return }
            if ["http", "https"].contains((u.scheme ?? "").lowercased()) { UIApplication.shared.open(u) }
            decisionHandler(.cancel); return
        }
        if allowed(u) {
            if u.path.lowercased().contains("/logout") { d.set(true, forKey: "noAutoLogin") } // signed out by hand: only filled in next time
            decisionHandler(.allow); return
        }
        let s = (u.scheme ?? "").lowercased()
        if action.navigationType == .linkActivated && roomKey(u.absoluteString) != "" {
            DispatchQueue.main.async { self.openRoom(u.absoluteString) }
            decisionHandler(.cancel); return
        }
        if s == "http" || s == "https" || s == "mailto" || s == "tel" { UIApplication.shared.open(u) }
        decisionHandler(.cancel)
    }

    func webView(_ w: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard w === web else { return }
        // Another page: its film is over, and so is its place on the screen.
        Sound.room(voice: false)
        film.drop(); film.rect("")
        setFull(false); resetBright()
        look()
    }

    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        guard w === web, let u = w.url?.absoluteString else { return }
        uncover()
        if !showingSetup { bareServer = false }
        if !showingSetup { hasSession { _ in } } // remembered for the next start
        roomTimer?.invalidate()
        if roomKey(u) != "" {
            roomTimer = Timer.scheduledTimer(timeInterval: 4, target: self, selector: #selector(readRoomName), userInfo: nil, repeats: false)
        }
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard w === web, (error as NSError).code != NSURLErrorCancelled else { return }
        // Typed without "https://" and nobody answers that way: at home many servers have only plain http. On the internet never by
        // itself: the password would travel for everybody to read.
        if bareServer, server.hasPrefix("https://"), MainVC.atHome(hostOf(server)) {
            bareServer = false
            server = "http://" + server.dropFirst(8)
            openLibrary()
            return
        }
        uncover()
        let failed = (error as NSError).userInfo[NSURLErrorFailingURLStringErrorKey] as? String ?? server
        let page = "<html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head>"
            + "<body style='background:#0b0b10;color:#f4f2fb;font-family:-apple-system;text-align:center;padding:30vh 24px 0'>"
            + "<p style='font-size:18px'>\(tr("failed"))</p>"
            + "<p><a style='color:#a78bfa;font-size:17px' href='\(failed)'>\(tr("retry"))</a></p></body></html>"
        w.loadHTMLString(page, baseURL: URL(string: server))
    }

    // The page asks for the microphone / camera (voice in rooms): only our own server's pages.
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let h = origin.host.lowercased()
        decisionHandler(w === web && (h == hostOf(server) || h == extraHost) ? .grant : .deny)
    }

    func webView(_ w: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let u = action.request.url {
            if allowed(u) && w === web { w.load(URLRequest(url: u)) }
            else if ["http", "https"].contains((u.scheme ?? "").lowercased()) { UIApplication.shared.open(u) }
        }
        return nil
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        a.addAction(UIAlertAction(title: tr("cancel"), style: .cancel) { _ in completionHandler(false) })
        present(a, animated: true)
    }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }
}

/// WKUserContentController keeps its handlers alive: a weak go-between avoids a loop.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

/// Build-machine test: plays one address with the app's own player and prints what happens (no page, no server).
final class SelfTestVC: UIViewController {
    private let film = Film()
    private let url: String
    private var last = ""
    init(url: String) { self.url = url; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.addSubview(film.view)
        print("NVSELFTEST keychain works: \(Vault.selfCheck())")
        film.webWidth = { 300 }
        film.hostBounds = { CGRect(x: 0, y: 0, width: 300, height: 200) }
        film.js = { [weak self] s in self?.last = s }
        // As in the app: the film is started first, the page tells the place a little later; it starts at 20 s.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-nvcookie"), i + 1 < args.count { AuthProxy.shared.cookie = args[i + 1] }
        AuthProxy.shared.hosts = ["127.0.0.1"]
        film.play(["url": url, "id": 1, "title": "selftest", "start": args.contains("-nvstart") ? 20 : 0])
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.film.rect("{\"x\":0,\"y\":0,\"w\":300,\"h\":200,\"iw\":300}")
        }
        if args.contains("-nvprobe"), let u0 = URL(string: url) {
            let w = AuthProxy.shared.wrap(u0)
            print("NVSELFTEST probe \(w)")
            URLSession.shared.dataTask(with: w) { d, r, e in
                let txt = String(data: d ?? Data(), encoding: .utf8) ?? "(binary \(d?.count ?? 0))"
                print("NVSELFTEST probe master status=\((r as? HTTPURLResponse)?.statusCode ?? -1) err=\(String(describing: e)) body=\(txt.prefix(500).replacingOccurrences(of: "\n", with: " / "))")
                if let seg = txt.components(separatedBy: "\n").first(where: { $0.hasPrefix("http") }), let su = URL(string: seg) {
                    URLSession.shared.dataTask(with: su) { d2, r2, e2 in
                        print("NVSELFTEST probe segment status=\((r2 as? HTTPURLResponse)?.statusCode ?? -1) bytes=\(d2?.count ?? 0) err=\(String(describing: e2))")
                    }.resume()
                }
            }.resume()
        }
        var n = 0
        Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] t in
            guard let self = self else { return }
            n += 1
            print("NVSELFTEST t=\(n * 4)s \(self.film.debug())")
            if self.last.contains("__nvDone") { print("NVSELFTEST done: \(self.last)") }
            if n >= 5 { print("NVSELFTEST end"); fflush(stdout); exit(0) }
            fflush(stdout)
        }
    }
}
