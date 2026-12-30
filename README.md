# Onyx

Your own AI, on your own PC, from all your devices.

The model runs on your Windows PC. The apps for iPhone, iPad, Mac, Windows, Android and Linux talk only to that PC, so your chats stay with you. There is no account, and nobody else's server in between.

[**Download**](../../releases) · [Install](#install-it-on-your-pc) · [Other devices](#your-other-devices) · [Privacy](#privacy-and-safety) · [Problems](#when-something-does-not-work) · [Build it](#build-it-yourself)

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

**Three kinds of work**

| Kind | What it is for |
|---|---|
| **Chat** | talks, looks things up on the web, reads files, pictures and videos |
| **Coding** | works in a folder: writes and changes files, runs commands, uses a browser. You watch the code while it is written, and can undo what a message changed |
| **Images** | draws pictures, and changes only the part you ask for |

**Chats**

- The same chats on every device, live. Start on the phone and go on at the desk.
- Several at once: three take turns on one graphics card and the rest wait in line. You say which goes first, and hold the stop button to pause one.
- Write while it works: a message joins what the AI is doing, or waits for the end of the reply.
- Send right away: a picture that is still uploading stands in the chat, and the reply starts by itself when it is there.
- Search the words inside all chats. Keep them in projects with their own files. Select many at once to rename, move, archive or delete them.
- Edit a sent message and keep the older version, copy a chat, or open a temporary one that is never saved.
- Pictures open inside the app: swipe to the next one, pinch to come closer, pull down to close.

**More it can do**

- **Voice:** dictate a message, or just talk with it. See [the table](#what-each-app-can-do) for where the words are recognised.
- **Memory** that all chats share. You see, change and delete every note.
- **Deep research:** first a plan that you can read, then the work, then a report with sources.
- **Scheduled tasks** that run by themselves when the PC is free.
- **Helpers:** the AI can give parts of a job to others and put the results together.
- **Skills** (folders with a `SKILL.md`) and **MCP servers**, by web address or as a program on the PC.
- **Its own browser**, which you can watch and take over from your devices.
- **Your other computers:** it can use a Mac or another PC that runs the Onyx app, if you switch that on there.
- **A vault** for passwords. The AI can ask for one to be filled in, but never gets to see it.
- **Off and on** from any device, so that the PC has its memory back for games.

## What you need

| | At least | Better |
|---|---|---|
| Windows | 10 (version 2004) or 11, 64-bit | |
| Memory | 16 GB | 32 GB or more, for larger models |
| Graphics card | none | NVIDIA with 6 GB or more |
| Free space | about 10 GB | 40 GB or more, for several models |

Without a graphics card it works, but slowly: the first answer can take minutes. Other makes of cards are used through Vulkan, which has not been tried much.

## Install it on your PC

1. Download **Onyx-Windows.zip** from the newest [release](../../releases) and unpack all of it.
2. Open **Install Onyx.cmd**. Its window shows what is there already and what is missing: Python 3.11 and Node.js through Microsoft's winget, and about 500 MB of helper programs. The installer is a script, so you can read all it does: `window.ps1` and `install.ps1`.
3. The setup page opens in your browser:
   - choose **chat, coding, pictures**, or any mix
   - it reads your memory, graphics card and free space, then looks for the best uncensored models that fit. You see the name and size of each one before anything is downloaded
   - or pick **any GGUF model**: one that is on your PC already (it can search all drives, or you choose the file), or an address on Hugging Face. It says plainly when a model will not run
   - make your **passcode**, and turn on access for your other devices if you want
4. A short tour shows you around. You find both again in the settings, under *Models and help*.

The files are not signed, so Windows may warn you. The installer holds no program of ours, and *Onyx* in the start menu opens in a window of Edge. The separate Windows app (`Onyx-Windows-App.zip`) is an unsigned program that some virus scanners take for a threat; you do not need it. If your scanner objects to anything, do not switch it off: tell us what it says.

**"Uncensored" models** have had their built-in refusals removed. They answer more, and that includes things that are wrong or harmful. What you do with the answers is up to you. Every model also has its own licence; you find it on its page at Hugging Face.

**Closed too early?** Nothing is lost. Open *Onyx server* in the start menu: the installation, the download or the setup goes on where it was, and finished parts are skipped.

**Start and stop:** *Onyx server* in the start menu starts it, and the settings of any app shut it down or start it again.

**Update:** Onyx on the PC and the Windows and Linux apps look for a new release on GitHub every few hours and offer it. They only install a file whose checksum is the one GitHub names. You can also download the release and run the installer again. Chats, models and settings stay.

## Your other devices

Onyx is never open to the internet. Your devices reach the PC through [Tailscale](https://tailscale.com), a private network between them (free for personal use):

1. Install Tailscale on the other device, and sign in with the account that you use on the PC.
2. On the setup page, press **Set up Tailscale**. It installs Tailscale if it is missing and opens the pages where you sign in and allow the address. It shows an address such as `https://name.something.ts.net`.
3. Enter that address and your passcode in the app.

| Device | How to get the app |
|---|---|
| Windows | *Onyx* in the start menu; on other PCs `Onyx.exe` from `Onyx-Windows-App.zip` |
| Android 10 or newer | `Onyx-Android.apk` from the [release](../../releases) |
| Linux | `Onyx-Linux.AppImage` or `Onyx-Linux.deb` from the [release](../../releases) |
| iPhone and iPad with iOS 26 | `Onyx-iPhone.ipa` with [Sideloadly](https://sideloadly.io) and your own Apple account, or [build it](#build-it-yourself) with Xcode. With a free account it has to be installed again after 7 days |
| Mac with an Apple chip and macOS 26 | `Onyx-Mac.zip`: unpack it and move Onyx to Applications. It is not notarised by Apple, so the first time macOS stops it: *System Settings, Privacy & Security, Open Anyway*. Or [build it](#build-it-yourself) with Xcode |
| Anything else | open the address in a browser |

### What each app can do

| | iPhone, iPad | Mac | Windows | Android | Linux | Browser |
|---|---|---|---|---|---|---|
| Made with | SwiftUI | SwiftUI | Rust | web page in an app | web page in an app | web page |
| Speech to text | on the device | on the device | on the device | on the device, if it can | on your PC | depends on the browser |
| Password vault | yes | yes | yes | no | no | no |
| Alerts | yes | yes | yes | yes | yes | yes, once you allow them |

iPhone and iPad also have widgets and a Live Activity that shows what the AI is doing.

## Folder or Full PC

You choose for each chat how far the AI may go.

- **Folder** is the careful one. It changes files only in the folder of the chat and asks you before anything else.
- **Full PC** lets it use the whole computer without asking. **It can then delete or change anything that you can.** Use it only for things you would let a stranger with your keyboard do, and keep a backup.

In the settings, *Permissions* makes Full PC ask first for deleting, installing, closing programs, changing Windows' settings, or using mouse and keyboard. A command is judged by its words, so this catches what the AI plainly does and not everything a script may do. Only Folder is a wall.

## Privacy and safety

**What stays on your PC:** models, chats, memory, files and pictures. There is no account with Onyx, and Onyx itself sends no statistics. The agent inside is OpenAI's Codex CLI; it runs here with your own model, without an OpenAI account, and its statistics are off.

**What goes out, and when**

- the installer and the setup download programs and models
- the AI searches the web (DuckDuckGo and Bing) or opens pages when a task needs it, so those sites see the search words and the address of your connection
- an MCP server or website that you connect sees what is sent to it
- alerts in a browser travel through the push service of that browser
- Tailscale sees which of your devices are connected, but not what they say to each other

**What protects it**

- The server listens only on the PC itself. Other devices come in through Tailscale and need your passcode.
- The vault is sealed with AES-256-GCM, and its key exists only on your devices, behind Face ID, Touch ID or Windows Hello. [docs/VAULT.md](docs/VAULT.md) says exactly what it protects against and what it does not.
- What a website says counts as information for the AI, not as an order. No AI follows that perfectly, so keep Folder for work with pages you do not trust.

**Where things are**

| Place | What |
|---|---|
| `Onyx` in your user folder | the programs, and `onyx.json` with your choice of models |
| `.codex` in your user folder | chats, settings and logins. If you use Codex CLI yourself, it keeps its things there too |
| `codex-workspace` in your user folder | uploads, pictures and the folders of chats |
| `models` in your user folder, or the folder that you chose | the models |

**Remove it:** switch off administrator rights in the settings if you turned them on, shut Onyx down, delete the `Onyx` folder and the two entries in the start menu, and turn off the address with `tailscale serve reset`. The other places hold your own things, so look before you delete them.

## When something does not work

| What you see | What helps |
|---|---|
| Windows warns about the file | It is not signed. *More info* shows a way to run it, or build it yourself |
| The first answer takes very long | The model reads its tools and rules first, and the chat shows how far it is. After that it is quick. If it stays slow, press *Choose a model* in the menu and take a smaller one |
| You want another model that is on the PC already | *Choose a model* in the menu: one list each for chat, coding and images. Press it, and the loaded one makes room for it. Every drive is searched by itself, and *Choose a file* points at one that was not found. If it does not start, Onyx goes back to the one before |
| The Windows app is new, but Onyx still behaves as before | `Onyx-Windows-App.zip` is only the window. Onyx itself is in `Onyx-Windows.zip` |
| "Too large for the memory of this computer" | Pick a smaller model, or a smaller version of it (Q4 instead of Q6) |
| "Your PC does not answer" on another device | Is the PC on and awake, and is Tailscale connected on both? |
| Tailscale "waits for you" | Turn on HTTPS certificates and Serve in its admin page, then try again |
| The model stands still | *Restart* in the settings, or `/restart` in a chat |
| Onyx says that the model did not load | It names the reason and has tried the processor without the graphics card already. Press *Choose another model* on the PC and take a smaller one |
| The installer says Onyx is running | Shut it down in the settings and run it again |
| Forgotten what a command is called | Type `/` in the message box |

Something else? Open an [issue](../../issues) and say which device, what you did and what happened. Leave out private chats, addresses and passwords.

## Build it yourself

Every folder builds on its own.

**Windows** (Rust, on Windows)

```
cd apps/windows
cargo build --release --locked
```

The app is `target/release/onyx.exe` and needs no installation. The server is installed from the code with `Install Onyx.cmd`.

**iPhone and iPad** (a Mac with Xcode 27)

```
cd apps/ios-native
TEAM=<your team> PHONE=<your device> ./install.sh
```

`xcrun devicectl list devices` shows the number of your device, and Xcode's settings under *Accounts* show your team. With a free Apple account the app has to be installed again after 7 days.

**Mac** (Apple chip, Xcode 27)

```
cd apps/macos-native
./build.sh Release && ./install.sh
```

The first time it also fetches Codex and checks its hash.

**Android** (JDK 17, the Android SDK, Gradle 8.14)

```
cd apps/android
gradle assembleRelease
```

**Linux** (Node.js 22 or newer)

```
cd apps/linux
npm ci && npm run build
```

### Try it without a model

```
pip install aiohttp
python tools/demo/demo.py
```

Then open http://127.0.0.1:8787. The passcode is `demo-pass`.

## How it is put together

```
your devices  ->  Tailscale  ->  phone_app.py  ->  Codex  ->  codex_proxy.py  ->  llama.cpp
                                 the server        the agent   the relay           the model
```

| Folder | What is in it |
|---|---|
| `server/` | what runs on the PC: `switch.py` turns everything on and off, `phone/` is the server and the web page, and `codex_proxy.py` decides whose turn it is on the model |
| `apps/windows` | Rust and egui |
| `apps/ios-native`, `apps/macos-native` | SwiftUI; the Mac app shares most files with the iPhone |
| `apps/android`, `apps/linux` | the web page as an app, with alerts, files, speech and an address you can change |
| `docs/` | how the [devices](docs/LINK.md) and the [vault](docs/VAULT.md) talk to the PC |
| `tools/` | the demo, and the tests that run on GitHub |

**Tests:** on every push GitHub builds the Windows and Linux apps, runs the Linux app and looks for personal details. Changes to the Android app run it in an emulator, from the sign-in to the alert. The installer is tested by hand on a fresh Windows, up to the first answer of a real model.

**Not tried yet:** Android on a real phone, and AMD or Intel graphics cards.

## Taking part

Ideas, reports and pull requests are welcome. Run `python tools/privacy_check.py` before you push: it finds mail addresses, personal folders, device numbers and keys.

## Made with

[llama.cpp](https://github.com/ggml-org/llama.cpp) runs the models, [Codex CLI](https://github.com/openai/codex) is the agent, [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) draws with [FLUX.2 klein](https://huggingface.co/black-forest-labs/FLUX.2-klein-4B), [faster-whisper](https://github.com/SYSTRAN/faster-whisper) hears and [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) speaks. Onyx is not connected with the makers of any of these.

## Licence

Onyx is under the [MIT licence](LICENSE): use it, change it and share it, as long as the licence text stays with it. The Geist font has [its own licence](apps/ios-native/LiveActivity/Geist-LICENSE.txt), and so do the programs and models that the setup downloads.
