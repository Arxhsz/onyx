// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// When the AI needs you: a card with questions, one after the other, and quick answers above the message box.
import SwiftUI

struct Question: Identifiable, Equatable {
    struct Option: Equatable { let label: String, about: String }
    let id: String, header: String, words: String, secret: Bool, options: [Option]

    init?(_ raw: JSON) {
        guard let id = raw["id"] as? String, let words = raw["question"] as? String else { return nil }
        (self.id, self.words, header, secret) = (id, words, raw["header"] as? String ?? "", raw["isSecret"] as? Bool ?? false)
        options = (raw["options"] as? [JSON] ?? []).compactMap { one in (one["label"] as? String).map { Option(label: $0, about: one["description"] as? String ?? "") } }
    }
}

struct QuestionCard: View {
    let ask: Ask
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var at = 0
    @State private var picked: [String: Int] = [:]   // the number of the option; one more than there are is the own answer
    @State private var own: [String: String] = [:]
    @State private var tall: CGFloat = 200           // how high all the choices are
    @FocusState private var writing: Bool

    /// While an own answer is being written, the keyboard needs the room of the choices.
    private var narrow: Bool {
        #if os(iOS)
        writing
        #else
        false
        #endif
    }
    private var last: Bool { at + 1 >= ask.questions.count }

    private func answer(_ one: Question) -> String? {
        guard let n = picked[one.id] else { return nil }
        if n < one.options.count { return one.options[n].label }
        let words = (own[one.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    var body: some View {
        if at < ask.questions.count {
            card(ask.questions[at])
                #if os(iOS)
                .onAppear { if store.draft.isEmpty { hideKeyboard() } }  // the choices need the room
                #endif
        }
    }

    private func card(_ one: Question) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(one.header.isEmpty ? "Question" : one.header)
                Spacer()
                if ask.questions.count > 1 { Text("\(at + 1) of \(ask.questions.count)").monospacedDigit().contentTransition(.numericText()) }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(one.words).font(.headline).fixedSize(horizontal: false, vertical: true)
            if narrow, !one.options.isEmpty {
                Button("Show the choices", systemImage: "chevron.up") { writing = false }.font(.footnote.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.plain)
            } else if !one.options.isEmpty {
                ScrollView { choices(one).onGeometryChange(for: CGFloat.self, of: \.size.height) { tall = $0 } }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(tall, store.draft.isEmpty ? 330 : 130))  // with a half-written message the keyboard is open
            }
            own(one)
            HStack(spacing: 10) {
                if at > 0 { button("Back", false) { withAnimation(.snappy) { at -= 1 } } }
                button("Skip", false) { picked[one.id] = nil; go() }
                button(last ? "Submit" : "Next", true) { go() }.disabled(answer(one) == nil).opacity(answer(one) == nil ? 0.4 : 1)
            }
        }
        .id(one.id).transition(.opacity)
        .sensoryFeedback(.selection, trigger: picked)
    }

    private func choices(_ one: Question) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(one.options.enumerated()), id: \.offset) { n, option in
                Button {
                    writing = false
                    withAnimation(.snappy(duration: 0.2)) { picked[one.id] = n }
                    guard !last else { return }
                    let here = at
                    Task { try? await Task.sleep(for: .milliseconds(220)); if at == here, picked[one.id] == n { go() } }  // long enough to see the ring fill
                } label: {
                    HStack(spacing: 12) {
                        ring(picked[one.id] == n)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label).font(.subheadline.weight(.semibold))
                            if !option.about.isEmpty { Text(option.about).font(.footnote).foregroundStyle(.secondary) }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .modifier(Choice(on: picked[one.id] == n))
                }
                .buttonStyle(PressStyle()).accessibilityLabel(option.label).accessibilityAddTraits(picked[one.id] == n ? .isSelected : [])
            }
        }
    }

    private func own(_ one: Question) -> some View {
        HStack(spacing: 12) {
            ring(picked[one.id] == one.options.count)
            Group { if one.secret { SecureField(hint(one), text: words(one)) } else { TextField(hint(one), text: words(one)) } }
                .textFieldStyle(.plain).font(.subheadline).focused($writing).submitLabel(last ? .send : .next)
                .onSubmit { if answer(one) != nil { go() } }
        }
        .modifier(Choice(on: picked[one.id] == one.options.count))
        .onTapGesture { writing = true }
        .onChange(of: writing) { if writing { withAnimation(.snappy(duration: 0.2)) { picked[one.id] = one.options.count } } }
    }

    private func hint(_ one: Question) -> String { one.options.isEmpty ? "Your answer" : "Other" }
    private func words(_ one: Question) -> Binding<String> { .init { own[one.id] ?? "" } set: { own[one.id] = $0 } }

    private func ring(_ on: Bool) -> some View {
        Circle().strokeBorder(on ? theme.accent : .secondary, lineWidth: 1.5).frame(width: 18, height: 18)
            .overlay { Circle().fill(theme.accent).frame(width: 9, height: 9).scaleEffect(on ? 1 : 0) }.accessibilityHidden(true)
    }

    private func go() {
        writing = false
        if !last { return withAnimation(.snappy) { at += 1 } }
        store.answer(ask, with: Dictionary(uniqueKeysWithValues: ask.questions.map { ($0.id, answer($0).map { [$0] } ?? []) }))
    }

    private func button(_ words: String, _ strong: Bool, _ then: @escaping () -> Void) -> some View {
        Button(action: then) {
            Text(words).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 44).foregroundStyle(strong ? .black : .white)
                .background(strong ? theme.accent : Color(hex: 0x2C2C2E), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
    }

    private struct Choice: ViewModifier {
        let on: Bool
        @Environment(\.theme) private var theme
        func body(content: Content) -> some View {
            content.padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .background(Color(hex: 0x2C2C2E), in: .rect(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.accent, lineWidth: 1.5).opacity(on ? 1 : 0) }
                .contentShape(.rect)
        }
    }
}

/// Short answers to a reply that wants something. A tap sends one.
struct QuickAnswers: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(store.more.answers.enumerated()), id: \.offset) { n, words in
                    Button { store.draft = words; store.submit() } label: {
                        Text(words).font(.subheadline.weight(.semibold)).lineLimit(1).padding(.horizontal, 16).frame(height: 40)
                            .foregroundStyle(n == 0 ? .black : .white).background(n == 0 ? theme.accent : Color.raised, in: .capsule).contentShape(.capsule)
                    }
                    .buttonStyle(PressStyle()).accessibilityHint("Sends this answer")
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}
