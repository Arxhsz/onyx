// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Only in test builds: counts frames and memory while a test opens, scrolls, types and streams.
#if DEBUG
import AppKit
import QuartzCore

@MainActor final class SpeedMeter: NSObject {
    static let shared = SpeedMeter()
    private let on = ProcessInfo.processInfo.environment["ONYX_SPEED"]
    private var link: CADisplayLink?, last = 0.0, gaps: [Double] = [], name = "start", lines: [String] = [], opened = Date.now

    func asked() { guard on != nil else { return }; mark("open"); opened = .now }

    func arrived(_ count: Int) {
        guard on != nil, name == "open" else { return }
        let network = Date.now.timeIntervalSince(opened) * 1000, start = Date.now
        DispatchQueue.main.async { DispatchQueue.main.async { [self] in
            lines.append(String(format: "opened: %d items came, %.0f ms until the answer was read, %.0f ms more until it was drawn", count, network, Date.now.timeIntervalSince(start) * 1000))
            save()
        } }
    }

    /// Closes the part that ran until now and starts the next one.
    func mark(_ next: String) {
        guard on != nil else { return }
        if link == nil {
            link = NSScreen.main?.displayLink(target: self, selector: #selector(frame))
            link?.add(to: .main, forMode: .common)
        }
        if !gaps.isEmpty {
            let late = gaps.filter { $0 > 25 }.count
            lines.append(String(format: "%@: %d frames, %d late, longest %.0f ms, memory %.0f MB, %d rows", name, gaps.count, late, gaps.max()!, Self.memory(), sharedStore.items.count))
        }
        gaps = []; name = next
        save()
    }

    @objc private func frame(_ link: CADisplayLink) {
        if last > 0 { gaps.append((link.timestamp - last) * 1000) }
        last = link.timestamp
    }

    private func save() { try? lines.joined(separator: "\n").write(toFile: "/tmp/onyx-speed-\(on ?? "").txt", atomically: true, encoding: .utf8) }

    private static func memory() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return ok == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
#endif