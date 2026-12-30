# Adding the widgets to the app

Run once, then rebuild (`Widgets/apply_hooks.py` changes nothing unless every spot is found, and is safe to run twice):

    python Widgets\apply_hooks.py
    python make_project.py

By hand: `push.ps1`, add `Widgets` to the `rm -rf HomeAgent Shared LiveActivity ...` list, or files removed here stay on the Mac.

What the script edits:

- `make_project.py`: groups 61 `Widgets/Shared` (app and extension), 62 `Widgets/App` (app), 63 `Widgets/Extension` (extension); `CODE_SIGN_ENTITLEMENTS="Widgets/Onyx.entitlements"` on both targets.
- `Info.plist`, `LiveInfo.plist`: `OnyxShareGroup` = `$(AppIdentifierPrefix)app.onyx.shared`.
- `LiveActivity.swift`: `HomeWidgets().body` after `SpeechLive()`.
- `HomeAgentApp.swift`: `WidgetBridge.start(sharedStore)` after `Pref.setDefaults()`.
- `Store.swift`: `link(_:)` calls `WidgetBridge.go(url, self)`; `receive` calls `WidgetBridge.learned(...)`; `signIn`, `signOut` and `.background` call `WidgetBridge.share()`.

No new app ID, App Group or URL scheme is needed. Links: `onyx://new`, `speak`, `images`, `chat/<id>`, `home`.
Any test build in DEBUG that uses a plain http server also needs `NSAllowsLocalNetworking` in the extension's plist.

`Widgets/Tests` is in no target: `stub_pc.py` is a made-up PC, `WidgetTests.swift` drives the Home Screen.