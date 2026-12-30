// The first start: what is needed, and where the computer with Onyx is. The passcode comes after it, in SignInView.
import SwiftUI

struct ConnectView: View {
    /// Nothing to go back to on the very first start.
    var back: (() -> Void)?
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var open
    @State private var address = ""
    @State private var problem = ""
    @State private var busy = false
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Connect to your PC").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Onyx runs on your own computer. This app is its remote.").foregroundStyle(.secondary).padding(.top, 6).padding(.bottom, 28)
                step(1, "Set up Onyx on the computer", "Install it there and finish its setup page. You choose the passcode for this app there.") { EmptyView() }
                step(2, "Connect Tailscale here", "A free private network between your devices. Sign in with the same account as on the computer, and keep it on.") {
                    small("Get Tailscale") { open(URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!) }
                }
                step(3, "Enter the address", "The setup page shows it under Your other devices.") {
                    HStack(spacing: 8) {
                        TextField("name.something.ts.net", text: $address).keyboardType(.URL).textContentType(.URL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).focused($typing).onSubmit(go)
                            .accessibilityIdentifier("address")
                        if address.isEmpty {
                            PasteButton(payloadType: String.self) { words in Task { @MainActor in address = words.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" } }
                                .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(Color.line)
                        }
                    }
                    .padding(.leading, 20).padding(.trailing, 8).frame(height: 50).background(Color.raised, in: .capsule)
                }
                if !problem.isEmpty { Text(problem).font(.footnote).foregroundStyle(Color.warn).padding(.leading, 42).padding(.bottom, 14) }
                Button(action: go) {
                    Group { if busy { OnyxSpinner() } else { Text("Connect").fontWeight(.semibold) } }.frame(maxWidth: .infinity).frame(height: 50).contentShape(.capsule)
                }
                .buttonStyle(.plain).background(theme.accent, in: .capsule).foregroundStyle(.black)
                .disabled(busy || address.isEmpty).opacity(address.isEmpty ? 0.4 : 1)
                if let back { Button("Back", action: back).buttonStyle(.plain).foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 50) }
            }
            .padding(.horizontal, 28).padding(.vertical, 40).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively).scrollBounceBehavior(.basedOnSize)
    }

    private func step(_ number: Int, _ title: String, _ words: String, @ViewBuilder more: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)").font(.footnote.weight(.bold)).frame(width: 28, height: 28).background(Color.raised, in: .circle).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).padding(.top, 3)
                Text(words).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                more().padding(.top, 8)
            }
        }
        .padding(.bottom, 24)
    }

    private func small(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "arrow.up.right").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(height: 44).background(Color.raised, in: .capsule) }
            .buttonStyle(.plain)
    }

    private func go() {
        guard !busy, !address.isEmpty else { return }
        (busy, typing, problem) = (true, false, "")
        Task {
            problem = await store.use(address) ?? ""
            busy = false
            if problem.isEmpty { back?() }
        }
    }
}
