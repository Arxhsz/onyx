// Several chats and projects at once, and vibration on devices that have it.
const BUZZ = {pick: 8, send: 12, done: [14, 70, 14], ask: [30, 60, 30], danger: [24, 40, 24, 40, 24]}, canBuzz = 'vibrate' in navigator && matchMedia('(pointer: coarse)').matches;
/** A short vibration. Android browsers have it; Safari does not. */
const buzz = kind => canBuzz && localStorage.buzz !== 'off' && navigator.vibrate(BUZZ[kind]);

let marked = null;  // {chats, projects}: Sets of ids while things are being selected
const many = (n, word) => n + ' ' + word + (n === 1 ? '' : 's');
const inWords = () => [marked.chats.size && many(marked.chats.size, 'chat'), marked.projects.size && many(marked.projects.size, 'project')].filter(Boolean).join(' and ');

function selecting(on, chat) {
  marked = on ? {chats: new Set(chat ? [chat] : []), projects: new Set()} : null;
  buzz('pick');
  chatList(threads);
}

function togglePick(kind, id) {
  if (!marked[kind].delete(id)) marked[kind].add(id);
  buzz('pick');
  chatList(threads);
}

/** Turns a row into one that can be ticked. A chat takes the click on its whole row, a project only on its tick: its name still opens it. */
function pickRow(row, kind, id, name) {
  const on = marked[kind].has(id), tick = el('button', undefined, 'tick' + (on ? ' on' : ''));
  tick.type = 'button';
  tick.setAttribute('role', 'checkbox');
  tick.setAttribute('aria-checked', on);
  tick.setAttribute('aria-label', name);
  const press = e => { e.stopPropagation(); e.preventDefault(); togglePick(kind, id); };
  tick.onclick = press;
  if (kind === 'chats') row.onclick = press;
  row.classList.toggle('picked', on);
  row.querySelector('.more')?.remove();
  row.prepend(tick);
  return row;
}

/** Holding a chat starts selecting, with that chat in it. */
function holdToPick(row, id) {
  let timer = 0, held = false;
  const end = () => clearTimeout(timer);
  row.addEventListener('touchstart', () => { held = false; timer = setTimeout(() => { held = true; selecting(true, id); }, 480); }, {passive: true});
  for (const e of ['touchend', 'touchmove', 'touchcancel']) row.addEventListener(e, end, {passive: true});
  row.addEventListener('contextmenu', e => { if (held || canBuzz) e.preventDefault(); });
}

/** The ids of all chats in the order of the list, so that numbers go from top to bottom. */
const shownChats = () => [...$('chats').querySelectorAll('.chat[data-id]')].map(row => row.dataset.id);

function drawSelect() {
  const bar = $('selectBar'), any = marked && marked.chats.size + marked.projects.size > 0;
  $('drawer').classList.toggle('selecting', !!marked);
  $('selectChats').textContent = marked ? 'Done' : 'Select';
  bar.hidden = !marked;
  if (!marked) return;
  const shown = shownChats(), all = shown.length > 0 && shown.every(id => marked.chats.has(id));
  const act = (label, work, off, cls) => { const b = el('button', label, cls); b.type = 'button'; b.disabled = off; b.onclick = work; return b; };
  bar.replaceChildren(el('span', any ? inWords() : 'Nothing selected'),
    act(all ? 'None' : 'All', () => { marked.chats = new Set(all ? [] : shown); if (all) marked.projects.clear(); buzz('pick'); chatList(threads); }, !shown.length),
    act('Rename', renameMany, !any), act('Move', moveMany, !marked.chats.size || !projects), act('Archive', archiveMany, !marked.chats.size),
    act('Delete', deleteMany, !any, 'danger'));
}

function doMany(what, more) {
  const order = [...new Set([...shownChats(), ...marked.chats])];
  const message = {op: 'many', do: what, chats: order.filter(id => marked.chats.has(id)), projects: (projects || []).filter(p => marked.projects.has(p.id)).map(p => p.id), ...more};
  if (what === 'move' || what === 'archive') message.projects = [];
  if (!send(message)) { $('state').textContent = 'No connection to the PC.'; return; }
  buzz(what === 'delete' ? 'danger' : 'pick');
  closeSheet();
  selecting(false);
}

function renameMany() {
  const name = el('input', undefined, 'name'), tell = el('p', '', 'note'), n = Math.max(marked.chats.size, marked.projects.size);
  name.maxLength = 80;
  name.placeholder = 'New name';
  name.oninput = () => { const s = name.value.trim() || 'Name'; tell.textContent = n > 1 ? `They become “${s}”, “${s} (1)”${n > 2 ? `, “${s} (2)” and so on` : ''}. A name that is taken is skipped.` : 'If the name is taken, it gets a number.'; };
  name.oninput();
  const go = () => name.value.trim() && doMany('rename', {name: name.value});
  name.onkeydown = e => { if (e.key === 'Enter') go(); };
  sheet('Rename ' + inWords(), [name, tell, pick('Rename', go, 'go')]);
  name.focus();
}

function moveMany() {
  sheet('Move ' + many(marked.chats.size, 'chat'), [el('p', 'From their next message on, the chats work in the folder of the project.', 'note'),
    ...projects.map(p => pick(p.name, () => doMany('move', {id: p.id}))), pick('Out of their projects', () => doMany('move', {id: null}))]);
}

function archiveMany() {
  sheet('Archive ' + many(marked.chats.size, 'chat') + '?', [el('p', 'They leave the list but are not deleted.', 'note'), pick('Archive', () => doMany('archive')), pick('Keep them', closeSheet)]);
}

function deleteMany() {
  const inside = new Set((projects || []).filter(p => marked.projects.has(p.id)).flatMap(p => p.chats)), extra = [...inside].filter(id => !marked.chats.has(id)).length;
  const words = [marked.chats.size && 'The selected chats are deleted from the PC, for every device. This cannot be undone. Pictures and files stay in the library.',
    marked.projects.size && 'The folders of the projects and all files in them stay on the PC.'].filter(Boolean).join(' ');
  sheet('Delete ' + inWords() + '?', [el('p', words, 'note'),
    pick(marked.projects.size ? extra ? 'Delete, but keep the other chats of the projects' : 'Delete' : 'Delete for good', () => doMany('delete'), 'danger'),
    ...(extra ? [pick('Delete, with all ' + many(extra + marked.chats.size, 'chat'), () => doMany('delete', {inside: true}), 'danger')] : []),
    pick('Keep them', closeSheet)]);
}

/** What the PC says when it is done. */
function manyDone(msg) {
  const what = {rename: 'Renamed', delete: 'Deleted', archive: 'Archived', move: 'Moved', pin: 'Pinned', unpin: 'Unpinned'}[msg.do] || 'Done';
  const n = [msg.chats && many(msg.chats, 'chat'), msg.projects && many(msg.projects, 'project')].filter(Boolean).join(' and ');
  if (!msg.failed.length) { $('state').textContent = `${what}: ${n || 'nothing'}.`; return; }
  const names = new Map(threads.threads.map(t => [t.id, bare(t.name || t.preview || 'Untitled').trim().slice(0, 60)]));
  sheet(what + ' ' + (n || 'nothing'), [el('p', many(msg.failed.length, 'chat') + ' could not be done:', 'note'),
    ...msg.failed.slice(0, 50).map(f => { const row = el('p', names.get(f.id) || 'A chat', 'why'); row.append(el('small', f.why)); return row; })]);
}

$('selectChats').onclick = () => selecting(!marked);
document.addEventListener('keydown', e => { if (e.key === 'Escape' && marked && $('sheet').hidden) { e.stopPropagation(); selecting(false); } }, true);
