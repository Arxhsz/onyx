// Skills, connected apps, scheduled tasks, undo, previews and hands-free talking. Uses the helpers of app.js.
let skills = null, connectors = null, schedule = null, picked = [], research = false, points = {}, skillOpen = null, study = null;
const showing = title => !$('sheet').hidden && $('sheetTitle').textContent === title;
const typing = () => !!$('sheetBody').querySelector('input:focus, textarea:focus, .editing');
const field = (label, value, about, tag = 'input') => {
  const row = el('label', label, 'own'), f = el(tag);
  f.value = value || ''; f.placeholder = about || '';
  if (tag === 'textarea') f.rows = 5;
  row.append(f);
  row.field = f;
  return row;
};
const small = (b, text) => { b.append(el('small', text)); b.classList.add('noteRow'); return b; };

// Skills

const FROM = {you: 'Added by you', claude: 'From Claude', onyx: 'Comes with Onyx', codex: 'Built in'};
function skillsSheet() {
  if (!skills) { sheet('Skills', [wideLoader(40)]); send({op: 'skills'}); return; }
  sheet('Skills', [el('p', 'Instructions for special jobs, the same kind Claude uses. The AI picks a fitting one by itself, or you choose one with +.', 'note'),
    pick('Add from GitHub', addSkill), pick('Write a skill', () => writeSkill({})),
    ...skills.map(s => { const b = pick(s.name, () => { sheet(s.name, [wideLoader(40)]); send({op: 'skillRead', name: s.name}); }); b.append(el('span', s.on ? '' : 'Off', 'state')); return small(b, FROM[s.from] + ' · ' + s.about); })]);
}
function addSkill() {
  const url = field('GitHub address', '', 'https://github.com/…');
  sheet('Add a skill', [el('p', 'Open the skill’s folder on GitHub and paste its address. It arrives switched off, so you can read it first.', 'note'), url,
    pick('Add', () => { if (url.field.value.trim() && send({op: 'skillAdd', url: url.field.value})) { sheet('Skills', [wideLoader(40)]); send({op: 'skills'}); } }), pick('Back', skillsSheet)]);
}
function writeSkill(s) {
  const name = field('Name', s.name, 'weekly-report'), about = field('When to use it', s.about, 'When I ask for my weekly report'), text = field('What to do', s.text, 'Step by step', 'textarea');
  text.field.rows = 10; name.field.disabled = !!s.name; name.classList.add('editing');
  sheet('Write a skill', [name, about, text, pick('Save', () => { if (send({op: 'skillWrite', name: name.field.value, about: about.field.value, text: text.field.value})) { skills = null; skillsSheet(); } }), pick('Back', skillsSheet)]);
}
function skillSheet(s) {
  const about = (skills || []).find(x => x.name === s.name) || {}, body = s.text.replace(/^\uFEFF?---[\s\S]*?\n---\s*/, '');
  const rows = [el('p', FROM[s.from] + (s.files.length > 1 ? ' · ' + s.files.length + ' files' : ''), 'note'),
    pick(s.on ? 'Switch off' : 'Switch on', () => { send({op: 'skillSet', name: s.name, on: !s.on}); skillsSheet(); })];
  if (s.on) rows.push(pick('Use in this chat', () => { if (!picked.includes(s.name)) picked.push(s.name); chips(); closeSheet(); $('text').focus(); }));
  if (s.from === 'you') rows.push(pick('Change', () => writeSkill({name: s.name, about: about.about, text: body})),
    pick('Remove', () => sheet('Remove this skill?', [el('p', 'Its folder is deleted from the PC, for every device.', 'note'), pick('Remove', () => { send({op: 'skillRemove', name: s.name}); skills = null; skillsSheet(); }, 'danger'), pick('Keep it', skillsSheet)]), 'danger'));
  const text = el('div', undefined, 'agent');
  text.append(...blocks(body));
  if (s.files.length > 1) text.append(el('p', 'Files: ' + s.files.join(', '), 'note'));
  sheet(s.name, [...rows, pick('Back', skillsSheet), text]);
}

// Connected apps

const STATE = {ready: 'Connected', signIn: 'Sign in', keys: 'Needs a key', own: 'Needs an app ID', problem: 'Problem'};
const from = c => [c.state === 'ready' ? c.tools + (c.tools === 1 ? ' tool' : ' tools') : '', c.kind === 'program' ? 'program on the PC' : 'web', c.by === 'AI' ? 'added by the AI' : ''].filter(Boolean).join(' · ');
const ASKS = {changes: 'Ask before it changes something', always: 'Ask every time', never: 'Never ask'};
function appsSheet() {
  if (!connectors) { sheet('MCP servers', [wideLoader(40)]); send({op: 'connectors'}); return; }
  const add = k => { const b = pick(k.name, () => k.signIn === 'own' ? ownApp({...k}) : (send({op: 'connectorAdd', name: k.name, url: k.url}), $('state').textContent = 'Connecting ' + k.name + '…')); return small(b, k.about + (k.signIn === 'open' ? ' · no sign-in' : k.signIn === 'program' ? ' · program on the PC' : k.signIn === 'own' ? ' · needs an app ID you make there' : '')); };
  sheet('MCP servers', [el('p', 'They give the AI more tools and your other apps. Add one here, or ask the AI in a chat to add it. Before it changes anything there, it asks you.', 'note'),
    pick('Add an MCP server', () => ownApp({}, true)), ...(connectors.connected.length ? [el('h3', 'Connected')] : []),
    ...connectors.connected.map(c => { const b = pick(c.name, () => appSheet(c.id)); b.append(el('span', c.on ? STATE[c.state] : 'Off', 'state' + (c.on && c.state !== 'ready' ? ' again' : ''))); return small(b, from(c)); }),
    el('h3', 'Available'), ...connectors.known.map(add)]);
}
function appSheet(id) {
  const c = connectors.connected.find(x => x.id === id);
  if (!c) return appsSheet();
  const set = more => send({op: 'connectorSet', id, ...more});
  const keys = (c.needs || []).map(n => { const f = field(n, '', 'Only this server gets it'); f.field.type = 'password'; f.field.autocomplete = 'off'; f.dataset.key = n; return f; });
  sheet(c.name, [el('p', c.problem || (c.state === 'ready' ? 'Connected.' : c.state === 'keys' ? 'It needs a key from you. The AI never sees it.' : 'Not signed in.'), 'note'), el('p', c.source || c.url, 'note source'),
    ...keys, ...(keys.length ? [pick('Save and connect', () => { if (keys.every(f => f.field.value.trim()) && send({op: 'connectorKeys', id, values: Object.fromEntries(keys.map(f => [f.dataset.key, f.field.value.trim()]))})) { keys.forEach(f => f.field.value = ''); appsSheet(); } })] : []),
    ...(c.state === 'keys' ? [] : c.state === 'own' ? [pick('Enter the app ID', () => ownApp(c))] : c.state !== 'ready' ? [pick(c.state === 'problem' || c.kind === 'program' ? 'Try again' : 'Sign in', () => send({op: 'connectorSignIn', id}))] : []),
    pick(c.on ? 'Switch off' : 'Switch on', () => set({on: !c.on})),
    ...Object.entries(ASKS).map(([k, label]) => pick(label, () => set({ask: k}), c.ask === k ? 'on' : '')),
    ...(c.ask === 'never' ? [el('p', 'The AI can then send, change and delete things in ' + c.name + ' without asking.', 'note')] : []),
    pick('Remove', () => { send({op: 'connectorRemove', id}); appsSheet(); }, 'danger'), pick('Back', appsSheet),
    ...((c.list || []).length ? [el('h3', c.tools + (c.tools === 1 ? ' tool' : ' tools')), ...c.list.map(t => { const row = el('div', t.name, 'tool'); row.append(el('small', t.about + (t.reads ? '' : (t.about ? ' · ' : '') + 'can change things'))); return row; })] : [])]);
  $('sheetBody').dataset.app = id;
}
function ownApp(c, other) {
  const name = field('Name', c.name, other ? 'Optional' : 'My app'), url = field('Address, command or JSON', c.url, 'https://…/mcp, or npx -y package', other ? 'textarea' : 'input'), id = field('App ID (client ID)', '', other ? 'Only if it needs one' : ''), secret = field('App secret', '', 'If it gives you one');
  secret.field.type = 'password'; secret.field.autocomplete = 'off'; name.classList.add('editing');
  sheet(c.name || 'Add an MCP server', [el('p', other ? 'Paste its web address, its command, or the JSON settings from its page. A command runs as a program on your PC, so add only what you trust.' : c.name + ' only lets registered programs in. Create an OAuth client in its developer settings, allow this return address, and enter its ID here:', 'note'),
    ...(other ? [url, name] : [el('p', location.origin + '/connect/done', 'note')]), id, secret,
    pick('Connect', () => { if (send({op: 'connectorAdd', name: name.field.value, url: url.field.value.trim(), clientId: id.field.value.trim(), clientSecret: secret.field.value.trim()})) appsSheet(); }), pick('Back', appsSheet)]);
}
function openSignIn(msg) {  // a tap of its own, or the browser blocks the new window
  const link = el('a', 'Continue to ' + msg.name, 'pick');
  if (!/^https:\/\//.test(msg.url)) return;
  link.href = msg.url; link.target = '_blank'; link.rel = 'noopener noreferrer';
  link.onclick = () => setTimeout(appsSheet, 300);
  sheet('Sign in', [el('p', 'You sign in on ' + new URL(msg.url).hostname + '. Onyx never sees your password.', 'note'), link, pick('Not now', appsSheet)]);
}

// Scheduled tasks

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
function scheduleSheet() {
  if (!schedule) { sheet('Scheduled', [wideLoader(40)]); send({op: 'schedule'}); return; }
  sheet('Scheduled', [el('p', 'The AI does these by itself, each time in a new chat, while the PC is on.', 'note'), pick('New task', () => taskSheet({})),
    ...schedule.map(t => { const b = pick(t.name, () => taskSheet(t)); b.append(el('span', t.running ? 'Running' : t.waits ? 'Waiting until the PC is free' : t.on ? '' : 'Off', 'state')); return small(b, t.words + (t.problem ? ' · ' + t.problem : '')); })]);
}
function taskSheet(t) {
  const when = t.when || {kind: 'daily', time: '08:00', days: []}, two = n => String(n).padStart(2, '0'), day = new Date();
  const name = field('Name', t.name, 'Morning news'), prompt = field('What to do', t.prompt, 'Look up … and give me a short summary.', 'textarea');
  const kind = field('How often', '', '', 'select'), time = field('Time', when.time || '08:00'), date = field('Day', when.date || day.getFullYear() + '-' + two(day.getMonth() + 1) + '-' + two(day.getDate()));
  const every = field('Every how many hours', String(when.every || 4)), which = field('Model', '', '', 'select'), access = field('Access', '', '', 'select'), deep = el('label', undefined, 'own check'), box = el('input');
  for (const [v, l] of [['daily', 'On chosen days'], ['once', 'Once'], ['hours', 'Every few hours']]) kind.field.append(new Option(l, v));
  for (const [v, l] of [['chat', models.chat || 'Chat'], ['coding', models.coding || 'Coding']]) which.field.append(new Option(l, v));
  for (const [v, l] of [['safe', 'Folder: asks you before anything else'], ['full', 'Full PC: never asks']]) access.field.append(new Option(l, v));
  kind.field.value = when.kind; which.field.value = t.model || 'chat'; access.field.value = t.mode || 'safe';
  time.field.type = 'time'; date.field.type = 'date'; every.field.type = 'number'; every.field.min = 1; every.field.max = 168;
  box.type = 'checkbox'; box.checked = !!t.research; deep.append(box, 'Deep research, with a report'); name.classList.add('editing');
  let days = new Set(when.days || []);
  const row = el('div', undefined, 'tabs');
  row.append(...DAYS.map((d, i) => { const b = el('button', d, days.has(i) ? 'on' : ''); b.type = 'button'; b.onclick = () => { days.has(i) ? days.delete(i) : days.add(i); b.classList.toggle('on'); }; return b; }));
  const fit = () => { const k = kind.field.value; row.hidden = k !== 'daily'; date.hidden = k !== 'once'; time.hidden = k === 'hours'; every.hidden = k !== 'hours'; };
  kind.field.onchange = fit; fit();
  sheet(t.id ? 'Task' : 'New task', [name, prompt, kind, row, date, time, every, which, access, deep,
    pick('Save', () => {
      if (!prompt.field.value.trim()) return prompt.field.focus();
      send({op: 'scheduleSet', id: t.id, name: name.field.value, prompt: prompt.field.value, model: which.field.value, mode: access.field.value, research: box.checked, cwd: t.cwd,
        when: {kind: kind.field.value, time: time.field.value, date: date.field.value, days: [...days], every: +every.field.value}});
      scheduleSheet();
    }),
    ...(t.id ? [pick('Run now', () => { send({op: 'scheduleRun', id: t.id}); scheduleSheet(); }), pick(t.on ? 'Pause' : 'Switch on', () => { send({op: 'scheduleOn', id: t.id, on: !t.on}); scheduleSheet(); }),
      ...(t.thread ? [pick('Open the last run', () => { closeSheet(); openChat(t.thread); })] : []), pick('Delete', () => { send({op: 'scheduleRemove', id: t.id}); scheduleSheet(); }, 'danger')] : []),
    pick('Back', scheduleSheet)]);
}

// What a message changed: look at it, preview it, take it back

function planSheet(msg) {
  const does = msg.files.filter(f => f.how !== 'kept'), kept = msg.files.filter(f => f.how === 'kept'), list = (title, rows) => rows.length ? [el('h3', title), ...rows.map(f => el('p', f.name, 'file'))] : [];
  sheet('Undo', [el('p', does.length ? 'The files go back to how they were before this message. Later messages of this chat are undone too. The chat itself stays.' : 'Nothing is left to undo.', 'note'),
    ...list('Put back', does.filter(f => f.how === 'restored')), ...list('Removed, because they were new', does.filter(f => f.how === 'deleted')), ...list('Left alone, because they were changed afterwards', kept),
    ...(does.length ? [pick('Undo ' + does.length + (does.length === 1 ? ' file' : ' files'), () => { send({op: 'undo', threadId, turnId: msg.turnId}); closeSheet(); }, 'danger')] : []), pick('Close', closeSheet)]);
}
function changesSheet(msg) {
  const pre = el('pre', undefined, 'diff');
  for (const line of msg.diff.split('\n')) pre.append(el('span', line + '\n', /^(diff|index|---|\+\+\+|new file|deleted file)/.test(line) ? 'dim' : line[0] === '+' ? 'more' : line[0] === '-' ? 'less' : line[0] === '@' ? 'dim' : ''));
  sheet('Changes', [pre, ...(msg.cut ? [el('p', 'Only the beginning is shown.', 'note')] : [])]);
}
function undone(msg) {
  const state = $('state');
  state.textContent = (msg.back ? 'Put back again: ' : 'Undone: ') + msg.files.length + (msg.files.length === 1 ? ' file. ' : ' files. ') + (msg.failed.length ? 'Not possible for ' + msg.failed.join(', ') + '. ' : '');
  if (!msg.back && msg.files.length) { const b = el('button', 'Put back again'); b.type = 'button'; b.onclick = () => { send({op: 'undoBack', threadId}); state.textContent = ''; }; state.append(b); }
}

function preview(what) {
  if (!send({op: 'preview', threadId, ...what})) return;
  if ($('surf').hidden) openSurf();
}
const CAN_SHOW = /^(html?|svg|css|js|javascript|md|markdown)$/i;
function previewButton(lang, code) {
  if (!CAN_SHOW.test(lang) && !/^\s*(<!doctype html|<html|<svg)/i.test(code)) return null;
  const b = el('button', 'Preview');
  b.type = 'button';
  b.onclick = () => preview({code, lang});
  return b;
}

// Hands-free: it listens, sends when you pause, reads the answer out and listens again. The browser itself recognizes your words, on this device.
// The voice is made on the PC, or by the browser when the PC cannot.

let talk = null, sound = null, orbOn = false, voicePerson = '', voiceOff = localStorage.voiceOff === '1';
function plain(text) {
  return text.replace(/```[\s\S]*?(```|$)/g, ' Code is in the chat. ').replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1').replace(/https?:\/\/\S+/g, '').replace(/^\s*\|.*$/gm, '').replace(/[*_`#>~|]/g, '').replace(/\s+/g, ' ').trim();
}
const fetchVoice = async words => {
  const r = await fetch('/say', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({text: words}), signal: AbortSignal.timeout(12000)});
  return r.status === 200 ? sound.audio.decodeAudioData(await r.arrayBuffer()) : null;
};
/** How loud it is now, 0 to 1. */
function talkLoud() {
  if (!talk) return 0;
  const state = $('talk').dataset.state;
  if (state === 'speaking' && !talk.playing) return speechSynthesis.speaking ? .4 + .3 * Math.sin(performance.now() / 59) * Math.sin(performance.now() / 190) : 0;
  const from = state === 'speaking' ? sound.voice : state === 'listening' ? sound.mic : null;
  if (!from) return 0;
  from.getFloatTimeDomainData(sound.data);
  return Math.min(1, Math.sqrt(sound.data.reduce((sum, v) => sum + v * v, 0) / sound.data.length) * (state === 'speaking' ? 5 : 9));
}
function openSound() {  // inside the tap, or the browser stays silent
  const audio = new AudioContext(), voice = audio.createAnalyser();
  voice.fftSize = 1024;
  voice.connect(audio.destination);
  sound = {audio, voice, mic: null, stream: null, data: new Float32Array(1024)};
  const mine = sound;
  navigator.mediaDevices?.getUserMedia({audio: true}).then(stream => {  // only to see how loud you are
    if (sound !== mine) { stream.getTracks().forEach(t => t.stop()); return; }
    mine.stream = stream;
    mine.mic = audio.createAnalyser(); mine.mic.fftSize = 1024;
    audio.createMediaStreamSource(stream).connect(mine.mic);
  }).catch(() => {});
}
function hush() { if (talk?.playing) { talk.playing.onended = null; talk.playing.stop(); talk.playing = null; } speechSynthesis.cancel(); }

/** Speaks what is new of the answer, sentence by sentence, while it is still being written. */
function speakMore(all) {
  const mine = talk, ready = plain(mine.said).split(/(?<=[.!?…])\s+/);
  if (!all) ready.pop();  // still being written
  if (voiceOff) { if (mine.said) $('talkWords').textContent = plain(mine.said); mine.told = ready.length; return; }
  for (const words of ready.slice(mine.told)) if (/[\p{L}\p{N}]/u.test(words)) mine.line.push({words});
  mine.told = Math.max(mine.told, ready.length);
  if (mine.busy) ahead(mine); else speakNext(mine);
}
/** The PC makes one sentence after the other, so only the next few are asked for. */
function ahead(mine) { if (!mine.pcAway) for (const next of mine.line.slice(0, 3)) next.made ??= fetchVoice(next.words).catch(() => null); }
async function speakNext(mine) {
  const next = mine.line[0], turn = mine.turn;
  if (!next) { mine.busy = false; if (mine.over) listen(); return; }
  mine.busy = true;
  closeEar();  // or it would hear the voice; a tap on the orb interrupts
  ahead(mine);
  const made = await next.made;
  if (talk !== mine || mine.turn !== turn) return;
  mine.line.shift();
  talkState('speaking', next.words);
  const done = () => { if (talk === mine && mine.turn === turn) { mine.playing = null; speakNext(mine); } };
  if (made) {
    const player = mine.playing = sound.audio.createBufferSource();
    player.buffer = made; player.onended = done;
    player.connect(sound.voice); player.start();
  } else {
    mine.pcAway = true;
    const u = new SpeechSynthesisUtterance(next.words), voice = speechSynthesis.getVoices().find(v => v.localService && v.lang.startsWith((navigator.language || 'en').slice(0, 2)));
    if (voice) u.voice = voice;
    u.onend = u.onerror = done;
    speechSynthesis.speak(u);
  }
}
async function startTalk() {
  if (!Speech || $('mic').hidden || !window.speechSynthesis) { $('state').textContent = 'This browser cannot listen on the device itself. Use the Onyx app for hands-free talking.'; return; }
  openSound();
  cue('listen');
  try {
    if (await Speech.available(speech) !== 'available' && !await Speech.install(speech)) throw new Error('the speech model could not be added');
  } catch (e) { sound.audio.close(); sound = null; $('state').textContent = 'Microphone: ' + e.message; return; }
  talk = {thread: threadId, words: '', said: '', timer: 0, line: [], told: 0, turn: 0};
  $('talk').hidden = false; talkButtons();
  if (!orbOn) { orbOn = true; orb($('talkCanvas'), () => ({shape: {listening: 'listen', thinking: 'think', speaking: 'speak'}[$('talk').dataset.state], loud: talkLoud()})); }
  speechSynthesis.speak(new SpeechSynthesisUtterance(''));  // inside the tap, or iOS stays silent later
  fetch('/say', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: '{"text":""}'}).catch(() => {});  // gets the voice ready
  listen();
}
function stopTalk() {
  if (!talk) return;
  clearTimeout(talk.timer);
  hush();
  closeEar();
  cue('heard');
  talk = null;
  sound.stream?.getTracks().forEach(t => t.stop());
  sound.audio.close(); sound = null;
  $('talk').hidden = true;
}
function talkState(state, words) { $('talk').dataset.state = state; $('talkState').textContent = {listening: 'Listening', thinking: 'Thinking', speaking: 'Speaking'}[state]; $('talkWords').textContent = words || ''; }
function listen() {
  if (!talk) return;
  hush();
  Object.assign(talk, {words: '', sent: false, line: [], told: 0, busy: false, over: false, pcAway: false, turn: talk.turn + 1});
  talkState('listening');
  openEar();
}
function closeEar() { const ear = talk.ear; clearTimeout(talk.timer); talk.ear = null; if (ear) { ear.onend = null; ear.stop(); } }
/** A breath in the middle of a sentence is no end, and "and" or "the" plainly goes on. */
const patience = words => /(?:[,…-]|\b(?:and|or|but|so|because|um|uh|like|then|the|an?|to|of|for|with|in|on|my|that|if|is|can|you|i|want))$/i.test(words) ? 3800 : 2400;
/** Also open while it thinks: what you say then is sent as well. */
function openEar() {
  if (!talk || talk.micOff || talk.ear) return;
  const ear = talk.ear = new Speech(), mine = talk;
  Object.assign(ear, {lang: speech.langs[0], processLocally: true, continuous: true, interimResults: true});
  ear.onresult = e => {
    mine.words = [...e.results].map(r => r[0].transcript).join('').trim();
    if (!mine.words) return;
    if ($('talk').dataset.state !== 'listening') { hush(); Object.assign(mine, {line: [], busy: false, turn: mine.turn + 1}); talkState('listening'); }
    $('talkWords').textContent = mine.words;
    clearTimeout(mine.timer);
    mine.timer = setTimeout(() => { mine.sent = true; ear.stop(); }, patience(mine.words));
  };
  ear.onerror = e => { if (e.error !== 'no-speech' && e.error !== 'aborted') { stopTalk(); $('state').textContent = 'Microphone: ' + e.error; } };
  ear.onend = () => {
    if (talk !== mine || mine.ear !== ear) return;
    mine.ear = null;
    if (!mine.sent) return setTimeout(openEar, 200);
    const words = mine.words;
    Object.assign(mine, {said: '', words: '', sent: false, line: [], told: 0, busy: false, over: false, turn: mine.turn + 1});
    if (/^(ok(ay)?,? )?(stop|wait|cancel|never ?mind|hold on|be quiet|stop talking)( it| now| please)?[.!]?$/i.test(words)) { send({op: 'stop', threadId: mine.thread}); return listen(); }
    talkState('thinking', words);
    send({op: 'send', threadId: mine.thread, text: words, mode: $('mode').value, ...(think ? {think} : {})});
    setTimeout(openEar, 200);
  };
  ear.start();
}
function talkEvent(method, p) {
  if (!talk || p.threadId !== talk.thread || $('talk').dataset.state === 'listening') return;
  if (method === 'item/started' && p.item.type === 'commandExecution') $('talkWords').textContent = 'Running ' + (p.item.command || 'a command').split('\n')[0].slice(0, 120);
  if (method === 'item/agentMessage/delta') { talk.said += p.delta || ''; speakMore(false); }
  if (method === 'item/completed' && p.item.type === 'agentMessage') { talk.said = p.item.text; speakMore(true); talk.said = ''; talk.told = 0; }
  if (method === 'turn/completed') {
    talk.over = true;
    if (voiceOff) { const answer = $('talkWords').textContent; listen(); $('talkWords').textContent = answer; } else if (!talk.busy) speakNext(talk);
  }
}
function talkButtons() {
  $('talkMic').textContent = talk?.micOff ? 'Microphone off' : 'Mute me'; $('talkMic').setAttribute('aria-pressed', !!talk?.micOff);
  $('talkVoice').textContent = voiceOff ? 'Voice off' : 'Mute voice'; $('talkVoice').setAttribute('aria-pressed', voiceOff);
  $('talkPerson').hidden = !voicePerson; $('talkPerson').textContent = voicePerson === 'male' ? 'Male' : 'Female';
}
$('talkMic').onclick = () => { talk.micOff = !talk.micOff; if (talk.micOff) closeEar(); else openEar(); talkButtons(); };
$('talkVoice').onclick = () => { voiceOff = !voiceOff; localStorage.voiceOff = voiceOff ? '1' : ''; if (voiceOff && talk.busy) { hush(); Object.assign(talk, {line: [], busy: false, turn: talk.turn + 1}); if (talk.over) listen(); else talkState('thinking'); } talkButtons(); };
$('talkPerson').onclick = () => { voicePerson = voicePerson === 'male' ? 'female' : 'male'; send({op: 'settings', voice: voicePerson}); talkButtons(); };

// Deep research: the plan is in a box at the end of the chat until somebody presses Start

function drawStudy() {
  const follow = atBottom(), old = $('study'), seen = JSON.stringify(study);
  if (!study) { if (old) old.remove(); return; }
  if (old && old.dataset.seen === seen && !old.nextSibling) return;
  const box = el('div', undefined, 'study' + (old ? ' still' : '')), {state, steps, searches, pages: read, now} = study;
  box.id = 'study'; box.dataset.seen = seen;
  const head = el('div', undefined, 'studyHead');
  head.append(icon('M10.500 4a6.500 6.500 0 1 0 .01 0M15.500 15.500L20 20'), el('span', state === 'planning' ? 'Making a plan…' : state === 'running' ? 'Researching…' : 'Deep research'));
  if (state !== 'ready') head.append(el('i', undefined, 'studyRing'));
  box.append(head);
  if (steps && steps.length) {
    const list = el('ol');
    list.append(...steps.map(s => el('li', s)));
    box.append(el('h3', study.title), list);
  }
  if (state === 'running') {
    const count = (n, one, more) => n + ' ' + (n === 1 ? one : more);
    box.append(el('p', count(searches || 0, 'search', 'searches') + ' · ' + count(read || 0, 'page read', 'pages read'), 'studyCount'));
    if (now) box.append(el('p', now, 'studyNow'));
  }
  if (state === 'ready') {
    const row = el('div', undefined, 'studyActs'), act = (label, what, cls) => { const b = el('button', label, cls); b.type = 'button'; b.onclick = what; row.append(b); };
    act('Cancel', () => send({op: 'researchCancel', threadId}));
    act('Edit', () => { $('text').placeholder = 'What should change in the plan?'; $('text').focus(); });
    act('Start research', () => send({op: 'researchStart', threadId}), 'go');
    box.append(row);
  }
  if (old) old.remove();
  $('log').append(box);
  if (follow) toBottom();
}

// News from the PC, and where all of this is found

function moreNews(msg) {
  const here = msg.threadId === threadId;
  if (msg.type === 'skills') { skills = msg.skills; if (showing('Skills')) skillsSheet(); }
  else if (msg.type === 'skill') skillSheet(msg);
  else if (msg.type === 'skillAdded') { $('state').textContent = 'Added. Read it, then switch it on.'; for (const name of msg.names.slice(0, 1)) send({op: 'skillRead', name}); }
  else if (msg.type === 'connectors') { connectors = msg; if ($('state').textContent.startsWith('Connecting')) $('state').textContent = ''; const id = $('sheetBody').dataset.app; if (showing('MCP servers')) appsSheet(); else if (id && !$('sheet').hidden && connectors.connected.some(c => c.id === id && showing(c.name)) && !typing()) appSheet(id); }
  else if (msg.type === 'connectorOpen') openSignIn(msg);
  else if (msg.type === 'schedule') { schedule = msg.tasks; if (showing('Scheduled')) scheduleSheet(); }
  else if (msg.type === 'undoPoints') { if (here) { points = msg.turns; drawCards(); } }
  else if (msg.type === 'changed') { if (here) { points[msg.turnId] = msg; drawCards(); } }
  else if (msg.type === 'research') { if (here) { study = msg.plan; drawStudy(); } }
  else if (msg.type === 'undoPlan') { if (here && showing('Undo')) planSheet(msg); }
  else if (msg.type === 'changes') { if (here && showing('Changes')) changesSheet(msg); }
  else if (msg.type === 'undone') { if (here) undone(msg); }
  else if (msg.type === 'exported') {
    const link = el('a', 'Download', 'pick');
    link.href = '/library/' + msg.id; link.download = msg.name;
    sheet('Saved as a file', [el('p', msg.name + ' is in the library.', 'note'), link]);
  } else return false;
  return true;
}
const foot = document.querySelector('#drawer .foot');
for (const [label, open] of [['Scheduled', () => { schedule = null; scheduleSheet(); }], ['Skills', () => { skills = null; skillsSheet(); }], ['MCP servers', () => { connectors = null; appsSheet(); }]]) {
  const b = el('button', label);
  b.type = 'button';
  b.onclick = () => { $('drawer').hidden = true; open(); };
  foot.prepend(b);
}
Object.assign(COMMANDS, {
  mcp: ['MCP servers: more tools and your other apps', () => { connectors = null; appsSheet(); }], skills: ['Instructions for special jobs', () => { skills = null; skillsSheet(); }],
  scheduled: ['Tasks the AI does by itself', () => { schedule = null; scheduleSheet(); }], research: ['Look into something thoroughly and write a report', text => { research = true; if (text) $('text').value = text; chips(); composerChanged(); $('text').focus(); }],
  talk: ['Talk hands-free', startTalk], export: ['Save this chat as a file', () => { if (send({op: 'export', threadId})) $('state').textContent = 'Saving…'; }]});
const attachMenu = $('attach').onclick;
$('attach').onclick = () => {
  attachMenu();
  const row = (label, shape, action) => { const b = pick(label, () => { closeSheet(); action(); }, 'menuRow'); b.prepend(icon(shape)); return b; };
  $('sheetBody').append(row('Deep research', 'M10.500 4a6.500 6.500 0 1 0 .01 0M15.500 15.500L20 20', () => { research = true; chips(); $('text').focus(); }),
    row('Use a skill', 'M12 3.500l2.300 5.700 5.700 2.300-5.700 2.300L12 19.500l-2.300-5.700L4 11.500l5.700-2.300z', () => { skills = null; skillsSheet(); }),
    row('Talk hands-free', 'M5 10v4M9 6v12M13 8.500v7M17 5v14M21 10v4', startTalk));
};
$('talkEnd').onclick = stopTalk;
$('talkOrb').onclick = () => { const s = $('talk').dataset.state; if (s !== 'listening') listen(); else if (talk?.words && talk.ear) { talk.sent = true; talk.ear.stop(); } };
