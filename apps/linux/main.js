// Onyx for Linux: a window around the page of your own PC, with alerts, the microphone and an address you can change.
const { app, BrowserWindow, Menu, Notification, dialog, ipcMain, session, shell } = require('electron');
const fs = require('node:fs'), path = require('node:path');
const update = require('./update.js');

const kept = () => path.join(app.getPath('userData'), 'onyx.json');
const load = () => { try { return JSON.parse(fs.readFileSync(kept(), 'utf8')); } catch { return {}; } };
const save = more => fs.writeFileSync(kept(), JSON.stringify({ ...load(), ...more }));
let window, server = process.env.ONYX_SERVER || load().server || '';

/** https anywhere, plain http only on this computer. */
function clean(typed) {
  let url;
  try { url = new URL(typed.includes('://') ? typed.trim() : 'https://' + typed.trim()); } catch { return ''; }
  return url.protocol === 'https:' || url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname) ? url.origin : '';
}
const ours = url => { try { return !!server && new URL(url).origin === server; } catch { return false; } };
const askAddress = why => window.loadFile('address.html', { query: { address: server, why: why || '' } });

function open() {
  const { bounds } = load();
  window = new BrowserWindow({
    width: 1180, height: 800, ...bounds, minWidth: 380, minHeight: 520, backgroundColor: '#000000', title: 'Onyx', icon: path.join(__dirname, 'icon.png'),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, sandbox: true, nodeIntegration: false, spellcheck: true, backgroundThrottling: false },
  });
  const page = window.webContents;
  page.setWindowOpenHandler(({ url }) => { if (/^https?:/.test(url)) shell.openExternal(url); return { action: 'deny' }; });
  page.on('will-navigate', (event, url) => { if (!ours(url)) { event.preventDefault(); if (/^https?:/.test(url)) shell.openExternal(url); } });
  page.on('did-fail-load', (_, code, words, url, main) => { if (main && code !== -3 && ours(url)) askAddress('Your PC does not answer. Is it on, and is Tailscale connected here?'); });
  page.on('context-menu', (_, at) => {
    const items = at.isEditable ? [{ role: 'cut' }, { role: 'copy' }, { role: 'paste' }] : at.selectionText ? [{ role: 'copy' }] : [];
    if (items.length) Menu.buildFromTemplate([...at.dictionarySuggestions.map(word => ({ label: word, click: () => page.replaceMisspelling(word) })), ...items]).popup();
  });
  window.on('close', () => save({ bounds: window.getNormalBounds() }));
  if (server) window.loadURL(server); else askAddress();
}

/** Looks for a new version. `asked`: the person wants an answer in any case. */
let updating = false;
async function updates(asked) {
  if (updating || !app.isPackaged) return asked && dialog.showMessageBox(window, { message: updating ? 'The update is on its way.' : 'This Onyx runs from its code.' });
  const mine = process.env.APPIMAGE, say = (message, detail, buttons = ['OK']) => dialog.showMessageBox(window, { message, detail, buttons, defaultId: 0, cancelId: buttons.length - 1, noLink: true });
  let release;
  try { release = await update.look(app.getVersion(), mine ? '.AppImage' : '.deb'); } catch (problem) { return asked && say('Onyx could not look for updates', problem.message); }
  if (!release) return asked && say(`Onyx ${app.getVersion()} is the newest version.`);
  if (!asked && load().later === release.version) return;
  const detail = `You have ${app.getVersion()}. ` + (mine ? 'The app opens again by itself.' : 'Your software installer opens with it, and asks for your password.');
  if ((await say(`Onyx ${release.version} is here`, detail, ['Update', 'Later'])).response) return save({ later: release.version });
  updating = true;
  try {
    const to = mine || path.join(app.getPath('downloads'), `Onyx-${release.version}.deb`);
    await update.download(release, to, share => window.isDestroyed() || window.setProgressBar(share));
    if (mine) { app.relaunch({ execPath: mine, args: process.argv.slice(1) }); return app.quit(); }
    if (await shell.openPath(to)) await say('The update is downloaded', `Install it with: sudo apt install "${to}"`);
  } catch (problem) { await say('The update did not work', problem.message); }
  finally { updating = false; if (!window.isDestroyed()) window.setProgressBar(-1); }
}

ipcMain.handle('use', async (event, typed) => {
  if (!event.senderFrame.url.startsWith('file:')) return 'Not allowed.';
  const to = clean(String(typed));
  if (!to) return 'That is not an address. It looks like https://name.something.ts.net';
  try {
    const said = await (await fetch(to + '/status', { signal: AbortSignal.timeout(12000) })).json();
    if (typeof said.loggedIn !== 'boolean') throw new Error();
  } catch { return 'Onyx does not answer there. Is that computer on, and is Tailscale connected here?'; }
  server = to;
  save({ server });
  window.loadURL(server);
  return '';
});
ipcMain.on('alert', (event, title, words, chat) => {
  if (!ours(event.senderFrame.url) || !Notification.isSupported()) return;
  const note = new Notification({ title: String(title).slice(0, 120), body: String(words).slice(0, 300), icon: path.join(__dirname, 'icon.png') });
  note.on('click', () => { window.show(); window.focus(); if (/^[\w-]{1,80}$/.test(chat)) window.webContents.send('chat', chat); });
  note.show();
});

if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on('second-instance', () => { if (window.isMinimized()) window.restore(); window.focus(); });
  app.whenReady().then(() => {
    // the page of your PC may use the microphone, the camera, the place and the clipboard; nothing else may use anything
    const fine = ['media', 'geolocation', 'clipboard-sanitized-write', 'clipboard-read', 'fullscreen'];
    session.defaultSession.setPermissionRequestHandler((page, what, answer, more) => answer(ours(more.requestingUrl || page.getURL()) && fine.includes(what)));
    session.defaultSession.setPermissionCheckHandler((_, what, from) => ours(from) && fine.includes(what));
    Menu.setApplicationMenu(Menu.buildFromTemplate([
      { label: 'Onyx', submenu: [{ label: 'Another computer…', click: () => askAddress() }, { label: 'Look for updates…', click: () => updates(true) }, { label: 'About Onyx', click: () => dialog.showMessageBox(window, { message: 'Onyx ' + app.getVersion(), detail: server || 'No computer chosen yet' }) }, { type: 'separator' }, { role: 'quit' }] },
      { role: 'editMenu' },
      { label: 'View', submenu: [{ role: 'reload' }, { type: 'separator' }, { role: 'zoomIn' }, { role: 'zoomOut' }, { role: 'resetZoom' }, { role: 'togglefullscreen' }] },
    ]));
    open();
    window.setMenuBarVisibility(false);  // Alt shows it
    window.setAutoHideMenuBar(true);
    setTimeout(updates, 8000);
    setInterval(updates, 6 * 3600 * 1000);
  });
  app.on('window-all-closed', () => app.quit());
}
