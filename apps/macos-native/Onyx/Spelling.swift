// Help while typing, all of it macOS's own: wrong words get a line under them, plain slips are corrected, and the rest of a word or
// sentence appears in grey (Tab takes it). Never in code, paths or commands. The arrow or Command-Z takes a correction back.
import AppKit
import SwiftUI

struct Spelling: ViewModifier {
    let text: String
    let typing: Bool
    @AppStorage(Typing.key) private var help = true

    func body(content: Content) -> some View {
        content
            .task(id: typing) { if typing { try? await Task.sleep(for: .milliseconds(60)); set() } }  // the text view exists once the box has the focus
            .onChange(of: Self.isCode(text)) { set() }
            .onChange(of: help) { set() }
    }

    private func set() {
        guard let box = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
        let on = help && !Self.isCode(text)
        box.isContinuousSpellCheckingEnabled = on
        box.isAutomaticSpellingCorrectionEnabled = on
        box.inlinePredictionType = on ? .yes : .no
        box.isAutomaticQuoteSubstitutionEnabled = false  // these would break commands and code
        box.isAutomaticDashSubstitutionEnabled = false
        box.isAutomaticTextReplacementEnabled = on
    }

    static func isCode(_ text: String) -> Bool {
        text.hasPrefix("/") || text.contains("```") || text.range(of: #"[{};]\s*$|=>|==|\w\(\w*\)|\w+\.\w+\(|</?\w+>|[A-Za-z]:\\|(^|\s)[~.]?/\w+/|^\s*(import|def|func|let|var|const|class|git|npm|pip|cd|sudo|run:) \S"#, options: .regularExpression) != nil
    }
}