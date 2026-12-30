// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The text view behind the message box. SwiftUI only hands over its text, but two things need the view itself: following what is said to the
// last line, and staying empty after sending. The keyboard corrects its last word late, and its dictation writes the whole text again.
import SwiftUI

@MainActor
final class MessageBox {
    static let shared = MessageBox()

    /// Whether `now` is the sent message, put back by the keyboard. Nobody types that much in a moment.
    nonisolated static func isBack(_ now: String, sent: String) -> Bool {
        let now = now.trimmingCharacters(in: .whitespacesAndNewlines), sent = sent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now.count > 1, !sent.isEmpty else { return false }
        if now == sent { return true }
        let same = zip(now.lowercased(), sent.lowercased()).prefix { $0 == $1 }.count  // a correction changes the last word
        return sent.count > 5 && same * 10 >= sent.count * 6 && abs(now.count - sent.count) <= max(12, sent.count / 4)
    }

    /// Empties the box, and again for as long as the keyboard may still write into it.
    func empty(_ store: Store) {
        let sent = store.draft
        store.draft = ""
        guard !sent.isEmpty else { return }
        #if DEBUG && os(iOS)
        if ProcessInfo.processInfo.environment["ONYX_KEYBOARD_REPEATS"] != nil {  // what a real keyboard does now and then
            Task { try? await Task.sleep(for: .milliseconds(120)); view?.insertText(sent + " ") }
        }
        #endif
        Task {
            for wait in [20, 80, 150, 250, 500, 1000] {
                try? await Task.sleep(for: .milliseconds(wait))
                if Self.isBack(store.draft, sent: sent) { store.draft = "" }
                guard store.draft.isEmpty else { return }  // something new is being written
                clear(sent)
            }
        }
    }

    #if os(iOS)
    fileprivate weak var view: UITextView?

    /// The keyboard hands over its last correction now, not after sending.
    func settle() {
        guard let view, view.isFirstResponder else { return }
        if view.markedTextRange != nil { view.unmarkText() }
        view.inputDelegate?.selectionWillChange(view)
        view.inputDelegate?.selectionDidChange(view)
    }

    private func clear(_ sent: String) {
        guard let view, Self.isBack(view.text, sent: sent) else { return }
        view.text = ""
        view.delegate?.textViewDidChange?(view)
    }

    /// Shows the last line, unless a finger is reading further up.
    func follow() {
        Task {
            await Task.yield()  // the new words are laid out first
            guard let view, !view.isTracking, !view.isDragging, !view.isDecelerating else { return }
            view.layoutIfNeeded()
            let end = view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height
            if end > view.contentOffset.y + 0.5 { view.setContentOffset(CGPoint(x: view.contentOffset.x, y: end), animated: false) }
        }
    }
    #else
    private var view: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    func settle() { if let view, view.hasMarkedText() { view.unmarkText() } }

    private func clear(_ sent: String) {
        guard let view, view.isFieldEditor, Self.isBack(view.string, sent: sent) else { return }
        view.string = ""
        view.didChangeText()
    }

    func follow() {
        Task {
            await Task.yield()
            guard let view, view.isFieldEditor else { return }
            let end = NSRange(location: (view.string as NSString).length, length: 0)
            view.setSelectedRange(end)
            view.scrollRangeToVisible(end)
        }
    }
    #endif
}

#if os(iOS)
/// Lies behind the message box and finds its text view.
struct BoxFinder: UIViewRepresentable {
    func makeUIView(context: Context) -> Finder { Finder() }
    func updateUIView(_ view: Finder, context: Context) { view.look() }

    final class Finder: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); look() }
        func look() {
            isUserInteractionEnabled = false
            Task { @MainActor in
                guard window != nil else { return }
                var above = superview
                for _ in 0..<6 {
                    guard let here = above else { return }
                    if let found = Self.text(in: here) { MessageBox.shared.view = found; return }
                    above = here.superview
                }
            }
        }
        private static func text(in view: UIView) -> UITextView? {
            if let view = view as? UITextView { return view }
            for inner in view.subviews { if let found = text(in: inner) { return found } }
            return nil
        }
    }
}
#endif
