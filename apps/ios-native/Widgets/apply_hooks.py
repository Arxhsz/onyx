"""Adds the widgets to the iPhone app: exact edits, all or nothing, safe to run twice.

python Widgets/apply_hooks.py [folder of the app, default: the folder above this one]
"""
import os, sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
P, L, S, A = "make_project.py", "LiveActivity/LiveActivity.swift", "HomeAgent/Store.swift", "HomeAgent/HomeAgentApp.swift"
KEY = "\t<key>OnyxShareGroup</key>\n\t<string>$(AppIdentifierPrefix)app.onyx.shared</string>\n"
ROOT_DICT = '<plist version="1.0">\n<dict>\n'
ENT = 'CODE_SIGN_ENTITLEMENTS="Widgets/Onyx.entitlements", '

EDITS = [  # file, find (once), put
    # project: three folders. App has Shared + App, the existing extension has Shared + Extension. No new app ID is needed.
    (P, """    o[5] = '{isa = PBXSourcesBuildPhase; files = ();}'\n""",
        """    o[61] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Widgets/Shared; sourceTree = "<group>";}'
    o[62] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Widgets/App; sourceTree = "<group>";}'
    o[63] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Widgets/Extension; sourceTree = "<group>";}'
    o[5] = '{isa = PBXSourcesBuildPhase; files = ();}'\n"""),
    (P, "fileSystemSynchronizedGroups = ({uid(2)}, {uid(41)}, );", "fileSystemSynchronizedGroups = ({uid(2)}, {uid(41)}, {uid(61)}, {uid(62)}, );"),
    (P, "fileSystemSynchronizedGroups = ({uid(43)}, {uid(41)}, );", "fileSystemSynchronizedGroups = ({uid(43)}, {uid(41)}, {uid(61)}, {uid(63)}, );"),
    (P, "groups, products, targets = [uid(2), uid(41), uid(43)]", "groups, products, targets = [uid(2), uid(41), uid(43), uid(61), uid(62), uid(63)]"),
    (P, 'app = dict(ASSETCATALOG', f"app = dict({ENT}ASSETCATALOG"),
    (P, 'INFOPLIST_FILE="LiveInfo.plist", ', f'INFOPLIST_FILE="LiveInfo.plist", {ENT}'),
    ("Info.plist", ROOT_DICT, ROOT_DICT + KEY),
    ("LiveInfo.plist", ROOT_DICT, ROOT_DICT + KEY),
    # the extension lists the widgets beside the Live Activities
    (L, "        SpeechLive()\n    }\n", "        SpeechLive()\n        HomeWidgets().body\n    }\n"),
    # the app: start, links, and news for the widgets
    (A, "        Pref.setDefaults()\n", "        Pref.setDefaults()\n        WidgetBridge.start(sharedStore)\n"),
    (S, """        drawerOpen = false
        if url.host() == "images" { showImages = true } else if url.host() == "chat" { show(url.lastPathComponent) }
""", "        WidgetBridge.go(url, self)  // waits for the connection when the app was not running\n"),
    (S, "    private func receive(_ message: Incoming) {\n        switch message {\n", """    private func receive(_ message: Incoming) {
        switch message {  // the widgets show these; approvals and endings are worth a refresh while the app is away
        case .ask, .answered, .turnCompleted, .imageDone, .imageFailed: WidgetBridge.learned(important: true)
        case .chats, .model, .turnStarted, .renamed, .archived, .images: WidgetBridge.learned()
        default: break
        }
        switch message {
"""),
    (S, "            Session.token = String(pair.dropFirst(\"session=\".count))\n", "            Session.token = String(pair.dropFirst(\"session=\".count))\n            WidgetBridge.share()\n"),
    (S, "    func signOut() {\n        Session.token = nil\n", "    func signOut() {\n        Session.token = nil\n        WidgetBridge.share()\n"),
    (S, """        case .background:
            active = false
""", """        case .background:
            active = false
            WidgetBridge.share()  // a new color or alert setting reaches the widgets
"""),
]

texts, done, problems = {}, 0, []
for name, find, put in EDITS:
    path = os.path.join(ROOT, name)
    if name not in texts:
        with open(path, encoding="utf-8", newline="") as f:
            raw = f.read()
        texts[name] = (raw.replace("\r\n", "\n"), "\r\n" in raw)
    text, crlf = texts[name]
    if put in text:
        done += 1
    elif text.count(find) == 1:
        texts[name] = (text.replace(find, put), crlf)
    else:
        problems.append(f"{name}: found {text.count(find)} times: {find.strip()[:90]}")
if problems:
    sys.exit("Nothing was changed.\n" + "\n".join(problems))
for name, (text, crlf) in texts.items():
    with open(os.path.join(ROOT, name), "w", encoding="utf-8", newline="") as f:
        f.write(text.replace("\n", "\r\n") if crlf else text)
print(f"widgets hooked in: {len(EDITS) - done} edits made, {done} were there already")
