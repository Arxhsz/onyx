# Messages the iPhone app uses for DELIGHT.md 14 to 18 and 22

A proposal by IPHONE, because none of these were defined yet. Whoever builds the server side may change it: then
change it here or say so, and the app follows. Everything missing or unknown is ignored by the app, and a feature
whose first message never comes stays hidden.

## Editing (14)
- App: `{"op":"edit","threadId","turnId", ...the same fields as send}`. `turnId` is the turn of the message that is edited.
- Everyone: `{"type":"reverted","threadId","turnId"}` before the new turn starts: drop that turn and all after it.
- Versions: the user message item carries `"versions":{"at":2,"threads":["<chat of version 1>","<this chat>"]}`.
  '<' and '>' open those chats.
- Live item events need the turn: `params.turnId`, as Codex already sends it.

## Pictures and files already on the PC, used again (14, 16)
- `"media":["<media id>"]` in `send` and `edit`: attach these again. Same ids as `/media/<id>`.

## Three ways to think (15)
- `"think":"instant"|"quick"|"deep"` in `send` and `edit`, only from chats of the chat model.
- `thread` has `"think"` for that chat. `settings` has `"think"` as the default; `{"op":"settings","think":"quick"}` sets it.
- The switch is shown once a `settings` or `thread` message had `think`.

## Pictures from the web (16)
- The tool item carries `"found":[{"media","title","site","link","width","height"}]`. The app loads `/media/<id>?thumb=1` and `/media/<id>`,
  never the foreign address.
- `{"op":"librarySave","media":"<id>"}` keeps one in the Library.

## Memory (18)
- `{"op":"memory"}` -> `{"type":"memory","on":true,"notes":[{"id","text","at","threadId","chat"}]}` (`chat` is the name), also to everyone after a change.
- `{"op":"memorySet","id","text"}`, `{"op":"memoryForget","id"}`, `{"op":"memoryClear"}`, `{"op":"memorySwitch","on":false}`.
- `{"type":"remembered","threadId","id","text"}` shows the quiet line; Undo sends `memoryForget`.

## Pins and deleting (22)
- `{"op":"pin","kind":"chat"|"folder"|"file","id","on"}`. `id` is the thread id, the folder path or the library id.
- `{"type":"pins","chats":[],"folders":[],"files":[]}` after every `list` and after a change.
- `{"op":"delete","threadId"}` -> everyone: `{"type":"deleted","threadId"}`, or an ordinary `error`.