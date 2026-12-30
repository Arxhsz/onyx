// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Signing in from the device in your hand: an ordinary browser window on the PC, shown live, with your own taps and letters passed on to it.
// Google and others only accept such a window. The PC's browser stays signed in afterwards, for every chat and every device.
import SwiftUI
#if os(macOS)
import AppKit
private typealias Shot = NSImage
#else
import UIKit
private typealias Shot = UIImage
#endif

extension View {
    /// Mac: shows the window when it was asked for at this place. A page can only put something over itself, so every place that offers it carries this.
    /// iPhone: it has a layer of its own above the whole app (SignInScreen), because a page that closes would take it along.
    @ViewBuilder func signInWindow(_ place: String) -> some View {
        #if os(macOS)
        modifier(SignInCover(place: place))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct SignInCover: ViewModifier {
    let place: String
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding { store.vault.viewing == place } set: { if !$0 { store.vault.leftSigningIn(place) } }) { SignInWindow().frame(width: 720, height: 760) }
    }
}
#else
@MainActor
final class SignInScreen {
    static let shared = SignInScreen()
    private var window: UIWindow?

    func show(_ on: Bool, _ theme: Theme) {
        if on {
            guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState != .unattached }) else { return }
            hideKeyboard()  // the one of the page below
            let new = UIWindow(windowScene: scene)
            new.windowLevel = .normal + 1  // questions from other chats still come over it
            new.overrideUserInterfaceStyle = .dark
            new.rootViewController = UIHostingController(rootView: SignInWindow().environment(sharedStore).environment(\.theme, theme).tint(theme.accent))
            new.alpha = 0
            new.makeKeyAndVisible()
            window = new
            UIView.animate(withDuration: 0.22) { new.alpha = 1 }
        } else if let old = window {
            window = nil
            old.endEditing(true)
            UIView.animate(withDuration: 0.2) { old.alpha = 0 } completion: { _ in old.isHidden = true; old.windowScene = nil }
        }
    }
}
#endif

struct SignInWindow: View {
    @Environment(Store.self) private var store
    @State private var picture: Image?
    @State private var shape = CGSize(width: 520, height: 860)
    @State private var words = ""
    @State private var hidden = false
    @State private var slow = false
    @FocusState private var typing: Bool
    private var vault: Vault { store.vault }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sign in").font(.headline)
                    Text(slow ? "Connecting again…" : "What you type is never passed to the AI. Onyx stays signed in afterwards.").font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { vault.doneSigningIn() } label: {
                    Text("Done").font(.subheadline.weight(.semibold)).foregroundStyle(.black).padding(.horizontal, 18).frame(height: 38).background(.white, in: .capsule).contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 6)
            screen
            if !vault.note.isEmpty, vault.viewKey != nil { Text(vault.note).font(.footnote).foregroundStyle(.orange) }
            keys
        }
        .padding(.horizontal, 10).padding(.vertical, 12).background(Color.black.ignoresSafeArea())
        .interactiveDismissDisabled()
        .task(id: vault.viewKey) { await watch() }
        .onDisappear { words = "" }
    }

    private var screen: some View {
        ZStack {
            Color(white: 0.045)
            if let picture {
                picture.resizable().aspectRatio(shape, contentMode: .fit)
                    .overlay {
                        GeometryReader { bounds in
                            Color.clear.contentShape(.rect)
                                .onTapGesture { spot in vault.input("tap", ["x": spot.x / bounds.size.width, "y": spot.y / bounds.size.height]) }
                                #if os(iOS)
                                .gesture(DragGesture(minimumDistance: 12).onEnded { drag in
                                    vault.input("wheel", ["x": drag.startLocation.x / bounds.size.width, "y": drag.startLocation.y / bounds.size.height, "dy": -drag.translation.height * shape.height / bounds.size.height])
                                })
                                #endif
                        }
                    }
                    .accessibilityLabel("The sign-in window. Tap where you want to tap in it.")
            } else if vault.viewKey == nil, !vault.note.isEmpty {
                Text(vault.note).font(.body).multilineTextAlignment(.center).padding(32)
            } else { OnyxSpinner(size: 32) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(.rect(cornerRadius: 18, style: .continuous))
    }

    /// Tap a field in the window, write here, send it there. Hidden letters also offer the passwords that are saved on this device.
    private var keys: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                Group {
                    if hidden { SecureField("Password", text: $words).textContentType(.password) } else { TextField("Type into the window", text: $words).textContentType(.username) }
                }
                .textFieldStyle(.plain).autocorrectionDisabled().focused($typing).onSubmit(send)
                #if os(iOS)
                .textInputAutocapitalization(.never).keyboardType(hidden ? .default : .emailAddress).submitLabel(.send)
                #endif
                key(hidden ? "eye" : "eye.slash", hidden ? "Show what I type" : "Hide what I type") { hidden.toggle(); typing = true }
            }
            .padding(.leading, 16).padding(.trailing, 4).frame(height: 44).background(Color.raised, in: .capsule)
            if words.isEmpty {
                key("delete.left", "Delete a letter") { vault.input("key", ["key": "Backspace"]) }
                key("arrow.right.to.line", "Next field") { vault.input("key", ["key": "Tab"]) }
                #if os(macOS)
                key("chevron.up", "Scroll up") { vault.input("wheel", ["x": 0.5, "y": 0.5, "dy": -360]) }
                key("chevron.down", "Scroll down") { vault.input("wheel", ["x": 0.5, "y": 0.5, "dy": 360]) }
                #endif
                key("return", "Enter") { vault.input("key", ["key": "Enter"]) }
            } else {
                Button(action: send) { Image(systemName: "arrow.up").font(.body.weight(.bold)).foregroundStyle(.black).frame(width: 44, height: 44).background(.white, in: .circle).contentShape(.circle) }
                    .buttonStyle(.plain).accessibilityLabel("Type it into the window")
            }
        }
        .animation(.snappy(duration: 0.2), value: words.isEmpty)
    }

    private func key(_ icon: String, _ name: String, _ then: @escaping () -> Void) -> some View {
        Button(action: then) { Image(systemName: icon).font(.body.weight(.medium)).foregroundStyle(.secondary).frame(width: 38, height: 44).contentShape(.rect) }
            .buttonStyle(.plain).help(name).accessibilityLabel(name)
    }

    /// What was written goes into the field that is chosen there; with nothing written, Enter does.
    private func send() {
        if words.isEmpty { vault.input("key", ["key": "Enter"]) } else { vault.input("text", ["text": words]); words = "" }
        typing = true
    }

    private func watch() async {
        guard let key = vault.viewKey else { return }
        var after = 0
        while !Task.isCancelled {
            #if os(iOS)
            if UIApplication.shared.applicationState == .background { try? await Task.sleep(for: .seconds(1)); continue }
            #endif
            do {
                let (data, answer) = try await store.signInFrame(key, after: after)
                guard let http = answer as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                slow = false
                if http.statusCode == 204 { continue }
                guard http.statusCode == 200, let shot = Shot(data: data) else { throw URLError(.badServerResponse) }
                try Task.checkCancellation()
                after = http.value(forHTTPHeaderField: "X-Frame").flatMap(Int.init) ?? 0
                shape = shot.size
                #if os(macOS)
                picture = Image(nsImage: shot)
                #else
                picture = Image(uiImage: shot)
                #endif
            } catch {
                if Task.isCancelled { return }
                (slow, after) = (true, 0)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
