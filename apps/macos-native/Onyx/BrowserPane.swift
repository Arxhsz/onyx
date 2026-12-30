// The browser next to a chat. "AI's browser" runs on the PC and is shown here as live pictures; clicks and keys go there only while you
// have the controls. "My pages" is an ordinary browser on this Mac that the AI cannot see. Messages: DELIGHT.md, 17.
import AppKit
import Observation
import SwiftUI
import WebKit

/// What the PC says about the browser of one chat.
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

@MainActor let sharedBrowser = BrowserModel()

@MainActor @Observable
final class BrowserModel {
    var shown = false
    var mine = false                                     // "My pages" instead of the AI's browser
    private(set) var open: [String: LiveBrowser] = [:]   // by chat
    private(set) var picture: CGImage?
    private(set) var pictureOf: String?
    @ObservationIgnored private var closed: Set<String> = []   // chats whose pane you closed; it does not come back by itself
    @ObservationIgnored private var lastMove = Date.distantPast
    @ObservationIgnored private var lastSize = CGSize.zero

    func receive(_ thread: String, _ state: LiveBrowser?) {
        let fresh = open[thread] == nil && state != nil
        if state == nil, open[thread] != nil, thread == sharedStore.threadID, shown, !mine, sharedStore.desk.shown == .page { withAnimation(.snappy) { shown = false } }  // the AI is done with it
        open[thread] = state
        if state == nil, pictureOf == thread { picture = nil; pictureOf = nil }
        if state?.yours != true { lastSize = .zero }
        if fresh, thread == sharedStore.threadID, !closed.contains(thread), !shown { withAnimation(.snappy) { mine = false; shown = true } }
    }

    func toggle() {
        withAnimation(.snappy) { shown.toggle() }
        guard let thread = sharedStore.threadID else { return }
        if shown {
            closed.remove(thread); send("state")
            if open[thread] == nil, sharedStore.desk.shown == .page, sharedStore.working { sharedStore.desk.shown = .code }
        } else { closed.insert(thread) }
    }

    func reset() { open = [:]; picture = nil; pictureOf = nil; closed = []; shown = false }

    func send(_ what: String, _ more: JSON = [:]) {
        guard let thread = sharedStore.threadID else { return }
        sharedStore.send((["op": "browser", "threadId": thread, "do": what] as JSON).merging(more) { $1 })
    }

    func input(_ kind: String, _ more: JSON = [:]) {
        guard let thread = sharedStore.threadID, open[thread]?.yours == true else { return }
        if kind == "move" {  // a mouse reports far more often than a page needs
            guard Date.now.timeIntervalSince(lastMove) > 0.03 else { return }
            lastMove = .now
        }
        sharedStore.send((["op": "browserInput", "threadId": thread, "kind": kind] as JSON).merging(more) { $1 })
    }

    /// The page gets the shape of the pane while you use it.
    func fit(_ size: CGSize) {
        guard let thread = sharedStore.threadID, open[thread]?.yours == true, size.width > 100, abs(size.width - lastSize.width) + abs(size.height - lastSize.height) > 8 else { return }
        lastSize = size
        send("size", ["width": Int(size.width), "height": Int(size.height)])
    }

    /// Runs only while the pane is on the screen: asking is what keeps the pictures going on the PC.
    func watch(_ thread: String) async {
        var number = 0
        while !Task.isCancelled {
            guard open[thread] != nil, !NSApp.isHidden else { try? await Task.sleep(for: .milliseconds(400)); continue }
            var request = sharedStore.request("browser/frame", query: [URLQueryItem(name: "threadId", value: thread), URLQueryItem(name: "after", value: "\(number)")])
            request.timeoutInterval = 30
            guard let (data, answer) = try? await sharedStore.net.data(for: request), let http = answer as? HTTPURLResponse else { try? await Task.sleep(for: .seconds(1)); continue }
            guard http.statusCode == 200 else {
                if http.statusCode != 204 { number = 0; try? await Task.sleep(for: .seconds(1)) }
                continue
            }
            number = http.value(forHTTPHeaderField: "X-Frame").flatMap(Int.init) ?? 0
            guard let image = await Self.decode(data), !Task.isCancelled else { continue }
            picture = image; pictureOf = thread
        }
    }

    nonisolated private static func decode(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Words become a search, a name becomes an https address. Nil for anything that is not a web page.
    static func address(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), text.contains("://") { return ["http", "https"].contains(scheme) && url.host() != nil ? url : nil }
        if !text.contains(" "), text.wholeMatch(of: /[^\s\/:]+\.[A-Za-z]{2,}(:\d+)?(\/.*)?/) != nil { return URL(string: "https://" + text) }
        if text.wholeMatch(of: /localhost(:\d+)?(\/.*)?/) != nil { return URL(string: "http://" + text) }
        var search = URLComponents(string: "https://duckduckgo.com/")!
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        return search.url
    }
}

struct BrowserPane: View {
    @Environment(Store.self) private var store
    @Bindable private var model = sharedBrowser
    @State private var pages = MyPages()
    @State private var typed = ""
    @FocusState private var typing: Bool

    private var live: LiveBrowser? { store.threadID.flatMap { model.open[$0] } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Browser", selection: $model.mine) { Text("AI's browser").tag(false); Text("My pages").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if model.mine, !pages.address.isEmpty, store.threadID != nil {
                    Button { let page = pages.address; model.mine = false; model.send(live == nil ? "open" : "go", ["url": page]) } label: { pill("Show Onyx", true) }
                        .help("Opens this address in the AI's browser. Your sign-in here stays with you.")
                }
                if !model.mine, live != nil { button("stop.circle", "Close the AI's browser", true) { model.send("close") } }
                button("xmark", "Hide this pane", true) { model.toggle() }
            }
            .padding(.horizontal, 12).frame(height: 52)
            if !model.mine {
                DeskTabs(pages: live?.tabs ?? [], pick: { model.send("pickTab", ["id": $0]) }, close: { model.send("closeTab", ["id": $0]) }) { model.send(live == nil ? "open" : "newTab") }
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
            if model.mine || store.desk.shown == .page { bar }
            if !model.mine, store.desk.shown != .page { DeskBody().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.35)) }
            else if model.mine { MyPagesView(pages: pages).overlay { if pages.address.isEmpty { hint("Your own pages", "Signed in and used only by you, on this Mac. The AI cannot see them until you press \"Show Onyx\", which opens the address in its own browser.") } } } else { ai }
        }
        .background(Color.panel.ignoresSafeArea())
        .buttonStyle(.plain)
        .onChange(of: shownAddress, initial: true) { _, now in if !typing { typed = now } }
        .onChange(of: typing) { _, now in if !now { typed = shownAddress } }
    }

    private var shownAddress: String { model.mine ? pages.address : live?.url ?? "" }

    private var bar: some View {
        HStack(spacing: 4) {
            button("chevron.left", "Back", model.mine ? pages.canBack : live?.canBack == true) { if model.mine { pages.view.goBack() } else { model.send("back") } }
            button("chevron.right", "Forward", model.mine ? pages.canForward : live?.canForward == true) { if model.mine { pages.view.goForward() } else { model.send("forward") } }
            HStack(spacing: 8) {
                Image(systemName: shownAddress.hasPrefix("https") ? "lock.fill" : "globe").font(.caption).foregroundStyle(.secondary)
                TextField("Address or search", text: $typed).textFieldStyle(.plain).focused($typing).autocorrectionDisabled().onSubmit { go() }
                if model.mine ? pages.loading : live?.loading == true { OnyxSpinner(size: 15).padding(.trailing, 6) }
                else if model.mine ? !pages.address.isEmpty : live != nil { button("arrow.clockwise", "Reload", true) { if model.mine { pages.view.reload() } else { model.send("reload") } } }
            }
            .padding(.leading, 12).padding(.trailing, 3).frame(height: 34).background(Color.raised, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(typing ? 0.28 : 0.08)) }
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    private func go() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        typing = false
        if model.mine { if let url = BrowserModel.address(text) { pages.view.load(URLRequest(url: url)) } else { pages.problem = "Only web pages can be opened here." } }
        else { model.send(live == nil ? "open" : "go", ["url": text]) }
    }

    @ViewBuilder private var ai: some View {
        if let live {
            VStack(spacing: 0) {
                GeometryReader { space in
                    LivePicture(image: model.pictureOf == store.threadID ? model.picture : nil, active: live.yours)
                        .overlay { if model.pictureOf != store.threadID { OnyxSpinner(size: 34) } }
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(live.yours ? Color.warn : .white.opacity(0.1), lineWidth: live.yours ? 2 : 1).allowsHitTesting(false) }
                        .onChange(of: space.size, initial: true) { _, size in model.fit(size) }
                        .onChange(of: live.yours) { _, now in if now { model.fit(space.size) } }
                }
                .padding(.horizontal, 10)
                SignInHint(page: live).padding(.horizontal, 10).padding(.top, 10)
                HStack(spacing: 10) {
                    Circle().fill(live.yours ? Color.warn : live.problem.isEmpty ? .white : .red).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(live.problem.isEmpty ? status(live) : live.problem).lineLimit(2)
                        if !live.title.isEmpty { Text(live.title).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    if live.user {
                        Button { model.send("give") } label: { pill("Give back", live.wants) }.help("The AI goes on from here")
                    }
                    if !live.yours { Button { model.send("take") } label: { pill("Take over", !live.user) }.help("Stops what the AI does in the browser and gives you the mouse and keyboard") }
                }
                .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8).background(Color.raised, in: .rect(cornerRadius: 12)).padding(10)
            }
            .task(id: store.threadID) { if let thread = store.threadID { await model.watch(thread) } }
        } else {
            hint("No page open", store.threadID == nil ? "Open a chat first." : "The AI opens pages here when it needs them. You can also type an address above. It has its own profile, apart from yours.")
                .task(id: store.threadID) { model.send("state") }
        }
    }

    private func status(_ live: LiveBrowser) -> String {
        if live.yours { return live.wants ? "You have the controls. The AI is waiting for them." : "You have the controls" }
        if live.user { return "Another device has the controls" }
        return live.doing.isEmpty ? "The AI has the controls" : live.doing
    }

    private func pill(_ text: String, _ strong: Bool) -> some View {
        Text(text).fontWeight(.medium).foregroundStyle(strong ? .black : .white).padding(.horizontal, 13).frame(height: 28).background(strong ? Color.white : .white.opacity(0.12), in: .rect(cornerRadius: 8)).fixedSize().contentShape(.rect)
    }

    private func button(_ icon: String, _ name: String, _ on: Bool, _ then: @escaping () -> Void) -> some View {
        Button(action: then) { Image(systemName: icon).frame(width: 28, height: 28).contentShape(.rect) }.disabled(!on).opacity(on ? 1 : 0.35).help(name).accessibilityLabel(name)
    }

    private func hint(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "globe").font(.system(size: 34)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.panel)
    }
}

// MARK: the AI's browser

private struct LivePicture: NSViewRepresentable {
    let image: CGImage?, active: Bool
    func makeNSView(context: Context) -> LivePictureView { LivePictureView() }
    func updateNSView(_ view: LivePictureView, context: Context) {
        if view.image !== image { view.image = image }
        if view.active != active { view.active = active; if active { view.window?.makeFirstResponder(view) } }
    }
}

/// Draws the newest picture and passes on what you do in it.
private final class LivePictureView: NSView {
    var active = false
    var image: CGImage? { didSet { layer?.contents = image } }
    private var pressed = false, dx = 0.0, dy = 0.0, wheeling = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.backgroundColor = NSColor.black.cgColor
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("The page in the AI's browser")
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { active }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// Where in the page that is, as a share of its size; nil beside the picture.
    private func place(_ event: NSEvent, inside: Bool = true) -> JSON? {
        guard let image, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale), at = convert(event.locationInWindow, from: nil)
        let x = (at.x - (bounds.width - size.width) / 2) / size.width, y = (at.y - (bounds.height - size.height) / 2) / size.height
        if inside, !(0...1).contains(x) || !(0...1).contains(y) { return nil }
        let keys = event.modifierFlags
        return ["x": min(max(x, 0), 1), "y": min(max(y, 0), 1), "shift": keys.contains(.shift), "alt": keys.contains(.option), "ctrl": keys.contains(.command)]
    }

    private func pass(_ kind: String, _ event: NSEvent, _ more: JSON = [:], inside: Bool = true) {
        guard active, let place = place(event, inside: inside) else { return }
        sharedBrowser.input(kind, place.merging(more) { $1 })
    }

    override func mouseDown(with event: NSEvent) {
        guard active else { return }
        window?.makeFirstResponder(self)
        guard place(event) != nil else { return }
        pressed = true
        pass("down", event, ["button": "left", "count": min(event.clickCount, 3)])
    }
    override func mouseDragged(with event: NSEvent) { if pressed { pass("move", event, ["held": true], inside: false) } }
    override func mouseUp(with event: NSEvent) { if pressed { pressed = false; pass("up", event, ["button": "left", "count": min(max(event.clickCount, 1), 3)], inside: false) } }
    override func rightMouseDown(with event: NSEvent) { pass("tap", event, ["button": "right"]) }
    override func mouseMoved(with event: NSEvent) { pass("move", event) }

    override func scrollWheel(with event: NSEvent) {
        guard active, let place = place(event) else { return }
        let step = event.hasPreciseScrollingDeltas ? 1.0 : 16.0
        dx -= event.scrollingDeltaX * step; dy -= event.scrollingDeltaY * step
        guard !wheeling else { return }
        wheeling = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wheeling = false
                if self.dx != 0 || self.dy != 0 { sharedBrowser.input("wheel", ["x": place["x"] ?? 0.5, "y": place["y"] ?? 0.5, "dx": self.dx, "dy": self.dy]) }
                self.dx = 0; self.dy = 0
            }
        }
    }

    override func keyDown(with event: NSEvent) { if active { interpretKeyEvents([event]) } else { super.keyDown(with: event) } }
    override func insertText(_ what: Any) { if active, let text = what as? String { sharedBrowser.input("text", ["text": text]) } }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard active, window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        switch key {
        case "v": if let text = NSPasteboard.general.string(forType: .string) { sharedBrowser.input("text", ["text": String(text.prefix(20_000))]) }  // this Mac's clipboard, because you pressed paste
        case "a", "z", "x": sharedBrowser.input("key", ["key": key, "ctrl": true])
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private static let keys: [Selector: (String, Bool)] = [
        #selector(insertNewline(_:)): ("Enter", false), #selector(insertTab(_:)): ("Tab", false), #selector(insertBacktab(_:)): ("Tab", true),
        #selector(deleteBackward(_:)): ("Backspace", false), #selector(deleteForward(_:)): ("Delete", false), #selector(cancelOperation(_:)): ("Escape", false),
        #selector(moveUp(_:)): ("ArrowUp", false), #selector(moveDown(_:)): ("ArrowDown", false), #selector(moveLeft(_:)): ("ArrowLeft", false), #selector(moveRight(_:)): ("ArrowRight", false),
        #selector(moveUpAndModifySelection(_:)): ("ArrowUp", true), #selector(moveDownAndModifySelection(_:)): ("ArrowDown", true),
        #selector(moveLeftAndModifySelection(_:)): ("ArrowLeft", true), #selector(moveRightAndModifySelection(_:)): ("ArrowRight", true),
        #selector(scrollPageUp(_:)): ("PageUp", false), #selector(scrollPageDown(_:)): ("PageDown", false), #selector(pageUp(_:)): ("PageUp", false), #selector(pageDown(_:)): ("PageDown", false),
        #selector(scrollToBeginningOfDocument(_:)): ("Home", false), #selector(scrollToEndOfDocument(_:)): ("End", false),
        #selector(moveToBeginningOfLine(_:)): ("Home", false), #selector(moveToEndOfLine(_:)): ("End", false)]
    override func doCommand(by selector: Selector) { if let (key, shift) = Self.keys[selector] { sharedBrowser.input("key", ["key": key, "shift": shift]) } }
}

// MARK: your own pages

@MainActor @Observable
final class MyPages: NSObject, WKNavigationDelegate, WKUIDelegate {
    private(set) var address = ""
    private(set) var canBack = false
    private(set) var canForward = false
    private(set) var loading = false
    var problem = ""
    @ObservationIgnored let view: WKWebView
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []

    override init() {
        view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        let look = { [weak self] in MainActor.assumeIsolated { self?.refresh() ?? () } }
        watching = [view.observe(\.url) { _, _ in look() }, view.observe(\.canGoBack) { _, _ in look() }, view.observe(\.canGoForward) { _, _ in look() }, view.observe(\.isLoading) { _, _ in look() }]
    }

    private func refresh() { address = view.url?.absoluteString ?? ""; canBack = view.canGoBack; canForward = view.canGoForward; loading = view.isLoading }

    /// Web pages only: a page cannot open other apps or files on this Mac.
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        problem = ""
        return ["http", "https", "about", "blob", "data"].contains(action.request.url?.scheme?.lowercased() ?? "") ? .allow : .cancel
    }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if (error as NSError).code != NSURLErrorCancelled { problem = error.localizedDescription } }

    /// A link that wants a new window opens right here.
    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { view.load(URLRequest(url: url)) }
        return nil
    }

    func webView(_ view: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async { _ = ask(message, frame, cancel: false) }
    func webView(_ view: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { ask(message, frame, cancel: true) }

    private func ask(_ message: String, _ frame: WKFrameInfo, cancel: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = "The page " + frame.securityOrigin.host + " says"
        alert.informativeText = String(message.prefix(600))
        alert.addButton(withTitle: "OK")
        if cancel { alert.addButton(withTitle: "Cancel") }
        return alert.runModal() == .alertFirstButtonReturn
    }
}

private struct MyPagesView: View {
    let pages: MyPages
    var body: some View {
        VStack(spacing: 0) {
            Web(view: pages.view)
            if !pages.problem.isEmpty { Text(pages.problem).foregroundStyle(.secondary).padding(10) }
        }
    }
    private struct Web: NSViewRepresentable {
        let view: WKWebView
        func makeNSView(context: Context) -> WKWebView { view }
        func updateNSView(_ view: WKWebView, context: Context) {}
    }
}