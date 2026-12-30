# Onyx

Your own AI, on your own PC, from all your devices.

The model runs on your Windows PC. The apps for iPhone, iPad, Mac, Windows, Android and Linux talk only to that PC, so your chats stay with you. There is no account, and nobody else's server in between.

The chats in these pictures are made up; they come from the demo in `tools/demo`.

**iPhone**

<p>
  <img src="docs/pictures/iphone-list.png" height="420" alt="The list of chats">
  <img src="docs/pictures/iphone-chat.png" height="420" alt="A chat with pictures">
  <img src="docs/pictures/iphone-code.png" height="420" alt="A coding chat">
  <img src="docs/pictures/iphone-viewer.png" height="420" alt="A picture, with the next one a swipe away">
</p>

**iPad**

<p>
  <img src="docs/pictures/ipad-chat.png" height="330" alt="The list beside the chat">
  <img src="docs/pictures/ipad-code.png" height="330" alt="A coding chat">
</p>

**Windows and Mac**

<p>
  <img src="docs/pictures/windows-chat.png" height="300" alt="The Windows app">
  <img src="docs/pictures/windows-viewer.png" height="300" alt="A picture in the Windows app">
  <img src="docs/pictures/mac-code.png" height="300" alt="The Mac app">
</p>

**Android and Linux**

<p>
  <img src="docs/pictures/android-answer.png" height="420" alt="An answer in the Android app">
  <img src="docs/pictures/android-viewer.png" height="420" alt="A picture in the Android app">
  <img src="docs/pictures/linux-answer.png" height="300" alt="An answer in the Linux app">
  <img src="docs/pictures/linux-viewer.png" height="300" alt="A picture in the Linux app">
</p>


## What it does

- **Chat, code and make pictures** with models that you choose. The coder works in your folders, runs commands and uses a browser, and asks you first.
- **Several chats at once.** They take turns on one graphics card, you say which goes first, and you can pause them.
- **The same chats everywhere**, live, with search, folders, projects, and selecting, renaming or deleting many at a time.
- **Send right away.** A picture that is still uploading stands in the chat, and the reply starts by itself when it is there.
- **Talk to it.** iPhone, iPad, Mac, Windows and Android turn speech into words on the device itself, if the device can. Linux lets your PC do it.
- **Memory, skills, connectors (MCP), scheduled tasks, deep research**, and a vault that the AI can use but never read.

## Install it on your PC

You need Windows 10 or 11 (64-bit) and 16 GB of memory. An NVIDIA card makes it much faster; it runs without one too.

1. Download **Onyx-Windows** from the newest [release](../../releases) and unpack it.
2. Open **Install Onyx.cmd**. It says what it is going to install and asks first.
3. The setup page opens in your browser:
   - choose **chat, coding, pictures**, or any mix
   - it reads your memory, graphics card and free space, then looks for the best uncensored models that fit. You see the name and size of each one before anything is downloaded
   - or pick **any GGUF model**: one that is on your PC already, a file, or an address on Hugging Face. It says plainly when a model will not run
   - make your **passcode**, and turn on access for your other devices if you want
4. A short tour shows you around. You find both again in the settings, under *Models and help*.

The files are not signed, so Windows may warn you. If your virus scanner objects, do not switch it off: build the app yourself from this code instead.

### Your other devices

Onyx is never open to the internet. Your devices reach the PC through [Tailscale](https://tailscale.com) (free for personal use): install it on both, sign in with the same account, and the setup page gives you the address to enter in the app.

| Device | How |
|---|---|
| Windows | `Onyx.exe`, comes with the installer |
| Android 10 or newer | `Onyx-Android.apk` from the release |
| Linux | `.AppImage` or `.deb` from the release |
| iPhone, iPad | build it with Xcode, see below |
| Mac | build it with Xcode, see below |
| Anything else | the address in a browser |

**iPhone and iPad:** on a Mac, `cd apps/ios-native && TEAM=<your team> PHONE=<your device> ./install.sh`. With a free Apple account the app has to be installed again after 7 days.
**Mac:** `cd apps/macos-native && ./build.sh Release && ./install.sh`.

## How it is put together

| Folder | What is in it |
|---|---|
| `server/` | what runs on the PC: `switch.py` turns everything on and off, `phone/` is the server and the web page, `codex_proxy.py` stands between the agent ([Codex CLI](https://github.com/openai/codex)) and the model |
| `apps/windows` | Rust and egui |
| `apps/ios-native`, `apps/macos-native` | SwiftUI; the Mac app shares most files with the iPhone |
| `apps/android`, `apps/linux` | the web page as an app, with alerts, vibration, speech, files and an address you can change |
| `docs/` | how the devices and the vault talk to the PC |
| `tools/` | a demo without a model, and the tests that run on GitHub |

The models run on [llama.cpp](https://github.com/ggml-org/llama.cpp), pictures on [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp).

**Try it without a model:** `pip install aiohttp && python tools/demo/demo.py`, then open http://127.0.0.1:8787. The passcode is `demo-pass`.

**Before you publish changes:** `python tools/privacy_check.py` finds mail addresses, personal folders, device numbers and keys. It also runs on every push.

Onyx is under the [MIT licence](LICENSE): use it, change it and share it, as long as the licence text stays with it. The Geist font has its own licence, which lies beside it.
