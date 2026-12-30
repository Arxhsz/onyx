// Copied from the iPhone app by sync_ios.py. Change it there, not here.
import SwiftUI

// Onyx on the PC, off and on. While it is off a very small program answers there in its place (switch.py), so every device can start it again.

enum Power: String { case off, starting, closing, waiting }

/// In place of "Reconnecting": Onyx is off, with a button that starts it.
struct PowerCard: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        if let power = store.power {
            HStack(spacing: 12) {
                if power != .off { OnyxSpinner(size: 18) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(power)).fontWeight(.semibold).monospacedDigit().contentTransition(.numericText())
                    Text(line(power)).font(.footnote).foregroundStyle(.secondary)
                    if power == .starting, let done = store.powerPercent {
                        ProgressView(value: Double(done), total: 100).tint(theme.accent).padding(.top, 6)
                            .animation(.linear(duration: 1), value: done).accessibilityLabel("Starting").accessibilityValue("\(done) percent")
                    }
                }
                Spacer(minLength: 8)
                if power == .off { button("Start", theme.accent, .black) { await store.setPower(true) } }
                else if power == .starting { button("Cancel", .white.opacity(0.12), .white) { await store.setPower(false) } }
            }
            .padding(16).background(Color.raised, in: .rect(cornerRadius: 22)).transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func button(_ name: String, _ fill: Color, _ words: Color, _ act: @escaping () async -> Void) -> some View {
        Button { Task { await act() } } label: {
            Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(words).padding(.horizontal, 18).frame(height: 38).background(fill, in: .capsule)
        }
        .buttonStyle(PressStyle())
    }

    private func title(_ power: Power) -> String {
        switch power { case .off: "Onyx is off"; case .starting: store.powerPercent.map { "Starting Onyx… \($0)%" } ?? "Starting Onyx…"
        case .closing: store.restarting ? "Restarting…" : "Shutting down…"
        case .waiting: store.restarting ? "Restarts when the chats are done" : "Shuts down when the chats are done" }
    }
    private func line(_ power: Power) -> String {
        switch power {
        case .off: store.powerProblem ?? "Your PC has its memory and graphics card for itself."
        case .starting: "Loading the model."
        case .closing: "The open chats are being kept."
        case .waiting: "Nothing is cut off."
        }
    }
}

/// In the settings.
struct PowerSection: View {
    @Environment(Store.self) private var store
    @State private var asks = false
    @State private var restart = false
    @State private var busy: [String] = []
    @State private var problem = ""

    var body: some View {
        Section {
            if store.power == .off { Button("Start Onyx") { Task { await store.setPower(true) } } }
            else {
                Button("Restart Onyx") { ask(restart: true) }.disabled(store.power != nil || store.unreachable)
                Button("Shut down Onyx", role: .destructive) { ask(restart: false) }.disabled(store.power != nil || store.unreachable)
            }
        } footer: {
            Text(problem.isEmpty ? "Restart helps when the model stands still. Shutting down frees the memory and the graphics card of your PC, for games for example. You can start it again from any device." : problem).font(.footnote).foregroundStyle(.secondary)
        }
        .confirmationDialog(busy.isEmpty ? restart ? "Restart Onyx?" : "Shut down Onyx?" : "Still working: " + busy.prefix(3).joined(separator: ", "), isPresented: $asks, titleVisibility: .visible) {
            if !busy.isEmpty { Button("When they finish") { shut("done") } }
            Button(restart ? busy.isEmpty ? "Restart" : "Stop them and restart" : busy.isEmpty ? "Shut down" : "Stop them and shut down", role: restart && busy.isEmpty ? nil : .destructive) { shut("now") }
        } message: { Text(restart ? "It comes back by itself, usually in less than a minute." : "Onyx stops on all your devices until somebody starts it.") }
    }

    private func ask(restart: Bool) {
        self.restart = restart
        Task {
            // only asks what is running; nothing ends before the answer
            busy = await store.atWork()
            asks = true
        }
    }
    private func shut(_ when: String) { Task { problem = await store.setPower(false, when: when, restart: restart) ?? "" } }
}
