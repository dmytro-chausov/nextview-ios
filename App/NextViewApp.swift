import SwiftUI
import WebKit
import AVFoundation

// NextView for iPhone/iPad: the server's NextView page in a WKWebView,
// plus a first screen (server address, rooms), like the Android app.

struct Room: Codable, Identifiable, Equatable {
    var link: String
    var name: String
    var id: String { link }
}

final class Store: ObservableObject {
    private let d = UserDefaults.standard
    @Published var server: String { didSet { d.set(server, forKey: "server") } }
    @Published var rooms: [Room] {
        didSet { if let x = try? JSONEncoder().encode(rooms) { d.set(x, forKey: "rooms") } }
    }
    /// What the web view should load now; nil = show the first screen.
    @Published var open: URL? = nil
    @Published var extraHost: String = ""

    init() {
        server = UserDefaults.standard.string(forKey: "server") ?? ""
        if let x = UserDefaults.standard.data(forKey: "rooms"), let r = try? JSONDecoder().decode([Room].self, from: x) { rooms = r } else { rooms = [] }
        extraHost = UserDefaults.standard.string(forKey: "extraHost") ?? ""
    }

    static func clean(_ typed: String) -> String {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if s.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) == nil { s = "https://" + s }
        s = s.replacingOccurrences(of: "/(index\\.php)?(/apps/.*|/login.*)?$", with: "", options: [.regularExpression, .caseInsensitive])
        while s.hasSuffix("/") { s.removeLast() }
        guard let u = URL(string: s), let h = u.host, !h.isEmpty else { return "" }
        return s
    }

    static func isRoom(_ s: String) -> Bool {
        s.range(of: "^https?://[^/]+(/[^?#]*?)?/(index\\.php/)?apps/nextview/party/[A-Za-z0-9_-]+", options: [.regularExpression, .caseInsensitive]) != nil
    }

    func openLibrary(_ typed: String) -> Bool {
        let s = Store.clean(typed)
        guard !s.isEmpty, let u = URL(string: s + "/index.php/apps/nextview/") else { return false }
        server = s
        open = u
        return true
    }

    func openRoom(_ typed: String) -> Bool {
        let s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Store.isRoom(s), let u = URL(string: s) else { return false }
        extraHost = (u.host ?? "").lowercased()
        UserDefaults.standard.set(extraHost, forKey: "extraHost")
        if !rooms.contains(where: { $0.link == s }) { rooms.insert(Room(link: s, name: ""), at: 0) }
        open = u
        return true
    }

    func noteRoomName(url: URL, title: String) {
        let s = url.absoluteString
        if let i = rooms.firstIndex(where: { s.hasPrefix($0.link) || $0.link.hasPrefix(s) }), !title.isEmpty, rooms[i].name != title {
            rooms[i].name = title
        }
    }

    func forgetServer() {
        server = ""
        open = nil
        let ds = WKWebsiteDataStore.default()
        ds.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { recs in
            ds.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: recs) {}
        }
    }

    func allowed(_ u: URL) -> Bool {
        let sch = (u.scheme ?? "").lowercased()
        if sch == "about" || sch == "blob" || sch == "data" { return true }
        let h = (u.host ?? "").lowercased()
        if h.isEmpty { return false }
        let mine = (URL(string: server)?.host ?? "").lowercased()
        return h == mine || h == extraHost
    }
}

@main
struct NextViewApp: App {
    @StateObject private var store = Store()

    init() {
        // Sound with the silent switch on, and keeps playing when the screen is off.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    if Store.isRoom(url.absoluteString) { _ = store.openRoom(url.absoluteString) }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.08, blue: 0.11).ignoresSafeArea()
            if let url = store.open {
                WebScreen(url: url)
            } else {
                HomeScreen()
            }
        }
        .onAppear {
            // Come back to the library the person used last.
            if store.open == nil && !store.server.isEmpty { _ = store.openLibrary(store.server) }
        }
    }
}

struct HomeScreen: View {
    @EnvironmentObject var store: Store
    @State private var serverText = ""
    @State private var roomText = ""
    @State private var problem = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("NextView").font(.largeTitle.bold())
                Text("Адрес вашего Nextcloud").font(.headline)
                TextField("cloud.example.com", text: $serverText)
                    .textInputAutocapitalization(.never).autocorrectionDisabled(true).keyboardType(.URL)
                    .padding(12).background(Color.white.opacity(0.1)).cornerRadius(10)
                Button {
                    if !store.openLibrary(serverText) { problem = "Не похоже на адрес сервера." } else { problem = "" }
                } label: {
                    Text("Открыть библиотеку").frame(maxWidth: .infinity).padding(12)
                        .background(Color.accentColor).foregroundColor(.white).cornerRadius(10)
                }
                Text("Комната совместного просмотра").font(.headline).padding(.top, 8)
                HStack {
                    TextField("Ссылка на комнату", text: $roomText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled(true).keyboardType(.URL)
                        .padding(12).background(Color.white.opacity(0.1)).cornerRadius(10)
                    Button("Вставить") { roomText = UIPasteboard.general.string ?? roomText }
                }
                Button {
                    if !store.openRoom(roomText) { problem = "Это не ссылка на комнату NextView." } else { problem = "" }
                } label: {
                    Text("Войти в комнату").frame(maxWidth: .infinity).padding(12)
                        .background(Color.white.opacity(0.15)).cornerRadius(10)
                }
                if !problem.isEmpty { Text(problem).foregroundColor(.orange) }
                if !store.rooms.isEmpty {
                    Text("Мои комнаты").font(.headline).padding(.top, 8)
                    ForEach(store.rooms.prefix(12)) { r in
                        HStack {
                            Button { _ = store.openRoom(r.link) } label: {
                                VStack(alignment: .leading) {
                                    Text(r.name.isEmpty ? "Комната" : r.name).foregroundColor(.white)
                                    Text(r.link).font(.caption).foregroundColor(.gray).lineLimit(1)
                                }
                                Spacer()
                            }
                            Button { store.rooms.removeAll { $0.link == r.link } } label: { Image(systemName: "trash").foregroundColor(.gray) }
                        }
                        .padding(12).background(Color.white.opacity(0.08)).cornerRadius(10)
                    }
                }
                if !store.server.isEmpty {
                    Button("Убрать сервер и выйти") { store.forgetServer(); serverText = "" }
                        .foregroundColor(.red).padding(.top, 12)
                }
            }
            .padding(20)
        }
        .foregroundColor(.white)
        .onAppear { serverText = store.server }
    }
}

struct WebScreen: View {
    @EnvironmentObject var store: Store
    let url: URL
    @State private var reloadTick = 0
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            WebView(url: url, reloadTick: reloadTick, failed: $failed)
                .ignoresSafeArea(edges: .bottom)
            Menu {
                if !store.server.isEmpty {
                    Button("Библиотека") { _ = store.openLibrary(store.server) }
                }
                Button("Обновить страницу") { reloadTick += 1 }
                Button("Комнаты и сервер") { store.open = nil }
            } label: {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.system(size: 26)).foregroundColor(.white.opacity(0.55)).padding(6)
            }
            if failed {
                VStack(spacing: 12) {
                    Text("Не удалось открыть страницу").font(.headline)
                    Text("Проверьте адрес сервера и сеть.").font(.footnote)
                    Button("Повторить") { failed = false; reloadTick += 1 }
                    Button("Комнаты и сервер") { store.open = nil }
                }
                .padding(24).background(Color.black.opacity(0.85)).cornerRadius(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundColor(.white)
    }
}

struct WebView: UIViewRepresentable {
    @EnvironmentObject var store: Store
    let url: URL
    let reloadTick: Int
    @Binding var failed: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.websiteDataStore = WKWebsiteDataStore.default()
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.isOpaque = false
        v.backgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
        v.scrollView.contentInsetAdjustmentBehavior = .automatic
        v.allowsBackForwardNavigationGestures = true
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        if #available(iOS 16.4, *) { v.isInspectable = true }
        v.load(URLRequest(url: url))
        context.coordinator.loaded = url
        context.coordinator.tick = reloadTick
        return v
    }

    func updateUIView(_ v: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.loaded != url {
            c.loaded = url
            v.load(URLRequest(url: url))
        } else if c.tick != reloadTick {
            c.tick = reloadTick
            if v.url != nil { v.reload() } else { v.load(URLRequest(url: url)) }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WebView
        var loaded: URL?
        var tick = 0
        init(_ p: WebView) { parent = p }

        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let u = action.request.url else { decisionHandler(.cancel); return }
            // A room link typed or tapped inside the page opens in the app.
            if Store.isRoom(u.absoluteString), action.navigationType == .linkActivated, !parent.store.allowed(u) {
                DispatchQueue.main.async { _ = self.parent.store.openRoom(u.absoluteString) }
                decisionHandler(.cancel); return
            }
            if parent.store.allowed(u) { decisionHandler(.allow); return }
            let sch = (u.scheme ?? "").lowercased()
            if sch == "http" || sch == "https" || sch == "mailto" || sch == "tel" {
                UIApplication.shared.open(u)
            }
            decisionHandler(.cancel)
        }

        func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
            parent.failed = false
            if let u = w.url { parent.store.noteRoomName(url: u, title: w.title ?? "") }
        }

        func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            parent.failed = true
        }

        // The page asks for the microphone / camera (voice in rooms): allow for our own server.
        @available(iOS 15.0, *)
        func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.grant)
        }

        // window.open / target=_blank: stay in the same window.
        func webView(_ w: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil, let u = action.request.url { w.load(URLRequest(url: u)) }
            return nil
        }

        func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            a.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(false) })
            top()?.present(a, animated: true)
        }

        func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            top()?.present(a, animated: true)
        }

        private func top() -> UIViewController? {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            var vc = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            while let p = vc?.presentedViewController { vc = p }
            return vc
        }
    }
}
