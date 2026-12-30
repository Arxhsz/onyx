// What the shared iPhone files expect from UIKit, said in Mac terms; plus files, the Keychain and permissions.
import AppKit
import Security
import SwiftUI
import UniformTypeIdentifiers

typealias UIImage = NSImage

extension Image { init(uiImage: NSImage) { self.init(nsImage: uiImage) } }

extension NSImage {
    func byPreparingForDisplay() async -> NSImage? { self }
    private var bitmap: NSBitmapImageRep? {
        representations.compactMap { $0 as? NSBitmapImageRep }.first ?? tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
    }
    func jpegData(compressionQuality: Double) -> Data? { bitmap?.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality]) }
    func pngData() -> Data? { bitmap?.representation(using: .png, properties: [:]) }

    /// A Mac picture can claim half its size on a sharp screen; uploads need the real one.
    var inPixels: NSImage {
        if let rep = representations.max(by: { $0.pixelsWide < $1.pixelsWide }), rep.pixelsWide > 0 { size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh) }
        return self
    }
}

final class UIGraphicsImageRendererFormat { var scale: CGFloat = 1 }

struct UIGraphicsImageRenderer {
    let size: CGSize
    init(size: CGSize, format: UIGraphicsImageRendererFormat) { self.size = size }

    func image(_ draw: (CGSize) -> Void) -> NSImage {
        let result = NSImage(size: size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: max(1, Int(size.width)), pixelsHigh: max(1, Int(size.height)), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return result }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(size)
        NSGraphicsContext.restoreGraphicsState()
        result.addRepresentation(rep)
        return result
    }
}

@MainActor final class UIApplication {
    enum State { case active, background }
    static let shared = UIApplication()
    var applicationState: State { NSApp.isActive ? .active : .background }
}

@MainActor final class UIPasteboard {
    static let general = UIPasteboard()
    var string: String? {
        get { NSPasteboard.general.string(forType: .string) }
        set { NSPasteboard.general.clearContents(); if let newValue { NSPasteboard.general.setString(newValue, forType: .string) } }
    }
}

@MainActor func hideKeyboard() {}

@MainActor enum LiveControl { static var handle: ((LiveAction) async -> Void)? = { await sharedStore.control($0) } }

enum LiveAction { case stop(String), answer(chat: String, key: String, ok: Bool) }

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1).animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

@MainActor enum Files {
    /// Asks where to put it. False when you cancelled.
    private static func place(_ name: String, _ type: UTType? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let type { panel.allowedContentTypes = [type] }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func save(_ image: NSImage, as title: String) throws -> Bool {
        let name = String(title.replacing(/[\/:\n]/, with: " ").prefix(50)).trimmingCharacters(in: .whitespaces)
        guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        guard let url = place(name.isEmpty ? "Picture" : name, .png) else { return false }
        try data.write(to: url)
        return true
    }

    static func copy(_ file: URL) throws -> Bool {
        guard let url = place(file.lastPathComponent) else { return false }
        try Data(contentsOf: file).write(to: url)
        return true
    }

    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Start chat here"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Everything secret this app keeps is in the Keychain, under its own service name.
enum Keychain {
    private static let service = "app.onyx.mac"
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
    }

    static func read(_ name: String) -> String? {
        var out: AnyObject?
        let ask = query(name).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(ask as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ name: String, _ value: String?) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value else { return }
        SecItemAdd(query(name).merging([kSecValueData as String: Data(value.utf8)]) { $1 } as CFDictionary, nil)
    }
}

enum Session {  // the sign-in token; read once, since the first reading can make macOS ask
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: String??

    static var token: String? {
        get {
            lock.withLock {
                if let known { return known }
                #if DEBUG
                known = .some(nil)  // test runs sign in themselves and leave the Keychain alone
                #else
                known = .some(Keychain.read("session"))
                #endif
                return known ?? nil
            }
        }
        set {
            lock.withLock { known = .some(newValue) }
            #if !DEBUG
            Keychain.write("session", newValue)
            #endif
        }
    }
}

extension View {
    /// The Mac shows a pointer over things that can be clicked, so hovering gets a quiet highlight.
    func hoverRow(_ on: Bool = false) -> some View { modifier(HoverRow(on: on)) }
}

private struct HoverRow: ViewModifier {
    let on: Bool
    @State private var over = false
    func body(content: Content) -> some View {
        content.background(on ? Color.raised : over ? Color.raised.opacity(0.55) : .clear, in: .rect(cornerRadius: 9)).contentShape(.rect(cornerRadius: 9))
            .onHover { over = $0 }.animation(.easeOut(duration: 0.13), value: over).animation(.easeOut(duration: 0.18), value: on)
    }
}

/// Home Screen widgets are only on the iPhone, so there is nobody to tell here.
@MainActor enum WidgetBridge {
    static func share() {}
    static func learned(important: Bool = false) {}
    static func go(_ url: URL, _ store: Store) {}
}
