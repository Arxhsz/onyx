// The setup page: what you want Onyx for, what this computer can do, which models fit, getting them, your passcode, and the start.
const $ = id => document.getElementById(id);
const el = (tag, words, kind) => { const e = document.createElement(tag); if (words !== undefined) e.textContent = words; if (kind) e.className = kind; return e; };
const KINDS = {chat: ['Chat', 'Talking, questions, writing, looking things up on the web'], coding: ['Coding', 'Writing and changing programs and files on this computer'], image: ['Images', 'Making and changing pictures from a description']};
const key = new URLSearchParams(location.hash.slice(1)).get('code') || sessionStorage.setupCode || '';
if (key) { sessionStorage.setupCode = key; history.replaceState(null, '', location.pathname); }
const wanted = new Set(), lists = {}, chosen = {};  // chosen: {kind: a model}; for coding, 'same' means the one for chat
let pc = null, step = 0, folder = '', passcode = '', saved = false, timer = 0;  // saved: the PC has a passcode already

const gb = n => n >= 1e12 ? (n / 2 ** 40).toFixed(1) + ' TB' : (n / 2 ** 30).toFixed(n < 10 * 2 ** 30 ? 1 : 0) + ' GB';
async function ask(what) {
  let reply;
  try { reply = await fetch('/setup/ask', {method: 'POST', headers: {'Content-Type': 'application/json', 'X-Setup-Code': key}, body: JSON.stringify(what)}); }
  catch { throw new Error('The setup is not running any more. Open Onyx server in the start menu: it goes on where it was.'); }
  if (reply.status === 401) throw new Error(pc?.running === undefined ? 'Open Onyx server in the start menu to come back here, or sign in to Onyx first.' : 'You are signed out. Sign in to Onyx again.');
  const body = await reply.json();
  if (body.error) throw new Error(body.error);
  return body;
}

function show(title, about, ...parts) { $('page').replaceChildren(el('h1', title), ...(about ? [el('p', about)] : []), ...parts.filter(Boolean)); }
function foot(words, action, back, off) {
  const row = el('div');
  if (back) { const b = el('button', 'Back', 'link'); b.onclick = back; row.append(b); }
  if (words) { const go = el('button', words, 'go'); go.id = 'go'; go.disabled = !!off; go.onclick = action; row.append(go); }
  $('foot').replaceChildren(row);
}
function at(n) {
  step = n; clearTimeout(timer);
  const count = pc?.running ? 4 : 5;
  $('steps').replaceChildren(...Array.from({length: count}, (_, i) => el('li', undefined, i <= n ? 'done' : '')));
  scrollTo(0, 0);
}
function card(role, on, title, about, size, press) {
  const b = el('button', undefined, 'card'), words = el('span', undefined, 'words');
  b.setAttribute('role', role); b.setAttribute('aria-checked', on);
  words.append(el('b', title)); if (about) words.append(el('small', about));
  b.append(el('span', undefined, 'mark'), words); if (size) b.append(el('span', size, 'size'));
  b.onclick = press; return b;
}
const trouble = e => { const p = el('p', e.message, 'warn'); p.setAttribute('role', 'alert'); return p; };

function kinds() {
  at(0);
  show('What do you want Onyx for?', 'Pick one, two or all of them. You can add the others later in Settings.', ...Object.entries(KINDS).map(([kind, [name, about]]) =>
    card('checkbox', wanted.has(kind), name, about, pc?.now?.[kind] || (kind === 'image' ? pc?.pictures : pc?.running) ? 'Set up' : '', () => { wanted.has(kind) ? wanted.delete(kind) : wanted.add(kind); kinds(); })));
  if (!pc.running) {  // models from an earlier setup, or of another program: chosen with one click, without a download
    if (!lists.here) mine();
    const now = lists.here, all = now.models, line = el('div', undefined, 'line'), note = el('p', now.problem, 'warn'); note.hidden = !now.problem;
    const take = m => {
      const b = card('button', false, m.name, m.why || [m.normal && 'Normal model, not abliterated: it can refuse things', speed(m), m.file].filter(Boolean).join(' · '), gb(m.size), async () => { wanted.clear(); wanted.add('chat').add('coding'); chosen.chat = m; chosen.coding = 'same'; b.disabled = true; await begin(); b.disabled = false; });
      b.removeAttribute('aria-checked'); b.disabled = !!m.why; return b;
    };
    const search = el('button', 'Search all drives', 'soft'), file = el('button', 'Choose a file', 'soft');
    search.onclick = () => mine(true);
    file.onclick = async () => {
      file.disabled = true; note.hidden = false; note.className = 'wait'; note.textContent = 'Choose the model in the window that opens';
      try {
        const got = (await ask({do: 'choose'})).models;
        if (got.length) { now.models = [...got, ...all.filter(m => !got.some(g => g.id === m.id))]; now.problem = ''; kinds(); return; }
        note.hidden = true;
      } catch (e) { note.className = 'warn'; note.textContent = e.message; }
      file.disabled = false;
    };
    search.disabled = now.busy; line.append(search, file);
    const words = now.busy ? el('div', now.everywhere ? 'Looking through all drives. This can take a minute or two' : 'Looking for models that are here already', 'wait')
      : el('p', all.length ? 'Take one of these for chat and coding, and skip the download.' : now.everywhere ? 'No model was found on your drives.' : 'None in the usual places. They can lie somewhere else:');
    $('page').append(el('h2', 'Models on this computer'), words, ...all.slice(0, now.everywhere ? 30 : 12).map(take), line, note);
  }
  if (pc?.back) {
    const b = el('button', 'Go back to the models from before', 'link');
    b.onclick = async () => { b.disabled = true; try { await ask({do: 'back'}); again('Your earlier models are chosen again.'); } catch (e) { $('page').append(trouble(e)); } };
    $('page').append(b);
  }
  foot('Next', models, pc?.running ? () => picker() : null, !wanted.size);
}

const speed = m => ({fast: 'Fast here', good: 'Good speed here', slow: 'Slow here', no: ''})[m.how] || '';
const order = () => Object.keys(KINDS).filter(k => wanted.has(k));

function row(kind, m, best) {
  const parts = [best ? 'Recommended' : '', m.normal ? 'Normal model, not abliterated: it can refuse things' : '', m.here ? 'Already on this computer' : m.tag, speed(m) + (m.speed ? `, about ${m.speed} words a second` : ''), m.eye || m.mmproj ? 'Sees pictures' : ''].filter(Boolean);
  const b = card('radio', chosen[kind]?.id === m.id, m.name, m.why || parts.join(' · '), gb(m.size), () => { chosen[kind] = m; models(); });
  b.disabled = !!m.why;
  return b;
}

async function find(kind) {
  const mine = lists[kind] = {models: [], busy: true};
  try {
    mine.models = (await ask({do: 'find', kind, folder})).models;
    if (!mine.models.length) mine.problem = 'Nothing fits this computer. You can still name a model of your own.';
  } catch (e) { mine.problem = e.message; }
  mine.busy = false;
  if (!chosen[kind] && mine.models.length) chosen[kind] = mine.models[0];
  if (step === 1) models();
}

async function mine(everywhere) {
  const before = lists.here?.models || [];
  lists.here = {models: before, busy: true, everywhere};
  if (everywhere) kinds();
  try { lists.here.models = (await ask({do: 'mine', everywhere})).models; } catch (e) { lists.here.problem = e.message; }
  lists.here.busy = false;
  if (step === 1) models(); else if (step === 0) kinds();
}

function models() {
  const top = step === 1 ? scrollY : 0;
  at(1);
  const card0 = pc.cards[0], facts = el('dl', undefined, 'facts');
  for (const [name, value] of [['Processor', pc.processor], ['Memory', gb(pc.memory)], ['Graphics card', card0 ? `${card0.name}, ${gb(card0.memory)}` : 'None for models, so the processor does the work'], ['Free space', gb(Math.max(...pc.drives.map(d => d.free), 0))]])
    facts.append(el('dt', name), el('dd', value));
  const parts = [facts];
  if (!lists.here) mine();
  for (const kind of order()) {
    const both = kind === 'coding' && wanted.has('chat');
    parts.push(el('h2', wanted.size > 1 ? KINDS[kind][0] : 'Models that fit'));
    if (both && chosen.coding === undefined) chosen.coding = 'same';
    const group = el('div'); group.setAttribute('role', 'radiogroup'); group.setAttribute('aria-label', KINDS[kind][0]);
    if (both) group.append(card('radio', chosen.coding === 'same', 'The same model as for chat', 'Changing between chat and coding takes no time', '', () => { chosen.coding = 'same'; models(); }));
    if (!lists[kind]) find(kind);
    const list = lists[kind], extra = (lists[kind + ' own']?.models || []);
    if (list.busy) group.append(el('div', 'Looking for the best abliterated models for this computer…', 'wait'));
    if (list.problem) group.append(el('p', list.problem, 'warn'));
    const known = new Set(), one = (m, best) => { if (!known.has(m.id)) { known.add(m.id); group.append(row(kind, m, best === true)); } };
    extra.forEach(m => one(m)); list.models.forEach((m, i) => one(m, i === 0));
    if (kind !== 'image') {
      lists.here.models.slice(0, 12).forEach(m => one(m));
      const line = el('div', undefined, 'line'), box = el('input'), go = el('button', 'Add', 'soft'), note = el('p');
      box.placeholder = 'Another model: huggingface.co link, or a file on this computer'; box.setAttribute('aria-label', 'Another model'); box.value = lists[kind + ' words'] || ''; box.spellcheck = false;
      box.oninput = () => { lists[kind + ' words'] = box.value; };
      go.onclick = async () => {
        if (!box.value.trim()) return box.focus();
        go.disabled = true; note.className = 'wait'; note.textContent = 'Checking whether it runs here…';
        try {
          const found = (await ask({do: 'given', kind, words: box.value, folder})).models, good = found.find(m => !m.why);
          lists[kind + ' own'] = {models: [...found, ...extra]}; if (good) chosen[kind] = good; lists[kind + ' words'] = ''; models();
        } catch (e) { note.className = 'warn'; note.textContent = e.message; go.disabled = false; }
      };
      box.onkeydown = e => { if (e.key === 'Enter') go.click(); };
      line.append(box, go); group.append(line, note);
    }
    parts.push(group);
  }
  show('Models for this computer', 'The first one is the best that fits. Bigger models know more, smaller ones answer sooner.', ...parts);
  if (top) { $('page').querySelectorAll(':scope > *').forEach(e => { e.style.animation = 'none'; }); scrollTo(0, top); }
  foot('Next', review, kinds, !order().every(k => chosen[k]));
}

function picks() { const out = {}; for (const k of order()) out[k] = chosen[k] === 'same' ? chosen.chat : chosen[k]; return out; }

function review() {
  at(2);
  const picked = picks(), get = new Map();
  for (const m of Object.values(picked)) if (!m.here) get.set(m.id, m.size);
  const total = [...get.values()].reduce((a, b) => a + b, 0), facts = el('dl', undefined, 'facts');
  for (const [k, m] of Object.entries(picked)) facts.append(el('dt', KINDS[k][0]), el('dd', `${m.name}${m.tag ? ' ' + m.tag : ''}, ${m.here ? 'already here' : gb(m.size)}`));
  const label = el('label', 'Save the models in'), box = el('input', undefined, 'field'); box.id = 'folder'; label.htmlFor = 'folder'; box.value = folder || pc.store; box.spellcheck = false; box.onchange = () => { folder = box.value.trim(); };
  show('Ready to download', total ? `This downloads about ${gb(total)}, and the program that runs the models if it is not here yet. You can stop and go on later; nothing is downloaded twice.` : 'Your models are here already. Only the program that runs them is downloaded if it is missing.', facts, ...(total ? [label, box] : []));
  foot(total ? 'Download and set up' : 'Set up', begin, models);
}

// Onyx is running: which model each kind of work uses. The one that is loaded steps aside for the one that is pressed.
let tab = 'chat', both = null, had = null;
async function models_(what) {
  let r;
  try { r = await fetch('/models', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(what)}); }
  catch { throw new Error('Onyx does not answer right now. One moment.'); }
  if (r.status === 401) throw new Error('You are signed out. Sign in to Onyx again.');
  return r.json();
}
async function picker(what = {}) {
  clearTimeout(timer);
  try { had = await models_(what); } catch (e) { if (!had) { show('Models', '', trouble(e)); foot(); } timer = setTimeout(picker, 2000); return; }
  if (both === null) both = !had.now.coding || had.now.chat?.file === had.now.coding?.file;
  drawPicker();
  if (had.looking || had.loading) timer = setTimeout(picker, 1000);
}
function drawPicker() {
  step = 0; $('steps').replaceChildren();
  const place = scrollY, tabs = el('div', undefined, 'tabs'), load = had.loading, now = had.now[tab];
  tabs.setAttribute('role', 'tablist'); tabs.setAttribute('aria-label', 'What the model is for');
  for (const [kind, [name]] of Object.entries(KINDS)) {
    const b = el('button', name); b.setAttribute('role', 'tab'); b.setAttribute('aria-selected', kind === tab); b.onclick = () => { tab = kind; drawPicker(); }; tabs.append(b);
  }
  const parts = [tabs];
  if (load) {
    const bar = el('div', undefined, 'bar'), fill = el('i'); fill.style.width = (load.percent || 0) + '%'; bar.append(fill);
    parts.push(el('div', `Loading ${load.name}${load.percent ? ' ' + load.percent + '%' : ''}`, 'wait'), bar);
  }
  if (had.problem) { const p = el('p', had.problem, 'warn'); p.setAttribute('role', 'alert'); parts.push(p); }
  if (tab !== 'image') parts.push(card('checkbox', both, 'One model for chat and coding', 'Changing between the two then takes no time', '', () => { both = !both; drawPicker(); }));
  const all = (tab === 'image' ? had.images : had.models) || [], group = el('div'); group.setAttribute('role', 'radiogroup'); group.setAttribute('aria-label', KINDS[tab][0]);
  const same = (a, b) => a && b && a.toLowerCase() === b.toLowerCase();
  if (now?.name && !all.some(m => same(m.file, now.file))) { const b = card('radio', true, now.name, 'In use now', '', () => {}); group.append(b); }
  for (const m of all) {
    const on = same(m.file, now?.file) && (tab === 'image' || !both || same(m.file, had.now.chat?.file) && same(m.file, had.now.coding?.file));
    const b = card('radio', on, m.name, m.why || [on && 'In use now', m.normal && 'Normal model, not abliterated: it can refuse things', speed(m), m.file].filter(Boolean).join(' · '), gb(m.size), () => {
      if (on) return;
      had.loading = {name: m.name}; had.problem = ''; drawPicker(); picker({do: 'use', kinds: tab === 'image' ? ['image'] : both ? ['chat', 'coding'] : [tab], file: m.file});
    });
    b.disabled = !!m.why || !!load; group.append(b);
  }
  parts.push(group);
  if (had.looking) parts.push(el('div', had.everywhere ? 'Looking through all drives. This can take a minute or two' : 'Looking for models on this computer', 'wait'));
  else if (!all.length) parts.push(el('p', tab === 'image' ? 'No other picture model is here. Onyx draws with FLUX.2 klein 4B.' : 'No model was found in the usual places.'));
  const line = el('div', undefined, 'line'), search = el('button', 'Search all drives', 'soft'), file = el('button', 'Choose a file', 'soft'), more = el('button', 'Download another', 'soft');
  search.onclick = () => picker({do: 'everywhere'}); search.disabled = had.looking || !!load; more.onclick = () => kinds(); more.disabled = !!load;
  file.onclick = () => { file.disabled = true; file.textContent = 'A window opened on the PC'; clearTimeout(timer); picker({do: 'choose'}); }; file.disabled = !!load;
  line.append(search, ...(tab === 'image' ? [] : [file]), more); parts.push(line);
  show('Models', tab === 'image' ? 'It is loaded when a picture is made.' : 'Press one. The loaded model makes room for it, and your chats stay.', ...parts);
  $('page').querySelectorAll(':scope > *').forEach(e => { e.style.animation = 'none'; }); scrollTo(0, place);
  foot('Done', () => { location.href = '/'; });
}

async function begin() {
  $('go').disabled = true;
  folder = $('folder')?.value.trim() || folder;
  const chosenNow = Object.fromEntries(Object.entries(picks()).map(([k, m]) => [k, m.here ? {here: true, file: m.file, name: m.name, mmproj: m.mmproj} : {id: m.id}]));
  try { await ask({do: 'start', chosen: chosenNow, folder}); getting(); } catch (e) { $('page').append(trouble(e)); $('go').disabled = false; }
}

// the setup was cut off while it was downloading: the same models again, from where each file ended
async function resume() {
  at(3); show('Going on where it stopped', '', el('div', 'Looking at what is there already', 'wait')); $('foot').replaceChildren();
  try { await ask({do: 'start', ...pc.unfinished}); getting(); } catch (e) { $('page').replaceChildren(el('h1', 'Going on where it stopped'), trouble(e)); foot('Try again', resume, kinds); }
}

const left = s => s == null ? '' : s < 90 ? 'about a minute left' : s < 5400 ? `about ${Math.round(s / 60)} minutes left` : `about ${(s / 3600).toFixed(1)} hours left`;
function getting() {
  at(3);
  const percent = el('div', '0%', 'percent'), bar = el('div', undefined, 'bar'), fill = el('i'), under = el('div', undefined, 'under'), what = el('span', 'Starting'), rate = el('span'), problem = el('p', undefined, 'warn');
  bar.append(fill); bar.setAttribute('role', 'progressbar'); bar.setAttribute('aria-label', 'Download'); under.append(what, rate); problem.hidden = true;
  const parts = [percent, bar, under, problem];
  if (!pc.running && !saved) parts.push(...secret());
  show('Getting everything', pc.running ? 'You can close this page and keep using Onyx. Come back here to see how far it is.' : saved ? 'You can close this page. The download goes on, and Onyx server in the start menu brings you back.' : 'You can use this time to choose your passcode.', ...parts);
  foot('Next', keep, null, true);
  const stop = el('button', 'Stop', 'link'); stop.onclick = async () => { stop.disabled = true; try { await ask({do: 'stop'}); } catch {} };
  $('foot').firstChild.prepend(stop);
  (async function look() {
    let j; try { j = await ask({do: 'state'}); } catch (e) { problem.hidden = false; problem.textContent = e.message; timer = setTimeout(look, 3000); return; }
    const share = j.stage === 'done' ? 100 : j.total ? Math.min(99, Math.floor(100 * j.done / j.total)) : 0;
    percent.textContent = share + '%'; fill.style.width = share + '%'; bar.setAttribute('aria-valuenow', share);
    what.textContent = j.what || ''; rate.textContent = j.stage === 'getting' && j.total ? [`${gb(j.done)} of ${gb(j.total)}`, left(j.left)].filter(Boolean).join(' · ') : '';
    const broke = j.stage === 'failed' || j.stage === 'stopped';
    problem.hidden = !j.problem; problem.textContent = j.problem || '';
    if (broke) { order().every(k => chosen[k]) && order().length ? foot('Try again', review) : j.stage === 'failed' && pc.unfinished ? foot('Try again', resume, kinds) : foot('Start over', kinds); return; }
    getting.done = j.stage === 'done'; ready();
    if (getting.done) { stop.remove(); return; }
    timer = setTimeout(look, 1000);
  })();
}

function secret() {
  const one = el('input', undefined, 'field'), two = el('input', undefined, 'field'), a = el('label', 'Your passcode, 8 characters or more'), b = el('label', 'The same again'), note = el('p', 'You sign in with it on every device. It is only kept on this computer, and nobody can look it up for you.');
  one.type = two.type = 'password'; one.id = 'one'; two.id = 'two'; a.htmlFor = 'one'; b.htmlFor = 'two'; one.autocomplete = two.autocomplete = 'new-password'; one.value = two.value = passcode;
  one.oninput = two.oninput = () => { passcode = one.value.length >= 8 && one.value === two.value ? one.value : ''; note.textContent = one.value && one.value.length < 8 ? 'It needs at least 8 characters.' : two.value && one.value !== two.value ? 'The two are not the same yet.' : 'You sign in with it on every device. It is only kept on this computer, and nobody can look it up for you.'; ready(); };
  return [a, one, b, two, note];
}
function ready() { if ($('go') && step === 3) $('go').disabled = !getting.done || !pc.running && !saved && !passcode; }

// the passcode is written down right away: whatever happens after this, it is there
async function keep() {
  if (!pc.running && !saved) {
    $('go').disabled = true;
    try {
      const r = await (await fetch('/setup/passcode', {method: 'POST', headers: {'Content-Type': 'application/json', 'X-Setup-Code': key}, body: JSON.stringify({passcode})})).json();
      if (r.error) throw new Error(r.error);
      saved = true;
    } catch (e) { $('page').append(trouble(e)); $('go').disabled = false; return; }
  }
  finish();
}

function again(words) {
  at(3);
  show('All set', words + ' Onyx has to restart once to use them. A reply that is still being written is finished first.');
  foot('Restart Onyx', async () => {
    $('go').disabled = true;
    try {
      const r = await (await fetch('/power', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({on: false, restart: true, when: 'done'})})).json();
      if (r.error) throw new Error(r.error);
      location.href = '/';
    } catch (e) { $('page').append(trouble(e)); $('go').disabled = false; }
  }, () => { location.href = '/'; });
}

async function finish() {
  if (pc.running) return again('Your new models are there.');
  at(4);
  const start = card('checkbox', false, 'Start Onyx with Windows', 'It is then ready whenever this computer is on', '', () => { const on = start.getAttribute('aria-checked') !== 'true'; start.setAttribute('aria-checked', on); });
  const net = el('div');
  show('Your other devices', 'Onyx stays on this computer. With Tailscale, a free private network, your phone and laptop reach it from anywhere, and nobody else does.', net, start);
  foot('Start Onyx', async () => {
    $('go').disabled = true;
    try {
      if (start.getAttribute('aria-checked') === 'true') await ask({do: 'startup', on: true});
      const r = await (await fetch('/setup/go', {method: 'POST', headers: {'X-Setup-Code': key}})).json();
      if (r.error) throw new Error(r.error);
      clearTimeout(timer); starting();
    } catch (e) { $('page').append(trouble(e)); $('go').disabled = false; }
  });
  async function look(open, again) {
    clearTimeout(timer);
    let n;
    try { n = await ask({do: 'network', open, again}); } catch (e) { n = {problem: e.message}; }
    if (step !== 4) return;
    $('go').disabled = !!n.busy;
    if (n.busy) { if (net.dataset.words !== n.busy) net.replaceChildren(el('div', n.busy, 'wait')); net.dataset.words = n.busy; timer = setTimeout(look, 1500); return; }
    delete net.dataset.words;
    const go = el('button', n.here ? 'Let my devices in' : 'Set up Tailscale', 'soft'); go.onclick = () => look(true);
    if (n.open) { const p = el('p', 'Your address: '); p.append(el('b', n.address)); return net.replaceChildren(p, el('p', 'Open it on a device that has Tailscale and the same account.')); }
    net.replaceChildren(...(n.problem ? [el('p', n.problem, 'warn')] : []), el('p', n.signedIn ? 'Tailscale is ready.' : n.here ? 'Tailscale is here. You sign in to it in your browser.' : 'This installs Tailscale, under the terms of its makers. Windows asks once, then you sign in to it in your browser.'), go);
  }
  look();
}

function starting() {
  const bar = el('div', undefined, 'bar'), fill = el('i'), note = el('p', 'The model is being loaded. The first time takes the longest.'); bar.append(fill);
  show('Starting Onyx', '', bar, note); $('foot').replaceChildren();
  (async function look() {
    let s = {}; try { s = await (await fetch('/status')).json(); } catch {}
    if (s.percent) fill.style.width = s.percent + '%';
    if (s.problem) {
      note.className = 'warn'; note.textContent = s.problem; bar.hidden = true;
      if (!$('go')) foot('Choose another model', async () => {
        $('go').disabled = true; $('go').textContent = 'The setup opens again';
        try { await fetch('/setup/again', {method: 'POST'}); } catch {}
      });
    }
    if (s.power === 'on' && !passcode) { location.href = '/'; return; }  // it was chosen on an earlier visit: the sign-in asks for it
    if (s.power === 'on') {
      const r = await (await fetch('/login', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({code: key, passcode})})).json();
      if (r.ok) { sessionStorage.removeItem('setupCode'); location.href = '/?tour'; return; }
      note.className = 'warn'; note.textContent = r.error; return;
    }
    setTimeout(look, 1000);
  })();
}

(async () => {
  show('Looking at this computer', '', el('div', 'One moment', 'wait')); at(0);
  try { pc = await ask({do: 'computer'}); } catch (e) { show('Set up Onyx', '', trouble(e)); return; }
  if (pc.running || pc.again && pc.job.stage === 'none') return pc.job.stage === 'getting' ? getting() : pc.running ? picker() : kinds();
  try { saved = (await (await fetch('/status')).json()).passcode === true; } catch {}
  if (pc.job.stage === 'done' && saved) finish();
  else if (pc.job.stage === 'getting' || pc.job.stage === 'done') getting();
  else if (pc.unfinished) resume();
  else kinds();
})();
