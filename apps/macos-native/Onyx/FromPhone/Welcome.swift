// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The empty screen: a greeting that types itself, then three ideas.
import SwiftUI

/// Starts a temporary chat; filled in while one is open, and then it goes back to an ordinary new chat.
struct TemporaryButton: View {
    let size: CGFloat
    @Environment(Store.self) private var store

    var body: some View {
        Button { withAnimation(.snappy) { store.toggleTemporary() } } label: {
            Image(systemName: store.temporary ? "eye.slash.fill" : "eye.slash").font(.system(size: size * 0.48))
                .foregroundStyle(store.temporary ? .black : .white).contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size).background(store.temporary ? Color.white : .clear, in: .circle).contentShape(.circle)
        }
        .help(store.temporary ? "Leave the temporary chat" : "Temporary chat: nothing is saved")
        .accessibilityLabel(store.temporary ? "Leave the temporary chat" : "Start a temporary chat")
    }
}

struct Welcome: View {
    let mode: String
    @Environment(Store.self) private var store
    @State private var greeting = ""
    @State private var ideas: [String] = []
    @State private var shown = 0
    @State private var turn = 0          // the same words are typed again too

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            TypedText(text: greeting) { reveal() }.id(turn).font(.title2.bold()).multilineTextAlignment(.center).padding(.horizontal, 12)
                .opacity(greeting.isEmpty ? 0 : 1)
                .accessibilityIdentifier("greeting")
            if store.temporary, mode != "images" {
                Label("Temporary chat", systemImage: "eye.slash").font(.subheadline.weight(.semibold)).padding(.top, 10)
                Text("Nothing here is saved, and the memory is not read or added to. It ends half an hour after you leave it.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
            }
            Spacer()
            ForEach(Array(ideas.enumerated()), id: \.element) { place, text in
                Button { store.draft = text; store.submit() } label: {
                    Text(text).font(.subheadline).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 46)
                        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.line) }.contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("idea")
                .opacity(place < shown ? 1 : 0).offset(y: place < shown ? 0 : 8)
                .allowsHitTesting(place < shown)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
        .contentShape(.rect)
        .onTapGesture { hideKeyboard() }
        .task(id: mode + (mode == "images" ? "" : store.threadID ?? "")) {
            guard mode == "images" || store.threadID != nil else { return }
            shown = 0; ideas = []; greeting = ""; turn += 1
            fill()
        }
        .onChange(of: store.spark.arrivals) { fill() }
    }

    private func fill() {
        let late = !greeting.isEmpty
        if ideas.isEmpty { ideas = store.spark.ideas(mode) }
        if greeting.isEmpty { greeting = (store.personal ?? Personal()).fill(store.spark.greeting(mode)) }
        if late { reveal() }
        store.spark.refill(mode)
    }

    private func reveal() {
        guard !greeting.isEmpty else { return }
        Task {
            for place in 0..<ideas.count where place >= shown {
                withAnimation(.easeOut(duration: 0.4)) { shown = place + 1 }
                try? await Task.sleep(for: .milliseconds(160))
            }
        }
    }
}