// Pictures and files in this Mac's chats, so that every device can show them. A picture gets an id made from its content;
// other devices only ever name an id, never a path. Also shortens what is too long to travel.
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class HomeMedia: @unchecked Sendable {
    struct Entry: Codable { let path: String, size: Int, changed: Double, width: Int?, height: Int? }

    private let lock = NSLock(), folder: URL, uploads: String
    private var known: [String: Entry] = [:], ids: [String: String] = [:]    // by id, and the id by path
    private var unsaved = false

    init(_ support: URL, uploads: URL) {
        folder = support.appending(path: "media")
        self.uploads = uploads.path + "/"
        if let data = try? Data(contentsOf: folder.appending(path: "index.json")), let all = try? JSONDecoder().decode([String: Entry].self, from: data) {
            known = all
            for (id, entry) in all { ids[entry.path] = id }
        }
    }

    // MARK: what the devices get

    /// A thread, turn, item or notification, ready to be sent: pictures and files named by id, long outputs cut.
    func dress(_ value: JSON) -> JSON {
        lock.lock()
        defer { lock.unlock() }
        let result = slim(value) as? JSON ?? value
        if unsaved { save() }
        return result
    }

    private func slim(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(slim) }
        guard var object = value as? JSON else { return value }
        switch object["type"] as? String {
        case "localImage", "imageView": if let path = object["path"] as? String { mark(&object, path) }
        case "imageGeneration": if let path = object["savedPath"] as? String { mark(&object, path) }
        case "image": inline(&object)
        case "userMessage": object["content"] = (object["content"] as? [JSON] ?? []).flatMap(files)
        case "commandExecution":
            if let text = object["aggregatedOutput"] as? String, text.utf8.count > 20_000 {
                object["aggregatedOutput"] = "…\n" + text.suffix(20_000)
                object["outputCut"] = true
            }
        default: break
        }
        return object.reduce(into: JSON()) { result, pair in
            guard let text = pair.value as? String else { result[pair.key] = slim(pair.value); return }
            if text.hasPrefix("data:") || (pair.key == "data" && text.utf8.count > 2000) { result[pair.key] = "" }
            else if pair.key == "diff", text.utf8.count > 20_000 { result[pair.key] = "…\n" + text.suffix(20_000) }
            else { result[pair.key] = text }
        }
    }

    private func mark(_ object: inout JSON, _ path: String) {
        guard let (id, entry) = entry(path, picture: true) else { return }
        object["media"] = id
        object["width"] = entry.width
        object["height"] = entry.height
    }

    /// Pictures inside a message, such as screenshots from a tool, become files like the others.
    private func inline(_ object: inout JSON) {
        let text = (object["data"] ?? object["url"]) as? String ?? ""
        let code = text.hasPrefix("data:") ? text.split(separator: ",", maxSplits: 1).last.map(String.init) ?? "" : object["data"] is String ? text : ""
        guard code.utf8.count > 100, let data = Data(base64Encoded: code) else { return }
        let file = folder.appending(path: Self.id(data) + ".img")
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        mark(&object, file.path)
    }

    /// "Attached file: path" becomes the file itself, but only for files this app saved for a message.
    private func files(_ part: JSON) -> [JSON] {
        guard part["type"] as? String == "text", let text = part["text"] as? String, text.contains("Attached file: ") else { return [part] }
        var words: [Substring] = [], found: [JSON] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let path = line.hasPrefix("Attached file: ") ? String(line.dropFirst(15)) : ""
            guard path.hasPrefix(uploads), !path.contains("/../") else { words.append(line); continue }
            var file: JSON = ["type": "file", "name": String((path as NSString).lastPathComponent.dropFirst(7))]  // without the random letters in front
            if let (id, entry) = entry(path, picture: false) { file["media"] = id; file["size"] = entry.size }
            found.append(file)
        }
        guard !found.isEmpty else { return [part] }
        let rest = words.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var said = part
        said["text"] = rest
        return (rest.isEmpty ? [] : [said]) + found
    }

    // MARK: files by id

    /// Nil for something that is not a picture although one is expected. A file that is gone keeps the id it had.
    private func entry(_ path: String, picture: Bool) -> (String, Entry)? {
        let url = URL(fileURLWithPath: path), old = ids[path].flatMap { id in known[id].map { (id, $0) } }
        guard let about = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]), about.isRegularFile == true,
              let size = about.fileSize else { return old }
        let changed = about.contentModificationDate?.timeIntervalSince1970 ?? 0
        if let old, old.1.size == size, old.1.changed == changed, !picture || old.1.width != nil { return old }
        var width: Int?, height: Int?
        if picture {
            guard size < 60 << 20, let source = CGImageSourceCreateWithURL(url as CFURL, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = facts[kCGImagePropertyPixelWidth] as? Int, let h = facts[kCGImagePropertyPixelHeight] as? Int else { return nil }
            let turned = (facts[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            (width, height) = turned ? (h, w) : (w, h)
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let id = Self.id(data), entry = Entry(path: path, size: size, changed: changed, width: width, height: height)
        known[id] = entry
        ids[path] = id
        unsaved = true
        return (id, entry)
    }

    private static func id(_ data: Data) -> String { "h" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(31) }

    private func save() {
        unsaved = false
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(known).write(to: folder.appending(path: "index.json"), options: .atomic)
    }

    /// Where the file behind an id is, if it still is what the chat showed.
    func place(_ id: String) -> (path: String, picture: Bool)? {
        guard let entry = lock.withLock({ known[id] }), let data = try? Data(contentsOf: URL(fileURLWithPath: entry.path), options: .mappedIfSafe), Self.id(data) == id else { return nil }
        return (entry.path, entry.width != nil)
    }

    /// The bytes behind an id that is in a chat, as they are or as a small JPEG.
    func read(_ id: String, thumb: Bool) -> (data: Data, type: String)? {
        guard let entry = lock.withLock({ known[id] }) else { return nil }
        let url = URL(fileURLWithPath: entry.path)
        if thumb {
            let wish = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary
            guard entry.width != nil, let source = CGImageSourceCreateWithURL(url as CFURL, nil), let small = CGImageSourceCreateThumbnailAtIndex(source, 0, wish) else { return nil }
            let out = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(target, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            return CGImageDestinationFinalize(target) ? (out as Data, "image/jpeg") : nil
        }
        // The content must still be what the chat showed.
        guard entry.size <= 25 << 20, let data = try? Data(contentsOf: url), Self.id(data) == id else { return nil }
        let kind = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType).flatMap { UTType($0 as String)?.preferredMIMEType }
        return (data, entry.width != nil ? kind ?? "application/octet-stream" : UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
    }

    /// The ids of the pictures in a part of a chat.
    static func pictures(in value: Any) -> Set<String> {
        if let list = value as? [Any] { return list.reduce(into: []) { $0.formUnion(pictures(in: $1)) } }
        guard let object = value as? JSON else { return [] }
        var found = object.values.reduce(into: Set<String>()) { if $1 is [Any] || $1 is JSON { $0.formUnion(pictures(in: $1)) } }
        if let id = object["media"] as? String, object["width"] != nil { found.insert(id) }
        return found
    }
}
