# Onyx Vault

Version 1. Passwords, sign-in tokens and API keys, saved on the PC and usable on every device after Face ID, Touch ID, fingerprint or Windows Hello.

- The PC's server stores only sealed data. It has no key and cannot open an entry. The one exception: a secret that you confirm for the AI's browser passes through its memory on the way into the page (section 4).
- Sealing and opening happen on the device: `windows-app\src\vault.rs` (Windows), `ios-native\HomeAgent\Vault.swift` (iPhone and Mac).
- The web page has no vault: a page served by the PC could be changed by a command on the PC to send the secrets away.
- The AI never gets a secret. It can only ask for one to be filled in.

---

# 1. What it protects against, and what it does not

**Protected**

| Who | Why |
|---|---|
| Someone who copies `onyx-vault.json`, a backup or the disk | Everything in it, names and addresses included, is AES-256-GCM. The key is not in it. |
| A Folder chat | As above, and its accounts are denied the file. |
| A Full PC command that reads files, or signs in to the server as a device | It gets the same sealed data. Entries cannot be moved, swapped or altered unnoticed: vault, entry, version and part are bound into the seal. |
| The server, if a command changed its code | Same. When a device is added, the code travels over your eyes and fingers, not over the server. |
| The AI, chats, logs, memory, Library | No message to or from the model contains a secret. The answer to a request is only "done", "declined" or "failed". |
| Someone with your unlocked phone or PC | Needs the biometric check. |

**Not protected: what a Full PC command could still do**

A Full PC chat runs with the same rights as you and as the Onyx app on that PC. Windows does not separate two programs of the same user. It **can never open the vault from files alone**, but while or after *you* use a secret on that PC it could:

1. **Read a page after filling in.** The password is then in the AI's browser, as if you had typed it. A command could read that browser's memory or its cookies, or the memory of the server that filled it in.
2. Read the clipboard during the 30 seconds after a copy.
3. Watch keys and the screen, for example while you type a new password or the recovery code.
4. Read the Onyx app's memory while the vault is unlocked. The app denies this to other programs of the same user (as KeePassXC does). That stops ordinary tools, not a determined program.
5. **Show its own Windows Hello prompt** and open the vault if you confirm it. Windows lets every program of yours ask for the same Hello key. **Confirm a Hello prompt only right after you pressed something in Onyx yourself.**
6. Replace the Onyx app with a changed one.
7. Read a secret at the moment it is used on this PC, **wherever you confirmed it**: from the server while it fills in a page, from a command it was given to, or from whatever that command writes. This one secret only, not the others.
8. Delete or damage the sealed file. Every device keeps a sealed copy of the last good state and can put it back.
9. **Pretend to be the server** (change its files, or take its place) and send a false fill request with a false address. If you confirm it, that one password is lost. The other entries stay sealed. **Confirm only what fits what you asked for just now.**

What follows from it:

- **For real safety on the PC, do not unlock the vault there while a Full PC chat is running.** The app warns, and uses "each time" instead of "5 minutes" then.
- The iPhone is the safest place to look at and copy secrets: commands on the PC cannot reach its memory, screen or Secure Enclave. But a secret that you confirm there for the AI's browser lands on the PC.
- For important accounts keep two-step sign-in on a different device.

Also visible to anyone with the file: how many entries there are, their approximate size, how often each changed, and the names of your devices.

---

# 2. Keys and seals

Only standard parts: AES-256-GCM, HKDF-SHA256, PBKDF2-HMAC-SHA256, the system's random numbers. Libraries: `ring` on Windows, CryptoKit and CommonCrypto on Apple.

    vault key      32 random bytes, made on the first device. Never stored or sent in plain form.
    sealed value   base64( nonce 12 | ciphertext | tag 16 ), a new random nonce every time
    bound text     UTF-8, joined with "\n":
        entry      onyx-vault/1, <vault>, <entry>, <version>, "card" or "secret"
        recovery   onyx-vault/1, <vault>, recovery
        joining    onyx-vault/1, <vault>, join, <join id>
        on device  onyx-vault/1, <vault>, device
    code key       PBKDF2-HMAC-SHA256(code, salt 16 random bytes, 600000 rounds, 32 bytes)

Ids are 32 lowercase hex digits, versions are decimal numbers.

**An entry has two parts, sealed separately.** `card` is what a list shows; `secret` is opened only when that one entry is used.

    card    {"kind":"login"|"token"|"key"|"note","name","sites":["https://example.com"],"user"}   or {"deleted":true}
    secret  {"secret","notes","otp"}

**Codes** are written in `0123456789ABCDEFGHJKMNPQRSTVWXYZ` (Crockford base32: no I, L, O, U), shown in groups of four. Before use: upper case, spaces and dashes removed, O becomes 0, I and L become 1.

- Recovery code: 28 characters, 140 random bits.
- Joining code: 16 characters, 80 random bits, one use, 10 minutes.

## The key on each device

- **Windows:** a Windows Hello key named `Onyx vault` (`KeyCredentialManager`) signs a fixed random challenge after the check. HKDF over the signature gives the key that seals the vault key. The same way is used by other password managers. The signature exists only after a Hello check. When the vault is set up, the app verifies that it is an RSA PKCS#1 v1.5 signature, which is always the same for the same challenge; otherwise it refuses.
- **iPhone, Mac:** a P-256 key in the Secure Enclave that works only after Face ID or Touch ID with **the faces and fingers enrolled now** (`biometryCurrentSet`). The vault key is sealed to it with HPKE (RFC 9180). If a face or finger is added, the key stops working and the device has to be added again.

The sealed key is a file on that device only. Without a biometric check there is no way in except the recovery code; there is no fallback to a device passcode.

## Unlocking

- **Each time** or **5 minutes**, chosen on the device. "Each time": one check opens the list, and the key is dropped at once; every secret needs its own check.
- Locked at once by: the button, sleep, a locked screen, signing out, and on iPhone leaving the app.

## Adding a device

1. The new device makes a joining code and **shows it**. It sends only its name to the server.
2. On a device that already has the vault: "Add a device", type that code, biometric check. The vault key is sealed with the code and passes through the server.
3. The new device opens it, does its own biometric check, and seals the key for itself.

The server never sees the code, so it can neither read the key nor slip in a vault of its own. A device can also join with the recovery code.

**Removing a device** takes it off the list. It may still hold the key, so if it was lost: "Change the key". That seals everything again under a new vault key and recovery code, and the other devices have to be added again. Passwords that a stolen, unlockable device could show should be changed at their websites.

## Two devices at once

Each change names the version it is based on. If another device was faster, the server refuses, sends the current entry, and the app shows both: keep mine or keep theirs. A deletion is a new version, too. A device remembers the highest version it has seen of each entry and says so when the server shows an older one or loses one.

---

# 3. Messages

Over `/ws`, only for signed-in connections without an `Origin` header. Everything sealed is base64 text. `req` is any text, and comes back in the answer.

| Device sends | Answer |
|---|---|
| `{"op":"vault","vault","since":0}` | `vault` below, only with entries changed after `since`. If `vault` is not the current one or `since` is higher than `rev`, everything (`since` 0) |
| `{"op":"vaultCreate","req","vault","recovery":{"salt","sealed"},"device":{"id","name","system"}}` | `vaultSaved`, or `vaultFailed` if there is a vault already. With `items` (and their `version`) when a device puts its copy back |
| `{"op":"vaultPut","req","vault","items":[{"id","base":3,"card","secret"}]}` | `vaultSaved` or `vaultConflict`. All entries or none. `base` is the version on the server, 0 for a new entry. The seal names version `base`+1, or a higher one given as `"version"` when a device puts back a newer copy |
| `{"op":"vaultRecovery","req","vault","rev","recovery"}` | `vaultSaved`: a new recovery code |
| `{"op":"vaultReplace","req","old","rev","vault","recovery","device","items":[{"id","card","secret"}]}` | `vaultSaved`: a new key |
| `{"op":"vaultJoin","join","name","system"}` | later `vaultAdmitted` |
| `{"op":"vaultAdmit","req","vault","join","sealed","salt"}` | `vaultSaved`; the new device gets `vaultAdmitted` |
| `{"op":"vaultJoined","req","vault","join","device"}` | `vaultSaved`: it worked; the device is listed. Without `join` after using the recovery code |
| `{"op":"vaultForget","req","vault","device"}` | `vaultSaved` |
| `{"op":"vaultFill","ask","origin","user","secret"}` | later `vaultAskGone`. The only message with a secret in plain form |
| `{"op":"vaultFilled","ask","result":"done"\|"declined"\|"failed","code":0}` | none. For a page only "declined" counts |

    {"type":"vault","exists":true,"vault","rev":12,"since":0,"recovery":{...},"items":[{"id","version","rev","card","secret"}],"devices":[{"id","name","system","added"}]}
    {"type":"vaultSaved","req","rev"}          {"type":"vaultFailed","req","message"}
    {"type":"vaultConflict","req","rev","items":[the current ones]}
    {"type":"vaultChanged","rev"}              to the other devices: ask with "since"
    {"type":"vaultJoinAsk","join","name","system"}      {"type":"vaultAdmitted","join","vault","salt","sealed"}
    {"type":"vaultAsk","ask","kind":"page","address":"https://example.com","want","chat"}          to all devices; the first answer counts
    {"type":"vaultAsk","ask","kind":"command","command","variable","want","chat"}                  only to the app on the PC itself
    {"type":"vaultAskGone","ask","result":"done"|"declined"|"failed"}
    {"type":"vaultRisk","computers":["pc"]}      where a Full PC chat is running now; also after every "vault"

**What a device must not believe.** Any program of the user on the PC can sign in and send these messages. So a device never throws away its sealed key or its sealed copy because the server shows another vault, no vault, or fewer entries. It says what is different and offers to put its copy back. After `vaultReplace` the server keeps the file of the old vault as `onyx-vault.old.json`.

---

# 4. Filling in

The model has two tools, `vault_fill` and `vault_run`. Neither returns anything but "done", "declined" or "failed".

**A page.** `vault_fill(want)`, `want` being a word such as "GitHub". It is for the page that is open in the AI's own browser on the PC. All your devices ask you, and you can confirm on any of them.

- The address is the origin of the top page, read from **the browser itself**, not from the model or the page's text. **It reaches your device through the PC's server, so a changed server could show a wrong address.** The sheet says so too. What still holds then: your device sends a secret only if the entry is saved for exactly the address shown.
- Shown in full: scheme, host and port. Foreign letters appear in their `xn--` form.
- Only entries saved for exactly this address are offered. `https` only, except this computer itself. `www.` counts as a different host. To use an entry on a new address, the user edits the entry first.
- Only after the check on that device, it sends this one user name and secret to the PC's server, over the same connection as everything else, for this one request and address. The server uses it once, for the fill step only. It goes to no other device and into no log, notification, file or answer, and it is dropped after use, on an error and when the request ends. Python cannot wipe memory, so traces may stay in the server's memory for a while. The server reads the address again before it fills in. Nothing is filled in if the address changed, and nothing goes into frames of another address.
- Until the page has moved on, the AI's tools must not show the filled field. That is the browser's part.

**A command.** `vault_run(command, want, variable)`. The user sees the exact command and which secret goes in. The app runs it once, itself, with the secret in that environment variable. The output is shown to the user and **not** given to the model, which gets only the exit code. The variable must be capital letters, digits and `_`, and not one that Windows or programs use themselves, such as `PATH`. The command runs with the user's own rights, so approve only what you understand. **If the command starts a script, another program could change that script between the approval and the start.**

A request ends after 5 minutes.

---

# 5. Importing

Chrome, Edge, Firefox and Apple Passwords can export a CSV file. The export in the Safari settings of an iPhone makes a ZIP with one CSV for each profile; Onyx opens that page itself (`SFSafariSettings`) and reads the ZIP in memory (`VaultZip.swift`, `zip_tables` in `vault.rs`). Apple's direct handover between apps (`ASCredentialImportManager`) needs an AutoFill extension, which a free Apple account cannot sign. **The user makes the export**; Onyx does not touch the stores of browsers or of Apple.

1. Choose the file. It is read on that device.
2. The list shows what is new, what is there already and what would change. No passwords are shown.
3. After the check the entries are sealed and sent together.
4. Onyx offers to delete the CSV, because it holds every password in plain text. It is deleted for good, not moved to the Recycle Bin. A copy may remain in OneDrive, iCloud or a backup; Onyx says so if the file lies in such a folder.

---

# 6. On screen

- Copying clears the clipboard after 30 seconds if it still holds that secret, and keeps it out of clipboard history and cloud clipboard.
- Windows: the window is left out of screenshots and recordings while the vault is open. Mac: the same. iPhone: covered in the app switcher and during recording; secrets stay blank in screenshots.
- No secret is written to a log, a setting or an error message.

---

# Added on 25 December 2026

**One vault on all devices.** A new device joins by asking; a device that is already in shows a number, both must match, and Face ID, Touch ID or Windows Hello confirms it. The vault key then travels sealed to the new device's own key, bound to both devices, so the server cannot take part. The test values are in `vault-vectors.json` (`pairing`). The joining code and the recovery code still work.

**Boxes in the chat.** `vault_fill` shows a box: a saved password after the device check, a name and password typed once, 'Sign in myself' (the person gets the controls), or a sign-in window on the PC (Google and others refuse a steered browser). `vault_code` shows a box for a one-time code on all devices, the web page included.

**Codes are sent at once.** The code goes from the person's device into the page, and the server presses the page's own 'Verify' or 'Continue' button right away; the model is not needed for it. Only a plain button of that very site and form counts. Pay, buy, allow or delete buttons are never pressed.

**Limits.** Our reader hides a typed code, but a page that repeats it as ordinary text could show it to the AI; it is short-lived. While a person holds the controls of the browser, the AI waits.
