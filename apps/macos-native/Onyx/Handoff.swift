// Moving to a fresh chat: a written handoff plus the whole conversation, in a folder of its own. Same words as on the PC (transfer.py).
import Foundation

enum Handoff {
    static let brief = """
    Write a handoff document for another AI that will take over this work and has not seen our conversation.
    Reply with only the document, in Markdown, without using any tools. Be thorough and specific. Leave nothing important out. Use these sections:

    # (a short project name)
    ## Goal - what I want and why
    ## Decisions - everything we settled, with the reasons
    ## Requirements - every feature, behavior, preference and limit I mentioned, as a checklist
    ## Ideas we rejected - and why
    ## Facts and links - research results, sources, names, numbers, file paths
    ## Plan - ordered steps, each small enough to check
    ## Open questions - what is still undecided, with your suggestion for each

    Do not invent anything. If something was not discussed, say so.
    """

    static func start(_ brief: String, _ chat: String, _ place: String) -> String { """
    You are taking over work from an earlier chat. Two files hold everything:
    - \(brief): the handoff document. Read it first.
    - \(chat): the full conversation. Check it when the handoff is unclear.

    Read the handoff, tell me in a few lines what you will do, then start on the plan. \(place)
    Where a question is open, use the suggested answer and tell me, unless it would be hard to undo.
    """ }

    /// What was said, plus one line for each tool that was used.
    static func transcript(_ turns: [JSON]) -> String {
        turns.flatMap { $0["items"] as? [JSON] ?? [] }.compactMap { item -> String? in
            switch item["type"] as? String {
            case "userMessage": "## Me\n\n" + (item["content"] as? [JSON] ?? []).map { $0["type"] as? String == "text" ? $0["text"] as? String ?? "" : "[picture]" }.joined(separator: "\n")
            case "agentMessage": (item["text"] as? String).flatMap { $0.isEmpty ? nil : "## Assistant\n\n" + $0 }
            case "commandExecution": "> Ran: " + (item["command"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300)
            case "mcpToolCall": "> Used \(item["tool"] as? String ?? ""): " + "\(item["arguments"] ?? "")".prefix(300)
            default: nil
            }
        }.joined(separator: "\n\n")
    }

    static func write(_ brief: String, _ chat: String, _ projects: URL) throws -> (folder: URL, brief: URL, chat: URL) {
        let heading = brief.split(separator: "\n").first { $0.hasPrefix("# ") }?.dropFirst(2) ?? ""
        var name = String(heading.replacing(/[^A-Za-z0-9]+/, with: "-").lowercased().prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if name.isEmpty { name = "project-\(Int(Date.now.timeIntervalSince1970))" }
        var folder = projects.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: folder.path) { folder = projects.appending(path: "\(name)-\(number)"); number += 1 }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (folder.appending(path: "HANDOFF.md"), folder.appending(path: "CHAT.md"))
        try Data((brief.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8).write(to: files.0)
        try Data((chat + "\n").utf8).write(to: files.1)
        return (folder, files.0, files.1)
    }
}
