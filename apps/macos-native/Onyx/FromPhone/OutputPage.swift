// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The whole output of a command. Only the lines on screen are laid out, so length does not matter.
import SwiftUI

struct OutputPage: View {
    let file: URL
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [Substring]?

    var body: some View {
        NavigationStack {
            Group {
                if let lines {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lines.indices, id: \.self) { n in
                                Text(lines[n].isEmpty ? " " : String(lines[n])).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(14)
                    }
                } else { OnyxSpinner(size: 34).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .frame(width: 760, height: 620).background(Color.black)
            .navigationTitle(lines.map { "\($0.count) lines" } ?? "Output")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { ShareLink(item: file) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task {
            let file = file
            lines = await Task.detached { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(omittingEmptySubsequences: false) { $0.isNewline } }.value
        }
    }
}