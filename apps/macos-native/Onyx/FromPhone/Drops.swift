// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The card that drops down inside the app when a chat needs a yes and you are looking at something else: another chat, the browser, a list.
import SwiftUI

struct DropCard: View {
    let ask: Ask
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var lift = 0.0

    private var name: String { store.chats.first { $0.id == ask.thread }?.name ?? store.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                    Text(name).font(.footnote.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(ask.isQuestion ? "Has a question" : ask.headline).font(.headline)
                Text(ask.whole ?? ask.brief).font(ask.isQuestion ? .subheadline : .system(size: 13, design: .monospaced)).foregroundStyle(.secondary).lineLimit(ask.whole == nil ? 2 : 9)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            .onTapGesture { store.see(ask) }
            HStack(spacing: 8) {
                if ask.isQuestion || ask.whole == nil {  // answered only where all of it can be read
                    button("Later", false) { put() }
                    button(ask.isQuestion ? "Answer" : "Look at it", true) { store.see(ask) }
                } else {
                    button("Deny", false) { store.answer(ask, ok: false) }
                    button("Approve once", true) { store.answer(ask, ok: true) }
                }
            }
        }
        .padding(16)
        .background(Color(hex: 0x1C1C1E), in: .rect(cornerRadius: 24, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.1)) }
        .shadow(color: .black.opacity(0.5), radius: 22, y: 10)
        .offset(y: lift)
        .gesture(DragGesture(minimumDistance: 8).onChanged { lift = min(0, $0.translation.height) }.onEnded { drag in
            if drag.translation.height < -36 { put() } else { withAnimation(.snappy) { lift = 0 } }
        })
        .accessibilityAction(named: "Later") { put() }
    }

    private func put() { withAnimation(.snappy) { _ = store.laidBy.insert(ask.id) } }

    private func button(_ text: String, _ strong: Bool, _ then: @escaping () -> Void) -> some View {
        Button(action: then) {
            Text(text).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 42).foregroundStyle(strong ? .black : .white)
                .background(strong ? theme.accent : .white.opacity(0.1), in: .rect(cornerRadius: 13, style: .continuous)).contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}

struct DropHost: View {
    @Environment(Store.self) private var store
    var size: (CGFloat) -> Void = { _ in }

    var body: some View {
        ZStack(alignment: .top) {
            if let ask = store.drop {
                DropCard(ask: ask).id(ask.id).frame(maxWidth: 480).padding(.horizontal, 12).padding(.top, 6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { size($0) }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(duration: 0.4, bounce: 0.2), value: store.drop?.id)
        .sensoryFeedback(.warning, trigger: store.drop?.id) { _, now in now != nil }
    }
}
