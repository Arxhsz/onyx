// Copied from the iPhone app by sync_ios.py. Change it there, not here.
import SwiftUI

struct ChimeRow: View {
    let chime: Chime
    @AppStorage private var on: Bool

    init(chime: Chime) {
        self.chime = chime
        _on = AppStorage(wrappedValue: true, chime.key)
    }

    var body: some View {
        HStack(spacing: 14) {
            Button { chime.play() } label: { Image(systemName: "play.circle").font(.title3).foregroundStyle(.secondary) }
                .buttonStyle(.borderless).help("Hear " + chime.label).accessibilityLabel("Hear " + chime.label)
            Toggle(chime.label, isOn: $on)
        }
    }
}

