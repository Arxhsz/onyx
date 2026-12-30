"""Copies the parts the iPhone app and the Mac app share into Onyx/FromPhone, with the few changes macOS needs.

Every change must match exactly once; if the iPhone file has moved on, this stops and names what to look at.
"""
import os
import re
import shutil

HERE = os.path.dirname(os.path.abspath(__file__))
IOS = os.path.join(os.path.dirname(HERE), "ios-native")
OUT = os.environ.get("ONYX_SYNC_TO") or os.path.join(HERE, "Onyx", "FromPhone")  # the variable is for trying it out


def read(name):
    with open(os.path.join(IOS, *name.split("/")), encoding="utf-8") as f:
        return f.read()


# buttons without words; the Mac says what they do when the pointer rests on them
TIPS = {"Edits.swift": ["label"], "Images.swift": ['"Close"', 'saved ? "Saved" : "Save"', '"Remove"', '"Delete comment"', '"Keep comment"', '"Make the changes"'],
        "Library.swift": ['"More for " + item.name'], "Markdown.swift": ['"Copy"'], "ChimeRow.swift": ['"Hear " + chime.label'],
        "MemoryPage.swift": ['"Undo remembering"'], "More.swift": ['"Close"', '"Remove " + name']}


def write(name, text):
    for tip in TIPS.get(name, []):
        text = change(name, text, (f".accessibilityLabel({tip})", f".help({tip}).accessibilityLabel({tip})"))
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, name), "w", encoding="utf-8", newline="\n") as f:
        f.write("// Copied from the iPhone app by sync_ios.py. Change it there, not here.\n" + text)


def change(name, text, *pairs):
    for old, new in pairs:
        if text.count(old) != 1:
            raise SystemExit(f"{name}: found {text.count(old)} times, expected once:\n{old}")
        text = text.replace(old, new)
    return text


def cut(name, text, start, end=None):
    """The part from `start` up to `end`."""
    if start not in text or (end and end not in text):
        raise SystemExit(f"{name}: {start!r} or {end!r} is gone")
    first = text.index(start)
    return text[first:text.index(end, first) if end else len(text)]


for plain in ("Shared/Theme.swift", "Shared/Figure.swift", "HomeAgent/Tidy.swift", "HomeAgent/ContextUse.swift", "HomeAgent/Listener.swift", "HomeAgent/Motion.swift", "HomeAgent/Orb.swift", "HomeAgent/Pasted.swift", "HomeAgent/Work.swift", "HomeAgent/Projects.swift", "HomeAgent/Selecting.swift", "HomeAgent/Box.swift", "HomeAgent/Tour.swift", "HomeAgent/Outgoing.swift", "HomeAgent/Speaker.swift", "HomeAgent/Welcome.swift", "HomeAgent/Chime.swift", "HomeAgent/Timeline.swift", "HomeAgent/Storm.swift",
              "HomeAgent/Edits.swift", "HomeAgent/Typing.swift", "HomeAgent/Shrink.swift", "HomeAgent/Question.swift", "HomeAgent/Waiting.swift", "HomeAgent/Drops.swift", "HomeAgent/Desk.swift", "HomeAgent/Location.swift", "HomeAgent/SignInWindow.swift"):
    write(plain.split("/")[1], read(plain))

write("Markdown.swift", change("Markdown", read("HomeAgent/Markdown.swift"), ("import UIKit", "import AppKit")))

write("Protocol.swift", change("Protocol", read("HomeAgent/Protocol.swift"), (
    "    static func shortCommand(_ command: String) -> String {\n",
    "    static func shortCommand(_ command: String) -> String {\n"
    "        if let unix = command.wholeMatch(of: /(?s)\\/\\S*\\/(?:zsh|bash|sh) -l?c (.+)/) { return unix.1.trimmingCharacters(in: CharacterSet(charactersIn: \"\\\"' \\n\")) }\n")))

store = read("HomeAgent/Store.swift")
store = store.replace(cut("Store", store, "enum Session {", "struct Attachment"), "")  # the Mac keeps its own Keychain entries
store = change("Store", store,
               ("import UIKit", "import AppKit"),
               ("    @ObservationIgnored let background = Background()\n", "    @ObservationIgnored let background = Background()\n    let hub = Hub()\n"),
               ("private let net: URLSession", "let net: URLSession"),
               ("private func request(_ path", "func request(_ path"),
               ("let parsed = Parser.parse(data)\n", "let parsed = Parser.parse(data), link = HubMessage(data)\n"),
               ("if let parsed { self.receive(parsed) }", "if let link { self.hub.receive(link) }\n                        if let parsed { self.receive(parsed) }"),
               ("        phase = .ready\n", "        phase = .ready\n        hub.connected()\n"),
               ("    private func lost() {\n", "    private func lost() {\n        hub.disconnected()\n"),
               ("JSONSerialization.data(withJSONObject: message) else { return }", "JSONSerialization.data(withJSONObject: hub.stamp(message)) else { return }"),
               ("        Session.token = nil\n", "        Session.token = nil\n        hub.signedOut()\n"))
store = change("Store", store,
               ("drawerOpen = false; newChat(in: nil) } else { chooseFolder() }", "drawerOpen = false; newChat(in: nil) } else { newInFolder() }"))
store = store.replace("UIImage(cgImage: small)", "UIImage(cgImage: small, size: .zero)")
write("Store.swift", store)

write("OutputPage.swift", change("OutputPage", read("HomeAgent/OutputPage.swift"),
      (".navigationBarTitleDisplayMode(.inline)", ""),
      ("placement: .topBarLeading", "placement: .primaryAction"),
      ("placement: .topBarTrailing", "placement: .confirmationAction"),
      ("            .background(Color.black)\n", "            .frame(width: 760, height: 620).background(Color.black)\n")))
write("Think.swift", change("Think", read("HomeAgent/Think.swift"),
      (".frame(width: 34, height: 34).contentShape(.rect)", ".frame(width: 30, height: 30).contentShape(.rect)"),
      ('.accessibilityLabel("Thinking: " + now.label)', '.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("How long it thinks: " + now.label).accessibilityLabel("Thinking: " + now.label)')))
write("Found.swift", change("Found", read("HomeAgent/Found.swift"),
      (".sheet(item: $opened) { FoundPage(one: $0) {} }", ".sheet(item: $opened) { FoundPage(one: $0) {}.frame(width: 720, height: 640) }")))
write("PictureSearch.swift", change("PictureSearch", read("HomeAgent/PictureSearch.swift"),
      (", placement: .navigationBarDrawer(displayMode: .always)", ""),
      ("FoundPage(one: $0) { store.panel = nil }", "FoundPage(one: $0) { store.panel = nil }.frame(width: 720, height: 600)")))
write("Vault.swift", read("HomeAgent/Vault.swift"))
write("VaultZip.swift", read("HomeAgent/VaultZip.swift"))
write("MemoryPage.swift", read("HomeAgent/MemoryPage.swift"))
write("More.swift", read("HomeAgent/More.swift"))
write("Talk.swift", read("HomeAgent/Talk.swift"))
write("Power.swift", read("HomeAgent/Power.swift"))
MAC = "GalleryView(start: start).frame(width: 980, height: 720)"
write("MediaTile.swift", change("Media", read("HomeAgent/Media.swift"),
      ("                    .matchedTransitionSource(id: media.id, in: space)\n", ""),
      ("    @Namespace private var space\n", ""),
      (".fullScreenCover(item: $gallery) { GalleryView(start: $0).navigationTransition(.zoom(sourceID: media.id, in: space)) }", ".sheet(item: $gallery) { start in " + MAC + " }")))
write("Gallery.swift", read("HomeAgent/Gallery.swift"))
write("Personal.swift", change("Personal", read("HomeAgent/Personal.swift"),
      ('TextField("Not given", text: $mine.name).textContentType(.givenName)', 'TextField("", text: $mine.name, prompt: Text("Not given")).multilineTextAlignment(.leading)'),
      ('TextField("Nothing", text: text, axis: .vertical)', 'TextField("", text: text, prompt: Text("Nothing"), axis: .vertical).multilineTextAlignment(.leading)'),
      ("        .scrollDismissesKeyboard(.interactively)\n", "        .formStyle(.grouped)\n"),
      ("        .navigationBarTitleDisplayMode(.inline)\n", "")))
reflex = read("HomeAgent/Reflex.swift")
reflex = reflex.replace(cut("Reflex", reflex, "/// One of your computers.", "struct ReflexNews"), "")  # the Mac has it in Hub.swift
write("ReflexPanel.swift", reflex)
write("SpeedMeter.swift", change("SpeedMeter", read("HomeAgent/SpeedMeter.swift"),
      ("import UIKit", "import AppKit\nimport QuartzCore"),
      ("link = CADisplayLink(target: self, selector: #selector(frame))", "link = NSScreen.main?.displayLink(target: self, selector: #selector(frame))"),
      ('"/tmp/homeagent/speed-', '"/tmp/onyx-speed-')))

pictures = read("HomeAgent/Images.swift")
save = cut("Images", pictures, "    private func save(_ image: UIImage) {", "\nprivate extension View")
pictures = pictures.replace(save, """    private func save(_ image: UIImage) {
        do { if try Files.save(image, as: picture.prompt) { withAnimation(.snappy) { saved = true } } } catch { problem = "Could not save it." }
    }
}
""")
pictures = change("Images", pictures,
                  ("import Photos\n", ""),
                  (".matchedTransitionSource(id: picture.id, in: space)\n", "\n"),
                  (".fullScreenCover(item: $opened)", ".sheet(item: $opened)"),
                  ("PictureViewer(picture: picture).navigationTransition(.zoom(sourceID: picture.id, in: space))",
                   "PictureViewer(picture: picture).frame(width: 720, height: 800)"),
                  ("Tap to save it or change it.", "Click to save it or change it."),
                  ("Tap the picture to comment on a spot", "Click the picture to comment on a spot"),
                  ("Tap again for another comment", "Click again for another comment"),
                  ("Save to Photos", "Save"),
                  )
write("Images.swift", re.sub(r"(TextField\([^\n]*?)(\.focused)", r"\1.textFieldStyle(.plain)\2", pictures))

library = read("HomeAgent/Library.swift")
library = library.replace(cut("Library", library, "private struct ShareSheet"), "")
library = library.replace("Â·", "·")
library = change("Library", library,
                 (", placement: .navigationBarDrawer(displayMode: .always)", ""),
                 (".fullScreenCover(item: $opened) { PictureViewer(picture: $0) { dismiss() } }",
                  ".sheet(item: $opened) { PictureViewer(picture: $0) { dismiss() }.frame(width: 720, height: 800) }"),
                 (".fullScreenCover(item: $gallery, onDismiss:", ".sheet(item: $gallery, onDismiss:"),
                 ("gallery = nil }\n        }", "gallery = nil }.frame(width: 980, height: 720)\n        }"),
                 ("        .sheet(item: $sharing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }\n", ""),
                 ("    @State private var sharing: Shared?\n", ""),
                 (".pickerStyle(.segmented).padding(.horizontal, 14)", ".pickerStyle(.segmented).labelsHidden().frame(width: 280).padding(.horizontal, 14)"),
                 ('.accessibilityLabel("More for " + item.name)', '.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for " + item.name)'),
                 ("    private struct Shared: Identifiable { let url: URL; var id: URL { url } }\n", ""),
                 ('Button("Save or share", systemImage: "square.and.arrow.up") { fetch(item) { sharing = Shared(url: $0) } }',
                  'Button("Save…", systemImage: "arrow.down.to.line") { fetch(item) { file in do { _ = try Files.copy(file) } catch { problem = "Could not save it." } } }'))
write("Library.swift", library)

chat = read("HomeAgent/ChatView.swift")
write("Rows.swift", "import SwiftUI\n\n" + change("ChatView", cut("ChatView", chat, "struct ItemView"),
      ("            .contextMenu { userActions(parts) }\n", "            .contextMenu { userActions(parts) }\n            .editOnHover(item)\n")))

panels = read("HomeAgent/Panels.swift")
write("Panels.swift", "import SwiftUI\n\n" + cut("Panels", panels, "struct StatsPanel"))

app = read("HomeAgent/HomeAgentApp.swift")
sign_in = change("SignIn", cut("App", app, "struct SignInView"),
                 (".textInputAutocapitalization(.characters)", ""),
                 (".textInputAutocapitalization(.never)", ""),
                 (".padding(.horizontal, 32)", ".frame(width: 340).buttonStyle(.plain).textFieldStyle(.plain)"))
write("SignIn.swift", "import SwiftUI\n\n" + sign_in)
write("Spark.swift", change("Spark", read("HomeAgent/Spark.swift"),
      ("works with files on the user's Windows PC", "works with files on the user's Mac"),
      ("runs on the user's own Windows PC", "works on the user's own Mac"),
      ("the PC's health, storage", "the Mac's health, storage"),
      ("writing, the web or the PC.", "writing, the web or the Mac.")))
alerts = cut("Background", read("HomeAgent/Background.swift"), "    /// For something you are looking at anyway")
write("Alerts.swift", "import UserNotifications\n\nextension Background {\n" + alerts)
write("ChimeRow.swift", "import SwiftUI\n\n" + cut("Panels", panels, "struct ChimeRow", "\nstruct ") + "\n")
sounds = os.path.join(HERE, "Onyx", "Sounds")
os.makedirs(sounds, exist_ok=True)
for name in ("approval", "question", "error", "complete", "listen", "heard"):
    shutil.copyfile(os.path.join(HERE, "..", "..", "server", "sounds", f"onyx-{name}.wav"), os.path.join(sounds, f"onyx-{name}.wav"))
write("HomeLabel.swift", "import SwiftUI\n\n" + cut("MainView", read("HomeAgent/MainView.swift"), "struct HomeLabel"))
print("copied from ios-native")
