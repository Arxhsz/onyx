// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// A short walk through Onyx, after the first set-up and whenever it is asked for in the settings, and the page that changes the models.
import SwiftUI
import WebKit

struct TourPage: Identifiable {
    let title: String, words: String, symbol: String
    var id: String { title }

    static let all = [
        TourPage(title: "Ask anything", words: "Write in the box, or press the microphone and talk. Everything runs on your own computer: no account, and no words that leave it unless the AI looks something up on the web.", symbol: "bubble.left"),
        TourPage(title: "Chat, Coding, Images", words: "The menu at the top of a chat changes what it is for. Chat talks and looks things up, Coding works in a folder on your computer, and Images draws and changes pictures.", symbol: "square.stack.3d.up"),
        TourPage(title: "Folder or Full PC", words: "In Folder the AI only changes files in the folder of the chat and asks before anything else. Full PC lets it use the whole computer without asking. You choose that for each chat.", symbol: "folder"),
        TourPage(title: "Write while it works", words: "A message you send during a reply joins what it is doing. Press stop to end it, or hold stop to pause it. Three chats can run at once, and the rest wait in line.", symbol: "pause.circle"),
        TourPage(title: "Keep things tidy", words: "Put chats into projects with their own files and notes. Select marks many chats at once to rename, move, archive or delete them. Search also finds words from inside chats.", symbol: "checklist"),
        TourPage(title: "It remembers, and it keeps secrets", words: "Say \u{201C}remember that\u{2026}\u{201D} and it knows it in every chat; Memory shows and changes all of it. Passwords stay in the vault. The AI can use one when you allow it, but it never sees it.", symbol: "lock"),
        TourPage(title: "On all your devices", words: "Your chats are the same on your phone, tablet and other computers. Any of them can also shut Onyx down or start it again, which gives your computer its memory back for games.", symbol: "laptopcomputer.and.iphone"),
    ]
}

struct TourView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var at = 0
    @State private var forward = true

    var body: some View {
        let page = TourPage.all[at], last = at == TourPage.all.count - 1
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: page.symbol).font(.system(size: 42, weight: .light)).frame(height: 56).padding(.bottom, 14).accessibilityHidden(true)
                Text(page.title).font(.title.bold()).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(page.words).font(.body).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(at)
            .transition(still ? .opacity : .asymmetric(insertion: .offset(x: forward ? 40 : -40).combined(with: .opacity), removal: .opacity))
            Spacer(minLength: 24)
            HStack {
                Button(at == 0 ? "Skip" : "Back") { if at == 0 { dismiss() } else { go(-1) } }.foregroundStyle(.secondary).frame(minWidth: 70, minHeight: 44, alignment: .leading)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(TourPage.all.indices, id: \.self) { Capsule().fill($0 == at ? Color.primary : Color.primary.opacity(0.25)).frame(width: $0 == at ? 18 : 6, height: 6) }
                }
                .accessibilityElement().accessibilityLabel("Page \(at + 1) of \(TourPage.all.count)")
                Spacer()
                Button { if last { dismiss() } else { go(1) } } label: {
                    Text(last ? "Start" : "Next").fontWeight(.semibold).foregroundStyle(.black).padding(.horizontal, 20).frame(minHeight: 44).background(theme.accent, in: .capsule)
                }
                .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(.plain)
        }
        .padding(28)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 30).onEnded { drag in
            guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
            if drag.translation.width < 0, !last { go(1) } else if drag.translation.width > 0, at > 0 { go(-1) }
        })
        .frame(minHeight: 400)
        #if os(macOS)
        .frame(width: 440)
        #else
        .presentationDetents([.height(470), .large]).presentationDragIndicator(.visible)
        #endif
    }

    private func go(_ way: Int) {
        forward = way > 0
        withAnimation(.snappy(duration: 0.3)) { at += way }
    }
}

/// The set-up page of the PC, signed in as this app. It closes when the page goes back to Onyx itself.
struct SetupPage: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack { Text("Models and setup").font(.headline); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }.padding(14)
            SetupWeb { dismiss() }
        }
        .frame(width: 640, height: 680).background(.black)
        #else
        NavigationStack {
            SetupWeb { dismiss() }.ignoresSafeArea(edges: .bottom).background(.black)
                .navigationTitle("Models and setup").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #endif
    }
}

@MainActor
final class SetupGuide: NSObject, WKNavigationDelegate {
    let web: WKWebView, end: () -> Void

    init(end: @escaping () -> Void) {
        self.end = end
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()  // the sign-in is only lent to this page
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        #if os(iOS)
        web.isOpaque = false
        web.backgroundColor = .black
        #endif
        let base = Store.base
        guard let token = Session.token, let host = base.host(),
              let cookie = HTTPCookie(properties: [.name: "session", .value: token, .domain: host, .path: "/", .secure: base.scheme == "https" ? "TRUE" : ""].filter { "\($0.value)" != "" }) else { return }
        config.websiteDataStore.httpCookieStore.setCookie(cookie) { [web] in web.load(URLRequest(url: base.appending(path: "setup"))) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let mine = url?.host() == Store.base.host() && url?.path().hasPrefix("/setup") == true
        decisionHandler(mine ? .allow : .cancel)
        if !mine, url?.host() == Store.base.host() { end() }
    }
}

#if os(iOS)
struct SetupWeb: UIViewRepresentable {
    let end: () -> Void
    func makeCoordinator() -> SetupGuide { SetupGuide(end: end) }
    func makeUIView(context: Context) -> WKWebView { context.coordinator.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
struct SetupWeb: NSViewRepresentable {
    let end: () -> Void
    func makeCoordinator() -> SetupGuide { SetupGuide(end: end) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif

/// Both, in the settings of every device.
struct HelpSection: View {
    @State private var tour = false
    @State private var setup = false

    var body: some View {
        Section {
            Button("Models and setup") { setup = true }.sheet(isPresented: $setup) { SetupPage() }  // on the row: a section would give its sheets to every row
            Button("Tour") { tour = true }.sheet(isPresented: $tour) { TourView() }
        } footer: { Text("Choose other models for chat, coding or images, or see again what Onyx can do.") }
    }
}
