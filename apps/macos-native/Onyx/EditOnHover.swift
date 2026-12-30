// A pencil beside your own messages while the mouse is over them.
import SwiftUI

extension View { func editOnHover(_ item: Item) -> some View { modifier(EditOnHover(item: item)) } }

private struct EditOnHover: ViewModifier {
    let item: Item
    @State private var over = false

    func body(content: Content) -> some View {
        HStack(alignment: .center, spacing: 4) {
            if item.turn != nil, !item.later, sharedStore.pins != nil, sharedStore.saved == nil {
                Button { sharedStore.beginEdit(item) } label: { Image(systemName: "pencil").frame(width: 28, height: 28).contentShape(.rect) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).opacity(over ? 1 : 0)
                    .help(sharedStore.working ? "Stop and edit" : "Edit").accessibilityLabel("Edit message")
            }
            content
        }
        .contentShape(.rect)
        .onHover { over = $0 }
        .animation(.easeOut(duration: 0.13), value: over)
    }
}