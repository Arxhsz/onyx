// Copied from the iPhone app by sync_ios.py. Change it there, not here.
import SwiftUI

struct StatsPanel: View {
    @Environment(Store.self) private var store
    @State private var now: PCStats?
    @State private var speed: Double?
    @State private var use: ContextUse?

    var body: some View {
        ScrollView {
            if let use { ContextCard(use: use).padding([.horizontal, .top], 16).transition(.opacity) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                if let usage = store.usage {
                    if use == nil { tile("Context used", usage.context.formatted() + (usage.window.map { " / " + $0.formatted(.number.notation(.compactName)) } ?? ""), usage.fraction) }
                    tile("Last reply", usage.lastOut.formatted() + " tokens")
                    tile("Chat total", usage.totalIn.formatted(.number.notation(.compactName)) + " in · " + usage.totalOut.formatted(.number.notation(.compactName)) + " out")
                } else { tile("Tokens", "After the next reply") }
                tile("Writing speed", now?.busy != true ? "Idle" : speed.map { String(format: "%.1f tokens/s", $0) } ?? "Reading…")
                if let now {
                    if let gpu = now.gpu { tile("GPU", "\(Int(gpu))%", gpu / 100) }
                    if let used = now.vramUsed, let total = now.vramTotal { tile("GPU memory", String(format: "%.1f of %.1f GB", used / 1024, total / 1024), used / total) }
                    if let heat = now.temperature { tile("GPU temperature", "\(Int(heat)) °C" + (now.power.map { " · \(Int($0)) W" } ?? "")) }
                    if let cpu = now.cpu { tile("CPU", "\(Int(cpu))%", cpu / 100) }
                    if let used = now.ramUsed, let total = now.ramTotal { tile("Memory", String(format: "%.1f of %.1f GB", used, total), used / total) }
                }
            }
            .padding(16)
        }
        .task(id: store.working) {  // when the sheet opens, and again after each reply
            let fresh = await store.contextUse()
            withAnimation(.smooth) { use = fresh }
        }
        .task {  // runs only while this sheet is open
            var before: (task: Int?, generated: Double, at: Date)?
            while !Task.isCancelled {
                if let fresh = await store.stats() {
                    let generated = fresh.generated ?? 0, at = Date.now
                    if let before, before.task == fresh.task, generated > before.generated { speed = (generated - before.generated) / at.timeIntervalSince(before.at) }
                    else { speed = nil }
                    before = (fresh.task, generated, at)
                    withAnimation(.smooth) { now = fresh }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func tile(_ label: String, _ value: String, _ fraction: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.75)
            if let fraction { ProgressView(value: min(1, max(0, fraction))).padding(.top, 3) }
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
        .padding(13)
        .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 16))
    }
}

struct FolderPanel: View {
    @Environment(Store.self) private var store
    @State private var computer = "pc"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let here = store.directory
        List {
            if let here {
                if let parent = here.parent { row("Back", "chevron.left", parent) }
                if here.path.isEmpty, here.home?.isPC ?? true { ForEach(pinned, id: \.self) { row(Parser.lastPart($0), "pin", $0) } }
                ForEach(here.shortcuts.filter { !pinned.contains($0) }, id: \.self) { row(Parser.lastPart($0), "star", $0) }
                ForEach(here.folders, id: \.self) { row(here.path.isEmpty ? $0 : Parser.lastPart($0), here.path.isEmpty ? "internaldrive" : "folder", $0) }
            } else { OnyxSpinner(size: 34).frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .safeAreaInset(edge: .top) {
            if store.homes.count > 1 {
                Picker("Computer", selection: Binding { here.map { $0.home?.id ?? "pc" } ?? computer } set: { computer = $0; store.browse("", on: $0) }) {
                    ForEach(store.homes) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .listStyle(.plain)
        .id(here?.path)
        .transition(.push(from: .trailing))
        .animation(.snappy(duration: 0.3), value: here?.path)
        .safeAreaInset(edge: .bottom) {
            if let here, !here.path.isEmpty {
                VStack(spacing: 8) {
                    Text(here.path).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    Button {
                        store.showImages = false
                        store.newChat(in: here.path, on: here.home?.id)
                        store.drawerOpen = false
                        dismiss()
                    } label: { Text("Start chat here").fontWeight(.semibold).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 50).background(.tint, in: .capsule) }
                    .buttonStyle(PressStyle())
                }
                .padding(16).background(.bar)
            }
        }
    }

    private var pinned: [String] { store.pins?.folders ?? [] }

    private func row(_ name: String, _ icon: String, _ path: String) -> some View {
        Button { store.browse(path, on: store.directory?.home?.id) } label: { Label(name, systemImage: icon).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(.rect) }
            .buttonStyle(.plain)
            .contextMenu {
                if store.pins != nil, !path.isEmpty, store.directory?.home?.isPC ?? true {
                    let on = pinned.contains(path)
                    Button(on ? "Unpin" : "Pin", systemImage: on ? "pin.slash" : "pin") { store.pin("folder", path, !on) }
                }
            }
            .listRowBackground(Color.clear)
    }
}
