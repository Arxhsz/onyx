// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The password vault on this device, for the iPhone and the Mac. The design, its limits and the messages are in VAULT.md.
// Everything is sealed and opened here; the PC's server only keeps what it cannot read.
// No secret goes into a message, a log, an error text or a setting.
import CommonCrypto
import CryptoKit
import LocalAuthentication
import Observation
#if os(iOS)
import SafariServices
#endif
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct VaultProblem: Error { let words: String; init(_ words: String) { self.words = words } }

// MARK: seals

enum VaultSeal {
    static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { fatalError("no random numbers") }
        return Data(bytes)
    }

    static func newID() -> String { random(16).map { String(format: "%02x", $0) }.joined() }

    static func bound(_ parts: [String]) -> Data { Data((["onyx-vault/1"] + parts).joined(separator: "\n").utf8) }

    static func seal(_ text: Data, _ key: SymmetricKey, _ parts: [String]) throws -> String {
        guard let box = try AES.GCM.seal(text, using: key, authenticating: bound(parts)).combined else { throw VaultProblem("The entry could not be sealed.") }
        return box.base64EncodedString()
    }

    static func open(_ sealed: String, _ key: SymmetricKey, _ parts: [String]) -> Data? {
        guard let data = Data(base64Encoded: sealed), let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: bound(parts))
    }

    static func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

    /// A code people can write down: `groups` times four letters.
    static func newCode(_ groups: Int) -> String {
        let code = random(groups * 4).map { letters[Int($0 & 31)] }
        return stride(from: 0, to: code.count, by: 4).map { String(code[$0..<$0 + 4]) }.joined(separator: "-")
    }

    static func plain(_ typed: String) -> String {
        String(typed.uppercased().filter { !$0.isWhitespace && $0 != "-" }.map { $0 == "O" ? "0" : $0 == "I" || $0 == "L" ? "1" : $0 })
    }

    static func codeKey(_ code: String, _ salt: Data) throws -> SymmetricKey {
        var key = [UInt8](repeating: 0, count: 32)
        let word = plain(code), salt = [UInt8](salt)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), word, word.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &key, key.count)
        defer { key.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        guard status == kCCSuccess else { throw VaultProblem("The code could not be used.") }
        return SymmetricKey(data: key)
    }

    /// The vault key under a code, for the recovery sheet or a new device.
    static func seal(_ key: SymmetricKey, code: String, _ parts: [String]) throws -> (salt: String, sealed: String) {
        let salt = random(16)
        return (salt.base64EncodedString(), try seal(bytes(key), codeKey(code, salt), parts))
    }

    static func open(code: String, salt: String, sealed: String, _ parts: [String]) -> SymmetricKey? {
        guard let salt = Data(base64Encoded: salt), let wrap = try? codeKey(code, salt), let key = open(sealed, wrap, parts), key.count == 32 else { return nil }
        return SymmetricKey(data: key)
    }

    /// Scheme, host and port the way a browser writes them; nil for an address that never gets a secret.
    static func origin(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: text.contains("://") ? text : "https://" + text), let scheme = url.scheme?.lowercased(),
              var host = (url.encodedHost ?? url.host)?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        guard !host.isEmpty, host.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != UInt8(ascii: "%") }) else { return nil }
        let here = ["localhost", "127.0.0.1", "[::1]"].contains(host) || host.hasSuffix(".localhost")
        guard scheme == "https" || scheme == "http" && here else { return nil }
        let port = url.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }
}

// MARK: entries

struct VaultCard: Codable, Equatable {
    var kind = "login", name = "", sites: [String] = [], user = ""

    /// nil: damaged. `.some(nil)`: deleted.
    static func read(_ data: Data) -> VaultCard?? {
        guard let v = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if v["deleted"] as? Bool == true { return .some(nil) }
        return VaultCard(kind: v["kind"] as? String ?? "login", name: v["name"] as? String ?? "",
                         sites: (v["sites"] as? [String] ?? []).compactMap(VaultSeal.origin), user: v["user"] as? String ?? "")
    }
}

struct VaultSecret: Codable, Equatable { var secret = "", notes = "", otp = "" }

/// One entry as it is stored: sealed.
struct VaultItem: Codable, Equatable {
    var version: Int, card: String, secret: String

    init?(_ raw: [String: Any]) {
        guard let version = raw["version"] as? Int, let card = raw["card"] as? String, let secret = raw["secret"] as? String else { return nil }
        (self.version, self.card, self.secret) = (version, card, secret)
    }

    init(_ card: VaultCard?, _ secret: VaultSecret, key: SymmetricKey, vault: String, id: String, version: Int) throws {
        let plain = try card.map { try JSONEncoder().encode($0) } ?? Data(#"{"deleted":true}"#.utf8)
        self.version = version
        self.card = try VaultSeal.seal(plain, key, [vault, id, "\(version)", "card"])
        self.secret = try VaultSeal.seal(JSONEncoder().encode(secret), key, [vault, id, "\(version)", "secret"])
    }

    func openCard(_ key: SymmetricKey, _ vault: String, _ id: String) -> VaultCard?? {
        VaultSeal.open(card, key, [vault, id, "\(version)", "card"]).flatMap(VaultCard.read)
    }

    func openSecret(_ key: SymmetricKey, _ vault: String, _ id: String) -> VaultSecret? {
        VaultSeal.open(secret, key, [vault, id, "\(version)", "secret"]).flatMap { try? JSONDecoder().decode(VaultSecret.self, from: $0) }
    }

    func message(_ id: String, base: Int) -> JSON { ["id": id, "base": base, "version": version, "card": card, "secret": secret] }

    static func list(_ raw: Any?) -> [String: VaultItem] {
        var out: [String: VaultItem] = [:]
        for one in raw as? [[String: Any]] ?? [] {
            if let id = one["id"] as? String, id.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }), let item = VaultItem(one) { out[id] = item }
        }
        return out
    }
}

// MARK: letting a device in without typing a code

/// Two devices agree on a key over the PC's server (X25519). Each shows six digits made from everything both have sent. The new device has promised
/// its part before it saw the other one, so a server in between cannot try until both numbers fit: it has one guess in a million.
struct VaultPair {
    let join: String, mine = Curve25519.KeyAgreement.PrivateKey(), nonce = VaultSeal.random(32)
    var theirs: Data?, vault = "", number = "", agreed = false, letter: (salt: String, sealed: String)?

    static func promise(_ join: String, _ key: Data, _ nonce: Data) -> String {
        Data(SHA256.hash(data: VaultSeal.bound(["pair", join]) + Data("\n".utf8) + key + nonce)).base64EncodedString()
    }

    var promise: String { Self.promise(join, mine.publicKey.rawRepresentation, nonce) }

    /// `old`: the key of the device that has the vault. `new`: that of the one that wants in.
    static func number(_ join: String, _ vault: String, old: Data, new: Data, _ nonce: Data) -> String {
        let hash = SHA256.hash(data: VaultSeal.bound(["number", join, vault]) + Data("\n".utf8) + old + new + nonce)
        let value = hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(format: "%06d", Int(value))
        return digits.prefix(3) + " " + digits.suffix(3)
    }

    func key(_ salt: Data) throws -> SymmetricKey {
        let other = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs ?? Data())
        return try mine.sharedSecretFromKeyAgreement(with: other).hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: VaultSeal.bound(["pair", join, vault]), outputByteCount: 32)
    }
}

/// An account that the AI's browser on the PC is signed in to, or was. Kept there, not in the vault.
struct VaultAccount: Identifiable, Equatable { let id: String, name: String, url: String, state: String }

// MARK: import

struct VaultRow { var card: VaultCard, secret: VaultSecret }

enum VaultImport {
    /// Works on bytes: for Swift, a line end of two characters is one.
    static func table(_ data: Data) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell: [UInt8] = [], quoted = false, was = false  // `was`: this cell began with a quote
        let bytes = [UInt8](data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data)
        func endCell() { row.append(String(decoding: cell, as: UTF8.self)); cell = []; was = false }
        func endRow() { endCell(); if row != [""] { rows.append(row) }; row = [] }
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if quoted {
                if b != 34 { cell.append(b) } else if i + 1 < bytes.count, bytes[i + 1] == 34 { cell.append(34); i += 1 } else { quoted = false }
            } else if b == 34, cell.isEmpty, !was { (quoted, was) = (true, true) }
            else if b == 44 { endCell() }
            else if b == 10 || b == 13 { if b == 13, i + 1 < bytes.count, bytes[i + 1] == 10 { i += 1 }; endRow() }
            else { cell.append(b) }
            i += 1
        }
        if !cell.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    /// A CSV file, or the ZIP that Safari's export makes: one table for each Safari profile, next to other things.
    static func read(_ data: Data) throws -> (rows: [VaultRow], empty: Int) {
        guard VaultZip.fits(data) else { return try readTable(data) }
        guard let tables = try? VaultZip.tables(data) else { throw VaultProblem("This ZIP file could not be read. Export it again.") }
        let found = tables.compactMap { try? readTable($0) }
        guard !found.isEmpty else { throw VaultProblem("There are no passwords in this file. Export again and leave Passwords switched on.") }
        var rows: [VaultRow] = []
        for row in found.flatMap(\.rows) where !rows.contains(where: { $0.card.sites == row.card.sites && $0.card.user == row.card.user && $0.secret.secret == row.secret.secret }) { rows.append(row) }
        return (rows, found.reduce(0) { $0 + $1.empty })
    }

    /// Reads what Chrome, Edge, Firefox, Safari and Apple Passwords export. `empty` counts lines without a password.
    static func readTable(_ data: Data) throws -> (rows: [VaultRow], empty: Int) {
        guard String(data: data, encoding: .utf8) != nil else { throw VaultProblem("This file is not a CSV export in UTF-8.") }
        var lines = table(data)
        let heads = lines.isEmpty ? [] : lines.removeFirst().map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func place(_ names: String...) -> Int? { heads.firstIndex { names.contains($0) } }
        guard let password = place("password"), let url = place("url") else { throw VaultProblem("This is not a password export from Chrome, Edge, Firefox or Apple Passwords.") }
        let name = place("name", "title"), user = place("username"), note = place("note", "notes"), otp = place("otpauth")
        var rows: [VaultRow] = [], empty = 0
        for line in lines {
            func cell(_ n: Int?) -> String { n.flatMap { line.indices.contains($0) ? line[$0] : nil } ?? "" }
            if cell(password).isEmpty { empty += 1; continue }
            let address = cell(url), site = VaultSeal.origin(address)
            var notes = cell(note)
            if site == nil, !address.isEmpty { notes = (notes + "\nAddress: " + address).trimmingCharacters(in: .whitespacesAndNewlines) }
            let title = cell(name).trimmingCharacters(in: .whitespaces)
            let row = VaultRow(card: VaultCard(name: title.isEmpty ? site?.components(separatedBy: "://").last ?? address : title, sites: site.map { [$0] } ?? [], user: cell(user)),
                               secret: VaultSecret(secret: cell(password), notes: notes, otp: cell(otp)))
            if !rows.contains(where: { $0.card.sites == row.card.sites && $0.card.user == row.card.user && $0.secret.secret == row.secret.secret }) { rows.append(row) }
        }
        return (rows, empty)
    }
}

// MARK: the check: Face ID, Touch ID, or a stand-in for tests

protocol VaultGuard: Sendable {
    /// Seals the vault key for this device only.
    func enroll(_ key: SymmetricKey, _ parts: [String]) throws -> [String: String]
    /// Asks the person, then opens it.
    func open(_ sealed: [String: String], _ parts: [String], reason: String) throws -> SymmetricKey
}

/// The vault key is sealed (HPKE, RFC 9180) to a key inside the Secure Enclave that works only after Face ID or Touch ID.
struct EnclaveGuard: VaultGuard {
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    func enroll(_ key: SymmetricKey, _ parts: [String]) throws -> [String: String] {
        let look = LAContext()
        guard SecureEnclave.isAvailable, look.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            throw VaultProblem("Turn on Face ID or Touch ID on this device first.")
        }
        // only the faces and fingers that are enrolled now; no way around it with the device's passcode
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil),
              let mine = try? SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access) else { throw VaultProblem("The Secure Enclave made no key.") }
        var sender = try HPKE.Sender(recipientKey: mine.publicKey, ciphersuite: Self.suite, info: VaultSeal.bound(parts))
        let sealed = try sender.seal(VaultSeal.bytes(key), authenticating: VaultSeal.bound(parts))
        return ["enclave": mine.dataRepresentation.base64EncodedString(), "sender": sender.encapsulatedKey.base64EncodedString(), "sealed": sealed.base64EncodedString()]
    }

    func open(_ sealed: [String: String], _ parts: [String], reason: String) throws -> SymmetricKey {
        func part(_ name: String) -> Data { sealed[name].flatMap { Data(base64Encoded: $0) } ?? Data() }
        let context = LAContext()
        context.localizedReason = reason
        context.touchIDAuthenticationAllowableReuseDuration = 0  // unlocking the device just now does not count
        context.localizedFallbackTitle = ""
        do {
            let mine = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: part("enclave"), authenticationContext: context)
            var recipient = try HPKE.Recipient(privateKey: mine, ciphersuite: Self.suite, info: VaultSeal.bound(parts), encapsulatedKey: part("sender"))
            return SymmetricKey(data: try recipient.open(part("sealed"), authenticating: VaultSeal.bound(parts)))
        } catch {
            if !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) { throw VaultProblem("Face ID or Touch ID is off or locked on this device.") }
            throw VaultProblem("The check did not work. If you changed your face or finger, add this device again.")
        }
    }
}

// MARK: the vault as the app uses it

@MainActor @Observable
final class Vault {
    struct Draft { var id: String?, card = VaultCard(), secret = VaultSecret(), sites = "" }
    struct Fill { let ask: String, want: String, chat: String, thread: String, isCode: Bool, address: String, origin: String?, until: Date; var going = false }
    enum Fate: Equatable { case new, same, changes(String) }
    struct Plan { let file: URL?, empty: Int; var rows: [(row: VaultRow, fate: Fate)], change = false }
    enum Page: Equatable { case list, entry(String), edit, more, plan, admit(String), pair }

    /// What this device keeps: its sealed key and a sealed copy of the last good state.
    private struct Local: Codable {
        var device: String, vault: String, sealed: [String: String], eachTime = true
        var recovery: [String: String] = [:], items: [String: VaultItem] = [:]
    }

    private enum Sent {
        case items([String: VaultItem], cards: [String: VaultCard?], draft: Draft?, file: URL?)
        case whole(Local), recovery([String: String]), other(String)
    }

    var page = Page.list
    var note = ""
    var draft = Draft()
    var plan: Plan?
    private(set) var cards: [String: VaultCard]?       // the open list
    private(set) var shown: (id: String, secret: VaultSecret)?
    private(set) var odd: [String] = []                // entries that are missing, older or damaged on the server
    private(set) var clash: Draft?
    private(set) var writeDown: String?                // a recovery code that has to be written down now
    private(set) var joining: (join: String, code: String, until: Date)?
    private(set) var joins: [(id: String, name: String, promise: String)] = []
    private(set) var pair: VaultPair?                  // on the new device
    private(set) var letting: (name: String, promise: String, pair: VaultPair, until: Date)?  // on the device that lets it in
    private(set) var accounts: [VaultAccount] = []
    private(set) var window = false                    // a sign-in window is open on the PC
    private(set) var viewing: String?                  // where in the app that window is shown on this device
    @ObservationIgnored private var answering = false  // the AI asked for this sign-in and the person does it here
    private(set) var viewKey: String?                  // for its pictures; the PC gives a new one after every connection
    private(set) var devices: [(id: String, name: String, system: String)] = []
    private(set) var fill: Fill?
    private(set) var leftFile: URL?                    // an imported CSV that still exists
    private(set) var busy = false
    private(set) var asked = false
    private(set) var exists = false
    var covered = false                                // the app switcher sees a blank page
    /// This computer's id among the homes (Mac only), to know when a Full PC chat runs here.
    @ObservationIgnored var computer: String?
    /// A Full PC chat is running on this same computer.
    var risky = false { didSet { if risky { key = nil } } }

    @ObservationIgnored private var local: Local?
    @ObservationIgnored private var remote = (vault: "", rev: 0, recovery: [String: String](), items: [String: VaultItem]())
    @ObservationIgnored private var key: SymmetricKey?
    @ObservationIgnored private var until = Date.distantPast
    @ObservationIgnored private var staged: (message: JSON, sent: Sent)?
    @ObservationIgnored private var sent: [String: Sent] = [:]
    /// Shows the chat's browser with the controls in your hands. The second part is a page to open first.
    @ObservationIgnored var browse: (String?, String?) -> Void = { _, _ in }
    @ObservationIgnored private var cardOpen = false   // the list was opened only for the box in the chat
    @ObservationIgnored private var copied: (at: Date, count: Int)?
    @ObservationIgnored private var clock: Task<Void, Never>?
    private let file: URL
    private let name: String
    private let send: (JSON) -> Void
    private let check: VaultGuard

    init(folder: URL? = nil, name: String, check: VaultGuard = EnclaveGuard(), send: @escaping (JSON) -> Void) {
        let folder = folder ?? URL.applicationSupportDirectory.appending(path: "Onyx")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        (file, self.name, self.check, self.send) = (folder.appending(path: "vault.json"), name, check, send)
        if let data = try? Data(contentsOf: file) {
            local = try? JSONDecoder().decode(Local.self, from: data)
            if local == nil { note = "The vault file of this device is damaged. Use the recovery code or another device." }
        }
        watch()
    }

    var member: Bool { local != nil }
    var strange: Bool { asked && local != nil && remote.vault != local?.vault }
    var thisDevice: String { local?.device ?? "" }
    var chosenEachTime: Bool { local?.eachTime ?? true }
    private var eachTime: Bool { risky || chosenEachTime }
    /// Something secret is, or could be, on the screen.
    var sensitive: Bool { cards != nil || joining != nil || writeDown != nil }

    func setEachTime(_ on: Bool) {
        local?.eachTime = on
        save()
        lock()
    }

    private func save() {
        guard let local, let data = try? JSONEncoder().encode(local) else { return }
        do {
            #if os(macOS)
            try data.write(to: file, options: .atomic)
            #else
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #endif
            var place = file, values = URLResourceValues()
            values.isExcludedFromBackup = true  // the sealed key works only on this device
            try? place.setResourceValues(values)
        } catch { note = "The vault could not be saved on this device." }
    }

    // MARK: locking

    func lock() {
        key = nil
        (cards, shown, plan, clash, draft, page) = (nil, nil, nil, nil, Draft(), .list)
    }

    /// When the person signs out or the app ends.
    func close() {
        lock()
        clearClipboard()
        answer("declined")
    }

    private func watch() {
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ work: @escaping @MainActor (Vault) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if let self { work(self) } } }
        }
        #if os(macOS)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            on(NSWorkspace.shared.notificationCenter, name) { $0.lock() }
        }
        on(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { $0.lock() }
        on(.default, NSApplication.willTerminateNotification) { $0.close() }
        #else
        // Face ID itself puts the app out of front until its check mark is gone. That is no reason to hide the page.
        on(.default, UIApplication.willResignActiveNotification) { if !$0.busy { $0.covered = true } }
        on(.default, UIApplication.didBecomeActiveNotification) { $0.covered = false }
        on(.default, UIApplication.didEnterBackgroundNotification) { $0.covered = true; $0.lock() }
        on(.default, UIApplication.protectedDataWillBecomeUnavailableNotification) { $0.lock() }
        on(.default, UIApplication.userDidTakeScreenshotNotification) { if $0.shown != nil { $0.shown = nil; $0.note = "You took a screenshot. Delete it if a password is on it." } }
        #endif
    }

    /// Runs only while something is open or copied.
    private func tick() {
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while let self, self.pass() { try? await Task.sleep(for: .seconds(1)) }
            self?.clock = nil
        }
    }

    private func pass() -> Bool {
        let now = Date()
        if cards != nil, until < now || until > now + 301 { lock() }  // also when somebody turned the clock back
        if let copied, copied.at + 30 < now { clearClipboard() }
        if !busy, let fill, fill.until < now { answer("declined") }
        if let joining, joining.until < now { stopJoining(); note = "That took too long. Start again." }
        if let letting, letting.until < now { stopLetting() }
        return cards != nil || copied != nil || fill != nil || joining != nil || letting != nil
    }

    // MARK: the key

    /// Does something that needs the key, after a check unless the vault is open for 5 minutes.
    func withKey(_ reason: String, _ work: @escaping @MainActor (SymmetricKey, String) throws -> Void) {
        guard !busy, let local else { return }
        note = ""
        if !eachTime, let key, until > Date() { return perform(key, local.vault, work) }
        busy = true
        let check = check, sealed = local.sealed, parts = [local.vault, "device"]
        Task {
            let result = await Task.detached { Result { try check.open(sealed, parts, reason: reason) } }.value
            busy = false
            switch result {
            case .success(let key): perform(key, local.vault, work)
            case .failure(let e): note = Self.words(e); if fill != nil, cards != nil { answer("declined") }
            }
        }
    }

    private func perform(_ key: SymmetricKey, _ vault: String, _ work: @MainActor (SymmetricKey, String) throws -> Void) {
        refresh(key)
        until = Date() + 300
        self.key = eachTime ? nil : key
        tick()
        do { try work(key, vault) } catch { note = Self.words(error) }
    }

    private static func words(_ e: Error) -> String { (e as? VaultProblem)?.words ?? "That did not work." }

    /// The server's entry, or this device's copy while the server has none of this vault.
    private func item(_ id: String) -> VaultItem? { remote.vault == local?.vault ? remote.items[id] : local?.items[id] }

    private func secret(_ id: String, _ key: SymmetricKey, _ vault: String) throws -> VaultSecret {
        guard let out = item(id)?.openSecret(key, vault, id) else { throw VaultProblem("This entry could not be opened.") }
        return out
    }

    /// Checks the seals of everything the server has, and keeps what is good as this device's own copy.
    private func refresh(_ key: SymmetricKey) {
        guard var mine = local else { return }
        var list: [String: VaultCard] = [:]
        guard remote.vault == mine.vault else {  // offline, or another vault on the server: the own copy still works
            for (id, item) in mine.items { if case .some(.some(let card)) = item.openCard(key, mine.vault, id) { list[id] = card } }
            cards = list
            return
        }
        var strange: [String] = [], changed = false
        for (id, item) in remote.items {
            let known = mine.items[id]
            guard known.map({ $0.version <= item.version }) ?? true, let card = item.openCard(key, mine.vault, id),
                  known == item || item.openSecret(key, mine.vault, id) != nil else { strange.append(id); continue }
            if known != item { mine.items[id] = item; changed = true }
            if let card { list[id] = card }
        }
        strange += mine.items.keys.filter { remote.items[$0] == nil }
        if changed { local = mine; save() }
        (cards, odd) = (list, strange)
    }

    func unlock() { withKey("open your passwords") { _, _ in } }

    func show(_ id: String) { withKey("show this password") { [self] key, vault in shown = (id, try secret(id, key, vault)) } }

    func hide() { shown = nil }

    func copy(_ id: String) {
        withKey("copy this password") { [self] key, vault in
            let secret = try secret(id, key, vault).secret
            #if os(macOS)
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(secret, forType: .string)
            board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))  // clipboard managers leave it out
            copied = (Date(), board.changeCount)
            #else
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: secret]], options: [.localOnly: true, .expirationDate: Date() + 30])
            copied = (Date(), UIPasteboard.general.changeCount)
            #endif
            note = "Copied. The clipboard is cleared in 30 seconds."
            tick()
        }
    }

    private func clearClipboard() {
        guard let copied else { return }
        self.copied = nil
        #if os(macOS)
        if NSPasteboard.general.changeCount == copied.count { NSPasteboard.general.clearContents() }
        #else
        if UIPasteboard.general.changeCount == copied.count { UIPasteboard.general.items = [] }
        #endif
    }

    // MARK: changing

    func startNew() { draft = Draft(); page = .edit }

    func edit(_ id: String) {
        withKey("change this entry") { [self] key, vault in
            guard let card = cards?[id] else { return }
            draft = Draft(id: id, card: card, secret: try secret(id, key, vault), sites: card.sites.joined(separator: "\n"))
            page = .edit
        }
    }

    func saveDraft() {
        let lines = draft.sites.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let sites = lines.compactMap(VaultSeal.origin)
        guard sites.count == lines.count else { note = "An address is not right. Use addresses that begin with https://"; return }
        draft.card.sites = sites
        store(draft)
    }

    private func store(_ draft: Draft) {
        withKey("save this entry") { [self] key, vault in try put([(draft.id ?? VaultSeal.newID(), draft.card, draft.secret)], key, vault, draft: draft) }
    }

    func delete(_ id: String) { withKey("delete this entry") { [self] key, vault in try put([(id, nil, VaultSecret())], key, vault) } }

    func settle(mine: Bool) {
        guard let clash else { return }
        self.clash = nil
        if mine { store(clash) } else { draft = Draft(); page = .list }
    }

    private func put(_ entries: [(String, VaultCard?, VaultSecret)], _ key: SymmetricKey, _ vault: String, draft: Draft? = nil, file: URL? = nil) throws {
        guard !entries.isEmpty else { throw VaultProblem("Nothing to save.") }
        var items: [String: VaultItem] = [:], names: [String: VaultCard?] = [:]
        for (id, card, secret) in entries {
            items[id] = try VaultItem(card, secret, key: key, vault: vault, id: id, version: max(remote.items[id]?.version ?? 0, local?.items[id]?.version ?? 0) + 1)
            names.updateValue(card, forKey: id)
        }
        post(["op": "vaultPut", "vault": vault, "items": items.map { $1.message($0, base: remote.items[$0]?.version ?? 0) }], .items(items, cards: names, draft: draft, file: file))
        note = "Saving…"
    }

    private func post(_ message: JSON, _ what: Sent) {
        let req = VaultSeal.newID()
        sent[req] = what
        send(message.merging(["req": req]) { $1 })
        Task {
            try? await Task.sleep(for: .seconds(12))
            if sent.removeValue(forKey: req) != nil { note = "Your PC did not answer, so nothing was saved yet. Try again when Onyx is connected." }
        }
    }

    /// Puts this device's good copies back over missing, older or damaged entries.
    func restore() {
        withKey("put your copies back") { [self] key, vault in
            var entries: [(String, VaultCard?, VaultSecret)] = []
            for id in odd { if let good = local?.items[id], let card = good.openCard(key, vault, id), let secret = good.openSecret(key, vault, id) { entries.append((id, card, secret)) } }
            guard !entries.isEmpty else { throw VaultProblem("This device has no good copy. Try it on another device.") }
            try put(entries, key, vault)
        }
    }

    /// The server has no vault, but this device has a copy: sent back as it is, still sealed.
    func putBack() {
        guard let local else { return }
        post(["op": "vaultCreate", "vault": local.vault, "recovery": local.recovery, "device": me(local.device), "items": local.items.map { $1.message($0, base: 0) }],
             .other("The vault is back on the PC's server."))
    }

    // MARK: import

    func read(_ url: URL) {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        do {
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < (url.pathExtension.lowercased() == "zip" ? 200 : 20) << 20 else { throw VaultProblem("This file is too large for a password export.") }
            offer(try VaultImport.read(Data(contentsOf: url)), url)
        } catch { note = (error as? VaultProblem)?.words ?? "The file could not be read." }
    }

    func offer(_ found: (rows: [VaultRow], empty: Int), _ url: URL?) {
        withKey("compare the file with your passwords") { [self] key, vault in
            let rows = found.rows.map { row -> (row: VaultRow, fate: Fate) in
                var fate = Fate.new
                for (id, card) in cards ?? [:] where card.user == row.card.user && (row.card.sites.isEmpty ? card.name == row.card.name : card.sites.contains { row.card.sites.contains($0) }) {
                    if (try? secret(id, key, vault))?.secret == row.secret.secret { return (row, .same) }
                    fate = .changes(id)
                }
                return (row, fate)
            }
            plan = Plan(file: url, empty: found.empty, rows: rows)
            page = .plan
        }
    }

    func importPlan() {
        withKey("import these passwords") { [self] key, vault in
            guard let plan else { return }
            var entries: [(String, VaultCard?, VaultSecret)] = []
            for (row, fate) in plan.rows {
                switch fate {
                case .new: entries.append((VaultSeal.newID(), row.card, row.secret))
                case .changes(let id) where plan.change:
                    var old = try secret(id, key, vault)  // notes and codes that are there already stay
                    old.secret = row.secret.secret
                    if let card = cards?[id] { entries.append((id, card, old)) }
                default: break
                }
            }
            try put(entries, key, vault, file: plan.file)  // the list stays until the PC has really saved it
        }
    }

    func leftover(delete: Bool) {
        guard let url = leftFile else { return }
        leftFile = nil
        guard delete else { return }
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        do { try FileManager.default.removeItem(at: url); note = "The file is deleted." } catch { note = "The file could not be deleted. Delete it yourself." }
    }

    // MARK: setting up

    private func me(_ id: String) -> JSON {
        #if os(macOS)
        ["id": id, "name": name, "system": "mac"]
        #else
        ["id": id, "name": name, "system": "ios"]
        #endif
    }

    /// Seals a key for this device and opens it once, so that a check that does not work is noticed now.
    private func enroll(_ reason: String, _ find: @escaping @Sendable () throws -> (SymmetricKey, String), _ done: @escaping @MainActor (Local, SymmetricKey) throws -> Void) {
        guard !busy else { return }
        (busy, note) = (true, "")
        let check = check, device = local?.device ?? VaultSeal.newID()
        Task {
            let result = await Task.detached { Result { () -> ([String: String], SymmetricKey, String) in
                let (key, vault) = try find()
                let sealed = try check.enroll(key, [vault, "device"])
                guard try VaultSeal.bytes(check.open(sealed, [vault, "device"], reason: reason)) == VaultSeal.bytes(key) else { throw VaultProblem("The check did not work.") }
                return (sealed, key, vault)
            } }.value
            busy = false
            do {
                let (sealed, key, vault) = try result.get()
                try done(Local(device: device, vault: vault, sealed: sealed), key)
            } catch { note = Self.words(error) }
        }
    }

    /// A new vault or key is sent only after the person has written down its recovery code.
    private func stage(_ message: JSON, _ what: Sent, _ code: String) { (staged, writeDown) = ((message, what), code) }

    func written(_ yes: Bool) {
        if yes, let staged { post(staged.message, staged.sent) }
        (staged, writeDown) = (nil, nil)
    }

    func create() {
        enroll("create your vault") { (SymmetricKey(size: .bits256), VaultSeal.newID()) } _: { [self] mine, key in
            var mine = mine
            let code = VaultSeal.newCode(7), box = try VaultSeal.seal(key, code: code, [mine.vault, "recovery"])
            mine.recovery = ["salt": box.salt, "sealed": box.sealed]
            stage(["op": "vaultCreate", "vault": mine.vault, "recovery": mine.recovery, "device": me(mine.device), "items": [JSON]()], .whole(mine), code)
        }
    }

    func recover(_ code: String) {
        let vault = remote.vault, box = remote.recovery
        enroll("add this device") {
            guard let key = VaultSeal.open(code: code, salt: box["salt"] ?? "", sealed: box["sealed"] ?? "", [vault, "recovery"]) else { throw VaultProblem("This recovery code is not right.") }
            return (key, vault)
        } _: { [self] mine, _ in joined(mine, nil) }
    }

    func join() {
        let new = (join: VaultSeal.newID(), code: VaultSeal.newCode(4), until: Date() + 600)
        let hands = VaultPair(join: new.join)
        (joining, pair) = (new, hands)
        send(["op": "vaultJoin"].merging(me(thisDevice)) { $1 }.merging(["join": new.join, "promise": hands.promise]) { $1 })
        tick()
    }

    func stopJoining() { (joining, pair) = (nil, nil) }

    /// The new device: the other one has answered, so both know each other's key now.
    private func paired(_ m: JSON) {
        guard var hands = pair, hands.theirs == nil, m["join"] as? String == hands.join, let vault = m["vault"] as? String,
              let key = (m["key"] as? String).flatMap({ Data(base64Encoded: $0) }), key.count == 32 else { return }
        (hands.theirs, hands.vault) = (key, vault)
        hands.number = VaultPair.number(hands.join, vault, old: key, new: hands.mine.publicKey.rawRepresentation, hands.nonce)
        pair = hands
        send(["op": "vaultPairOpen", "join": hands.join, "key": hands.mine.publicKey.rawRepresentation.base64EncodedString(), "nonce": hands.nonce.base64EncodedString()])
    }

    /// The person says that both numbers are the same. Only then this device takes the key it is sent.
    func numbersMatch() { pair?.agreed = true; finishPair() }

    private func finishPair() {
        guard let hands = pair, hands.agreed, let letter = hands.letter else { return }
        enroll("add this device") {
            guard let salt = Data(base64Encoded: letter.salt), let plain = VaultSeal.open(letter.sealed, try hands.key(salt), [hands.vault, "pair", hands.join]), plain.count == 32 else {
                throw VaultProblem("The two devices did not agree. Start again.")
            }
            return (SymmetricKey(data: plain), hands.vault)
        } _: { [self] mine, _ in joined(mine, hands.join) }
    }

    /// The device that has the vault: starts letting the new one in.
    func letIn(_ join: String) {
        guard let found = joins.first(where: { $0.id == join }), let vault = local?.vault else { return }
        guard !found.promise.isEmpty else { page = .admit(join); return }  // an older Onyx there
        var hands = VaultPair(join: join)
        hands.vault = vault
        letting = (found.name, found.promise, hands, Date() + 600)
        page = .pair
        send(["op": "vaultPair", "vault": vault, "join": join, "key": hands.mine.publicKey.rawRepresentation.base64EncodedString()])
        tick()
    }

    private func opened(_ m: JSON) {
        guard var now = letting, now.pair.theirs == nil, m["join"] as? String == now.pair.join, let key = (m["key"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let nonce = (m["nonce"] as? String).flatMap({ Data(base64Encoded: $0) }), key.count == 32, nonce.count == 32 else { return }
        guard VaultPair.promise(now.pair.join, key, nonce) == now.promise else { stopLetting(); note = "Something between the two devices changed the messages. It was not added."; return }
        now.pair.theirs = key
        now.pair.number = VaultPair.number(now.pair.join, now.pair.vault, old: now.pair.mine.publicKey.rawRepresentation, new: key, nonce)
        letting = now
    }

    func stopLetting() {
        if let letting { joins.removeAll { $0.id == letting.pair.join } }
        letting = nil
        if page == .pair { page = .list }
    }

    /// The same number is on both screens: the vault key goes over, sealed for that device alone.
    func confirmLetting() {
        withKey("let the other device in") { [self] key, vault in
            guard let hands = letting?.pair, hands.theirs != nil, vault == hands.vault else { return }
            let salt = VaultSeal.random(16), sealed = try VaultSeal.seal(VaultSeal.bytes(key), hands.key(salt), [vault, "pair", hands.join])
            stopLetting()
            post(["op": "vaultAdmit", "vault": vault, "join": hands.join, "salt": salt.base64EncodedString(), "sealed": sealed], .other("Done. Press \"The number is the same\" on the other device too."))
        }
    }

    private func admitted(_ m: JSON) {
        guard let joining, m["join"] as? String == joining.join, let vault = m["vault"] as? String, let salt = m["salt"] as? String, let sealed = m["sealed"] as? String else { return }
        if pair?.theirs != nil {  // a wrong letter changes nothing: the right one can still come
            guard let hands = pair, let bytes = Data(base64Encoded: salt), let key = try? hands.key(bytes), VaultSeal.open(sealed, key, [hands.vault, "pair", hands.join]) != nil else { return }
            pair?.letter = (salt, sealed)
            return finishPair()
        }
        let (join, code) = (joining.join, joining.code)
        enroll("add this device") {
            guard let key = VaultSeal.open(code: code, salt: salt, sealed: sealed, [vault, "join", join]) else { throw VaultProblem("The code was typed wrongly on the other device. Type it there again.") }
            return (key, vault)
        } _: { [self] mine, _ in joined(mine, join) }
    }

    private func joined(_ mine: Local, _ join: String?) {
        if let local, local.vault != mine.vault {
            let old = file.deletingLastPathComponent().appending(path: "vault.old.json")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.copyItem(at: file, to: old)
        }
        (joining, pair, local, note) = (nil, nil, mine, "This device is now part of the vault. Your passwords are here too.")
        local?.recovery = remote.recovery
        save()
        var message: JSON = ["op": "vaultJoined", "vault": mine.vault, "device": me(mine.device)]
        if let join { message["join"] = join }
        post(message, .other(""))
    }

    func admit(_ join: String, code: String) {
        withKey("add the other device") { [self] key, vault in
            let box = try VaultSeal.seal(key, code: code, [vault, "join", join])
            joins.removeAll { $0.id == join }
            page = .more
            post(["op": "vaultAdmit", "vault": vault, "join": join, "salt": box.salt, "sealed": box.sealed], .other("Sent. The other device finishes by itself if the code was right."))
        }
    }

    func ignore(_ join: String) { joins.removeAll { $0.id == join } }

    // MARK: accounts the AI's browser is signed in to

    #if os(macOS)
    static let here = "Sign in on this Mac", hereIcon = "laptopcomputer"
    #else
    static let here = "Sign in on this " + ThisDevice.name, hereIcon = ThisDevice.isPad ? "ipad" : "iphone"
    #endif

    func askAccounts() { send(["op": "signins"]) }
    func signIn(_ id: String) { note = "Finish signing in in the window on your PC, then close it."; send(["op": "signin", "id": id]) }
    func signIn(at url: String) { note = "Finish signing in in the window on your PC, then close it."; send(["op": "signin", "url": url]) }

    /// The same window, shown and used on this device. `place` is the page of the app that shows it.
    func signInHere(_ id: String? = nil, at url: String? = nil, place: String) {
        (viewing, viewKey, note) = (place, nil, "")
        var ask: JSON = ["op": "signin", "here": true]
        if let id { ask["id"] = id }
        if let url { ask["url"] = url }
        #if os(macOS)
        (ask["width"], ask["height"]) = (900, 800)
        #endif
        send(ask)
    }
    func input(_ kind: String, _ more: JSON) {
        guard viewKey != nil else { return }
        send((["op": "signinInput", "kind": kind] as JSON).merging(more) { $1 })
    }
    /// The page went off the screen without "Done". The window stays open on the PC and can be shown again; without anybody it closes by itself.
    func leftSigningIn(_ place: String) { if viewing == place { (viewing, viewKey) = (nil, nil) } }

    func doneSigningIn() {
        if viewKey != nil { send(["op": "signinDone"]) }
        (viewing, viewKey) = (nil, nil)
    }

    func signOut(_ id: String) { send(["op": "signout", "id": id]) }

    func forget(_ device: String) { post(["op": "vaultForget", "vault": remote.vault, "device": device], .other("Removed from the list. If that device was lost, change the key as well.")) }

    func newRecovery() {
        withKey("make a new recovery code") { [self] key, vault in
            let code = VaultSeal.newCode(7), box = try VaultSeal.seal(key, code: code, [vault, "recovery"]), both = ["salt": box.salt, "sealed": box.sealed]
            stage(["op": "vaultRecovery", "vault": vault, "rev": remote.rev, "recovery": both], .recovery(both), code)
        }
    }

    /// Everything again under a new vault key.
    func rotate() {
        withKey("change the key of your vault") { [self] key, vault in
            guard remote.vault == vault else { throw VaultProblem("This needs a connection to your PC.") }
            guard odd.isEmpty else { throw VaultProblem("Restore the damaged entries first.") }
            let new = SymmetricKey(size: .bits256), id = VaultSeal.newID(), code = VaultSeal.newCode(7), rev = remote.rev, each = chosenEachTime
            var items: [String: VaultItem] = [:]
            for (entry, card) in cards ?? [:] { items[entry] = try VaultItem(card, secret(entry, key, vault), key: new, vault: id, id: entry, version: 1) }
            let box = try VaultSeal.seal(new, code: code, [id, "recovery"]), ready = items
            enroll("use the new key") { (new, id) } _: { [self] mine, _ in
                var mine = mine
                (mine.items, mine.recovery, mine.eachTime) = (ready, ["salt": box.salt, "sealed": box.sealed], each)
                stage(["op": "vaultReplace", "old": vault, "rev": rev, "vault": id, "recovery": mine.recovery, "device": me(mine.device),
                       "items": ready.map { $1.message($0, base: 0) }], .whole(mine), code)
            }
        }
    }

    // MARK: messages from the server

    /// After every connection.
    func connected() {
        sent = [:]
        askNews()
        if viewing != nil, viewKey != nil { viewKey = nil; send(["op": "signin", "here": true]) }  // goes on where it was
    }

    private func askNews() { send(["op": "vault", "vault": remote.vault, "since": remote.rev]) }

    func receive(_ data: Data) {
        guard let m = try? JSONSerialization.jsonObject(with: data) as? JSON else { return }
        let words = m["message"] as? String ?? "", what = (m["req"] as? String).flatMap { sent.removeValue(forKey: $0) }
        switch m["type"] as? String {
        case "vault": news(m)
        case "signins":
            accounts = (m["accounts"] as? [JSON] ?? []).compactMap { one in
                guard let id = one["id"] as? String, let name = one["name"] as? String else { return nil }
                return VaultAccount(id: id, name: name, url: one["url"] as? String ?? "", state: one["state"] as? String ?? "out")
            }
            window = m["window"] as? Bool == true
            if !window, viewKey != nil { (viewing, viewKey) = (nil, nil) }
        case "signinView":
            if m["open"] as? Bool == true { if viewing == nil, answering { viewing = sharedStore.panel == .vault ? "vault" : "chat" }; answering = false; viewKey = viewing == nil ? nil : m["key"] as? String } else {
                viewKey = nil
                if let why = m["why"] as? String, viewing != nil { note = why } else { viewing = nil }  // the reason stays on the screen until it is closed
            }
        case "vaultPair": paired(m)
        case "vaultPairOpen": opened(m)
        case "vaultChanged": askNews()
        case "vaultSaved": if let what { saved(what, m["rev"] as? Int ?? 0) }
        case "vaultConflict":
            remote.items.merge(VaultItem.list(m["items"])) { $1 }
            if case .items(_, _, let draft?, _) = what { clash = draft; note = "" } else if what != nil { note = "Another device changed this just now. Try again." }
            askNews()
        case "vaultFailed": note = words
        case "vaultJoinAsk":
            guard let id = m["join"] as? String else { return }
            joins = joins.filter { $0.id != id }.suffix(4) + [(id, String((m["name"] as? String ?? "Device").prefix(80)), m["promise"] as? String ?? "")]
        case "vaultAdmitted": admitted(m)
        case "vaultAsk": wanted(m)
        case "vaultAskGone":
            guard let fill, fill.ask == m["ask"] as? String else { return }
            endFill()
            let result = m["result"] as? String
            note = result == "done" ? "Filled in." : result == "failed" && fill.going ? "It was not filled in. The page may have changed." : ""
        case "vaultRisk": risky = computer.map { (m["computers"] as? [String] ?? []).contains($0) } ?? false
        default: break
        }
    }

    private func news(_ m: JSON) {
        let items = VaultItem.list(m["items"])
        if m["since"] as? Int ?? 0 == 0 { remote.items = items } else { remote.items.merge(items) { $1 } }
        (asked, exists) = (true, m["exists"] as? Bool == true)
        (remote.vault, remote.rev, remote.recovery) = (m["vault"] as? String ?? "", m["rev"] as? Int ?? 0, m["recovery"] as? [String: String] ?? [:])
        devices = (m["devices"] as? [JSON] ?? []).map { ($0["id"] as? String ?? "", $0["name"] as? String ?? "", $0["system"] as? String ?? "") }
        if let mine = local, mine.vault == remote.vault, mine.recovery != remote.recovery {
            if !mine.recovery.isEmpty { note = "The recovery code was changed on another device. If that was not you, make a new one." }
            local?.recovery = remote.recovery
            save()
        }
        if cards != nil, !eachTime, let key { refresh(key) }  // new names show at once while the vault is open
    }

    private func saved(_ what: Sent, _ rev: Int) {
        switch what {
        case let .items(items, names, draft, file):
            if rev == remote.rev + 1 { remote.rev = rev } else { askNews() }  // a gap: another device was in between
            remote.items.merge(items) { $1 }
            local?.items.merge(items) { $1 }
            save()
            odd.removeAll { items[$0] != nil }
            if draft != nil { self.draft = Draft() }
            if cards != nil { for (id, card) in names { cards?[id] = card } }
            (shown, page, plan, note, leftFile) = (nil, .list, nil, items.count == 1 ? "Saved." : "Saved \(items.count) entries. All your devices with this vault have them now.", file ?? leftFile)
        case .whole(let mine):
            local = mine
            save()
            remote = (mine.vault, rev, mine.recovery, mine.items)
            exists = true
            lock()
            note = "The vault is ready."
            askNews()
        case .recovery(let box):
            local?.recovery = box
            save()
            (remote.recovery, remote.rev) = (box, rev)
            note = "The new recovery code is valid. The old one no longer works."
        case .other(let words):
            if !words.isEmpty { note = words }
            askNews()
        }
    }

    // MARK: filling in

    private func wanted(_ m: JSON) {
        guard let ask = m["ask"] as? String else { return }
        // commands are run only by the PC's own app; when this device cannot answer, another one may
        guard let kind = m["kind"] as? String, kind == "page" || kind == "code", fill == nil else { return }
        let address = m["address"] as? String ?? ""
        fill = Fill(ask: ask, want: m["want"] as? String ?? "", chat: m["chat"] as? String ?? "", thread: m["threadId"] as? String ?? "", isCode: kind == "code",
                    address: address, origin: VaultSeal.origin(address), until: Date() + 290)
        note = ""
        tick()
    }

    private func endFill() {
        fill = nil
        if cardOpen { cardOpen = false; lock() }
    }

    /// Opens the list for the box in the chat, and closes it again with it.
    func openForCard() {
        withKey("choose a password") { [self] _, _ in cardOpen = page == .list }
    }

    /// Typed just now. The same way as a saved one: once, for this page only.
    func use(user: String, secret: String, keep: Bool) {
        guard let fill, !fill.isCode, !fill.going, let place = fill.origin, !secret.isEmpty else { return }
        send(["op": "vaultFill", "ask": fill.ask, "origin": place, "user": user, "secret": secret])
        self.fill?.going = true
        guard keep, member else { return }
        withKey("save this password") { [self] key, vault in
            let old = (cards ?? [:]).first { $1.sites.contains(place) && $1.user == user }, name = place.components(separatedBy: "://").last ?? place
            var kept = try old.map { try self.secret($0.key, key, vault) } ?? VaultSecret()
            kept.secret = secret
            cardOpen = page == .list
            defer { if self.fill == nil { endFill() } }
            try put([(old?.key ?? VaultSeal.newID(), old?.value ?? VaultCard(name: name, sites: [place], user: user), kept)], key, vault)
        }
    }

    func use(code: String) {
        guard let fill, fill.isCode, !fill.going else { return }
        send(["op": "vaultCode", "ask": fill.ask, "code": code])
        self.fill?.going = true
        Task { try? await Task.sleep(for: .seconds(6)); if self.fill?.ask == fill.ask { self.fill?.going = false } }  // refused: type it again
    }

    /// The person signs in on the page itself, or in an ordinary window on the PC.
    func myself(onPC: Bool, here: Bool = false) {
        guard let fill, !fill.isCode else { return }
        #if os(iOS)
        if here { sharedStore.browsing = false }  // the window comes over the chat as soon as the PC has opened it
        #endif
        answering = here
        answer(here ? "here" : onPC ? "window" : "self")
        if here { return }
        if !onPC { browse(fill.thread, nil) }
    }

    /// Entries saved for exactly the address of the page.
    var fitting: [(id: String, card: VaultCard)] {
        guard let place = fill?.origin else { return [] }
        return (cards ?? [:]).filter { $1.sites.contains(place) }.map { ($0, $1) }.sorted { $0.card.name < $1.card.name }
    }

    func use(_ id: String) {
        withKey("fill in this password") { [self] key, vault in
            guard let fill, let place = fill.origin, let card = cards?[id], card.sites.contains(place) else { return answer("failed") }
            // the PC's server puts it into the page, if that still has exactly this address
            send(["op": "vaultFill", "ask": fill.ask, "origin": place, "user": card.user, "secret": try secret(id, key, vault).secret])
            self.fill?.going = true
        }
    }

    /// Only these words go back, never a reason that could carry something secret.
    func answer(_ result: String) {
        guard let fill else { return }
        endFill()
        send(["op": "vaultFilled", "ask": fill.ask, "result": result])
    }
}

// MARK: the screen

struct VaultView: View {
    @Bindable var vault: Vault
    @State private var search = ""
    @State private var typed = ""
    @State private var sure = false
    @State private var picking = false
    @State private var asking: Question?
    @State private var tried = false
    @State private var tab = 0
    @State private var site = ""
    @State private var quiet = false      // has already asked the other devices once
    @Environment(\.scenePhase) private var phase
    @Environment(\.theme) private var theme
    #if !os(macOS)
    @Environment(\.isSceneCaptured) private var captured
    #endif

    private enum Question: Identifiable { case delete(String), rotate; var id: String { if case .delete(let id) = self { id } else { "rotate" } } }

    private var hidden: Bool {
        #if os(macOS)
        false
        #else
        vault.covered || captured
        #endif
    }

    var body: some View {
        Form {
            if vault.risky { Section { Label("A Full PC chat is running on this computer. Its commands could read what you show, copy or fill in here. Wait until it is done, or use your phone.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
            if !vault.note.isEmpty { Section { Text(vault.note).foregroundStyle(.secondary) } }
            content.disabled(vault.busy)
        }
        .formStyle(.grouped)
        .signInWindow("vault")  // on the page: on a section every row of it would open the window, and the first to go closes it again
        .overlay {
            if hidden {
                ZStack { Rectangle().fill(.background); Label("Hidden", systemImage: "lock.fill").foregroundStyle(.secondary) }.ignoresSafeArea()
            }
        }
        #if os(macOS)
        .background(WindowShield(on: vault.sensitive))
        #endif
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, .zip, .plainText]) { if case .success(let url) = $0 { vault.read(url) } }
        .alert(item: $asking) { question in
            switch question {
            case .delete(let id):
                Alert(title: Text("Delete this entry?"), message: Text("It disappears from all your devices and cannot be brought back."), primaryButton: .destructive(Text("Delete")) { vault.delete(id) }, secondaryButton: .cancel())
            case .rotate:
                Alert(title: Text("Change the key?"), message: Text("For a lost device. All other devices have to be added again, and you get a new recovery code."), primaryButton: .destructive(Text("Change")) { vault.rotate() }, secondaryButton: .cancel())
            }
        }
        .onDisappear { vault.lock(); tried = false }
        .onChange(of: phase) { _, now in if now == .background { tried = false } }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG && !os(macOS)
        if let door = ProcessInfo.processInfo.environment["ONYX_DOOR"] { if door == "bring" { bring } else { knock } } else { pages }
        #else
        pages
        #endif
    }

    private var knock: some View {
        door.task(id: phase) {  // asks by itself, once each time the page is opened
            guard phase == .active, !tried else { return }
            tried = true
            try? await Task.sleep(for: .milliseconds(120))
            if vault.cards == nil, !Task.isCancelled { vault.unlock() }
        }
    }

    @ViewBuilder private var pages: some View {
        if let file = vault.leftFile {
            Section {
                Button("Delete the file for good", role: .destructive) { vault.leftover(delete: true) }
                Button("Keep it") { vault.leftover(delete: false) }
            } header: { Text(file.lastPathComponent) } footer: { Text("It still holds every password in plain text. If it is in iCloud Drive, empty \"Recently Deleted\" there as well.") }
        } else if let code = vault.writeDown {
            Section {
                Shielded { Text(code).font(.title3.monospaced()).frame(maxWidth: .infinity) }.frame(minHeight: 70)
                Toggle("I have written it down", isOn: $sure)
                Button("Continue") { vault.written(true); sure = false }.disabled(!sure)
                Button("Cancel", role: .cancel) { vault.written(false); sure = false }
            } header: { Text("Your recovery code") } footer: { Text("Write it on paper and keep it away from your devices. It is the only way in if you lose all of them, and it is not shown again.") }
        } else if vault.fill != nil { Section { VaultCardBox(vault: vault) } }
        else if vault.joining != nil { waiting }
        else if tab == 1 { chooser; accounts }
        else if !vault.member { chooser; welcome }
        else if vault.clash != nil {
            Section {
                Button("Keep mine") { vault.settle(mine: true) }
                Button("Keep theirs") { vault.settle(mine: false) }
            } footer: { Text("This entry was changed on another device while you edited it.") }
        } else {
            if vault.page != .edit, vault.page != .pair { chooser }
            if vault.strange { strange }
            if vault.page == .pair, vault.letting != nil { letting }
            else if vault.page != .edit, let join = vault.joins.first {
                Section {
                    Button("Let it in") { vault.letIn(join.id) }.fontWeight(.semibold)
                    Button("Not mine", role: .destructive) { vault.ignore(join.id) }
                } header: { Text("\"\(join.name)\" wants your passwords") } footer: { Text("Only if you have just opened Passwords on that device.") }
            }
            if vault.page == .pair { EmptyView() } else if vault.cards == nil, vault.page != .edit {
                knock
            } else {
                switch vault.page {
                case .list: list
                case .entry(let id): entry(id)
                case .edit: edit
                case .more: more
                case .plan: plan
                case .admit(let join):
                    Section {
                        TextField("Code", text: $typed).font(.body.monospaced()).autocorrectionDisabled()
                        Button("Add it") { vault.admit(join, code: typed); typed = "" }.disabled(VaultSeal.plain(typed).count != 16)
                        Button("Back") { typed = ""; vault.page = .more }
                    } header: { Text("Type the code that the new device shows") }
                case .pair: EmptyView()
                }
            }
        }
    }

    private static let eye = { let context = LAContext(); _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil); return context.biometryType }()

    private var door: some View {
        Section {
            Button { vault.unlock() } label: {
                VStack(spacing: 16) {
                    Image(systemName: Self.eye == .faceID ? "faceid" : Self.eye == .touchID ? "touchid" : "lock.fill").font(.system(size: 42, weight: .regular))
                        .foregroundStyle(.black).frame(width: 104, height: 104).background(theme.accent, in: .rect(cornerRadius: 28, style: .continuous))
                    Text(vault.busy ? "Waiting for you" : "Unlock").font(.headline).foregroundStyle(.white)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, minHeight: 260)
            .listRowBackground(Color.clear)
        }
    }

    private var chooser: some View {
        Section {
            Picker("Show", selection: $tab) { Text("Passwords").tag(0); Text("Sign-ins").tag(1) }.pickerStyle(.segmented).labelsHidden()
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        }
    }

    /// This device is new here and waits for one that has the vault.
    @ViewBuilder private var waiting: some View {
        if let pair = vault.pair, !pair.number.isEmpty {
            Section {
                Text(pair.number).font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit().frame(maxWidth: .infinity).padding(.vertical, 8)
                if pair.agreed { HStack { OnyxSpinner(size: 18); Text("Confirm it on the other device too.").foregroundStyle(.secondary) } }
                else { Button("The number is the same") { vault.numbersMatch() }.fontWeight(.semibold) }
                Button("It is different", role: .destructive) { vault.stopJoining() }
            } header: { Text("Compare the number") } footer: { Text("Your other device shows a number as well. Continue only if both are the same.") }
        } else {
            Section {
                HStack(spacing: 12) { OnyxSpinner(size: 22); Text("Open Onyx on a device that has your passwords and press \"Let it in\".") }
                Button("Cancel", role: .cancel) { vault.stopJoining(); quiet = true }
            }
            if let joining = vault.joining {
                Section {
                    DisclosureGroup("Use a code instead") {
                        Text(joining.code).font(.title3.monospaced()).frame(maxWidth: .infinity)
                        Text("On the other device: Passwords, More, \"Type a code\".").font(.footnote).foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Use the recovery code") {
                        SecureField("Recovery code", text: $typed)
                        Button("Use it") { vault.stopJoining(); vault.recover(typed); typed = "" }.disabled(VaultSeal.plain(typed).count != 28)
                    }
                }
            }
        }
    }

    /// This device lets another one in.
    @ViewBuilder private var letting: some View {
        if let now = vault.letting {
            Section {
                if now.pair.number.isEmpty { HStack(spacing: 12) { OnyxSpinner(size: 22); Text("Waiting for \"\(now.name)\"…") } }
                else {
                    Text(now.pair.number).font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit().frame(maxWidth: .infinity).padding(.vertical, 8)
                    Button("The number is the same") { vault.confirmLetting() }.fontWeight(.semibold)
                }
                Button(now.pair.number.isEmpty ? "Cancel" : "It is different", role: .destructive) { vault.stopLetting() }
            } header: { Text("Compare the number") } footer: { Text("\"\(now.name)\" shows a number as well. Continue only if both are the same.") }
        }
    }

    @ViewBuilder private var accounts: some View {
        if vault.window {
            Section {
                HStack(spacing: 12) { OnyxSpinner(size: 20); Text("A sign-in window is open on your PC.") }
                Button("Show it here") { vault.signInHere(place: "vault") }
            }
        }
        Section {
            ForEach(vault.accounts.sorted { rank($0) < rank($1) }) { one in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(one.name)
                        Text(one.state == "in" ? "Signed in" : one.state == "again" ? "Sign in again" : "Not signed in").font(.footnote).foregroundStyle(one.state == "again" ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                    Spacer()
                    if one.state == "in" { Button("Sign out") { vault.signOut(one.id) }.buttonStyle(.borderless) } else {
                        Menu("Sign in") {
                            Button(Vault.here, systemImage: Vault.hereIcon) { vault.signInHere(one.id, place: "vault") }
                            Button("Sign in on the PC", systemImage: "desktopcomputer") { vault.signIn(one.id) }
                        }.buttonStyle(.borderless).fixedSize().disabled(vault.window)
                    }
                }
            }
            if vault.accounts.isEmpty { Text("Connecting to your PC…").foregroundStyle(.secondary) }
        } footer: { Text("Accounts that Onyx's browser on your PC stays signed in to. No password is saved for them. Sign in once, from any device.") }
        Section("Another website") {
            TextField("https://", text: $site).autocorrectionDisabled()
            Button(Vault.here) { vault.signInHere(at: site, place: "vault"); site = "" }.disabled(!site.contains(".") || vault.window)
            Button("Sign in on the PC") { vault.signIn(at: site); site = "" }.disabled(!site.contains(".") || vault.window)
        }
        .task { vault.askAccounts() }
    }

    private func rank(_ one: VaultAccount) -> Int { one.state == "again" ? 0 : one.state == "in" ? 1 : 2 }

    @ViewBuilder private var strange: some View {
        Section {
            if vault.exists { Button("Add this device again") { vault.join() } } else { Button("Put it back") { vault.putBack() } }
        } footer: {
            Text(vault.exists ? "The PC has a different vault than this device. If you changed the key on another device, add this one again. If not, somebody replaced it."
                 : "The vault is missing on the PC. This device has a sealed copy.")
        }
    }

    @ViewBuilder private var welcome: some View {
        if !vault.asked { Section { Text("Connecting to your PC…") } }
        else if !vault.exists {
            Section { Button("Create the vault") { vault.create() } } footer: { Text("Your passwords, sign-in tokens and API keys, sealed on your PC and opened only with Face ID, Touch ID or Windows Hello. The AI never sees them.") }
        } else {
            Section { Button("Add this device") { vault.join() } } footer: { Text("Your passwords are already on another device. It lets this one in.") }
                .task { if !quiet { quiet = true; vault.join() } }  // asks by itself, once
        }
    }

    @ViewBuilder private var list: some View {
        if !vault.odd.isEmpty {
            Section { Button("Put my copies back") { vault.restore() } } footer: { Text("\(vault.odd.count) entries on the PC are missing, older than before or damaged.") }
        }
        Section {
            TextField("Search", text: $search).autocorrectionDisabled()
            Button("New", systemImage: "plus") { vault.startNew() }
            Button("More", systemImage: "ellipsis") { vault.page = .more }
            Button("Lock", systemImage: "lock") { vault.lock() }
        }
        let words = search.lowercased().split(separator: " ")
        let found = (vault.cards ?? [:]).filter { _, c in words.allSatisfy { w in c.name.lowercased().contains(w) || c.user.lowercased().contains(w) || c.sites.contains { $0.contains(w) } } }
            .sorted { $0.value.name.lowercased() < $1.value.name.lowercased() }
        Section {
            if found.isEmpty { Text(words.isEmpty ? "Nothing saved yet." : "Nothing found.").foregroundStyle(.secondary) }
            ForEach(found, id: \.key) { id, card in
                Button { vault.page = .entry(id) } label: {
                    VStack(alignment: .leading) { Text(card.name); if !card.user.isEmpty { Text(card.user).font(.footnote).foregroundStyle(.secondary) } }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if vault.cards?.isEmpty == true { bring }
    }

    @ViewBuilder private func entry(_ id: String) -> some View {
        if let card = vault.cards?[id] {
            Section(card.name) {
                ForEach(card.sites, id: \.self) { Text($0) }
                if !card.user.isEmpty { Text(card.user).textSelection(.enabled) }
                if let shown = vault.shown, shown.id == id {
                    Shielded { Text(shown.secret.secret).font(.body.monospaced()).frame(maxWidth: .infinity, alignment: .leading) }.frame(minHeight: 44)
                    if !shown.secret.notes.isEmpty { Shielded { Text(shown.secret.notes).frame(maxWidth: .infinity, alignment: .leading) }.frame(minHeight: 44) }
                } else { Text("••••••••") }
            }
            Section {
                Button("Copy", systemImage: "doc.on.doc") { vault.copy(id) }
                if vault.shown?.id == id { Button("Hide", systemImage: "eye.slash") { vault.hide() } } else { Button("Show", systemImage: "eye") { vault.show(id) } }
                Button("Edit", systemImage: "pencil") { vault.edit(id) }
                Button("Delete", systemImage: "trash", role: .destructive) { asking = .delete(id) }.tint(.red)
                Button("Back", systemImage: "chevron.left") { vault.hide(); vault.page = .list }
            }
        } else { Section { Button("Back") { vault.page = .list } } }
    }

    @ViewBuilder private var edit: some View {
        Section {
            Picker("Kind", selection: $vault.draft.card.kind) { Text("Password").tag("login"); Text("Sign-in token").tag("token"); Text("API key").tag("key"); Text("Note").tag("note") }
            TextField("Name", text: $vault.draft.card.name)
            TextField("User name", text: $vault.draft.card.user).autocorrectionDisabled()
            SecureField("Secret", text: $vault.draft.secret.secret)
        }
        Section { TextField("https://", text: $vault.draft.sites, axis: .vertical).autocorrectionDisabled() } header: { Text("Addresses, one per line") } footer: { Text("It is filled in only on exactly these.") }
        Section("Notes") { TextField("Notes", text: $vault.draft.secret.notes, axis: .vertical) }
        Section {
            Button("Save") { vault.saveDraft() }.disabled(vault.draft.card.name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) { vault.draft = .init(); vault.page = .list }
        }
    }

    @ViewBuilder private var more: some View {
        Section {
            Button("Back", systemImage: "chevron.left") { vault.page = .list }
            Picker("Ask for Face ID or Touch ID", selection: Binding { vault.chosenEachTime } set: { vault.setEachTime($0) }) { Text("For each use").tag(true); Text("Every 5 minutes").tag(false) }
        }
        bring
        Section {
            ForEach(vault.devices, id: \.id) { device in
                HStack {
                    Text(device.name)
                    Spacer()
                    if device.id == vault.thisDevice { Text("This device").foregroundStyle(.secondary) } else { Button("Remove") { vault.forget(device.id) }.buttonStyle(.borderless) }
                }
            }
            ForEach(vault.joins, id: \.id) { join in Button("Type a code for \"\(join.name)\"") { vault.page = .admit(join.id) } }
        } header: { Text("Devices") } footer: { Text("All of them have the same passwords. To add one, open Passwords on it. It then asks here.") }
        Section {
            Button("New recovery code") { vault.newRecovery() }
            Button("Change the key", role: .destructive) { asking = .rotate }
        }
    }

    /// Apple lets no app read its passwords. The person exports them, and the file is read here.
    private var bring: some View {
        Section {
            #if os(macOS)
            Button("Open Apple Passwords", systemImage: "key") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Passwords.app")) }
            #else
            Button("Export from this \(ThisDevice.name)", systemImage: "key") {
                SFSafariSettings.openExportBrowsingDataSettings { if $0 != nil { vault.note = "Settings did not open. Go to Settings, Apps, Safari, Export." } }
            }
            #endif
            Button("Choose the exported file", systemImage: "square.and.arrow.down") { picking = true }
        } header: { Text("Bring in your passwords") } footer: {
            #if os(macOS)
            Text("In Apple Passwords choose File, then \"Export All Passwords to File\". Then choose that file here. Exports of Chrome, Edge and Firefox work too.\n\nPasskeys, Wi-Fi passwords and \"Sign in with Apple\" cannot be exported.")
            #else
            Text("1. Export from this \(ThisDevice.name) opens Apple's page. Only Passwords has to be on.\n2. Save the file and come back.\n3. Choose it here. Onyx shows what is new before it saves anything, and offers to delete the file.\n\nPasskeys, Wi-Fi passwords and \"Sign in with Apple\" cannot be exported.")
            #endif
        }
    }

    @ViewBuilder private var plan: some View {
        if let plan = vault.plan {
            let new = plan.rows.filter { $0.fate == .new }.count, same = plan.rows.filter { $0.fate == .same }.count, other = plan.rows.count - new - same
            Section {
                Text("\(new) new, \(same) already here, \(other) with a different password, \(plan.empty) without a password.")
                if other > 0 { Toggle("Replace the different passwords with those from the file", isOn: Binding { vault.plan?.change ?? false } set: { vault.plan?.change = $0 }) }
                Button("Import") { vault.importPlan() }.disabled(new == 0 && !(other > 0 && plan.change))
                Button("Cancel", role: .cancel) { vault.plan = nil; vault.page = .list }
            }
            Section {
                ForEach(plan.rows.indices, id: \.self) { n in
                    LabeledContent(plan.rows[n].row.card.name, value: plan.rows[n].fate == .new ? "new" : plan.rows[n].fate == .same ? "already here" : "different password")
                }
            }
        }
    }
}

/// The private box in the chat: a password, a code, or signing in yourself. What is typed here goes from this device into the page, never into the chat.
struct VaultCardBox: View {
    @Bindable var vault: Vault
    @State private var user = ""
    @State private var secret = ""
    @State private var code = ""
    @State private var keep = true
    @State private var typing = false
    @Environment(\.theme) private var theme

    var body: some View {
        if let fill = vault.fill {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: fill.isCode ? "number.square" : "key.fill")
                    Text(fill.isCode ? "Code needed" : "Sign in").font(.headline)
                    Spacer()
                    if fill.going || vault.busy { OnyxSpinner(size: 16) }
                }
                VStack(alignment: .leading, spacing: 3) {
                    if !fill.want.isEmpty { Text(fill.want).lineLimit(3) }
                    Text(fill.address).font(.callout.monospaced().weight(.semibold)).textSelection(.enabled)
                }
                if fill.isCode { codeRow } else if let place = fill.origin { password(place) } else { Text("This page is not on a secure address, so nothing is filled in there.").foregroundStyle(.orange) }
                if !vault.note.isEmpty { Text(vault.note).font(.footnote).foregroundStyle(.secondary) }
                HStack(spacing: 14) {
                    if !fill.isCode {
                        Menu("Sign in myself") {
                            Button(Vault.here, systemImage: Vault.hereIcon) { vault.myself(onPC: false, here: true) }
                            Button("Sign in on the PC", systemImage: "desktopcomputer") { vault.myself(onPC: true) }
                            Button("In the chat's browser", systemImage: "globe") { vault.myself(onPC: false) }
                        }
                        .fixedSize()
                    }
                    Spacer()
                    Button("Decline") { vault.answer("declined") }.foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Text("Only for this page. The AI does not see it.").font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).disabled(fill.going)
            .onChange(of: fill.ask) { (user, secret, code, typing) = ("", "", "", false) }
            .onDisappear { (user, secret, code) = ("", "", "") }
        }
    }

    private var codeRow: some View {
        HStack(spacing: 10) {
            TextField("Code", text: $code).font(.title3.monospaced()).autocorrectionDisabled().onSubmit(sendCode)
                #if os(iOS)
                .textContentType(.oneTimeCode).keyboardType(.asciiCapable).textInputAutocapitalization(.never)
                #else
                .textFieldStyle(.plain)
                #endif
                .modifier(VaultField())
            Button("Send", action: sendCode).modifier(VaultButton(strong: true)).fixedSize(horizontal: true, vertical: false).disabled(code.count < 3)
        }
    }

    private func sendCode() { guard code.count >= 3 else { return }; vault.use(code: code); code = "" }

    @ViewBuilder private func password(_ place: String) -> some View {
        if vault.member, !vault.strange, !typing {
            if vault.cards == nil {
                Button { vault.openForCard() } label: { Text("Use a saved password").modifier(VaultButton(strong: true)) }
            } else {
                if vault.fitting.isEmpty { Text("Nothing is saved for this address yet.").font(.subheadline).foregroundStyle(.secondary) }
                ForEach(vault.fitting, id: \.id) { id, card in
                    Button { vault.use(id) } label: { Text(card.user.isEmpty ? card.name : card.user).lineLimit(1).modifier(VaultButton(strong: true)) }
                }
            }
            Button { typing = true } label: { Text("Type a password").modifier(VaultButton(strong: vault.cards != nil && vault.fitting.isEmpty)) }
        } else {
            TextField("E-mail or user name", text: $user).autocorrectionDisabled()
                #if os(iOS)
                .textContentType(.username).textInputAutocapitalization(.never).keyboardType(.emailAddress)
                #else
                .textFieldStyle(.plain)
                #endif
                .modifier(VaultField())
            SecureField("Password", text: $secret).onSubmit(sendPassword)
                #if os(iOS)
                .textContentType(.password)
                #else
                .textFieldStyle(.plain)
                #endif
                .modifier(VaultField())
            if vault.member, !vault.strange { Toggle("Save it for all my devices", isOn: $keep).font(.subheadline) }
            Button(action: sendPassword) { Text("Fill in").modifier(VaultButton(strong: true)) }.disabled(secret.isEmpty)
        }
    }

    private func sendPassword() { guard !secret.isEmpty else { return }; vault.use(user: user, secret: secret, keep: keep); (user, secret) = ("", "") }
}

private struct VaultField: ViewModifier {
    func body(content: Content) -> some View { content.padding(.horizontal, 14).frame(height: 42).background(Color.black, in: .rect(cornerRadius: 12)) }
}

private struct VaultButton: ViewModifier {
    let strong: Bool
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content.fontWeight(strong ? .semibold : .regular).padding(.horizontal, 16).frame(maxWidth: .infinity).frame(height: 42)
            .foregroundStyle(strong ? .black : .white).background(strong ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color(hex: 0x2C2C2E)), in: .capsule).contentShape(.capsule)
    }
}

#if os(macOS)
/// Asks macOS to leave the window out of screenshots and recordings. Some newer capture programs ignore it.
private struct WindowShield: NSViewRepresentable {
    let on: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { DispatchQueue.main.async { view.window?.sharingType = on ? .none : .readOnly } }
    static func dismantleNSView(_ view: NSView, coordinator: ()) { view.window?.sharingType = .readOnly }
}

private struct Shielded<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { content }
}
#else
/// Draws inside the layer iOS uses for password fields, which screenshots leave blank. This is not an official use of it:
/// if a new iOS changes the field, the content shows normally.
private struct Shielded<Content: View>: UIViewRepresentable {
    @ViewBuilder let content: Content

    func makeCoordinator() -> UIHostingController<Content> { UIHostingController(rootView: content) }

    func makeUIView(context: Context) -> UIView {
        let field = UITextField()
        field.isSecureTextEntry = true
        let holder = field.subviews.first ?? UIView(), inner = context.coordinator.view!
        holder.subviews.forEach { $0.removeFromSuperview() }
        holder.isUserInteractionEnabled = true
        inner.backgroundColor = .clear
        inner.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(inner)
        NSLayoutConstraint.activate([inner.topAnchor.constraint(equalTo: holder.topAnchor), inner.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                                     inner.leadingAnchor.constraint(equalTo: holder.leadingAnchor), inner.trailingAnchor.constraint(equalTo: holder.trailingAnchor)])
        return holder
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.rootView = content }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        return CGSize(width: width, height: context.coordinator.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}
#endif
