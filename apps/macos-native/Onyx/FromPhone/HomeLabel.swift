// Copied from the iPhone app by sync_ios.py. Change it there, not here.
import SwiftUI

struct HomeLabel: View {
    let home: Home
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(home.online ? Color.green : .secondary).frame(width: 6, height: 6)
            Text(home.online ? home.name : home.name + ", offline")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(home.name + (home.online ? ", online" : ", offline"))
    }
}
