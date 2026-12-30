// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// How long the chat model takes for an answer.
import SwiftUI

enum Think: String, CaseIterable, Identifiable {
    case instant, quick, deep
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var icon: String { switch self { case .instant: "bolt"; case .quick: "hare"; case .deep: "brain" } }
    var about: String {
        switch self {
        case .instant: "Answers at once, by itself"
        case .quick: "Thinks briefly, can use sub-agents"
        case .deep: "Takes its time, plans and checks"
        }
    }
}

struct ThinkMenu: View {
    @Environment(Store.self) private var store

    var body: some View {
        if let now = store.think, store.model == "chat", !store.showImages {
            Menu {
                ForEach(Think.allCases) { way in
                    Button { store.setThink(way) } label: {
                        Text(way.label)
                        Text(way.about)
                        Image(systemName: now == way ? "checkmark" : way.icon)
                    }
                }
            } label: {
                Image(systemName: now.icon).font(.body.weight(.medium)).frame(width: 30, height: 30).contentShape(.rect)
                    .contentTransition(.symbolEffect(.replace))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("How long it thinks: " + now.label).accessibilityLabel("Thinking: " + now.label)
        }
    }
}