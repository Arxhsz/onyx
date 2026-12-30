// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// What a reply is made of: the plan that ticks itself off, the helpers, and the files it changed.
import SwiftUI

struct Step: Equatable { let text: String, state: String }

struct Helper: Identifiable, Equatable {
    struct Row: Equatable { let text: String, state: String }
    let id: String, name: String, role: String, task: String, state: String, doing: String, result: String, report: String
    let steps: Int, log: [Row], since: Double, until: Double?
    var kind: String { switch role { case "reader": "Reader"; case "coder": "Coder"; default: "Sub-agent" } }
    var title: String { name.isEmpty || name == "Helper" ? kind : name }
    var runs: Bool { state == "working" || state == "waiting" }
    var words: String {
        switch state { case "waiting": "needs your approval"; case "working": doing.isEmpty ? "Thinking" : doing; case "done": "finished"; case "failed": "did not manage it"; default: "stopped" }
    }

    init(_ raw: JSON) {
        let text = { (key: String) in raw[key] as? String ?? "" }
        id = text("id"); name = text("name"); role = text("role"); state = text("state"); doing = text("doing"); result = text("result")
        task = text("brief").isEmpty ? text("task") : text("brief"); report = text("report").isEmpty ? text("result") : text("report")
        steps = (raw["steps"] as? NSNumber)?.intValue ?? 0; since = (raw["since"] as? NSNumber)?.doubleValue ?? 0; until = (raw["until"] as? NSNumber)?.doubleValue
        log = (raw["log"] as? [JSON] ?? []).map { Row(text: $0["text"] as? String ?? "", state: $0["state"] as? String ?? "done") }
    }
}

struct Work: Equatable {
    var plan: [Step] = [], helpers: [Helper] = []
    var isEmpty: Bool { plan.isEmpty && helpers.isEmpty }

    init(_ raw: JSON) {
        plan = (raw["plan"] as? [JSON] ?? []).map { Step(text: $0["text"] as? String ?? "", state: $0["state"] as? String ?? "open") }
        helpers = (raw["helpers"] as? [JSON] ?? []).map(Helper.init)
    }
}

/// Everything that stands under one reply.
struct TurnCard: Equatable { let turn: String, work: Work?, changed: Changed? }

struct TurnCardView: View {
    let card: TurnCard
    var live = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let work = card.work {
                if !work.plan.isEmpty { PlanList(steps: work.plan, live: live) }
                if !work.helpers.isEmpty { HelperList(helpers: work.helpers) }
            }
            if let changed = card.changed { ChangedFiles(changed: changed) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlanList: View {
    let steps: [Step]
    let live: Bool
    @State private var open = false

    var body: some View {
        let done = steps.count { $0.state == "done" }
        VStack(alignment: .leading, spacing: 11) {
            if !live {
                Button { withAnimation(.snappy) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text(done == steps.count ? "All \(done) steps done" : "\(done) of \(steps.count) steps done")
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .font(.footnote).foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if live || open {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .top, spacing: 11) {
                        mark(live || step.state != "now" ? step.state : "open").frame(width: 20, height: 20)
                        Text(step.text).foregroundStyle(step.state == "open" ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .ignore).accessibilityLabel(step.text).accessibilityValue(step.state == "done" ? "Done" : step.state == "now" ? "Being done" : "Open")
                }
                .transition(.opacity)
            }
        }
        .animation(.snappy, value: steps)
    }

    @ViewBuilder private func mark(_ state: String) -> some View {
        switch state {
        case "done": Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).symbolRenderingMode(.palette).foregroundStyle(.black, .green).transition(.scale(scale: 0.5).combined(with: .opacity))
        case "now": OnyxSpinner(size: 18)
        default: Circle().strokeBorder(.secondary.opacity(0.7), lineWidth: 1.4).frame(width: 16, height: 16)
        }
    }
}

struct HelperMark: View {
    let state: String
    var size: CGFloat = 17
    var body: some View {
        switch state {
        case "working", "now": OnyxSpinner(size: size)
        case "waiting": Circle().fill(Color.warn).frame(width: 9, height: 9)
        case "done": Image(systemName: "checkmark.circle.fill").font(.system(size: size - 1)).symbolRenderingMode(.palette).foregroundStyle(.black, .green).transition(.scale(scale: 0.5).combined(with: .opacity))
        case "failed", "bad": Image(systemName: "xmark").font(.system(size: size - 5, weight: .bold)).foregroundStyle(Color.warn)
        default: Image(systemName: "stop.circle").font(.system(size: size - 1)).foregroundStyle(.secondary)
        }
    }
}

struct HelperStop: View {
    let helper: Helper
    var body: some View {
        Button { sharedStore.send(["op": "helperStop", "threadId": sharedStore.threadID ?? "", "id": helper.id]) } label: {
            Image(systemName: "stop.fill").font(.system(size: 9)).frame(width: 28, height: 28).background(Color.raised, in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain).accessibilityLabel("Stop " + helper.title)
    }
}

/// Under the reply: one line for each sub-agent. A tap shows it beside the chat.
struct HelperList: View {
    let helpers: [Helper]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(helpers) { helper in
                HStack(spacing: 10) {
                    Button { sharedStore.desk.show(helper) } label: {
                        HStack(spacing: 10) {
                            HelperMark(state: helper.state).frame(width: 20)
                            Text(helper.title).fontWeight(.medium)
                            Text(helper.words + " · \(helper.steps) \(helper.steps == 1 ? "step" : "steps")").foregroundStyle(.secondary).lineLimit(1).contentTransition(.opacity)
                            Spacer(minLength: 4)
                            if !helper.runs { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityHint("Shows what it does")
                    if helper.runs { HelperStop(helper: helper) }
                }
                .frame(minHeight: 34)
            }
        }
        .font(.subheadline).padding(.horizontal, 12).padding(.vertical, 6).background(Color.panel, in: .rect(cornerRadius: 14))
        .animation(.snappy, value: helpers)
    }
}

struct ChangedFiles: View {
    let changed: Changed
    @State private var all = false
    private var more: More { sharedStore.more }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(changed.files == 1 ? "1 file changed" : "\(changed.files) files changed").fontWeight(.medium).lineLimit(1)
                if !changed.list.isEmpty { count(changed.list.compactMap(\.plus).reduce(0, +), changed.list.compactMap(\.minus).reduce(0, +)) }
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            ForEach(changed.list.prefix(all ? .max : 5), id: \.name) { file in
                HStack(spacing: 8) {
                    Image(systemName: file.how == "new" ? "doc.badge.plus" : "doc.text").foregroundStyle(.secondary).frame(width: 18)
                    Text(file.name.split(separator: "/").last.map(String.init) ?? file.name).strikethrough(file.how == "deleted").lineLimit(1).truncationMode(.middle)
                    if file.how != "edited" { Text(file.how).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    if let plus = file.plus { count(plus, file.how == "new" ? 0 : file.minus ?? 0) }
                }
                .accessibilityElement(children: .combine)
            }
            if changed.list.count > 5 { Button(all ? "Show less" : "\(changed.list.count - 5) more") { withAnimation(.snappy) { all.toggle() } }.foregroundStyle(.secondary) }
            HStack(spacing: 18) {
                Button("Changes") { more.changes(changed.turn) }
                if changed.show.count == 1 { Button("Preview") { more.preview(file: changed.show[0]) } }
                else if !changed.show.isEmpty { Menu("Preview") { ForEach(changed.show, id: \.self) { file in Button(file) { more.preview(file: file) } } }.fixedSize() }
                Button("Undo") { more.look(changed.turn) }
            }
            .fontWeight(.medium).padding(.top, 2)
        }
        .buttonStyle(.plain).font(.footnote).foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).background(Color.panel, in: .rect(cornerRadius: 14))
    }

    private func count(_ plus: Int, _ minus: Int) -> some View {
        HStack(spacing: 6) {
            Text("+\(plus.formatted())").foregroundStyle(.green)
            if minus > 0 { Text("\u{2212}\(minus.formatted())").foregroundStyle(Color.warn) }
        }
        .font(.system(size: 12, design: .monospaced)).fixedSize()
    }
}
