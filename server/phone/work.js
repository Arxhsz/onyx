// What a reply is made of (plan, helpers, changed files), projects, and what every chat may do.
let doneWork = {}, projects = null, projectsUsual = '', permissions = null, openProjects = new Set(), projectChats = new Map(), projectShown = null, projectFor = null, unfolded = new Set();
const n1 = (n, word) => n.toLocaleString() + ' ' + word + (n === 1 ? '' : 's');
const ROLE = {reader: 'Reader', coder: 'Coder'};
const TICK = '<svg viewBox="0 0 24 24"><path d="M6.500 12.500l3.700 3.700 7.300-8"/></svg>';

function counts(plus, minus) {
  const box = el('span', undefined, 'counts');
  box.append(el('i', '+' + plus.toLocaleString(), 'came'));
  if (minus) box.append(el('i', '\u2212' + minus.toLocaleString(), 'went'));
  return box;
}
function folding(key, words, open) {
  const b = el('button', words, 'fold' + (open ? ' open' : ''));
  b.type = 'button';
  b.onclick = () => { if (!unfolded.delete(key)) unfolded.add(key); drawCards(); };
  return b;
}
function planBox(turn, plan, live) {
  const box = el('div', undefined, 'plan'), done = plan.filter(s => s.state === 'done').length, key = 'plan ' + turn, open = live || unfolded.has(key);
  if (!live) box.append(folding(key, done === plan.length ? `All ${done} steps done` : `${done} of ${plan.length} steps done`, open));
  if (open) for (const s of plan) {
    const state = !live && s.state === 'now' ? 'open' : s.state, row = el('div', undefined, 'step ' + state), mark = state === 'now' ? loader(18, 'Being done') : el('span', undefined, 'ring');
    if (state === 'done') mark.innerHTML = TICK;
    row.append(mark, el('span', s.text));
    box.append(row);
  }
  return box;
}
/** All sub-agents of this chat, the newest first. */
const agents = () => Object.values(doneWork).flatMap(w => w.helpers || []).sort((a, b) => (b.since || 0) - (a.since || 0));
const running = h => h.state === 'working' || h.state === 'waiting';
const agentName = h => h.name && h.name !== 'Helper' ? h.name : ROLE[h.role] || 'Sub-agent';
const agentWords = h => h.state === 'waiting' ? 'needs your approval' : h.state === 'working' ? h.doing || 'Thinking' : h.state === 'done' ? 'finished' : h.state === 'failed' ? 'did not manage it' : 'stopped';
function agentMark(h, size) {
  if (h.state === 'working') return loader(size, 'Working');
  const mark = el('span', undefined, 'ring ' + (h.state === 'waiting' ? 'asks' : h.state));
  if (h.state === 'done') mark.innerHTML = TICK;
  return mark;
}
function agentStop(h) {
  const stop = el('button', '■', 'halt');
  stop.type = 'button'; stop.setAttribute('aria-label', 'Stop ' + agentName(h));
  stop.onclick = () => send({op: 'helperStop', threadId, id: h.id});
  return stop;
}
function helperBox(helpers) {
  const box = el('div', undefined, 'helpers');
  for (const h of helpers) {
    const row = el('div', undefined, 'helper'), top = el('button', undefined, 'who');
    top.type = 'button'; top.title = 'See what it does';
    top.append(agentMark(h, 17), el('b', agentName(h)), el('span', agentWords(h) + ' · ' + n1(h.steps, 'step')));
    top.onclick = () => showAgent(h.id);
    row.append(top);
    if (running(h)) row.append(agentStop(h));
    box.append(row);
  }
  return box;
}

// The tab beside the chat: what each sub-agent does, step by step.
const agentOpen = new Map();  // id -> what the user chose; otherwise those that work are unfolded
function showAgent(id) { agentOpen.set(id, true); desk.shown = 'agents'; if ($('surf').hidden) openSurf(); else showDesk('agents'); }
const lasted = h => { const s = Math.max(0, Math.round((h.until || Date.now() / 1000) - h.since)); return s < 60 ? s + ' s' : Math.floor(s / 60) + ' min' + (s < 600 && s % 60 ? ' ' + s % 60 + ' s' : ''); };
function agentCard(h) {
  const box = el('section', undefined, 'agent'), head = el('div', undefined, 'helper'), top = el('button', undefined, 'who'), open = agentOpen.get(h.id) ?? running(h);
  top.type = 'button'; top.setAttribute('aria-expanded', open);
  top.append(agentMark(h, 19), el('b', agentName(h)), el('span', [h.name && h.name !== 'Helper' ? ROLE[h.role] : '', n1(h.steps, 'step'), h.since ? lasted(h) : ''].filter(Boolean).join(' · ')));
  top.onclick = () => { agentOpen.set(h.id, !open); drawAgents(); };
  head.append(top);
  if (running(h)) head.append(agentStop(h));
  box.append(head);
  if (!open) { box.append(el('p', running(h) ? agentWords(h) : h.result || agentWords(h), 'brief')); return box; }
  box.append(el('h4', 'Task'), el('p', h.brief || h.task, 'task'));
  if ((h.log || []).length || running(h)) {
    const list = el('div', undefined, 'agentLog');
    for (const row of h.log || []) {
      const line = el('div', undefined, 'step ' + row.state), mark = row.state === 'now' ? loader(15, 'Being done') : el('span', undefined, 'ring ' + ({bad: 'failed', done: 'done'}[row.state] || 'stopped'));
      if (row.state === 'done') mark.innerHTML = TICK;
      line.append(mark, el('span', row.text));
      list.append(line);
    }
    if (running(h) && !(h.log || []).some(r => r.state === 'now')) { const line = el('div', undefined, 'step now'); line.append(h.state === 'waiting' ? agentMark(h) : loader(15, 'Working'), el('span', agentWords(h))); list.append(line); }
    box.append(el('h4', 'What it does'), list);
  }
  if (h.report || h.result) { const said = el('div', undefined, 'report'); rich(said, h.report || h.result); box.append(el('h4', running(h) ? 'What it says' : 'Report'), said); }
  return box;
}
function drawAgents() {
  if ($('surf').hidden || desk.shown !== 'agents') return;
  const box = $('deskBody'), top = box.scrollTop, all = agents(), now = all.filter(running), over = all.filter(h => !running(h));
  if (!all.length) return box.replaceChildren(el('p', 'Onyx starts sub-agents by itself when a part of a task stands alone, or when you ask: “use sub-agents for this”. You can watch each of them here.', 'deskHint'));
  box.replaceChildren(...(now.length ? [el('h3', 'Working now · ' + now.length), ...now.map(agentCard)] : []), ...(over.length ? [el('h3', 'Finished · ' + over.length), ...over.map(agentCard)] : []));
  box.scrollTop = top;
}
setInterval(() => { if (agents().some(running)) drawAgents(); }, 1000);
function filesBox(turn, p) {
  const box = el('div', undefined, 'files'), head = el('div', undefined, 'filesHead'), list = p.list || [], key = 'files ' + turn, all = unfolded.has(key);
  head.append(el('b', n1(p.files, 'file') + ' changed'));
  if (list.length) head.append(counts(list.reduce((n, f) => n + (f.plus || 0), 0), list.reduce((n, f) => n + (f.minus || 0), 0)));
  const act = (label, what) => { const b = el('button', label); b.type = 'button'; b.onclick = what; return b; }, acts = el('span', undefined, 'acts');
  if (p.show && p.show.length) acts.append(act('Preview', () => p.show.length === 1 ? preview({file: p.show[0]}) : sheet('Preview', p.show.map(f => pick(f, () => { closeSheet(); preview({file: f}); })))));
  acts.append(act('Changes', () => { sheet('Changes', [wideLoader(40)]); send({op: 'changes', threadId, turnId: turn}); }),
    act('Undo', () => { sheet('Undo', [wideLoader(40)]); send({op: 'undoLook', threadId, turnId: turn}); }));
  head.append(acts);
  box.append(head);
  for (const f of list.slice(0, all ? undefined : 6)) {
    const row = el('div', undefined, 'file ' + f.how), cut = f.name.lastIndexOf('/');
    row.append(el('span', f.name.slice(cut + 1), 'called'), el('small', [f.how === 'edited' ? '' : f.how, f.name.slice(0, Math.max(cut, 0))].filter(Boolean).join(' · ')));
    if (f.plus != null) row.append(counts(f.plus, f.how === 'new' ? 0 : f.minus));
    box.append(row);
  }
  if (list.length > 6) box.append(folding(key, all ? 'Show less' : list.length - 6 + ' more', all));
  return box;
}

/** One card under the last part of every reply that has something to show. The one of the running reply stands at the end. */
function drawCards() {
  const follow = atBottom(), log = $('log'), nodes = [...log.querySelectorAll('[data-turn]:not(.card)')], live = working && nodes.length ? nodes.at(-1).dataset.turn : '';
  const last = new Map(nodes.map(n => [n.dataset.turn, n]));
  for (const old of log.querySelectorAll('.card')) old.remove();
  for (const turn of new Set([...Object.keys(points), ...Object.keys(doneWork)])) {
    const w = doneWork[turn] || {}, p = points[turn], on = turn === live, parts = [];
    if (w.plan && w.plan.length) parts.push(planBox(turn, w.plan, on));
    if (w.helpers && w.helpers.length) parts.push(helperBox(w.helpers));
    if (p && p.files && !on) parts.push(filesBox(turn, p));
    if (!parts.length || !last.has(turn)) continue;
    const card = el('div', undefined, 'card');
    card.dataset.turn = turn;
    card.append(...parts);
    if (on) log.append(card); else last.get(turn).after(card);
  }
  if (follow) toBottom();
}
let cardsTimer;
const cardsSoon = () => { clearTimeout(cardsTimer); cardsTimer = setTimeout(drawCards, 60); };

// Projects
const projectOf = id => (projects || []).find(p => p.chats.includes(id));

/** The rows above the chat list. `row` makes the row of a chat. */
function projectRows(row, msg) {
  if (!projects || $('search').value.trim()) return [];
  const out = [], head = el('h4', 'Projects', 'projectsHead'), add = el('button', '+');
  add.type = 'button'; add.setAttribute('aria-label', 'New project'); add.onclick = () => projectNew();
  head.append(add);
  out.push(head);
  for (const p of projects) {
    const open = openProjects.has(p.id), box = el('div', undefined, 'project' + (open ? ' open' : '')), name = el('button', p.name), more = el('button', '⋯', 'more');
    name.type = more.type = 'button';
    name.onclick = () => { if (!openProjects.delete(p.id)) { openProjects.add(p.id); send({op: 'projectOpen', id: p.id}); } chatList(threads); };
    more.setAttribute('aria-label', 'Project options'); more.onclick = () => projectSheet(p.id);
    box.append(name);
    if (!open && p.chats.some(c => msg.waiting.includes(c))) box.append(el('span', undefined, 'unread asks'));
    else if (!open && p.chats.some(c => msg.busy.includes(c))) box.append(loader(16, 'Working'));
    else if (!open && p.chats.some(c => (msg.unread || []).includes(c))) box.append(el('span', undefined, 'unread'));
    box.append(more);
    out.push(marked ? pickRow(box, 'projects', p.id, p.name) : box);
    if (!open) continue;
    const known = new Map([...(projectChats.get(p.id) || []), ...msg.threads].map(t => [t.id, t]));
    const inside = p.chats.filter(c => !pins.chats.includes(c) && known.has(c)).map(c => known.get(c)).sort((a, b) => b.updatedAt - a.updatedAt).map(row);
    for (const r of inside) r.classList.add('inside');
    const start = pick('New chat in ' + p.name, () => startIn(p.id), 'inside newInside');
    out.push(start, ...inside);
  }
  return out;
}
function startIn(id) { $('drawer').hidden = true; openProjects.add(id); send({op: 'new', project: id}); }

function projectNew(thread) {
  projectFor = thread || null;
  const name = field('Name', '', 'Tea shop'), about = field('What the AI should know (optional)', '', 'What it is about, and how you want things done', 'textarea');
  name.classList.add('editing');
  let own = false, place = projectsUsual;
  const where = el('p', '', 'note'), tell = () => { where.textContent = own ? place || 'Pick a folder' : 'In ' + place; };
  const kind = own ? 1 : 0, two = el('div', undefined, 'two'), list = el('div', undefined, 'projectDirs');
  list.hidden = true;
  const choice = [['Make a new folder', false], ['Use a folder I have', true]].map(([label, to]) => pick(label, () => {
    own = to; place = own ? '' : projectsUsual; list.hidden = !own; if (own) send({op: 'dirs', path: ''});
    choice.forEach((b, i) => b.classList.toggle('on', !!i === own)); tell();
  }, !!kind === to ? 'on' : ''));
  two.append(...choice);
  projectDirs = msg => {
    if (!list.isConnected || list.hidden) return false;
    place = msg.path; tell();
    const last = f => f.split('\\').filter(Boolean).pop() || f;
    list.replaceChildren(...(msg.parent != null ? [pick('‹ Back', () => send({op: 'dirs', path: msg.parent}))] : []),
      ...[...(msg.path ? [] : msg.shortcuts || []), ...msg.folders].map(f => pick(msg.path ? last(f) : f, () => send({op: 'dirs', path: f}))));
    return true;
  };
  tell();
  const other = pick('Choose another place', () => { list.hidden = !list.hidden; if (!list.hidden) send({op: 'dirs', path: place}); });
  sheet('New project', [name, el('p', 'Folder on your PC', 'label'), two, where, other, list, about, pick('Create project', () => {
    if (own ? !place : !name.field.value.trim()) { $('state').textContent = own ? 'Pick a folder first.' : 'Give it a name first.'; return; }
    send({op: 'projectNew', name: name.field.value.trim(), about: about.field.value, ...(own ? {folder: place} : place !== projectsUsual ? {inside: place} : {}), ...(projectFor ? {threadId: projectFor} : {})});
  }, 'go')]);
}
let projectDirs = () => false;

function projectSheet(id) {
  const p = (projects || []).find(p => p.id === id);
  if (!p) return closeSheet();
  if (!projectShown || projectShown.id !== id) { projectShown = {id}; send({op: 'projectOpen', id}); }
  const name = field('Name', p.name), about = field('What the AI should know', p.about, 'What it is about, and how you want things done', 'textarea'), input = el('input');
  input.type = 'file'; input.multiple = true; input.hidden = true;
  input.onchange = async () => {
    const names = [];
    for (const f of input.files) { const name = await storeFile(f); if (name) names.push(name); }
    if (names.length) { send({op: 'projectAdd', id, files: names}); projectShown = null; projectSheet(id); }
  };
  const list = projectShown.files;
  sheet('Project', [pick('New chat', () => { closeSheet(); startIn(id); }), name, about,
    pick('Save', () => { send({op: 'projectEdit', id, name: name.field.value.trim() || p.name, about: about.field.value}); closeSheet(); }),
    el('p', p.there ? 'Files in ' + p.folder : 'The folder is not there any more: ' + p.folder, 'note'), pick('Add files', () => input.click()), input,
    ...(list ? list.length ? list.slice(0, 100).map(f => { const row = el('div', f.name, 'projectFile'); row.append(el('small', f.size < 1e6 ? Math.ceil(f.size / 1e3) + ' KB' : (f.size / 1e6).toFixed(1) + ' MB')); return row; }) : [el('p', 'Nothing in it yet. What the chats of this project make goes in here.', 'note')] : [wideLoader(30)]),
    pick('Remove project', () => sheet('Remove this project?', [el('p', 'Its chats stay, and so does the folder with all files.', 'note'), pick('Remove', () => { send({op: 'projectRemove', id}); closeSheet(); }, 'danger'), pick('Keep it', closeSheet)]), 'danger')]);
}
/** In the options of a chat. */
const projectPick = id => projects ? [pick('Project…', () => {
  const now = projectOf(id);
  sheet('Move to a project', [el('p', 'From its next message on, the chat works in the folder of the project.', 'note'),
    ...projects.map(p => pick(p.name, () => { send({op: 'projectChat', threadId: id, id: p.id}); closeSheet(); }, now === p ? 'on' : '')),
    pick('New project', () => projectNew(id)), ...(now ? [pick('Take out of the project', () => { send({op: 'projectChat', threadId: id, id: null}); closeSheet(); })] : [])]);
})] : [];

function adminTo(to) {
  const go = () => { send({op: 'settings', rights: {admin: to}}); closeSheet(); };
  if (to === 'off' || permissions.admin === 'free' || permissions.admin === 'ask' && to === 'ask') return go();
  sheet('Administrator rights', [el('p', 'The AI can then change everything on the PC, and a web page or file that tricks it could too. Programs that run under your account could also use the helper. Every command is written down on the PC.', 'note'),
    ...(permissions.admin === 'off' ? [el('p', 'Windows asks once on the PC. Click Yes there.', 'note')] : []), pick(to === 'free' ? 'Allow without asking' : 'Allow, ask each time', go), pick('Cancel', permissionSheet)]);
}

// What every chat may do; the PC keeps it for all devices.
function permissionSheet() {
  if (!permissions) return;
  const set = change => { permissions = {...permissions, ...change}; send({op: 'settings', rights: permissions}); permissionSheet(); };
  sheet('Permissions', [el('p', 'Ask before it buys, sends or deletes in its browser', 'label'),
    ...[['folder', 'Not in Full PC'], ['always', 'Always'], ['never', 'Never']].map(([to, label]) => pick(label, () => set({browser: to}), permissions.browser === to ? 'on' : '')),
    el('p', 'The AI may', 'label'), pick('Search the web and open pages', () => set({web: !permissions.web}), permissions.web ? 'on' : ''),
    pick('Start sub-agents for parts of a task', () => set({helpers: !permissions.helpers}), permissions.helpers ? 'on' : ''),
    ...(permissions.admin === undefined ? [] : [
      el('p', 'Full PC does without asking', 'label'),
      ...[['delete', 'Delete files'], ['install', 'Install and remove programs'], ['system', 'Change Windows settings'], ['close', 'Close programs, restart, shut down'], ['control', 'Use the mouse and keyboard']]
        .map(([key, label]) => pick(label, () => set({[key]: !permissions[key]}), permissions[key] ? 'on' : '')),
      el('p', 'Without the check mark it asks you first. A command is judged by its words, so this does not stop a script that does it later. For chats on the PC.', 'note'),
      el('p', 'Administrator rights in Full PC', 'label'),
      ...[['off', 'Off'], ['ask', 'Ask each time'], ['free', 'Without asking']].map(([to, label]) => pick(label, () => adminTo(to), permissions.admin === to ? 'on' : '')),
      el('p', 'The AI runs commands as administrator without a Windows prompt. Turning off protection, erasing disks and changing accounts always asks.', 'note')]),
    el('p', 'These apply on all your devices, from the next message on. Whether a chat may use the whole PC is chosen at the top of the chat.', 'note')]);
}

// Where this device is, for the AI: only while this browser's own switch is on. The PC's side is where.py.
const shareHere = () => send({op: 'where', id: localStorage.place || 'browser', on: localStorage.location === 'on', name: 'the browser'});
/** The PC asks (`ask`), or a message was just sent and this page may be closed before the AI gets to it. */
function here(ask) {
  if (localStorage.location !== 'on') return;
  const tell = more => { if (localStorage.location === 'on') send({op: 'here', ...(ask ? {ask} : {}), ...more}); };
  navigator.geolocation.getCurrentPosition(
    p => tell({lat: p.coords.latitude, lon: p.coords.longitude, accuracy: p.coords.accuracy, at: p.timestamp / 1000}),
    () => ask && tell({problem: 'the browser did not give a position'}), {timeout: 12000, maximumAge: 30000});
}
function locationSheet(words = '') {
  const on = localStorage.location === 'on';
  const set = to => { localStorage.place ||= 'browser-' + Math.random().toString(36).slice(2, 12); localStorage.location = to; shareHere(); locationSheet(); };
  sheet('Location', [
    pick("Share this device's location", () => on ? set('off') : navigator.geolocation
      ? navigator.geolocation.getCurrentPosition(() => set('on'), () => locationSheet('This browser does not allow it. You can change that in its settings for this page.'))
      : locationSheet('This browser has no location.'), on ? 'on' : ''),
    ...(words ? [el('p', words, 'note')] : []),
    el('p', 'The AI can look up where you are when a question needs it, such as the weather or places nearby. The position goes to your PC when you send a message or the AI asks. The PC forgets it after six hours, but what the AI looked up stays in that chat.', 'note')]);
}

function workNews(msg) {
  if (msg.type === 'work') { if (msg.threadId === threadId) { doneWork = msg.part ? {...doneWork, ...msg.turns} : msg.turns; drawCards(); drawTabs(); drawAgents(); } }
  else if (msg.type === 'projects') { projects = msg.projects; projectsUsual = msg.usual; chatList(threads); }
  else if (msg.type === 'project') { projectChats.set(msg.id, msg.threads); if (projectShown && projectShown.id === msg.id) { projectShown.files = msg.files; if (showing('Project') && !typing()) projectSheet(msg.id); } chatList(threads); }
  else if (msg.type === 'projectMade') { openProjects.add(msg.id); closeSheet(); if (!projectFor) startIn(msg.id); }
  else return false;
  return true;
}
(() => {
  const b = el('button', 'Permissions');
  b.type = 'button';
  b.onclick = () => { $('drawer').hidden = true; permissionSheet(); };
  $('defaultButton').after(b);
  const place = el('button', 'Location');
  place.type = 'button';
  place.onclick = () => { $('drawer').hidden = true; locationSheet(); };
  b.after(place);
})();
