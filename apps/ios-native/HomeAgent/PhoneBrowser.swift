// The browser of a chat: the AI's page on the PC as live pictures, or pages of your own that it cannot see.
import SwiftUI
import WebKit
struct LiveBrowser: Equatable {
    var url = "", title = "", doing = "", problem = "", signin = "", tabs: [PageTab] = []
    var loading = false, canBack = false, canForward = false, user = false, yours = false, wants = false
    var width = 1280.0, height = 800.0

    init?(_ raw: JSON) {
        guard raw["open"] as? Bool == true else { return nil }
        let text = { (key: String) in raw[key] as? String ?? "" }, on = { (key: String) in raw[key] as? Bool == true }
        url = text("url"); title = text("title"); doing = text("doing"); problem = text("problem")
        loading = on("loading"); canBack = on("canBack"); canForward = on("canForward"); user = text("control") == "user"; yours = on("yours"); wants = on("wants")
        width = max(1, (raw["width"] as? NSNumber)?.doubleValue ?? 1280); height = max(1, (raw["height"] as? NSNumber)?.doubleValue ?? 800)
        signin = text("signin"); tabs = (raw["tabs"] as? [JSON] ?? []).compactMap(PageTab.init)
    }
}

// MARK: the screen

struct PhoneBrowser: View {
    let thread: String
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var typing = ""
    @State private var picture: UIImage?
    @State private var retrying = false
    @State private var signIns = false
    @State private var mine = OwnPages()
    private var page: LiveBrowser? { store.pages[thread] }

    private func command(_ action: String, _ fields: JSON = [:]) {
        guard store.threadID == thread else { return }
        store.send((["op": "browser", "do": action, "threadId": thread] as JSON).merging(fields) { $1 })
    }
    private func input(_ kind: String, _ fields: JSON) {
        guard page?.yours == true, store.threadID == thread else { return }
        store.send((["op": "browserInput", "kind": kind, "threadId": thread] as JSON).merging(fields) { $1 })
    }

    var body: some View {
        VStack(spacing: 10) {
            top
            if store.ownPages { own } else {
                DeskTabs(pages: page?.tabs ?? [], pick: { command("pickTab", ["id": $0]) }, close: { command("closeTab", ["id": $0]) }) { command(page == nil ? "open" : "newTab") }
                if store.desk.shown == .page { remote } else { PageFrame(edge: nil) { DeskBody() } }
            }
        }
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 6)
        .background(Color.black.ignoresSafeArea())
        .presentationDragIndicator(.hidden)
        .signInWindow("page")
        .sheet(isPresented: $signIns) { BrowserSignIns().presentationDetents([.medium, .large]) }
        .onAppear {
            store.ownPages = false
            if page == nil, store.desk.shown == .page, store.working { store.desk.shown = .code }
            #if DEBUG
            if ProcessInfo.processInfo.environment["ONYX_BROWSE"]?.contains("sign") == true { signIns = true }
            #endif
        }
        .onDisappear { store.ownPages = false }
        .onChange(of: page?.yours) { typing = "" }
        .onChange(of: page == nil) {
            guard page == nil else { return }
            // The AI is done with it. Only a page that was really seen here closes the screen, and never under a sign-in: that takes the page's browser itself.
            if picture != nil, !store.ownPages, store.desk.shown == .page, !signIns, store.vault.viewing == nil, !store.vault.window { store.browsing = false }
            picture = nil
        }
        .task(id: phase) { if phase == .active { command("state") } }
        .task(id: phase == .active && page != nil && !store.ownPages && store.desk.shown == .page) { await watch() }
    }

    // MARK: the top: whose pages these are, and the way out

    private var top: some View {
        HStack(spacing: 0) {
            RoundButton(icon: "person.crop.circle", name: "Sign-ins") { signIns = true }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                side("Onyx", false)
                side("Just me", true)
            }
            .padding(3).background(Color.raised, in: .capsule)
            Spacer(minLength: 8)
            RoundButton(icon: "xmark", name: "Close") { store.browsing = false }
        }
    }

    private func side(_ name: String, _ own: Bool) -> some View {
        let on = store.ownPages == own
        return Button { withAnimation(.snappy(duration: 0.25)) { store.ownPages = own } } label: {
            Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(on ? .black : .secondary)
                .frame(width: 92, height: 34).background(on ? .white : .clear, in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: the AI's page on the PC

    @ViewBuilder private var remote: some View {
        PageFrame(edge: page?.yours == true ? .orange : nil) {
            if page == nil {
                BrowserHint(icon: "sparkles.rectangle.stack", title: "Nothing open", words: "Onyx's page shows up here while it works on one, and goes away when it is done. You can open one for it below.")
            } else if let picture {
                Image(uiImage: picture).resizable().scaledToFit()
                    .overlay {
                        GeometryReader { bounds in
                            Color.clear.contentShape(.rect)
                                .onTapGesture { point in input("tap", ["x": point.x / bounds.size.width, "y": point.y / bounds.size.height]) }
                                .gesture(DragGesture().onEnded { value in input("wheel", ["x": 0.5, "y": 0.5, "dx": 0, "dy": -value.translation.height * 2]) })
                        }
                    }
                    .allowsHitTesting(page?.yours == true)
            } else { OnyxSpinner(size: 32) }
        }
        if let page {
            SignInHint(page: page)
            BrowserStrip(dot: page.yours ? .orange : page.problem.isEmpty ? .green : .red, words: retrying ? "Connecting again" : page.problem.isEmpty ? status(page) : page.problem,
                         detail: page.title, button: page.yours ? "Give back" : "Take over", strong: !page.yours || page.wants) { command(page.yours ? "give" : "take") }
            if page.yours {
                HStack(spacing: 8) {
                    TextField("Type into the page", text: $typing).textFieldStyle(.plain).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .padding(.horizontal, 16).frame(height: 44).background(Color.raised, in: .capsule)
                    RoundButton(icon: typing.isEmpty ? "return" : "arrow.up", name: typing.isEmpty ? "Enter" : "Type", strong: !typing.isEmpty) {
                        if typing.isEmpty { input("key", ["key": "Enter"]) } else { input("text", ["text": typing]); typing = "" }
                    }
                }
            }
        }
        BrowserBar(url: page?.url ?? "", loading: page?.loading == true, back: page?.canBack == true, forward: page?.canForward == true, open: page != nil) { step in
            switch step {
            case .back: command("back")
            case .forward: command("forward")
            case .reload: command("reload")
            case .close: command("close")
            case .go(let text): command(page == nil ? "open" : "go", ["url": text])
            }
        }
    }

    private func status(_ page: LiveBrowser) -> String {
        if page.yours { return page.wants ? "Onyx waits for the page" : "You have the page" }
        if page.user { return "In use on another device" }
        return page.doing.isEmpty ? "Onyx has the page" : page.doing
    }

    private func watch() async {
        picture = nil
        guard phase == .active, page != nil, !store.ownPages, store.desk.shown == .page else { return }
        var after = 0
        while !Task.isCancelled {
            do {
                let (data, response) = try await store.frame(thread, after: after)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if http.statusCode == 204 { continue }
                guard http.statusCode == 200, let image = UIImage(data: data) else { throw URLError(.badServerResponse) }
                let ready = await image.byPreparingForDisplay()
                try Task.checkCancellation()
                after = http.value(forHTTPHeaderField: "X-Frame").flatMap(Int.init) ?? 0
                picture = ready ?? image
                retrying = false
            } catch {
                if Task.isCancelled { return }
                retrying = true
                after = 0
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: your own pages

    @ViewBuilder private var own: some View {
        PageFrame(edge: nil) {
            if mine.url.isEmpty {
                BrowserHint(icon: "eye.slash", title: "Only you see this", words: "Pages here open on this \(ThisDevice.name), away from Onyx. They are forgotten when you close this.")
            } else { OwnPage(web: mine.web) }
        }
        if !mine.url.isEmpty {
            BrowserStrip(dot: .white, words: "Only you see this", detail: mine.title, button: "Show Onyx", strong: false) {
                let url = mine.url
                withAnimation(.snappy) { store.ownPages = false }
                command(page == nil ? "open" : "go", ["url": url])
            }
        }
        BrowserBar(url: mine.url, loading: mine.loading, back: mine.back, forward: mine.forward, open: !mine.url.isEmpty) { mine.take($0) }
    }
}

// MARK: its parts

private enum BrowserStep { case back, forward, reload, close, go(String) }

private struct RoundButton: View {
    let icon: String, name: String
    var strong = false
    let then: () -> Void
    var body: some View {
        Button(action: then) {
            Image(systemName: icon).font(.body.weight(.medium)).foregroundStyle(strong ? .black : .white).frame(width: 44, height: 44)
                .background(strong ? Color.white : Color.raised, in: .circle).contentShape(.circle).contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressStyle()).accessibilityLabel(name)
    }
}

private struct PageFrame<Content: View>: View {
    let edge: Color?
    @ViewBuilder let content: Content
    var body: some View {
        ZStack { Color(white: 0.045); content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(edge ?? .white.opacity(0.08), lineWidth: edge == nil ? 1 : 2) }
    }
}

private struct BrowserHint: View {
    let icon: String, title: String, words: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(.secondary).padding(.bottom, 4)
            Text(title).font(.title3.weight(.semibold))
            Text(words).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
    }
}

/// What is going on, in one line, and the one thing to do about it.
private struct BrowserStrip: View {
    let dot: Color, words: String, detail: String, button: String, strong: Bool
    let then: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(dot).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(words).font(.subheadline.weight(.medium)).lineLimit(1).contentTransition(.opacity)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 6)
            Button(action: then) {
                Text(button).font(.subheadline.weight(.semibold)).foregroundStyle(strong ? .black : .white).padding(.horizontal, 16).frame(height: 36)
                    .background(strong ? Color.white : .white.opacity(0.12), in: .capsule).fixedSize().contentShape(.capsule)
            }
            .buttonStyle(PressStyle())
        }
        .padding(.leading, 14).padding(.trailing, 4).frame(minHeight: 44)
        .animation(.easeOut(duration: 0.2), value: words)
    }
}

/// The address at the bottom, where the thumb is.
private struct BrowserBar: View {
    let url: String, loading: Bool, back: Bool, forward: Bool, open: Bool
    let then: (BrowserStep) -> Void
    @State private var text = ""
    @FocusState private var writing: Bool

    private var host: String { URL(string: url)?.host()?.replacing(/^www\./, with: "") ?? "" }

    var body: some View {
        HStack(spacing: 8) {
            if open, !writing {
                RoundButton(icon: "chevron.left", name: "Back") { then(.back) }.disabled(!back).opacity(back ? 1 : 0.35)
                if forward { RoundButton(icon: "chevron.right", name: "Forward") { then(.forward) } }
            }
            HStack(spacing: 8) {
                if writing || host.isEmpty { Image(systemName: "magnifyingglass").font(.subheadline).foregroundStyle(.secondary) }
                ZStack {
                    TextField(host.isEmpty || writing ? "Search or enter an address" : "", text: $text).textFieldStyle(.plain).keyboardType(.webSearch).submitLabel(.go)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).focused($writing).onSubmit(go)
                    if !writing, !host.isEmpty {
                        HStack(spacing: 5) {
                            if url.hasPrefix("https") { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
                            Text(host).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity).allowsHitTesting(false)
                    }
                }
                if writing { if !text.isEmpty { small("xmark.circle.fill", "Clear") { text = "" } } }
                else if loading { OnyxSpinner(size: 16).frame(width: 30) }
                else if open { small("arrow.clockwise", "Reload") { then(.reload) } }
            }
            .padding(.leading, 16).padding(.trailing, 8).frame(height: 48).background(Color.raised, in: .capsule)
            .contentShape(.capsule).onTapGesture { writing = true }
            .contextMenu {
                if open {
                    Button(Vault.here, systemImage: Vault.hereIcon) { sharedStore.vault.signInHere(at: url, place: "page") }
                    Button("Sign in on the PC", systemImage: "desktopcomputer") { sharedStore.vault.signIn(at: url) }
                    Button("Copy the address", systemImage: "doc.on.doc") { UIPasteboard.general.string = url }
                    Button("Close this page", systemImage: "xmark", role: .destructive) { then(.close) }
                }
            }
            if writing { RoundButton(icon: "chevron.down", name: "Done writing") { writing = false } }
        }
        .animation(.snappy(duration: 0.22), value: writing).animation(.snappy(duration: 0.22), value: open).animation(.snappy(duration: 0.22), value: forward)
        .onChange(of: writing) { _, now in text = now ? url : "" }
    }

    private func small(_ icon: String, _ name: String, _ then: @escaping () -> Void) -> some View {
        Button(action: then) { Image(systemName: icon).font(.subheadline).foregroundStyle(.secondary).frame(width: 30, height: 40).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(name)
    }

    private func go() {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        writing = false
        if !wanted.isEmpty { then(.go(wanted)) }
    }
}

// MARK: sign-ins

/// The accounts that Onyx's browser stays signed in to. It opens every site with them, and videos that need them.
private struct BrowserSignIns: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    private var vault: Vault { store.vault }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Sign-ins").font(.title2.bold())
                    Spacer()
                    RoundButton(icon: "xmark", name: "Close") { dismiss() }
                }
                Text("Sign in once, and Onyx's browser stays signed in. \"Continue with Google\" then works on other sites too, and so do videos that need an account. Onyx never sees your password.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if vault.window {
                    HStack(spacing: 12) {
                        OnyxSpinner(size: 20); Text("The sign-in window is open on your PC.").font(.subheadline); Spacer(minLength: 0)
                        Button("Show it here") { vault.signInHere(place: "list") }.font(.subheadline.weight(.semibold)).tint(.white)
                    }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Color.raised, in: .rect(cornerRadius: 18, style: .continuous))
                }
                VStack(spacing: 0) {
                    ForEach(vault.accounts) { one in
                        row(one)
                        if one.id != vault.accounts.last?.id { Divider().padding(.leading, 16) }
                    }
                    if vault.accounts.isEmpty { OnyxSpinner(size: 24).frame(maxWidth: .infinity).padding(24) }
                }
                .background(Color.raised, in: .rect(cornerRadius: 18, style: .continuous))
                Text("You sign in once, from any device. It is saved in the browser on your PC.").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .background(Color.black)
        .signInWindow("list")
        .task { vault.askAccounts() }
    }

    private func row(_ one: VaultAccount) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(one.name).font(.body.weight(.medium))
                Text(one.state == "in" ? "Signed in" : one.state == "again" ? "Signed out by the site" : "Not signed in").font(.footnote).foregroundStyle(one.state == "in" ? .green : one.state == "again" ? .orange : .secondary)
            }
            Spacer()
            if one.state == "in" {
                Menu { Button("Sign out", role: .destructive) { vault.signOut(one.id) } } label: { Image(systemName: "ellipsis").frame(width: 40, height: 40).contentShape(.rect) }.tint(.white).accessibilityLabel("More for " + one.name)
            } else {
                Menu {
                    Button(Vault.here, systemImage: Vault.hereIcon) { vault.signInHere(one.id, place: "list") }
                    Button("Sign in on the PC", systemImage: "desktopcomputer") { vault.signIn(one.id) }
                } label: { Text("Sign in").font(.subheadline.weight(.semibold)).foregroundStyle(.black).padding(.horizontal, 16).frame(height: 34).background(.white, in: .capsule) }
                    .disabled(vault.window)
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 11)
    }
}

// MARK: your own pages. A separate WebKit session that keeps nothing and has no bridge to the PC's browser.

@MainActor @Observable
private final class OwnPages: NSObject, WKNavigationDelegate {
    private(set) var url = ""
    private(set) var title = ""
    private(set) var loading = false
    private(set) var back = false
    private(set) var forward = false
    @ObservationIgnored let web: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        web.allowsBackForwardNavigationGestures = true
        super.init()
        web.navigationDelegate = self
    }

    func take(_ step: BrowserStep) {
        switch step {
        case .back: web.goBack()
        case .forward: web.goForward()
        case .reload: web.reload()
        case .close: web.stopLoading(); web.load(URLRequest(url: URL(string: "about:blank")!)); (url, title, loading) = ("", "", false)
        case .go(let text): if let there = Self.address(text) { (url, loading) = (there.absoluteString, true); web.load(URLRequest(url: there)) }
        }
    }

    /// Words become a search, a name becomes an https address.
    static func address(_ text: String) -> URL? {
        if text.contains("://") { return URL(string: text).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host() != nil ? $0 : nil } }
        if !text.contains(" "), text.wholeMatch(of: /[^\s\/:]+\.[A-Za-z]{2,}(:\d+)?(\/.*)?/) != nil { return URL(string: "https://" + text) }
        var search = URLComponents(string: "https://duckduckgo.com/")!
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        return search.url
    }

    private func look(_ busy: Bool) {
        let there = web.url?.absoluteString ?? ""
        url = there == "about:blank" ? "" : there
        (title, loading, back, forward) = (url.isEmpty ? "" : web.title ?? "", busy && !url.isEmpty, web.canGoBack, web.canGoForward)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = webView.url?.absoluteString != "about:blank" }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { look(true) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { look(false) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { look(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        look(false)
        if (error as? URLError)?.code != .cancelled { title = "This page could not be opened." }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(["http", "https", "about"].contains(action.request.url?.scheme?.lowercased() ?? "") ? .allow : .cancel)
    }
}

private struct OwnPage: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
