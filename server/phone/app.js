// All model and tool text is added with textContent, so nothing it says can run or draw buttons.
const $ = id => document.getElementById(id);
let ws, threadId = localStorage.thread || null, items = new Map(), recorder, dirPath = '';
let pastes = [], pictures = [], files = [], reused = [], shelf = null, shelfKind = 'all', searchSeq = 0, searchTimer = 0, found = null;
let cwd = '', models = {}, model = '', working = false, loading = false;
let again = [], editing = null, draft = null, pins = {chats: [], folders: [], files: []}, canPin = false, think = '', starts = new Map();
let usage = null, threads = {threads: [], busy: [], waiting: []}, retry, noticeTimer, statsTimer;
let ideas = {greetings: [], ideas: [], words: []}, ideasFor = '', defaultModel = 'last', awaySince = 0;
// Long texts that were pasted. In the message box a short sign stands for each, inside a sent message two invisible marks go around it.
// That way exactly what was pasted becomes a card, however long the rest is. The marks are the same on every device.
const PASTE_IN = '\u2062', PASTE_OUT = '\u2063', bare = text => (text || '').replace(/[\u2062\u2063]/g, '');
const isLong = text => text.length > 300 || text.trim().split('\n').length > 5;
/** What a message is made of: [text, was it pasted]. Nobody types 8000 letters, so older messages keep their card. */
function partsOf(text) {
  const out = [], typed = t => { t = bare(t).trim(); if (t) out.push([t, t.length > 8000]); };
  let at = 0;
  for (const m of text.matchAll(/\u2062([^\u2063]*)(?:\u2063|$)/g)) { typed(text.slice(at, m.index)); if (m[1].trim()) out.push([m[1], true]); at = m.index + m[0].length; }
  typed(text.slice(at));
  return out;
}
function signFor(text) {
  const n = pastes.length ? pastes.at(-1).n + 1 : 1, sign = `[Pasted text #${n} · ${text.length.toLocaleString()} characters]`;
  pastes = [...pastes, {n, sign, text: bare(text)}];
  return sign;
}
const unfold = text => pastes.reduce((t, p) => t.replace(p.sign, () => PASTE_IN + p.text + PASTE_OUT), text);
const foldIn = text => text.replace(/\u2062([^\u2063]*)(?:\u2063|$)/g, (_, inside) => signFor(inside));
/** A sign that was only partly deleted goes as a whole. */
function mendSigns(before, box) {
  const now = box.value, gone = pastes.filter(p => before.includes(p.sign) && !now.includes(p.sign));
  if (!gone.length) return;
  let head = 0, tail = 0;
  while (head < Math.min(before.length, now.length) && before[head] === now[head]) head++;
  while (tail < Math.min(before.length, now.length) - head && before.at(-1 - tail) === now.at(-1 - tail)) tail++;
  let from = head, to = before.length - tail;
  for (const p of gone) { const a = before.indexOf(p.sign), b = a + p.sign.length; if (from < b && to > a) { from = Math.min(from, a); to = Math.max(to, b); } }
  const start = before.slice(0, from) + now.slice(head, now.length - tail);
  box.value = start + before.slice(to);
  box.setSelectionRange(start.length, start.length);
}
function pastedCard(text) {
  const card = el('details', undefined, 'pasted'), top = el('summary'), words = el('span', undefined, 'what');
  top.innerHTML = '<svg class="page" viewBox="0 0 24 24"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M9 13h6M9 17h6"/></svg>';
  words.append(el('b', 'Pasted text'), el('small', text.length.toLocaleString() + ' characters'));
  const show = el('span', undefined, 'show');
  show.innerHTML = '<svg viewBox="0 0 24 24"><path d="M6 9l6 6 6-6"/></svg>';
  top.append(words, show);
  card.append(top, el('pre', text));
  return card;
}

function el(tag, text, cls) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (cls) node.className = cls;
  return node;
}
const send = message => ws && ws.readyState === 1 && (ws.send(JSON.stringify(message)), true);
// The chat follows its newest words until the person scrolls up. Something tall that arrives at once does not end that.
let following = true, gliding = 0, wasAt = 0, wasTall = 0;
const away = () => $('log').scrollHeight - $('log').scrollTop - $('log').clientHeight;
const atBottom = () => following;
const toBottom = () => { following = true; if (!gliding) $('log').scrollTop = $('log').scrollHeight; };
// Straight down, and down only: far away it starts just above the end. The end may move meanwhile.
function glideDown() {
  const log = $('log'), end = () => log.scrollHeight - log.clientHeight, began = performance.now();
  following = true;
  const from = Math.max(log.scrollTop, end() - 1500), mine = gliding = began || 1;
  const step = now => {
    if (gliding !== mine) return;
    const t = Math.min(1, Math.max(0, now - began) / 280);
    log.scrollTop = from + Math.max(0, end() - from) * (1 - (1 - t) ** 3);
    if (t < 1) requestAnimationFrame(step); else { gliding = 0; toBottom(); }
  };
  requestAnimationFrame(step);
}

function copy(button, text) {
  const done = ok => { button.textContent = ok ? 'Copied' : 'Could not copy'; setTimeout(() => { button.textContent = 'Copy'; }, 1500); };
  if (navigator.clipboard) navigator.clipboard.writeText(text).then(() => done(true), () => done(false));
  else done(false);
}

function copyButton(text) {
  const b = el('button', 'Copy');
  b.type = 'button';
  b.onclick = () => copy(b, text());
  return b;
}

// Bold, italic, struck out, code and links, also inside each other. Only http(s) links become links.
function inline(node, text) {
  const pattern = /\\([!-\/:-@[-`{-~])|(`+)([\s\S]*?[^`])\2(?!`)|(\*\*\*|\*\*|~~|\*)(?!\s)([\s\S]*?[^\s\\])\4(?!\*)|(?<![\p{L}\p{N}])(__|_)(?!\s)([\s\S]*?[^\s\\])\6(?![\p{L}\p{N}])|\[([^\]\n]+)\]\(<?([^\s)>]*(?:\([^\s)]*\)[^\s)>]*)*)>?(?:\s+["'][^)]*)?\)|<?(https?:\/\/[^\s<>"']+)>?/gu;
  let last = 0, m;
  const link = (words, url) => {
    let place;
    try { place = new URL(url); } catch { }
    if (!place || !/^https?:$/.test(place.protocol)) return node.append(inline(el('span'), words));
    const a = words === url ? el('a', url) : inline(el('a'), words);
    a.href = url; a.target = '_blank'; a.rel = 'noopener noreferrer'; a.title = url;
    node.append(a);
    if (words !== url && !words.includes(place.host)) node.append(el('small', ' (' + place.host + ')'));
  };
  while ((m = pattern.exec(text))) {
    node.append(text.slice(last, m.index));
    last = pattern.lastIndex;
    if (m[1]) node.append(m[1]);
    else if (m[2]) node.append(el('code', m[2].length > 1 ? m[3].trim() : m[3]));
    else if (m[4] === '***') { const b = el('strong'); b.append(inline(el('em'), m[5])); node.append(b); }
    else if (m[4] || m[6]) node.append(inline(el({'**': 'strong', '__': 'strong', '~~': 'del'}[m[4] || m[6]] || 'em'), m[5] || m[7]));
    else if (m[8]) link(m[8], m[9]);
    else {
      const url = m[10].replace(/[.,;:!?*)\]]+$/, end => (end.startsWith(')') && m[10].includes('(') ? ')' : ''));
      link(url, url);
      last = m.index + (m[0][0] === '<' && m[0].endsWith('>') ? m[0].length : m[0].indexOf(url) + url.length);
      pattern.lastIndex = last;
    }
  }
  node.append(text.slice(last));
  return node;
}

// The cells of a table's row; a line inside code or after a backslash does not divide them
function cells(line) {
  const out = [];
  let cell = '', code = false;
  const bare = line.trim().replace(/^\|/, '');
  for (let i = 0; i < bare.length; i++) {
    if (bare[i] === '\\' && bare[i + 1] === '|') { cell += '|'; i++; }
    else if (bare[i] === '|' && !code) { out.push(cell.trim()); cell = ''; }
    else { if (bare[i] === '`') code = !code; cell += bare[i]; }
  }
  if (cell.trim()) out.push(cell.trim());
  return out;
}

function blocks(text) {
  const out = [], lines = Tidy.tidy(text).split('\n');
  let para = [], list = null, point = null;
  const flush = () => { if (para.length) out.push(inline(el('p'), para.join('\n'))); para = []; list = point = null; };
  const ruled = line => /^[|\-: ]+$/.test((line || '').trim()) && line.includes('|') && line.includes('-');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    let m;
    if ((m = Tidy.fence(line))) {
      flush();
      const code = [], deep = /^ */.exec(line)[0].length;
      while (++i < lines.length && !Tidy.closes(m, lines[i])) code.push(lines[i].replace(new RegExp('^ {0,' + deep + '}'), ''));
      const box = el('div', undefined, 'code'), head = el('div'), body = code.join('\n');
      head.append(el('span', m[2].split(/[ {,]/)[0] || 'code'), ...[previewButton(m[2].split(/[ {,]/)[0], body)].filter(Boolean), copyButton(() => body));
      box.append(head, el('pre', body));
      out.push(box);
    } else if ((m = /^\s*(#{1,6})\s+(.*?)\s*#*\s*$/.exec(line))) {
      flush(); out.push(inline(el(m[1].length < 3 ? 'h2' : 'h3'), m[2]));
    } else if (para.length && /^={3,}\s*$/.test(line)) {
      const words = para.join(' ');
      para = []; flush(); out.push(inline(el('h2'), words));
    } else if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
      flush(); out.push(el('hr'));
    } else if ((m = /^(\s*)(?:([-*+•])|(\d{1,4})[.)])\s+(.*)/.exec(line))) {
      const tag = m[3] ? 'OL' : 'UL', deep = Math.min(4, m[1].replace(/\t/g, '    ').length >> 1);
      if (!list || list.tagName !== tag || list.deep !== deep) {
        flush(); list = el(tag); list.deep = deep;
        if (m[3]) list.start = +m[3];
        if (deep) list.style.marginLeft = deep * 18 + 'px';
        out.push(list);
      }
      const task = /^\[([ xX])\](?=\s|$)\s*/.exec(m[4]);
      point = {node: el('li', undefined, task ? 'task' : ''), text: task ? (task[1] === ' ' ? '☐ ' : '☑ ') + m[4].slice(task[0].length) : m[4]};
      list.append(inline(point.node, point.text));
    } else if (line.includes('|') && ruled(lines[i + 1])) {
      flush();
      const table = el('table'), wrap = el('div', undefined, 'scroll'), wide = cells(line).length;
      const row = (source, tag) => { const tr = el('tr'), all = cells(source); while (all.length < wide) all.push(''); all.forEach(c => tr.append(inline(el(tag), c))); table.append(tr); };
      row(line, 'th');
      for (i += 2; i < lines.length && lines[i].includes('|'); i++) row(lines[i], 'td');
      i--;
      wrap.append(table); out.push(wrap);
    } else if (/^\s*>/.test(line)) {
      flush();
      const quote = [];
      for (; i < lines.length && /^\s*>/.test(lines[i]); i++) {
        const words = lines[i].replace(/^[\s>]+/, ''), note = /^\[!(\w+)\]\s*$/.exec(words);
        quote.push(note ? '**' + note[1][0].toUpperCase() + note[1].slice(1).toLowerCase() + '**' : words.replace(/^[-*+]\s+/, '• ').replace(/^#+\s+/, ''));
      }
      i--;
      out.push(inline(el('blockquote'), quote.join('\n').trim()));
    } else if (!line.trim()) { if (para.length) flush(); else { list = null; } }
    else if (!para.length && point && /^\s{2,}\S/.test(line)) {
      point.text += '\n' + line.trim();  // a point goes on in the next line
      point.node.replaceChildren(); inline(point.node, point.text);
    } else { if (list || point) flush(); para.push(line); }
  }
  flush();
  return out;
}

function rich(node, text) {
  node.replaceChildren(...blocks(text));
  if (text.trim()) {
    const row = el('div', undefined, 'actions');
    row.append(copyButton(() => node.raw));
    node.append(row);
  }
}

// While a reply streams, redraw at most once per frame
function redraw(node) {
  if (node.queued) return;
  node.queued = true;
  setTimeout(() => requestAnimationFrame(() => {
    node.queued = false;
    const follow = atBottom(), began = performance.now();
    rich(node, node.raw);
    if (follow) toBottom();
    node.pause = Math.min(1000, Math.max(33, (performance.now() - began) * 4));
  }), node.pause || 0);
}

// The command itself, without the program that carries it out.
function shortCommand(command) {
  const inner = /(?:powershell|pwsh)/i.test(command) && /\s-c(?:ommand)?\s+([\s\S]+)$/i.exec(command) || /^\S*\/(?:zsh|bash|sh) -l?c ([\s\S]+)$/.exec(command);
  return inner && inner[1].replace(/^["'\s]+|["'\s]+$/g, '') || command;
}

function describe(item) {
  if (item.type === 'commandExecution')
    return [item.title || shortCommand(item.command), shortCommand(item.command) + '\n\n' + (item.aggregatedOutput || item.status || '')];
  if (item.type === 'mcpToolCall') {
    const out = (item.result && item.result.content || []).map(c => c.text || '[' + c.type + ']').join('\n');
    return [item.title ? item.title : item.tool === 'remember' ? 'Memory: ' + (item.arguments && item.arguments.note || '') : 'Tool: ' + item.server + ' / ' + item.tool,
            JSON.stringify(item.arguments) + '\n\n' + (out || (item.error && item.error.message) || item.status)];
  }
  if (item.type === 'fileChange')
    return ['File change (' + item.status + ')', (item.changes || []).map(c => c.path + '\n' + c.diff).join('\n\n')];
  if (item.type === 'reasoning') {
    const text = [...item.summary || [], ...item.content || []].map(p => p.text || p).filter(p => typeof p === 'string').join('\n\n').trim();
    return text ? ['Thought', text] : null;
  }
  if (item.type === 'collabAgentToolCall') {
    const task = (item.prompt || '').trim(), first = task.split('\n')[0].slice(0, 90);
    return [{spawnAgent: 'Sub-agent: ' + (first || 'started'), wait: 'Waiting for the sub-agents', closeAgent: 'Sub-agent closed'}[item.tool] || 'Message to a sub-agent: ' + first, task || item.status];
  }
  if (item.type === 'imageView') return ['Looked at a picture', ''];
  return [item.type, JSON.stringify(item, null, 1)];
}

// Pictures and files in a chat come by id. The size is known beforehand, so nothing moves when they arrive.
function pictureTile(c) {
  const b = el('button', undefined, 'shot');
  b.type = 'button';
  const gone = () => { b.replaceChildren(el('span', 'No longer on the PC')); b.classList.add('gone'); b.onclick = null; };
  if (!c.media || !c.width) { gone(); return b; }
  const img = el('img');
  img.width = c.width; img.height = c.height;
  img.loading = 'lazy'; img.decoding = 'async'; img.alt = 'Picture';
  img.style.aspectRatio = c.width + ' / ' + c.height;
  img.onerror = gone;
  img.src = '/media/' + c.media + '?thumb=1';
  b.append(img);
  b.dataset.media = c.media;
  b.setAttribute('aria-label', 'Open picture');
  b.onclick = () => {  // all pictures of the chat, in their order
    const all = [...new Set([...$('log').querySelectorAll('.shot[data-media]:not(.gone)')].map(s => s.dataset.media))];
    if (!all.includes(c.media)) all.push(c.media);
    gallery(all.map(id => ({src: '/media/' + id, small: '/media/' + id + '?thumb=1', name: 'picture'})), all.indexOf(c.media));
  };
  return b;
}

function fileTile(f) {
  if (f.size === undefined) return el('span', f.name + ' · no longer on the PC', 'fileTile');
  const a = el('a', f.name, 'fileTile');
  a.href = '/media/' + f.media;
  a.download = f.name;
  a.append(el('small', bytes(f.size)));
  return a;
}

// What a message had with it, so that it can be sent again
const withIt = item => (item.content || []).flatMap(c => c.type === 'text' ? (c.files || []).filter(f => f.size !== undefined).map(f => ({media: f.media, name: f.name}))
  : c.media && c.width ? [{media: c.media, name: 'Picture'}] : []);
const saidIn = item => (item.content || []).filter(c => c.type === 'text').map(c => c.plain ?? c.text).join('\n\n');

function startEdit(item, turn) {
  if (working) { $('state').textContent = 'Stop the reply first, then edit the message.'; return; }
  if (!editing) editing = {kept: {text: $('text').value, pastes, pictures, files, reused, again}};
  editing.turn = turn;
  pastes = []; pictures = []; files = []; reused = []; again = withIt(item);
  $('text').value = foldIn(saidIn(item));
  $('editing').hidden = false;
  chips(); composerChanged(); $('text').focus();
}

function stopEdit() {
  if (!editing) return;
  const kept = editing.kept;
  editing = null;
  $('editing').hidden = true;
  $('text').value = kept.text;
  ({pastes, pictures, files, reused, again} = kept);
  chips(); composerChanged();
}

function messageMenu(item, turn) {
  const text = saidIn(item), rows = [];
  if (canPin && turn) rows.push(pick('Edit', () => { closeSheet(); startEdit(item, turn); }));
  if (text) { const b = pick('Copy', () => copy(b, text)); rows.push(b); }
  if (rows.length) sheet('Message', rows);
}

function mine(bubble, item, turn) {
  const box = el('div', undefined, 'mine'), line = el('div', undefined, 'mineLine');
  const first = turn && (!starts.has(turn) || starts.get(turn) === item.id);
  if (first) starts.set(turn, item.id);
  if (first && canPin) {
    const pencil = el('button', undefined, 'pencil');
    pencil.type = 'button';
    pencil.setAttribute('aria-label', 'Edit message');
    pencil.append(icon('M5 19l.9-3.8L16.6 4.5a1.9 1.9 0 0 1 2.7 2.7L8.7 18z'));
    pencil.onclick = () => startEdit(item, turn);
    line.append(pencil);
  }
  let held = 0;
  const let_go = () => clearTimeout(held);
  bubble.addEventListener('touchstart', e => { let_go(); if (e.touches.length === 1) held = setTimeout(() => messageMenu(item, first ? turn : null), 480); }, {passive: true});
  for (const type of ['touchend', 'touchmove', 'touchcancel']) bubble.addEventListener(type, let_go, {passive: true});
  line.append(bubble);
  box.append(line);
  const v = item.versions;
  if (first && v && v.threads.length > 1) {  // one that joined a running reply belongs to the first
    const row = el('div', undefined, 'versions');
    const step = (label, about, to) => {
      const b = el('button', label);
      b.type = 'button'; b.disabled = !to;
      b.setAttribute('aria-label', about);
      b.onclick = () => openChat(to);
      return b;
    };
    row.append(step('‹', 'Older version', v.threads[v.at - 2]), el('span', v.at + '/' + v.threads.length), step('›', 'Newer version', v.threads[v.at]));
    box.append(row);
  }
  return box;
}

// Pictures the AI found on the web. They come from the PC, never from the foreign address.
function foundRow(list) {
  const row = el('div', undefined, 'foundRow');
  row.append(...list.map(p => {
    const b = el('button', undefined, 'foundOne'), img = el('img');
    b.type = 'button';
    img.width = p.width; img.height = p.height; img.loading = 'lazy'; img.alt = p.title || 'Picture';
    img.style.aspectRatio = p.width + ' / ' + p.height;
    img.src = '/media/' + p.media + '?thumb=1';
    b.append(img, el('small', p.site || ''));
    b.onclick = () => {
      const full = el('img', undefined, 'full'), link = el('a', 'Open the page: ' + (p.site || 'source'), 'pick');
      full.src = '/media/' + p.media; full.alt = p.title || 'Picture';
      full.style.aspectRatio = img.style.aspectRatio;
      const nodes = [full, el('p', p.title || '', 'note')];
      if (/^https?:\/\//.test(p.link || '')) { link.href = p.link; link.target = '_blank'; link.rel = 'noopener noreferrer'; nodes.push(link); }
      nodes.push(pick('Use in this chat', () => { if (!again.some(a => a.media === p.media)) again.push({media: p.media, name: p.title || 'Picture'}); chips(); closeSheet(); $('text').focus(); }),
        pick('Save to the library', () => { send({op: 'librarySave', media: p.media}); closeSheet(); }));
      sheet('Picture', nodes);
    };
    return b;
  }));
  return row;
}

// A message was edited: its turn and everything after it leave the screen
function takeBack(turn) {
  delete $('log').dataset.seen;
  const from = [...$('log').querySelectorAll('[data-turn]')].find(n => n.dataset.turn === turn);
  if (!from) return send(openOp(threadId));
  const at = pages.findIndex(p => p.node.contains(from));
  const gone = [...from.parentElement.children].slice([...from.parentElement.children].indexOf(from));
  for (const p of pages.splice(at + 1)) { gone.push(...p.node.children); p.node.remove(); }
  for (const [id, node] of items) if (gone.includes(node)) items.delete(id);
  for (const node of gone) { starts.delete(node.dataset.turn); node.remove(); }
  clearAsks();
}

function show(item, turn) {
  const empty = $('log').querySelector('.suggest');
  if (empty) empty.remove();
  const follow = !loading && atBottom();
  let node;
  if (item.type === 'contextCompaction') node = el('div', 'Earlier messages were summarized to make room', 'madeRoom');
  else if (item.type === 'userMessage') {
    if (!loading) arrived();
    node = el('div', undefined, 'me');
    const bubble = node;
    for (const c of [...(item.content || [])].sort((a, b) => (a.type === 'text') - (b.type === 'text'))) {  // the pictures above the words, as while it was sent
      if (c.type === 'skill') { node.append(el('small', c.name === 'deep-research' ? 'Deep research' : 'Skill: ' + c.name, 'usedSkill')); continue; }
      if (c.type !== 'text') { node.append(pictureTile(c)); continue; }
      const text = c.plain ?? c.text;
      for (const [part, long] of partsOf(text)) node.append(long ? pastedCard(part) : el('div', part));
      node.append(...(c.files || []).map(fileTile));
    }
    node = mine(bubble, item, turn);
  } else if (item.type === 'agentMessage') {
    node = el('div', undefined, 'agent');
    node.raw = item.text || '';
    rich(node, node.raw);
  } else {
    const parts = describe(item);
    if (!parts) { if (items.has(item.id) && items.get(item.id).auto !== undefined) items.get(item.id).open = false; return; }
    node = el('details');
    node.append(el('summary', parts[0]));
    if (item.status === 'inProgress' && working) { node.classList.add('runs'); node.firstChild.prepend(loader(15, 'Running')); }
    if (parts[1]) {
      const pre = el('pre', parts[1].slice(0, 6000));
      node.append(pre);
      if (item.outputCut || parts[1].length > 6000) {
        const all = el('button', 'Show everything', 'all');
        all.type = 'button';
        all.onclick = () => {
          if (item.outputCut) { all.textContent = 'Loading…'; send({op: 'output', threadId, itemId: item.id}); }
          else { pre.textContent = parts[1]; all.remove(); }
        };
        node.append(all);
      }
    }
    const seen = item.type === 'imageView' ? [item] : (item.result && item.result.content || []).filter(c => c.type === 'image' && c.media);
    if (seen.length) { node.append(...seen.map(pictureTile)); node.open = true; }
    // what opened by itself while it ran closes again; what you opened stays open
    if (item.found && item.found.length) {
      const box = el('div', undefined, 'foundBox');
      box.append(node, foundRow(item.found));
      node = box;
    } else if (items.has(item.id)) node.open = !!seen.length || (items.get(item.id).open && !items.get(item.id).auto);
  }
  if (turn) node.dataset.turn = turn;
  if (!loading && !items.has(item.id)) node.classList.add('new');
  if (items.has(item.id)) items.get(item.id).replaceWith(node);
  else (target || newestPage()).append(node);
  items.set(item.id, node);
  if (follow) toBottom();
}

// A long chat is kept in pages. Only those near the screen are drawn; the others keep their height and are fetched again.
let pages = [], target = null;
const PAGE = 30, NEAR = 2500, FAR = 6000;

function newestPage() {
  if (!pages.length) {
    pages = [{cursor: null, earlier: null, drawn: true, node: el('div', undefined, 'page')}];
    $('log').append(pages[0].node);
  }
  return pages[pages.length - 1].node;
}

function drawPage(page, turns) {
  loading = true;
  target = page.node;
  page.node.replaceChildren();
  for (const turn of turns) for (const item of turn.items) show(item, turn.id);
  target = null;
  loading = false;
  // what the chat has in it by now needs no second place
  const said = turns.flatMap(t => t.items).filter(i => i.type === 'userMessage').map(i => (i.content || []).map(c => c.text || '').join('\n'));
  for (const o of outHere()) if (o.sent && (!o.body.text || said.some(words => words.includes(o.body.text)))) arrived(o);
  page.drawn = true;
  page.asked = false;
  page.node.style.height = '';
}

function forget(page) {
  page.node.style.height = page.node.offsetHeight + 'px';
  for (const [id, node] of items) if (page.node.contains(node)) items.delete(id);
  page.node.replaceChildren();
  page.drawn = false;
}

function lookAround() {
  const log = $('log');
  if (!pages.length || !log.clientHeight) return;
  const top = log.scrollTop, bottom = top + log.clientHeight, oldest = pages[0];
  for (const page of pages.slice(0, -1)) {
    const start = page.node.offsetTop - log.offsetTop, end = start + page.node.offsetHeight;
    const away = Math.max(start - bottom, top - end);
    if (page.drawn && away > FAR) forget(page);
    else if (!page.drawn && !page.asked && away < NEAR) page.asked = send({op: 'earlier', threadId, cursor: page.cursor, limit: PAGE});
  }
  if (oldest.earlier && !oldest.fetching && top < NEAR) oldest.fetching = send({op: 'earlier', threadId, cursor: oldest.earlier, limit: PAGE});
}

function earlierPage(msg) {
  if (msg.threadId !== threadId || !pages.length) return;
  const log = $('log');
  let page = pages.find(p => p.cursor === msg.cursor && !p.drawn);
  const added = !page;
  if (!page) {
    if (pages[0].earlier !== msg.cursor) return;
    pages[0].fetching = false;
    page = {cursor: msg.cursor, earlier: msg.earlier, node: el('div', undefined, 'page')};
    log.insertBefore(page.node, pages[0].node);
    pages.unshift(page);
  }
  const above = added || page.node.offsetTop - log.offsetTop < log.scrollTop, before = log.scrollHeight, at = log.scrollTop;
  drawPage(page, msg.turns);
  if (above) log.scrollTop = at + log.scrollHeight - before;  // what is being read stays where it is
  requestAnimationFrame(lookAround);
}

const openOp = id => ({op: 'open', threadId: id, limit: PAGE});

// Output and thoughts appear while they are being made. Only the last part is kept on screen until the item is done.
function live(id, method, text, turn) {
  if (!items.has(id)) show({id, type: 'reasoning', summary: ['…']}, turn);
  const node = items.get(id), pre = node.querySelector('pre'), follow = atBottom();
  if (!pre) return;
  if (node.live === undefined) {
    node.live = '';
    node.auto = !node.open;
    node.open = true;
    node.classList.add('live');
    node.querySelector('summary').addEventListener('click', () => { node.auto = false; });
    if (method.startsWith('item/reasoning')) node.querySelector('summary').textContent = 'Thinking';
  }
  node.live = (node.live + text).slice(-6000);
  pre.textContent = node.live;
  pre.scrollTop = pre.scrollHeight;
  if (follow) toBottom();
}

function busy(on) {
  if (on) hint = '';
  if (working !== on) cardsSoon();
  working = on;
  if (on) quick = [];
  setTimeout(showHint);
  $('stop').hidden = !on;
  drawPause();
  if (on) $('down').hidden = true;
  drawLine();
  sendButtons();
  $('state').textContent = '';
  if (on) { mark.start(); if (!wordTimer) newWord(); }
  else { mark.stop(); clearTimeout(wordTimer); wordTimer = 0; doingNow = ''; }
}

// While the AI works, Send hands the message to the running reply, and the AI judges how it belongs to it
function sendButtons() {
  drawQuick();
  const filled = !!($('text').value || sendingPictures.length || pictures.length || files.length || reused.length || again.length);
  $('send').hidden = working && !filled;
  if (!$('send').disabled) $('send').setAttribute('aria-label', working ? 'Add to the reply' : 'Send');
  $('send').title = working ? 'The AI takes it into what it is doing. Ctrl+Enter keeps it until the reply is done.' : '';
}

const lines = new Map();  // chat -> messages that were written while the AI works; the PC keeps them
function drawLine() {
  const line = lines.get(threadId), box = $('queue');
  if (line) arrived();
  box.hidden = !line;
  box.replaceChildren();
  if (!line) return;
  if (line.held) box.append(el('div', 'On hold, because the reply was stopped', 'held'));
  for (const item of line.items) {
    const row = el('div', undefined, 'one'), words = el('div');
    words.append(el('p', item.text || 'Files'), el('small', item.joins ? 'The AI reads it at its next step' : 'Queued'));
    row.append(words);
    const act = (label, what) => { const b = el('button', label); b.type = 'button'; b.onclick = what; row.append(b); };
    const tell = what => send({op: 'queue', threadId, id: item.id, do: what});
    if (!item.joins) {
      act(working ? 'Add now' : 'Send now', () => tell('now'));
      if (!item.extra) act('Edit', () => { $('text').value = [item.text, $('text').value].filter(Boolean).join('\n\n'); tell('drop'); composerChanged(); $('text').focus(); });
      act('Cancel', () => tell('drop'));
    }
    box.append(row);
  }
}

// Beside the moving mark: what is really happening when that is known, else a playful word
const mark = thinkingMark($('mark'));
let wordTimer = 0, doingNow = '';

function newWord() {
  clearTimeout(wordTimer);
  const words = ideas.words, old = $('word').dataset.word;
  let word = words.length ? words[Math.floor(Math.random() * words.length)] : 'Working';
  if (word === old && words.length > 1) word = words[(words.indexOf(word) + 1) % words.length];
  $('word').dataset.word = word;
  drawWord();
  wordTimer = setTimeout(newWord, 6000 + Math.random() * 4000);
}

// Pausing by hand: a chat is held back so that the others get the model.
let paused = new Set(), firstChats = new Set(), holding = 0, held = false;
const pauseChat = (id, on) => send({op: 'pause', threadId: id, on});
function drawPause() {
  const on = paused.has(threadId), button = $('stop');
  button.classList.toggle('paused', on);
  button.title = on ? 'Continue. Hold it for more.' : 'Stop. Hold it to pause.';
  button.setAttribute('aria-label', on ? 'Continue' : 'Stop');
  if (working) drawWord();
}
function pauseChoices(id) {
  const on = paused.has(id);
  return [pick(on ? 'Continue' : 'Pause', () => { pauseChat(id, !on); closeSheet(); }), pick('Stop', () => { send({op: 'stop', threadId: id}); closeSheet(); })];
}

function drawWord() {
  const text = (paused.has(threadId) ? 'Paused' : doingNow || $('word').dataset.word || 'Working') + (paused.has(threadId) ? '' : '…');
  if ($('word').textContent === text) return;
  $('word').textContent = text;
  $('word').classList.remove('turn');
  void $('word').offsetWidth;
  $('word').classList.add('turn');
}

let readingLine = '';
function nowDoing(item) {
  doingNow = {commandExecution: 'Running a command', fileChange: 'Editing files', webSearch: 'Searching the web',
              contextCompaction: 'Making room',
              mcpToolCall: 'Using ' + String(item && item.tool || 'a tool').replace(/_/g, ' ')}[item && item.type] || '';
  if (working) drawWord();
}

// Questions of the AI, one after the other: options to pick from, and a line for an own answer.
function questionCard(card, key, questions) {
  const picked = questions.map(() => null), own = questions.map(() => '');
  let at = 0;
  const answer = n => { const q = questions[n], o = (q.options || [])[picked[n]]; return o ? o.label : picked[n] === null ? '' : own[n].trim(); };
  const go = () => {
    if (at + 1 < questions.length) { at++; return draw(); }
    if (send({op: 'answer', key, ok: true, answers: Object.fromEntries(questions.map((q, n) => [q.id, answer(n) ? [answer(n)] : []]))})) card.remove();
  };
  function draw() {
    const q = questions[at], options = q.options || [], last = at + 1 === questions.length, n = at, list = el('div', undefined, 'options'), row = el('div'), input = el('input');
    const head = el('small', q.header || 'Question'), next = el('button', last ? 'Submit' : 'Next'), skip = el('button', 'Skip');
    if (questions.length > 1) head.append(el('span', `${at + 1} of ${questions.length}`));
    const choose = i => {
      picked[n] = i;
      [...list.children].forEach((c, k) => { c.classList.toggle('on', k === i); if (c.role === 'radio') c.setAttribute('aria-checked', k === i); });
      next.disabled = !answer(n);
    };
    options.forEach((o, i) => {
      const b = el('button');
      b.role = 'radio';
      b.append(el('b', o.label), o.description ? el('small', o.description) : '');
      b.onclick = () => { choose(i); if (!last) setTimeout(() => { if (at === n && picked[n] === i) go(); }, 180); };
      list.append(b);
    });
    input.placeholder = options.length ? 'Other: write your own answer' : 'Your answer';
    input.type = q.isSecret ? 'password' : 'text';
    input.value = own[n];
    input.onfocus = () => choose(options.length);
    input.oninput = () => { own[n] = input.value; choose(options.length); };
    input.onkeydown = e => { if (e.key === 'Enter' && answer(n)) { e.preventDefault(); go(); } };
    list.append(input);
    list.role = 'radiogroup';
    skip.onclick = () => { picked[n] = null; go(); };
    next.onclick = go;
    if (at) { const back = el('button', 'Back'); back.onclick = () => { at--; draw(); }; row.append(back); }
    row.append(skip, next);
    card.replaceChildren(head, el('strong', q.question), list, row);
    choose(picked[n]);
  }
  if (questions.length) draw();
}

// Short answers to a reply that wants something. A tap sends one.
let quick = [];
function drawQuick() {
  const box = $('quick'), fits = quick.length && !working && !$('text').value && !$('asks').children.length;
  box.hidden = !fits;
  if (fits) box.replaceChildren(...quick.map(words => { const b = el('button', words); b.type = 'button'; b.onclick = () => { $('text').value = words; composerChanged(); $('composer').requestSubmit(); }; return b; }));
}

function question(msg) {
  const p = msg.params, card = el('div', undefined, 'ask');
  card.id = 'ask-' + msg.key;
  if (document.getElementById(card.id)) return;
  if (msg.method === 'item/tool/requestUserInput') {
    questionCard(card, msg.key, p.questions || []);
    return $('asks').append(card);
  } else {
    const what = p.command || p.message || p.reason || msg.method;
    card.append(el('strong', 'Allow this?'), el('pre', Array.isArray(what) ? what.join(' ') : what));
    if (p.command && p.reason) card.append(el('p', p.reason));
    if (p.cwd) card.append(el('p', 'In ' + p.cwd));
    const extra = p._meta && p._meta.tool_params || p.permissions || p.networkApprovalContext || p.changes;
    if (extra) card.append(el('pre', JSON.stringify(extra, null, 1)));
    if (msg.method === 'item/fileChange/requestApproval') {
      const change = items.get(p.itemId);
      if (change) card.append(el('pre', change.textContent.slice(0, 3000)));
    }
  }
  const row = el('div');
  const reply = ok => { if (send({op: 'answer', key: msg.key, ok, text: ''})) card.remove(); };
  const no = el('button', 'Deny'), yes = el('button', 'Approve once');
  no.onclick = () => reply(false);
  yes.onclick = () => reply(true);
  row.append(no, yes);
  card.append(row);
  $('asks').append(card);
}

// The card that drops down when another chat, or this one behind the browser or a list, needs a yes.
const openAsks = new Map(), laidBy = new Set();
function showDrop() {
  const behind = !$('sheet').hidden || !$('surf').hidden && innerWidth < 1000;
  const next = [...openAsks.values()].find(m => !laidBy.has(m.key) && (m.params.threadId !== threadId || behind) && threads.threads.some(t => t.id === m.params.threadId));
  const old = document.querySelector('.drop');
  if (old && next && old.dataset.key === next.key) return;
  if (old) old.remove();
  if (!next) return;
  const p = next.params, id = p.threadId, asks = next.method === 'item/tool/requestUserInput', row = el('div'), card = el('div', undefined, 'drop');
  const said = asks ? (p.questions || []).map(q => q.question).join('\n') : p.command || p.message || p.reason || next.method, words = Array.isArray(said) ? said.join(' ') : said;
  const known = threads.threads.find(t => t.id === id), whole = !asks && next.method !== 'item/fileChange/requestApproval' && words.length <= 300;
  const see = () => { closeSheet(); if (innerWidth < 1000) closeSurf(); if (id !== threadId) send(openOp(id)); showDrop(); };
  const button = (text, then) => { const b = el('button', text); b.onclick = e => { e.stopPropagation(); then(); }; row.append(b); };
  const answer = ok => { if (send({op: 'answer', key: next.key, ok, text: ''})) { openAsks.delete(next.key); const c = $('ask-' + next.key); if (c) c.remove(); showDrop(); } };
  card.dataset.key = next.key;
  card.setAttribute('role', 'alertdialog');
  card.append(el('small', known.name || known.preview || 'Chat'), el('strong', asks ? 'Has a question' : 'Allow this?'), el('p', whole ? words : words.slice(0, 160)), row);
  if (whole) { button('Deny', () => answer(false)); button('Approve once', () => answer(true)); }  // answered only where all of it can be read
  else { button('Later', () => { laidBy.add(next.key); showDrop(); }); button(asks ? 'Answer' : 'Look at it', see); }
  card.onclick = see;
  document.body.append(card);
}

// A one-time code for the page the AI is signing in to. It goes to the PC and into that page only: not into the chat, and the AI does not see it.
function clearAsks() { for (const card of [...$('asks').children]) if (!card.id.startsWith('code-')) card.remove(); }  // a code box stays, whatever chat is open
function codeBox(msg) {
  if ($('code-' + msg.ask)) return;
  if (innerWidth < 1000) closeSurf();  // the browser must not hide the box
  const card = el('div', undefined, 'ask'), field = el('input'), row = el('div'), no = el('button', 'Decline'), yes = el('button', 'Send');
  card.id = 'code-' + msg.ask;
  field.placeholder = 'Code';
  field.inputMode = 'text';
  field.autocomplete = 'one-time-code';
  field.autocapitalize = 'off';
  card.append(el('strong', 'Code needed'));
  if (msg.want) card.append(el('p', msg.want));
  card.append(el('p', msg.address, 'place'), field, el('p', 'Only for this page. The AI does not see it.', 'note'), row);
  no.onclick = () => { if (send({op: 'vaultFilled', ask: msg.ask, result: 'declined'})) card.remove(); };
  yes.onclick = () => {
    const code = field.value.trim();
    if (code.length < 3 || !send({op: 'vaultCode', ask: msg.ask, code})) return;
    field.value = '';
    $('state').textContent = '';
    yes.disabled = no.disabled = field.disabled = true;
  };
  field.onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); yes.onclick(); } };
  row.append(no, yes);
  $('asks').append(card);
}

// The accounts the AI's browser stays signed in to. Signing in goes through that browser, by hand.
let accounts = {accounts: [], window: false};
function signinSheet() {
  const words = {in: 'Signed in', again: 'Sign in again', out: 'Not signed in'};
  sheet('Sign-ins', [
    el('p', 'The AI’s browser on your PC stays signed in to these. No password is saved for them. Google only allows it in a window on the PC: start that in the Onyx app.', 'note'),
    ...(accounts.accounts.length ? accounts.accounts.map(a => {
      const b = pick(a.name, () => { closeSheet(); $('drawer').hidden = true; if (a.state !== 'in' && threadId) { openSurf(); send({op: 'browser', threadId, do: 'open', url: a.url}); setTimeout(() => surf('take'), 4000); } });
      b.append(el('small', words[a.state] || '', 'state ' + a.state));
      return b;
    }) : [wideLoader(40)])]);
}
$('signinsButton').onclick = () => { signinSheet(); send({op: 'signins'}); };

// The AI's browser: pictures of the page on the PC. The AI drives until somebody takes over.
let surfing = new Map(), page = null, frames = 0;
const surf = (what, more) => send({op: 'browser', threadId, do: what, ...more});
const touch = (kind, more) => { if (page && page.yours) send({op: 'browserInput', threadId, kind, ...more}); };
function globe() {
  const mark = el('span', undefined, 'globe');
  mark.append($('globe').querySelector('svg').cloneNode(true));
  mark.title = 'Has a page open';
  return mark;
}
function showGlobe() {
  $('globe').hidden = !canPin || !threadId;
  const chat = surfing.get(threadId);
  $('globe').classList.toggle('busy', !!(chat && chat.doing || page && page.open && page.doing));
  $('globe').classList.toggle('dotted', !!(chat || page && page.open));
}
function pageNews(msg) {
  if (msg.open && msg.yours && !(page && page.yours) && !$('surf').hidden) {  // the page takes the shape of this screen while it is used here
    const box = $('surfPage');
    surf('size', {width: Math.max(360, box.clientWidth), height: box.clientHeight});
  }
  const over = page && page.open && !msg.open && page.threadId === msg.threadId;
  page = msg;
  drawTabs();
  if (over && !$('surf').hidden && desk.shown === 'page') closeSurf();  // the AI is done with it
  showGlobe();
  const open = msg.open, mine = open && msg.yours;
  $('surfBack').disabled = !open || !msg.canBack;
  $('surfForward').disabled = !open || !msg.canForward;
  $('surfReload').disabled = !open;
  $('surfTake').hidden = !open;
  $('surfTake').textContent = mine ? 'Give back to the AI' : 'Take over';
  $('surfPage').classList.toggle('mine', !!mine);
  if (document.activeElement !== $('surfUrl')) $('surfUrl').value = open ? msg.url : '';
  $('surfDoing').textContent = !open ? '' : msg.problem || (mine ? 'You are in control' + (msg.wants ? '. The AI is waiting for the page.' : '') : msg.control === 'user' ? 'Another device is in control' : msg.doing || (msg.loading ? 'Loading…' : msg.title));
  if (!open) { $('surfImage').hidden = true; $('surfEmpty').hidden = false; }
  $('surfSign').hidden = !open || !msg.signin;
  $('surfSign').textContent = msg.signin === 'google' ? 'Google wants an ordinary browser window for this. Open the sign-in window from the Onyx app on your PC, Mac or iPhone.' : 'Refused here? The Onyx apps can open an ordinary window on your PC for signing in.';
}

// Beside the chat: web pages, the code while the AI writes it, and files, each in a tab.
let desk = {shown: 'page', files: [], parts: [], looks: new Map(), place: null, watching: false, asked: ''};
const lastPart = path => path.split(/[\\/]/).filter(Boolean).pop() || path;
const ask = path => send({op: 'look', threadId, path: path || null});
function deskChat() {
  desk = {shown: 'page', files: [], parts: [], looks: new Map(), place: null, watching: false, asked: ''};
  if (!$('surf').hidden) showDesk('page');
}
function deskWatch() {
  const on = !$('surf').hidden && desk.shown === 'code';
  if (on !== desk.watching) { desk.watching = on; send({op: 'watchCode', threadId, on}); }
}
function showDesk(tab) {
  desk.shown = tab;
  const web = tab === 'page';
  for (const id of ['surfBar', 'surfPage', 'surfFoot']) $(id).hidden = !web;
  $('surfSign').hidden = !web || !(page && page.open && page.signin);
  $('deskBody').hidden = web;
  $('deskBody').replaceChildren();
  deskWatch();
  drawTabs();
  if (tab === 'code') drawCode(true);
  else if (tab === 'agents') drawAgents();
  else if (tab === 'files') { ask(desk.place && !desk.place.why && desk.place.path); drawFiles(); }
  else if (!web) { ask(tab.slice(5)); drawFile(tab.slice(5)); }
}
function openFile(path) {
  if (!desk.files.includes(path)) { desk.files.push(path); if (desk.files.length > 8) desk.looks.delete(desk.files.shift()); }
  desk.asked = path;
  showDesk('file:' + path);
}
function drawTabs() {
  if ($('surf').hidden) return;
  const row = [];
  const tab = (name, on, then, close) => {
    const b = el('span', undefined, 'tab' + (on ? ' on' : '')), t = el('button', name);
    t.type = 'button'; t.setAttribute('role', 'tab'); t.setAttribute('aria-selected', on); t.onclick = then;
    b.append(t);
    if (on && close) { const x = el('button', '\u00d7', 'shut'); x.type = 'button'; x.setAttribute('aria-label', 'Close ' + name); x.onclick = close; b.append(x); }
    row.push(b);
  };
  const pages = page && page.open && page.tabs || [];
  tab('Live code', desk.shown === 'code', () => showDesk('code'));
  if (!pages.length) tab('Browser', desk.shown === 'page', () => showDesk('page'));
  for (const p of pages) {
    let name = p.title; if (!name) try { name = new URL(p.url).host; } catch { name = 'New page'; }
    tab(name || 'New page', p.on && desk.shown === 'page', () => { if (!p.on) surf('pickTab', {id: p.id}); showDesk('page'); }, () => surf('closeTab', {id: p.id}));
  }
  const busy = agents().filter(running).length;
  tab(busy ? `Sub-agents · ${busy}` : 'Sub-agents', desk.shown === 'agents', () => showDesk('agents'));
  tab('Files', desk.shown === 'files', () => showDesk('files'));
  for (const path of desk.files) tab(lastPart(path), desk.shown === 'file:' + path, () => showDesk('file:' + path), () => {
    const at = desk.files.indexOf(path);
    desk.files.splice(at, 1); desk.looks.delete(path);
    showDesk(desk.files.length ? 'file:' + desk.files[Math.min(at, desk.files.length - 1)] : 'files');
  });
  $('deskTabs').replaceChildren(...row);
}
function codeLine(mark, text, number) {
  const p = el('div', undefined, 'line' + (mark === '+' ? ' ins' : mark === '-' ? ' del' : mark === '~' ? ' gap' : ''));
  p.append(el('i', number || (mark === ' ' || mark === '~' ? '' : mark)), el('span', mark === '~' ? '' : text));
  return p;
}
function drawPart(part) {
  const count = m => part.marks.reduce((n, x) => n + (x === m), 0), head = el('button', undefined, 'codeHead');
  head.type = 'button';
  head.append(el('b', part.title));
  if (count('+')) head.append(el('span', '+' + count('+'), 'ins'));
  if (count('-')) head.append(el('span', '\u2212' + count('-'), 'del'));
  head.onclick = () => part.path && openFile(part.path);
  if (part.head) part.head.replaceWith(head);
  part.head = head;
}
function drawCode(all) {
  const box = $('deskBody');
  if (!desk.parts.length) { box.replaceChildren(el('p', 'When Onyx writes code or runs a command in this chat, you see it here, line by line.', 'deskHint')); return; }
  if (all) {
    box.replaceChildren(...desk.parts.map(part => { const s = el('section'); part.head = null; drawPart(part); part.box = el('div'); part.box.append(...part.lines.map((l, n) => codeLine(part.marks[n], l))); s.append(part.head, part.box); return s; }));
    box.scrollTop = box.scrollHeight;
  }
}
function coding(msg) {
  if (msg.first) desk.parts = [];
  if (!msg.id) { if (desk.shown === 'code') drawCode(true); return; }
  let part = desk.parts[desk.parts.length - 1], fresh = !part || part.id !== msg.id;
  if (fresh) { part = {id: msg.id, lines: [], marks: []}; desk.parts.push(part); if (desk.parts.length > 30) desk.parts.shift(); }
  const keep = Math.min(msg.keep || 0, part.lines.length);
  part.title = msg.title; part.path = msg.path;
  part.lines.length = part.marks.length = keep;
  part.lines.push(...msg.lines); part.marks.push(...[...msg.marks]);
  if (desk.shown !== 'code' || $('surf').hidden) return;
  if (fresh || !part.box) return drawCode(true);
  const box = $('deskBody'), low = box.scrollHeight - box.scrollTop - box.clientHeight < 60;
  while (part.box.childNodes.length > keep) part.box.lastChild.remove();
  part.box.append(...msg.lines.map((l, n) => codeLine(msg.marks[n], l)));
  drawPart(part);
  if (low) box.scrollTop = box.scrollHeight;
}
function looked(msg) {
  if (msg.folder) { desk.place = msg; if (desk.shown === 'files') drawFiles(); return; }
  if (desk.asked && desk.asked !== msg.path) {
    const was = desk.asked, at = desk.files.indexOf(was);
    if (at >= 0) desk.files.includes(msg.path) ? desk.files.splice(at, 1) : desk.files[at] = msg.path;
    if (desk.shown === 'file:' + was) desk.shown = 'file:' + msg.path;
  }
  desk.asked = '';
  desk.looks.set(msg.path, msg);
  drawTabs();
  if (desk.shown === 'file:' + msg.path) drawFile(msg.path);
}
function drawFiles() {
  const box = $('deskBody'), place = desk.place;
  if (!place) return;
  if (place.why) { box.replaceChildren(el('p', place.why, 'deskHint')); return; }
  const rows = [], add = (name, then, note) => { const b = el('button', undefined, 'fileRow'); b.type = 'button'; b.append(el('span', name)); if (note) b.append(el('small', note)); b.onclick = then; rows.push(b); };
  const size = n => n < 1000 ? n + ' B' : n < 1e6 ? Math.round(n / 1000) + ' KB' : (n / 1e6).toFixed(1) + ' MB';
  if (place.recent.length) { rows.push(el('h3', 'Written by Onyx')); for (const p of place.recent) add(lastPart(p), () => openFile(p)); }
  rows.push(el('h3', place.name));
  if (place.up) add('\u2039 Back', () => ask(place.up));
  for (const i of place.items) { const path = place.path.replace(/\\$/, '') + '\\' + i.name; add(i.name + (i.folder ? '\\' : ''), () => i.folder ? ask(path) : openFile(path), i.folder ? '' : size(i.size)); }
  box.replaceChildren(...rows);
  box.scrollTop = 0;
}
function drawFile(path) {
  const box = $('deskBody'), file = desk.looks.get(path);
  if (!file) return;
  const src = `/look/file?threadId=${encodeURIComponent(threadId)}&path=${encodeURIComponent(path)}`, top = box.scrollTop;
  let view;
  if (file.kind === 'text') {
    view = el('div', undefined, 'file');
    view.append(...file.text.split('\n').slice(0, 8000).map((l, n) => codeLine(' ', l, String(n + 1))));
    if (file.cut) view.append(el('p', 'The file goes on. Only its beginning is shown.', 'deskHint'));
  } else if (file.kind === 'image') { view = el('img'); view.alt = file.name; view.src = src; }
  else if (file.kind === 'video' || file.kind === 'audio') { view = el(file.kind); view.controls = true; view.src = src; }
  else if (file.kind === 'pdf') { view = el('a', 'Open ' + file.name, 'deskHint'); view.href = src; view.target = '_blank'; view.rel = 'noopener'; }
  else view = el('p', file.why || 'This kind of file cannot be shown here.', 'deskHint');
  box.replaceChildren(el('p', path, 'path'), view);
  box.scrollTop = top;
}
function openSurf() {
  $('surf').hidden = false;
  setTimeout(showDrop);
  $('globe').setAttribute('aria-pressed', 'true');
  showDesk(desk.shown === 'page' && !(page && page.open) && working ? 'code' : desk.shown);
  surf('state');
  watchPage();
}
function closeSurf() {
  $('surf').hidden = true;
  $('globe').removeAttribute('aria-pressed');
  frames++;  // ends the loop
  deskWatch();
  if (page && page.yours) surf('give');
  $('surfImage').hidden = true;
  $('surfEmpty').hidden = false;
}
async function watchPage() {
  const run = ++frames, chat = threadId;
  let after = 0;
  while (run === frames) {
    if (document.hidden || !page || !page.open) { await wait(400); continue; }
    try {
      const reply = await fetch(`/browser/frame?threadId=${encodeURIComponent(chat)}&after=${after}`);
      if (run !== frames) return;
      if (reply.status === 200) {
        after = Number(reply.headers.get('X-Frame')) || 0;
        const picture = await createImageBitmap(await reply.blob()), canvas = $('surfImage');
        if (run !== frames) return;
        if (canvas.width !== picture.width || canvas.height !== picture.height) { canvas.width = picture.width; canvas.height = picture.height; }
        canvas.getContext('2d').drawImage(picture, 0, 0);
        picture.close();
        canvas.hidden = false;
        $('surfEmpty').hidden = true;
      } else if (reply.status !== 204) { after = 0; await wait(1000); }
    } catch { await wait(1500); }
  }
}
$('globe').onclick = () => $('surf').hidden ? openSurf() : closeSurf();
$('surfClose').onclick = closeSurf;
$('deskAdd').onclick = () => { showDesk('page'); surf(page && page.open ? 'newTab' : 'open'); };
$('surfTake').onclick = () => surf(page && page.yours ? 'give' : 'take');
for (const [id, what] of [['surfBack', 'back'], ['surfForward', 'forward'], ['surfReload', 'reload']]) $(id).onclick = () => surf(what);
$('surfBar').onsubmit = e => { e.preventDefault(); const url = $('surfUrl').value.trim(); if (url) { surf('go', {url}); $('surfUrl').blur(); } };
{
  const keys = $('surfKeys'), spot = e => {
    const r = $('surfImage').getBoundingClientRect();
    return {x: Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)), y: Math.min(1, Math.max(0, (e.clientY - r.top) / r.height))};
  };
  let from = null;
  keys.onpointerdown = e => { from = {id: e.pointerId, y: e.clientY, x: e.clientX, moved: false, mouse: e.pointerType === 'mouse'}; };
  keys.onpointermove = e => {
    if (!from || from.id !== e.pointerId || from.mouse) return;
    const dx = from.x - e.clientX, dy = from.y - e.clientY;
    if (!from.moved && Math.hypot(dx, dy) < 8) return;
    touch('wheel', {...spot(e), dx: dx * 1.5, dy: dy * 1.5});
    Object.assign(from, {x: e.clientX, y: e.clientY, moved: true});
  };
  keys.onpointerup = e => {
    if (from && !from.moved) { if (page && page.open && !page.yours) $('surfDoing').textContent = 'Press “Take over” to use the page yourself'; else touch('tap', {...spot(e), button: e.button === 2 ? 'right' : 'left', count: 1}); }
    from = null;
  };
  keys.onpointercancel = () => { from = null; };
  keys.oncontextmenu = e => e.preventDefault();
  keys.addEventListener('wheel', e => { e.preventDefault(); touch('wheel', {...spot(e), dx: e.deltaX, dy: e.deltaY}); }, {passive: false});
  keys.oninput = e => { if (e.isComposing) return; if (keys.value) touch('text', {text: keys.value}); keys.value = ''; };
  keys.addEventListener('compositionend', () => { if (keys.value) touch('text', {text: keys.value}); keys.value = ''; });
  keys.onkeydown = e => {
    if (!page || !page.yours || e.isComposing) return;
    const special = /^(Enter|Escape|Tab|Backspace|Delete|Arrow(Up|Down|Left|Right)|PageUp|PageDown|Home|End)$/.test(e.key);
    if (!special && !(e.ctrlKey && /^[aczxy]$/i.test(e.key))) return;
    e.preventDefault();
    touch('key', {key: e.key, shift: e.shiftKey, ctrl: e.ctrlKey, alt: e.altKey});
  };
}

function event(method, p) {
  if (p.threadId !== threadId) return;
  if (method === 'turn/completed' && !document.hidden) send({op: 'seen', threadId});
  if (method === 'turn/started') { busy(true); if (/^(Making room|This is the copy|Saved)/.test($('state').textContent)) $('state').textContent = ''; }
  else if (method === 'turn/completed') {
    buzz('done');
    busy(false);
    clearAsks();
    if (p.turn.error) $('state').textContent = p.turn.error.message;
    if (newestPage().childElementCount > 160 && atBottom()) { delete $('log').dataset.seen; send(openOp(threadId)); }  // starts a fresh page
  } else if (method === 'item/started' || method === 'item/completed') { if (method === 'item/completed' || p.item.type !== 'contextCompaction') show(p.item, p.turnId); nowDoing(method === 'item/started' ? p.item : null); }
  else if (method === 'item/agentMessage/delta') {
    if (!items.has(p.itemId)) show({id: p.itemId, type: 'agentMessage', text: ''}, p.turnId);
    const node = items.get(p.itemId);
    node.raw += p.delta;
    redraw(node);
  } else if (/^item\/(commandExecution|fileChange|reasoning)\/\w*Delta$/.test(method)) live(p.itemId, method, p.delta, p.turnId);
  else if (method === 'thread/tokenUsage/updated') setUsage(p.tokenUsage);
  else if (method === 'error' && p.willRetry) { doingNow = readingLine = 'Connecting to the model again'; if (working) drawWord(); }  // Codex tries again by itself
  else if (method === 'error') $('state').textContent = p.error && p.error.message || 'Error';
}

// A title that the AI has made is written letter by letter, in the list and at the top.
const typedTitles = new Map();  // chat -> {name, from: when it began}
const TITLE_PACE = 32;  // ms for a letter
function typedTitle(id, name) {
  const t = typedTitles.get(id);
  if (!t) return null;
  const letters = [...t.name], n = Math.floor((performance.now() - t.from) / TITLE_PACE);
  return n < letters.length ? letters.slice(0, n).join('') : null;
}
function drawTitle(node, name, typing) {
  node.textContent = typing ?? name;
  node.classList.toggle('typing', typing !== null);
}
function typeTitle(id, name) {
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  typedTitles.set(id, {name, from: still ? -1e9 : performance.now()});
  const step = () => {
    const typing = typedTitle(id);
    if (typing === null) typedTitles.delete(id);
    if (id === threadId) drawTitle($('title'), name, typing);
    const row = document.querySelector(`#chats .chat[data-id="${CSS.escape(id)}"] .called`);
    if (row) drawTitle(row, name, typing);
    if (typing !== null) setTimeout(step, TITLE_PACE);
  };
  step();
}

const searched = () => $('search').value.trim();
const relist = () => send({op: 'list', ...(searched() ? {search: searched()} : {})});

function chatNews(msg) {
  if ((msg.search || '') !== searched()) return;
  const known = new Set(msg.threads.map(t => t.id)), page = msg.threads.filter(t => !t.pinnedOnly), last = page.length ? page[page.length - 1].updatedAt : 0;
  if (msg.cursor) {  // the next page
    listAsked = false;
    if (msg.cursor !== threads.next) return;
    msg = {...msg, threads: [...threads.threads.filter(t => !known.has(t.id)), ...msg.threads]};
  } else if (threads.search === msg.search && msg.next) {  // the first page anew; older ones that were loaded stay
    const older = threads.threads.filter(t => !known.has(t.id) && t.updatedAt < last);
    if (older.length) msg = {...msg, threads: [...msg.threads, ...older], next: threads.next};
  }
  tellShell(threads, msg);
  chatList(msg);
}
/** In the Android and Linux apps: alerts for chats that have finished or ask, and whether something still runs. */
function tellShell(before, now) {
  if (!shell || !now.busy) return;
  const name = id => (now.threads.find(t => t.id === id) || before.threads?.find(t => t.id === id) || {}).name || 'Your chat';
  for (const id of now.waiting) if (before.waiting && !before.waiting.includes(id)) outside(name(id), 'Needs your approval', id);
  for (const id of before.busy || []) if (!now.busy.includes(id) && !now.waiting.includes(id)) outside(name(id), 'The reply is there', id);
  shell.busy(now.busy.length + now.waiting.length > 0);
}

let listAsked = false;
function moreChats() {
  const box = $('chats');
  if (threads.next && !listAsked && box.scrollHeight - box.scrollTop - box.clientHeight < 600)
    listAsked = send({op: 'list', cursor: threads.next, ...(threads.search ? {search: threads.search} : {})});
}

function chatList(msg) {
  threads = msg;
  showDrop();
  const want = $('search').value.trim().toLowerCase(), today = new Date().setHours(0, 0, 0, 0), out = [];
  let last = '';
  const active = t => msg.busy.includes(t.id) || msg.waiting.includes(t.id);
  const top = t => pins.chats.indexOf(t.id) + 1 || Infinity;  // pinned chats first, in the order they were pinned
  const order = (a, b) => top(a) === top(b) ? active(b) - active(a) || b.updatedAt - a.updatedAt : top(a) - top(b);
  const rowOf = t => {
    const name = bare(t.name || t.preview || 'Untitled').trim().slice(0, 80), folder = (t.cwd || '').split(String.fromCharCode(92)).pop();
    const flag = msg.waiting.includes(t.id) ? 'Needs approval · ' : msg.busy.includes(t.id) ? paused.has(t.id) ? 'Paused · ' : 'Working · ' : '';
    const row = el('div', undefined, 'chat');
    row.dataset.id = t.id;
    if (leaving.has(t.id)) {  // grey and pulsing until the PC has deleted it
      const gone = el('button', name);
      gone.disabled = true;
      gone.append(el('small', 'Deleting…'));
      row.classList.add('leaving');
      row.append(gone);
      return row;
    }
    const open = el('button', undefined, t.id === threadId ? 'current' : ''), more = el('button', '⋯', 'more'), label = el('span', undefined, 'called');
    drawTitle(label, name, typedTitle(t.id));
    open.append(label, el('small', want && t.found ? bare(t.found) : flag + folder));
    const unread = (msg.unread || []).includes(t.id) && t.id !== threadId;
    row.onclick = () => send(openOp(t.id));  // the whole row, not only the name
    more.setAttribute('aria-label', 'Chat options');
    more.onclick = e => { e.stopPropagation(); chatOptions(t.id, name); };
    row.append(open);
    if (firstChats.has(t.id)) row.append(el('span', '↑', 'first'));
    if (surfing.has(t.id)) row.append(globe());
    if (msg.busy.includes(t.id)) { if (!paused.has(t.id)) row.append(loader(16, 'Working')); }
    else if (unread) row.append(el('span', undefined, 'unread'));
    row.append(more);
    if (marked) return pickRow(row, 'chats', t.id, name);
    holdToPick(row, t.id);
    return row;
  };
  if (!want) out.push(...projectRows(rowOf, msg));
  for (const t of [...msg.threads].sort(order)) {
    if (!want && top(t) === Infinity && projectOf(t.id)) continue;  // it stands under its project
    const words = (bare(t.name || t.preview) + ' ' + (t.found || '') + ' ' + (t.cwd || '').split(String.fromCharCode(92)).pop()).toLowerCase();
    if (want && msg.search !== searched() && !words.includes(want)) continue;
    const at = t.updatedAt * 1000;
    const group = top(t) < Infinity ? 'Pinned' : active(t) ? 'Active' : at >= today ? 'Today' : at >= today - 864e5 ? 'Yesterday' : at >= today - 7 * 864e5 ? 'Previous 7 days' : 'Older';
    if (group !== last) out.push(el('h4', last = group));
    out.push(rowOf(t));
  }
  const box = $('chats'), places = new Map([...box.querySelectorAll('.chat')].map(row => [row.dataset.id, row.offsetTop]));
  box.replaceChildren(...out);
  if (box.offsetParent) for (const row of out) {  // a chat that moved glides to its new place
    const by = places.has(row.dataset.id) ? places.get(row.dataset.id) - row.offsetTop : 0;
    if (by) row.animate([{transform: `translateY(${by}px)`}, {transform: 'none'}], {duration: 220, easing: 'cubic-bezier(.22, 1, .36, 1)'});
  }
  drawSelect();
  const open = msg.threads.find(t => t.id === threadId);
  if (open && $('title').textContent === 'New chat') $('title').textContent = bare(open.name || open.preview) || 'New chat';
  $('menu').classList.toggle('dotted', msg.threads.some(t => t.id !== threadId && (msg.unread || []).includes(t.id)));
}

const leaving = new Map();  // chats that are being deleted, with the timer that brings a row back when no answer comes
function leave(id, on) {
  clearTimeout(leaving.get(id));
  leaving.delete(id);
  if (on) leaving.set(id, setTimeout(() => { leave(id, false); $('state').textContent = 'The chat could not be deleted. Try again.'; }, 45000));
  chatList(threads);
}

function sheet(title, nodes) {
  setTimeout(showDrop);
  clearInterval(statsTimer);
  $('sheetBody').className = title === 'Stats' ? 'stats' : title === 'Library' ? 'library' : '';
  $('sheetTitle').textContent = title;
  $('sheetBody').replaceChildren(...nodes);
  $('sheet').hidden = false;
}

function closeSheet() { clearInterval(statsTimer); $('sheet').hidden = true; showDrop(); }

function pick(label, action, cls) {
  const b = el('button', undefined, 'pick' + (cls ? ' ' + cls : ''));
  b.type = 'button';
  b.append(label);
  b.onclick = action;
  return b;
}

function moveOn(id, to) {
  if (send({op: 'transfer', threadId: id, to, mode: id === threadId ? $('mode').value : savedMode(id)}))
    $('state').textContent = 'Handing over to ' + (models[to] || to) + '…';
}

// Name, about you and your own instructions. Kept on the PC and the same on every device.
const PERSONAL = [['name', 'Your name', 60], ['about', 'About you', 1000], ['all', 'Instructions for every chat', 8000],
                  ['chat', 'Only for the chat model', 8000], ['coding', 'Only for the coding model', 8000]];

function personalSheet(known) {
  if (!known) { sheet('Personal', [wideLoader(40)]); send({op: 'personal'}); return; }
  const fields = PERSONAL.map(([key, label, most]) => {
    const row = el('label', label, 'own'), field = el(key === 'name' ? 'input' : 'textarea');
    field.maxLength = most;
    field.value = known[key];
    field.dataset.key = key;
    if (key !== 'name') field.rows = key === 'about' ? 3 : 4;
    row.append(field);
    return row;
  });
  sheet('Personal', [el('p', 'Leave out what you do not want to give. It stays on your PC and counts from the next message on.', 'note'), ...fields,
    pick('Save', () => {
      const all = {};
      for (const f of $('sheetBody').querySelectorAll('[data-key]')) all[f.dataset.key] = f.value;
      if (send({op: 'personalSet', ...all})) { closeSheet(); $('state').textContent = 'Saved.'; }
    })]);
}

function chatOptions(id, name) {
  const field = el('input', undefined, 'name');
  field.value = name;
  sheet('Chat', [
    field,
    pick('Save name', () => {
      if (field.value.trim()) send({op: 'rename', threadId: id, name: field.value});
      closeSheet();
    }),
    ...projectPick(id),
    pick(firstChats.has(id) ? 'Remove priority' : 'Make priority', () => { send({op: 'priority', threadId: id, on: !firstChats.has(id)}); closeSheet(); }),
    ...(threads.busy?.includes(id) ? pauseChoices(id) : []),
    pick('Fork: an exact copy to try something else', () => { send({op: 'fork', threadId: id}); closeSheet(); }),
    ...Object.entries(models).map(([to, label]) => pick('Continue in a new chat with ' + label, () => { moveOn(id, to); closeSheet(); })),
    ...(canPin ? [pick(pins.chats.includes(id) ? 'Unpin' : 'Pin to the top', () => { send({op: 'pin', kind: 'chat', id, on: !pins.chats.includes(id)}); closeSheet(); })] : []),
    pick('Save as a file', () => { send({op: 'export', threadId: id}); closeSheet(); $('state').textContent = 'Saving…'; }),
    pick('Select more chats', () => { closeSheet(); selecting(true, id); }),
    pick('Archive', () => sheet('Archive this chat?', [
      pick('Archive (it is not deleted)', () => { send({op: 'archive', threadId: id}); closeSheet(); })])),
    ...(canPin ? [pick('Delete', () => sheet('Delete this chat?', [
      el('p', '“' + name + '” and the older versions of its messages are deleted from the PC, for every device. This cannot be undone. Pictures and files stay in the library.', 'note'),
      pick('Delete for good', () => { if (send({op: 'delete', threadId: id})) leave(id, true); closeSheet(); }, 'danger'), pick('Keep it', closeSheet)]), 'danger')] : [])]);
}

const THEMES = {mono: 'Mono', blue: 'Blue', green: 'Green', purple: 'Purple', amber: 'Amber', pink: 'Pink'};

function setTheme(name) {
  if (!Object.hasOwn(THEMES, name)) name = 'mono';
  document.documentElement.dataset.theme = localStorage.theme = name;
}

function themeSheet() {
  sheet('Appearance', Object.entries(THEMES).map(([name, label]) => {
    const dot = el('span', undefined, 'dot');
    dot.dataset.theme = name;
    const b = pick(label, () => { setTheme(name); themeSheet(); }, localStorage.theme === name ? 'on' : '');
    b.prepend(dot);
    return b;
  }).concat(canBuzz ? [pick('Vibration', () => { localStorage.buzz = localStorage.buzz === 'off' ? 'on' : 'off'; buzz('done'); themeSheet(); }, localStorage.buzz === 'off' ? '' : 'on')] : []));
}

function setUsage(value) {
  usage = value;
  const used = value && value.last.totalTokens, size = value && value.modelContextWindow;
  $('ring').setAttribute('stroke-dasharray', (used && size ? Math.min(100, Math.max(2, used / size * 100)) : 0) + ' 100');
}

function stat(label, value, fraction) {
  const row = el('div', undefined, 'stat');
  row.append(el('span', label), el('span', value));
  if (fraction !== undefined) {
    const bar = el('progress');
    bar.max = 1;
    bar.value = Math.min(1, fraction);
    row.append(bar);
  }
  return row;
}

// What fills the context: one bar with a color per part, then a row for each
const SHADES = {system: '#8e8e93', tools: '#5e9eff', files: '#4fd1c5', user: '#f4f4f4', replies: '#35d07f',
                results: '#f5b83d', personal: '#ff8a65', images: '#f783c6', summary: '#a78bfa'};

function contextCard(c) {
  const card = el('div', undefined, 'stat wide'), bar = el('div', undefined, 'parts');
  const n = v => v.toLocaleString(), percent = v => (v / c.window * 100).toFixed(v / c.window < 0.1 ? 1 : 0) + '%';
  card.append(el('span', 'Context'), el('span', n(c.used) + ' of ' + n(c.window) + ' tokens · ' + percent(c.used)), bar);
  const row = (name, tokens, color) => {
    const line = el('div', undefined, 'part'), dot = el('i');
    dot.style.background = color;
    line.append(dot, el('span', name), el('b', n(tokens)), el('small', percent(tokens)));
    card.append(line);
  };
  for (const p of c.parts) {
    const piece = el('i');
    piece.style.width = p.tokens / c.window * 100 + '%';
    piece.style.background = SHADES[p.id] || '#8e8e93';
    bar.append(piece);
    row(p.name, p.tokens, SHADES[p.id] || '#8e8e93');
  }
  row('Free space', Math.max(0, c.window - c.used), '#262626');
  if (c.compactsAt) card.append(el('small', c.used >= c.compactsAt ? 'Compacts with the next message'
    : n(c.compactsAt - c.used) + ' tokens left until it compacts'));
  return card;
}

function statsSheet() {
  let before = null;
  const draw = async () => {
    if (document.hidden) return;
    let s = {};
    let filled = null;
    try {
      [s, filled] = await Promise.all([fetch('/stats').then(r => r.json()),
        fetch('/context?threadId=' + encodeURIComponent(threadId || '')).then(r => r.ok ? r.json() : null)]);
    } catch { }
    if ($('sheet').hidden || $('sheetTitle').textContent !== 'Stats') return;
    const n = v => Math.round(v).toLocaleString(), rows = [];
    if (usage) {
      const size = usage.modelContextWindow;
      rows.push(filled && filled.parts.length ? contextCard(filled)
        : stat('Context used', n(usage.last.totalTokens) + (size ? ' of ' + n(size) : ''), size ? usage.last.totalTokens / size : undefined),
                stat('Last reply', n(usage.last.outputTokens) + ' tokens out'),
                stat('This chat in total', n(usage.total.inputTokens) + ' in · ' + n(usage.total.outputTokens) + ' out'));
    } else rows.push(filled && filled.parts.length ? contextCard(filled) : stat('Tokens', 'Shown after the next reply'));
    const now = Date.now();
    if (s.generated !== undefined) {
      const same = before && s.task === before.task && s.generated >= before.generated;
      const speed = same ? (s.generated - before.generated) / ((now - before.at) / 1000) : null;
      rows.push(stat('Writing speed', !s.busy ? 'Idle' : speed ? speed.toFixed(1) + ' tokens/s' : 'Reading…'));
      before = {task: s.task, generated: s.generated, at: now};
    }
    if (s.gpu !== undefined) rows.push(stat('GPU', s.gpu + '%', s.gpu / 100),
      stat('GPU memory', (s.vramUsed / 1024).toFixed(1) + ' of ' + (s.vramTotal / 1024).toFixed(1) + ' GB', s.vramUsed / s.vramTotal),
      stat('GPU temperature', s.temperature + ' °C · ' + Math.round(s.power) + ' W'));
    if (s.cpu !== undefined && s.cpu !== null) rows.push(stat('CPU', Math.round(s.cpu) + '%', s.cpu / 100));
    if (s.ramTotal) rows.push(stat('Memory', s.ramUsed.toFixed(1) + ' of ' + s.ramTotal.toFixed(1) + ' GB', s.ramUsed / s.ramTotal));
    $('sheetBody').replaceChildren(...rows);
  };
  sheet('Stats', [wideLoader(40)]);
  draw();
  statsTimer = setInterval(draw, 2000);
}

// The empty chat: a greeting that types itself, then three ideas. Until some were written there is only the message box.
function suggestions() {
  const old = $('log').querySelector('.suggest');
  if (old) old.remove();
  const box = el('div', undefined, 'suggest');
  $('log').append(box);
  fillSuggestions(box);
}

const wait = ms => new Promise(done => setTimeout(done, ms));

// Greeting and ideas are written separately, so each appears when it is there
async function fillSuggestions(box) {
  let typing = box.typing;
  if (!box.querySelector('h2') && ideas.greetings.length) typing = box.typing = greet(box, ideas.greetings.shift());
  if (box.querySelector('button') || !ideas.ideas.length) return;
  const buttons = ideas.ideas.splice(0, 3).map(text => {
    const b = el('button', text, calm.matches ? '' : 'later');
    b.type = 'button';
    b.onclick = () => { $('text').value = text; composerChanged(); $('composer').requestSubmit(); };
    return b;
  });
  box.append(...buttons);
  if (ideas.greetings.length < 2 || ideas.ideas.length < 3) send({op: 'ideas'});
  await typing;
  await wait(60);
  for (const b of buttons) { b.classList.remove('later'); await wait(160); }
}

async function greet(box, greeting) {
  const title = el('h2'), typed = el('span'), rest = el('span', greeting, 'rest'), cursor = el('i', undefined, 'cursor');
  title.setAttribute('aria-label', greeting);
  title.append(typed, cursor, rest);  // the untyped rest keeps its place, so lines do not jump
  box.prepend(title);
  if (calm.matches) { typed.textContent = greeting; rest.remove(); cursor.remove(); return; }
  await wait(250);
  for (let i = 1; i <= greeting.length && box.isConnected; i++) {
    typed.textContent = greeting.slice(0, i);
    rest.textContent = greeting.slice(i);
    await wait(22 + Math.random() * 26 + (/[,.?!]/.test(greeting[i - 1]) ? 130 : 0));
  }
  setTimeout(() => cursor.classList.add('gone'), 1600);
}

document.addEventListener('visibilitychange', () => {
  if (document.hidden) awaySince = Date.now();
  else if (Date.now() - awaySince > 60000 && $('log').querySelector('.suggest')) suggestions();
});

const setPower = body => fetch('/power', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body)}).then(r => r.json()).catch(() => ({error: 'The PC does not answer.'}));
async function shutdownSheet(restart = false) {
  const now = await setPower({on: false, when: 'ask'}), busy = now.busy || [];
  if (now.error) { $('state').textContent = now.error; return; }
  const shut = async when => {
    closeSheet();
    const said = await setPower({on: false, when, restart});
    $('state').textContent = said.error || (said.power === 'waiting' ? `Onyx ${restart ? 'restarts' : 'shuts down'} when the chats are done.` : restart ? 'Restarting…' : 'Shutting down…');
  };
  sheet(restart ? 'Restart Onyx?' : 'Shut down Onyx?', [
    el('p', busy.length ? 'Still working: ' + busy.slice(0, 3).join(', ') : restart ? 'It comes back by itself, usually in less than a minute.' : 'It stops on all your devices until somebody starts it. Any device can.', 'note'),
    ...(busy.length ? [pick('When they finish', () => shut('done'))] : []),
    pick((busy.length ? 'Stop them and ' : '') + (restart ? busy.length ? 'restart' : 'Restart' : busy.length ? 'shut down' : 'Shut down'), () => shut('now'))]);
}

/** A newer Onyx: offered once for every version, and always when somebody asks in the settings. */
async function updateSheet(asked) {
  const now = await fetch('/update' + (asked ? '?now' : '')).then(r => r.ok ? r.json() : null).catch(() => null);
  if (!now?.new || !asked && localStorage.later === now.new) {
    if (asked) $('state').textContent = !now ? 'The PC does not answer.' : now.here ? `Onyx ${now.here} is the newest version.` : 'This Onyx is updated by hand.';
    return;
  }
  const words = el('p', `You have ${now.here}. The PC installs it when the open chats are done, and nothing of yours is lost.`, 'note');
  const start = pick('Update', async () => {
    start.disabled = true;
    await fetch('/update', {method: 'POST'}).catch(() => {});
    const look = async () => {
      const s = await fetch('/update').then(r => r.json()).catch(() => ({share: 1}));
      words.textContent = s.problem || (s.share < 1 ? `Downloading… ${Math.round((s.share || 0) * 100)}%` : 'Installing. A window on the PC shows how far it is.');
      start.disabled = !s.problem;
      if (!s.problem && !(s.share >= 1)) setTimeout(look, 1000);
    };
    setTimeout(look, 600);
  });
  sheet(`Onyx ${now.new} is here`, [words, start, pick('Later', () => { localStorage.later = now.new; closeSheet(); })]);
}

function defaultSheet() {
  sheet('Default model', [
    ...[['last', 'Last used'], ['chat', models.chat || 'Chat'], ['coding', models.coding || 'Coding']].map(([name, label]) =>
      pick(label, () => { send({op: 'settings', defaultModel: name}); defaultModel = name; defaultSheet(); }, defaultModel === name ? 'on' : '')),
    el('p', 'New chats start with this model, on every device. If something is still running, a new chat waits for it to finish first.', 'note')]);
}

function connect() {
  clearTimeout(retry);
  if (ws) { ws.onclose = null; ws.onmessage = null; ws.close(); }
  ws = new WebSocket(location.origin.replace(/^http/, 'ws') + '/ws');
  ws.onopen = () => {
    clearTimeout(noticeTimer);
    noticeTimer = null;
    if ($('state').textContent === 'Reconnecting…') $('state').textContent = '';
    send({op: 'visible', on: !document.hidden});
    shareHere();
    send({op: 'list'});
    send(threadId ? openOp(threadId) : {op: 'new'});
    flush();
  };
  ws.onmessage = e => {
    const msg = JSON.parse(e.data);
    if (/^image/.test(msg.type)) pictureNews(msg);
    else if (workNews(msg)) { /* plan, helpers, projects: work.js */ }
    else if (moreNews(msg)) { /* skills, apps, tasks, undo: more.js */ }
    else if (msg.type === 'locate') here(msg.ask);
    else if (msg.type === 'quick') { if (msg.threadId === threadId) { quick = msg.answers; drawQuick(); } }
    else if (msg.type === 'priority') { firstChats = new Set(msg.chats); if (threads.busy) chatNews({...threads, cursor: undefined}); }
    else if (msg.type === 'paused') { paused = new Set(msg.chats); drawPause(); if (threads.busy) chatNews({...threads, cursor: undefined}); }
    else if (msg.type === 'threads') chatNews(msg);
    else if (msg.type === 'earlier') earlierPage(msg);
    else if (msg.type === 'pins') {
      const first = !canPin;
      pins = msg; canPin = true;
      showGlobe();
      if (first && threadId && pages.length) { delete $('log').dataset.seen; send(openOp(threadId)); }  // now with the pencils
      chatList(threads);
      if ($('shelf') && !$('sheet').hidden) drawShelf();
      if (!$('picker').hidden) send({op: 'dirs', path: dirPath});
    }
    else if (msg.type === 'reverted') { if (msg.threadId === threadId) { draft = null; takeBack(msg.turnId); } }
    else if (msg.type === 'think') { if (msg.threadId === threadId) showThink(msg.think); }
    else if (msg.type === 'memory') memoryNews(msg);
    else if (msg.type === 'remembered' || msg.type === 'forgot') remembered(msg);
    else if (msg.type === 'notice') { if (msg.threadId === threadId) $('state').textContent = msg.text; }
    else if (msg.type === 'librarySaved') $('state').textContent = 'Saved to the library.';
    else if (msg.type === 'output') {
      const node = msg.threadId === threadId && items.get(msg.itemId), all = node && node.querySelector('.all');
      if (all) { node.querySelector('pre').textContent += '\n\n— Everything —\n' + msg.output; all.remove(); }
    }
    else if (msg.type === 'forked') {
      openChat(msg.to);
      $('state').textContent = 'This is the copy.' + (model === 'coding' ? ' Both chats work in the same folder.' : '');
    }
    else if (msg.type === 'personal') { if (!$('sheet').hidden && $('sheetTitle').textContent === 'Personal' && !$('sheetBody').querySelector('[data-key]')) personalSheet(msg); }
    else if (msg.type === 'dirs') { if (!projectDirs(msg)) showDirs(msg); }
    else if (msg.type === 'model') showModel(msg);
    else if (msg.type === 'settings') { if (msg.voice) voicePerson = msg.voice; if (msg.rights) { permissions = msg.rights; if (showing('Permissions')) permissionSheet(); } defaultModel = msg.defaultModel; if (msg.think) { defaultThink = msg.think; if (!think || !threadId) showThink(msg.think); } if (!$('sheet').hidden && $('sheetTitle').textContent === 'Default model') defaultSheet(); }
    else if (msg.type === 'queued') {
      if (!msg.threadId) lines.clear(); else if (msg.items.length) lines.set(msg.threadId, msg); else lines.delete(msg.threadId);
      drawLine();
    }
    else if (msg.type === 'reading') {
      const line = msg.percent === null ? '' : `${msg.words || 'Reading the chat'}, ${msg.percent}%`;
      if (msg.threadId === threadId && (line || doingNow === readingLine)) {
        doingNow = readingLine = line;
        if (working) drawWord();
      }
    }
    else if (msg.type === 'suggestion') { if (msg.threadId === threadId) { hint = msg.text; showHint(hintAsked); } hintAsked = false; }
    else if (msg.type === 'ideas') {
      ideas = {greetings: [...msg.greetings], ideas: [...msg.ideas], words: msg.words};
      const box = $('log').querySelector('.suggest');
      if (box) fillSuggestions(box);
      if (working && !$('word').dataset.word) newWord();
    }
    else if (msg.type === 'thread') {
      if (threadId !== msg.thread.id) { closeSurf(); page = null; deskChat(); }
      if (threadId !== msg.thread.id) quick = [];
      threadId = msg.thread.id;
      drawOutgoing();
      showGlobe();
      drawLine();
      localStorage.thread = threadId;
      const seen = JSON.stringify([msg.thread, msg.busy]);
      relist();
      if (seen === $('log').dataset.seen) return;
      $('log').dataset.seen = seen;
      items = new Map(); starts = new Map(); points = {}; doneWork = {}; study = null;
      if (editing) stopEdit();
      if (msg.think) showThink(msg.think);
      cwd = msg.thread.cwd || '';
      showMode(msg.mode || savedMode(threadId));
      setUsage(msg.usage || null);
      $('log').replaceChildren();
      clearAsks();
      $('title').textContent = msg.thread.name || msg.thread.preview || 'New chat';
      pages = [];
      drawPage({node: newestPage()}, msg.thread.turns || []);
      pages[0].earlier = msg.earlier || null;
      nowDoing(null);
      if (!newestPage().childElementCount) suggestions();
      $('temporary').setAttribute('aria-pressed', String(!!msg.temporary));
      const box = msg.temporary && $('log').querySelector('.suggest');
      if (box) box.prepend(el('p', 'Nothing here is saved, and the memory is not read or added to. It ends half an hour after you leave it.', 'temporary'));
      busy(msg.busy);
      toBottom();
      requestAnimationFrame(lookAround);
      showDrop();
    } else if (msg.type === 'ask') { buzz('ask'); if (msg.params.threadId === threadId) question(msg); openAsks.set(msg.key, msg); showDrop(); }
    else if (msg.type === 'openAsks') { for (const key of [...openAsks.keys()]) if (!msg.keys.includes(key)) openAsks.delete(key); showDrop(); }
    else if (msg.type === 'answered') { const c = $('ask-' + msg.key); if (c) c.remove(); openAsks.delete(msg.key); showDrop(); }
    else if (msg.type === 'library') { shelf = msg.items; if (!$('sheet').hidden && $('sheetTitle').textContent === 'Library') drawShelf(); }
    else if (msg.type === 'libraryResults') { if (msg.seq === searchSeq) { found = msg; if ($('shelfFind') && !$('sheet').hidden) drawShelf(); } }
    else if (msg.type === 'mode') { if (msg.threadId === threadId) showMode(msg.mode); }
    else if (msg.type === 'transfer') {
      if (msg.to) { $('state').textContent = ''; if (msg.threadId === threadId) openChat(msg.to); }
      else $('state').textContent = msg.message || msg.stage + '…';
    }
    else if (msg.type === 'deleting') leave(msg.threadId, msg.on);
    else if (msg.type === 'many') manyDone(msg);
    else if (msg.type === 'browser') { if (msg.threadId === threadId) pageNews(msg); }
    else if (msg.type === 'coding') { if (msg.threadId === threadId) coding(msg); }
    else if (msg.type === 'look') { if (msg.threadId === threadId) looked(msg); }
    else if (msg.type === 'browsing') { surfing = new Map(msg.chats.map(c => [c.threadId, c])); showGlobe(); chatList(threads); }
    else if (msg.type === 'signins') { accounts = msg; if (!$('sheet').hidden && $('sheetTitle').textContent === 'Sign-ins') signinSheet(); }
    else if (msg.type === 'vaultAsk') { if (msg.kind === 'code') codeBox(msg); }
    else if (msg.type === 'vaultFailed') { $('state').textContent = msg.message; for (const e of document.querySelectorAll('[id^="code-"] :disabled')) e.disabled = false; }
    else if (msg.type === 'vaultAskGone') { const box = $('code-' + msg.ask); if (box) box.remove(); }
    else if (msg.type === 'archived' || msg.type === 'deleted') {
      if (leaving.has(msg.threadId)) { clearTimeout(leaving.get(msg.threadId)); leaving.delete(msg.threadId); }
      if (msg.threadId === threadId) { threadId = null; send({op: 'new'}); }
      threads.threads = threads.threads.filter(t => t.id !== msg.threadId);
      relist();
    }
    else if (msg.type === 'renamed') {
      const shown = threads && threads.threads.find(t => t.id === msg.threadId);
      if (shown) shown.name = msg.name;
      if (msg.made) typeTitle(msg.threadId, msg.name);
      else if (msg.threadId === threadId && !typedTitles.has(threadId)) $('title').textContent = msg.name;
      relist();
    }
    else if (msg.type === 'event') {
      event(msg.method, msg.params);
      talkEvent(msg.method, msg.params);
      if (msg.method.startsWith('turn/')) relist();
      if (msg.method === 'turn/completed' && msg.params.threadId === threadId && !$('surf').hidden && desk.shown.startsWith('file')) desk.shown === 'files' ? ask(desk.place && desk.place.path) : ask(desk.shown.slice(5));
      if (msg.method === 'turn/started') setTimeout(relist, 2000);  // a new chat is in the list only after its first message was stored
    } else if (msg.type === 'relist') { relist();
    }
    else if (msg.type === 'error') {
      $('state').textContent = msg.message;
      if (draft) {  // the edit was not accepted: nothing changed, and the text comes back
        editing = draft.editing; $('text').value = draft.text; ({pastes, pictures, files, reused, again} = draft); draft = null;
        $('editing').hidden = false; chips(); composerChanged(); busy(/Stop the reply/.test(msg.message));
      }
      // A chat that was never used is not saved, so it cannot be reopened
      if (/not found|no rollout|is archived/i.test(msg.message)) { threadId = null; delete localStorage.thread; send({op: 'new'}); }
    }
  };
  ws.onclose = () => {
    // only mention it if it takes a while; coming back to the app should look seamless
    if (!noticeTimer) noticeTimer = setTimeout(() => { $('state').textContent = 'Reconnecting…'; }, 3000);
    retry = setTimeout(start, 1000);
  };
}

async function start() {
  let status;
  try { status = await (await fetch('/status')).json(); }
  catch { return setTimeout(start, 3000); }
  if (['off', 'starting', 'closing'].includes(status.power)) return location.reload();  // the switch shows its own page
  $('boot').hidden = true;
  $('login').hidden = status.loggedIn;
  if (status.loggedIn && !$('log').childElementCount) $('log').append(wideLoader());
  $('app').hidden = !status.loggedIn;
  $('code').hidden = !status.needsSetup;
  $('passcode').placeholder = status.needsSetup ? 'Choose a passcode (8+ characters)' : 'Passcode';
  if (status.loggedIn) { connect(); setTimeout(updateSheet, 6000); }
}

$('login').onsubmit = async e => {
  e.preventDefault();
  const reply = await fetch('/login', {method: 'POST', headers: {'Content-Type': 'application/json'},
                                       body: JSON.stringify({code: $('code').value, passcode: $('passcode').value})});
  const body = await reply.json();
  $('loginError').textContent = body.error || '';
  if (body.ok) { $('passcode').value = ''; start(); }
};
$('composer').onsubmit = e => {
  e.preventDefault();
  const later = e.later === true;  // waits for the end of the running reply, instead of going into it
  if (!editing && !pastes.length && !pictures.length && !files.length && !reused.length && !again.length && command($('text').value.trim())) return;
  if ($('send').disabled) return;
  const waits = sendingPictures;
  if (waits.length && (editing || !threadId)) { sendWhenReady = true; $('state').textContent = 'Sending when everything is there.'; return; }
  const text = unfold($('text').value.trim());
  const what = editing ? {op: 'edit', turnId: editing.turn} : {op: 'send', ...(later && working ? {when: 'next'} : {})};
  if ((text || waits.length || pictures.length || files.length || reused.length || again.length) &&
      goes(waits, {...what, threadId, text, images: pictures, files: files.map(f => f.name), library: reused.map(i => i.id), media: again.map(a => a.media),
            mode: $('mode').value, ...(think && model === 'chat' ? {think: research ? 'deep' : think} : {}),
            ...(picked.length || research ? {skills: [...picked, ...(research ? ['deep-research'] : [])]} : {})})) {
    here();
    buzz('send');
    if (recorder) { const late = recorder; recorder = null; late.abort(); }
    if (editing) { draft = {editing, text: $('text').value, pastes, pictures, files, reused, again}; editing = null; $('editing').hidden = true; }
    $('text').value = ''; pastes = []; pictures = []; files = []; reused = []; again = []; picked = []; research = false; sendingPictures = []; chips(); composerChanged();
    if (!outgoing.some(o => o.body.threadId === threadId)) { busy(true); delete $('log').dataset.seen; }
    drawOutgoing();
  }
};
$('text').addEventListener('keydown', e => { if (e.key === 'Enter' && e.ctrlKey && working && !editing) { e.preventDefault(); $('composer').onsubmit({preventDefault() {}, later: true}); } });
$('menu').onclick = () => { $('drawer').hidden = !$('drawer').hidden; relist(); };
// chat mode needs no folder; coding starts by picking one
$('newChat').onclick = () => { $('drawer').hidden = true; send(model === 'chat' ? {op: 'new'} : {op: 'dirs', path: ''}); };
const newTemporary = () => send({op: 'new', temporary: true});
$('temporary').onclick = () => { if ($('temporary').getAttribute('aria-pressed') === 'true') send({op: 'new'}); else newTemporary(); };
$('compose').onclick = () => $('newChat').onclick();
function grow() {
  const box = $('text'), at = box.scrollTop, end = recorder || box.selectionEnd === box.value.length;
  box.style.height = 'auto';
  box.style.height = box.scrollHeight + 'px';
  box.scrollTop = end ? box.scrollHeight : at;  // what is said or typed at the end stays in view
}
$('text').addEventListener('input', () => { grow(); sendButtons(); });
// A message you may want to write next. It shows only when you stay in the empty box for a while.
let hint = '', hintWait = 0, hintAsked = false;  // asked: the wait is already over
function showHint(now) {
  clearTimeout(hintWait);
  const box = $('text'), fits = () => document.activeElement === box && !box.value && !working && !$('chips').children.length;
  $('hint').hidden = true;
  if (!fits()) return;
  hintWait = setTimeout(() => {
    if (!fits()) return;
    if (!hint) { hintAsked = true; return void send({op: 'suggest', threadId}); }
    $('hintText').textContent = hint;
    $('hint').hidden = false;
  }, now === true ? 0 : 4000);
}
function takeHint() { $('text').value = hint; $('hint').hidden = true; $('text').focus(); composerChanged(); }
$('hint').onpointerdown = e => { e.preventDefault(); takeHint(); };
$('text').addEventListener('keydown', e => { if (e.key === 'Tab' && !e.shiftKey && !$('hint').hidden) { e.preventDefault(); takeHint(); } });
for (const news of ['focus', 'blur', 'input']) $('text').addEventListener(news, showHint);
function composerChanged() {
  grow();
  sendButtons();
}
$('log').onclick = () => { $('drawer').hidden = true; };
let looking = false;
$('log').addEventListener('scroll', () => {
  const log = $('log'), gap = away();
  if (gap < 40) following = true;
  else if (!gliding && log.scrollTop < wasAt - 1 && log.scrollHeight >= wasTall) following = false;
  wasAt = log.scrollTop; wasTall = log.scrollHeight;
  $('down').hidden = following || gap < 120;
  if (!looking) { looking = true; setTimeout(() => { looking = false; lookAround(); }, 80); }
}, {passive: true});
$('chats').addEventListener('scroll', moreChats, {passive: true});
let searchChats = 0;
$('down').onclick = () => { $('down').hidden = true; glideDown(); };
for (const kind of ['wheel', 'touchstart']) $('log').addEventListener(kind, () => { gliding = 0; }, {passive: true});
$('log').addEventListener('load', () => { if (following) toBottom(); }, true);  // a picture that has just got its size
new ResizeObserver(() => { if (following) toBottom(); }).observe($('log'));  // the thinking line or the keyboard took some of its room
$('search').oninput = () => {
  chatList(threads);  // what is loaded at once, older ones a moment later
  clearTimeout(searchChats);
  searchChats = setTimeout(relist, 250);
};
$('personalButton').onclick = () => { $('drawer').hidden = true; personalSheet(); };
$('defaultButton').onclick = () => { $('drawer').hidden = true; defaultSheet(); };
$('themeButton').onclick = () => { $('drawer').hidden = true; themeSheet(); };
$('statsButton').onclick = statsSheet;
$('editCancel').onclick = stopEdit;
$('memoryButton').onclick = () => { $('drawer').hidden = true; memorySheet(); };
$('pinDir').onclick = () => send({op: 'pin', kind: 'folder', id: dirPath, on: !pins.folders.includes(dirPath)});
$('sheetClose').onclick = closeSheet;
$('sheet').onclick = e => { if (e.target === $('sheet')) closeSheet(); };

// the chat list, and bottom sheets, move with your finger
let drag = null;
const scrollsSideways = node => { for (; node && node !== document.body; node = node.parentElement) if (node.scrollWidth > node.clientWidth + 2 && /auto|scroll/.test(getComputedStyle(node).overflowX)) return true; return false; };

addEventListener('touchstart', e => {
  drag = null;
  if ($('app').hidden || e.touches.length !== 1 || !$('picker').hidden) return;
  const t = e.touches[0], panel = document.querySelector('.panel');
  if (!$('sheet').hidden) {
    if (panel.contains(e.target) && panel.scrollTop <= 0) drag = {kind: 'sheet', node: panel, x: t.clientX, y: t.clientY};
  } else if (!scrollsSideways(e.target) && !e.target.closest('textarea, input, select')) {
    drag = {kind: 'drawer', node: $('drawer'), x: t.clientX, y: t.clientY, open: !$('drawer').hidden};
  }
}, {passive: true});

addEventListener('touchmove', e => {
  if (!drag) return;
  const t = e.touches[0], dx = t.clientX - drag.x, dy = t.clientY - drag.y, sheetDrag = drag.kind === 'sheet';
  if (!drag.moving) {
    if (Math.abs(dx) < 8 && Math.abs(dy) < 8) return;
    const wanted = sheetDrag ? dy > Math.abs(dx) : Math.abs(dx) > Math.abs(dy) && (drag.open ? dx < 0 : dx > 0);
    if (!wanted) { drag = null; return; }
    drag.moving = true;
    drag.size = sheetDrag ? drag.node.offsetHeight : drag.node.offsetWidth;
    $('app').classList.add('dragging');
    if (!sheetDrag && !drag.open) relist();
  }
  e.preventDefault();
  drag.speed = (sheetDrag ? t.clientY - (drag.last ?? t.clientY) : t.clientX - (drag.last ?? t.clientX));
  drag.last = sheetDrag ? t.clientY : t.clientX;
  if (sheetDrag) {
    drag.at = Math.max(0, dy);
    drag.node.style.transform = 'translateY(' + drag.at + 'px)';
  } else {
    drag.at = Math.min(0, Math.max(-drag.size, (drag.open ? 0 : -drag.size) + dx));
    drag.node.style.visibility = 'visible';
    drag.node.style.transform = 'translateX(' + drag.at + 'px)';
    $('scrim').style.opacity = .6 * (1 + drag.at / drag.size);
  }
}, {passive: false});

function release() {
  if (!drag || !drag.moving) { drag = null; return; }
  const {kind, node, at, size, speed} = drag;
  drag = null;
  $('app').classList.remove('dragging');
  node.getBoundingClientRect();  // settle where the finger left it, then animate from there
  node.style.transform = node.style.visibility = $('scrim').style.opacity = '';
  if (kind === 'sheet') { if (speed > 6 || at > size / 3) closeSheet(); }
  else $('drawer').hidden = !(speed > 4 || (speed > -4 && at > -size / 2));
}
addEventListener('touchend', release);
addEventListener('touchcancel', release);
$('scrim').onclick = () => { $('drawer').hidden = true; };

// no pinch zoom, and keep the message box above the keyboard
for (const type of ['gesturestart', 'gesturechange']) addEventListener(type, e => e.preventDefault(), {passive: false});
if (window.visualViewport) {
  const fit = () => {
    const follow = atBottom();
    document.documentElement.style.setProperty('--vh', visualViewport.height + 'px');
    scrollTo(0, 0);
    if (follow) toBottom();
  };
  visualViewport.addEventListener('resize', fit);
  visualViewport.addEventListener('scroll', fit);
}
setTheme(localStorage.theme);
$('cancelDir').onclick = () => { $('picker').hidden = true; };
$('useDir').onclick = () => { $('picker').hidden = true; send({op: 'new', cwd: dirPath}); };
$('model').onchange = () => send({op: 'model', name: $('model').value});
$('text').addEventListener('paste', e => {
  const text = e.clipboardData.getData('text');
  if (isLong(text)) { e.preventDefault(); document.execCommand('insertText', false, signFor(text)); }
});
let typedBefore = '';
$('text').addEventListener('beforeinput', () => { typedBefore = $('text').value; });
$('text').addEventListener('input', () => { if (pastes.length) mendSigns(typedBefore, $('text')); });
const icon = d => {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), path = document.createElementNS(svg.namespaceURI, 'path');
  svg.setAttribute('viewBox', '0 0 24 24');
  path.setAttribute('d', d);
  svg.append(path);
  return svg;
};
const picker = window.webkit && webkit.messageHandlers && webkit.messageHandlers.pick;
const ATTACH = [
  ['photos', 'Photos', 'file', 'M4 5h16v14H4zM4 16l5-5 4 4 3-3 4 4M9 9h.01'],
  ['camera', 'Camera', 'camera', 'M4 8h3l2-3h6l2 3h3v11H4zM12 10.5a3 3 0 1 0 .01 0'],
  ['files', 'Files', 'anyFile', 'M7 3h7l5 5v13H7zM14 3v5h5']];

$('attach').onclick = () => sheet('Attach', ATTACH.map(([kind, label, input, shape]) => {
  const b = pick(label, () => {
    closeSheet();
    if (picker) picker.postMessage(kind);
    else $(input).click();
  }, 'menuRow');
  b.prepend(icon(shape));
  return b;
}));

/** Into the PC's uploads; returns its name there. */
async function storeFile(blob) {
  $('state').textContent = 'Uploading ' + blob.name + '…';
  try {
    const body = await (await fetch('/upload?name=' + encodeURIComponent(blob.name), {method: 'POST', body: blob})).json();
    $('state').textContent = body.error || '';
    return body.name;
  } catch { $('state').textContent = 'The upload did not go through.'; }
}
/** At most 1600 points as a JPEG, which is all the PC keeps; a phone photo is sent in a tenth of the time. */
async function smaller(blob) {
  try {
    const image = await createImageBitmap(blob, {imageOrientation: 'from-image'});
    const scale = Math.min(1, 1600 / Math.max(image.width, image.height)), canvas = el('canvas');
    canvas.width = Math.round(image.width * scale); canvas.height = Math.round(image.height * scale);
    const paint = canvas.getContext('2d');
    paint.fillStyle = '#fff'; paint.fillRect(0, 0, canvas.width, canvas.height);
    paint.imageSmoothingQuality = 'high';
    paint.drawImage(image, 0, 0, canvas.width, canvas.height);
    image.close();
    return await new Promise(done => canvas.toBlob(small => done(small || blob), 'image/jpeg', .85));
  } catch { return blob; }  // a kind that this browser cannot read; perhaps the PC can
}

/** Sends something to the PC and tells how far it is. */
const post = (url, blob, told) => new Promise((done, fail) => {
  const ask = new XMLHttpRequest();
  ask.open('POST', url);
  ask.upload.onprogress = e => { if (e.lengthComputable) told(e.loaded / e.total); };
  ask.onload = () => { try { done(JSON.parse(ask.responseText)); } catch { fail(new TypeError('no answer')); } };
  ask.onerror = ask.onabort = () => fail(new TypeError('no connection'));
  ask.send(blob);
});

// Pictures and files on their way to the PC: {blob, label, picture, view, share, name once it is there, failed}
let sendingPictures = [], sendWhenReady = false;
const pictureViews = new Map();  // name on the PC -> what this browser shows for it

/** It is shown at once and goes to the PC meanwhile. */
async function bring(one) {
  Object.assign(one, {share: 0, failed: ''});
  try {
    const what = one.picture ? await smaller(one.blob) : one.blob;
    if (one.picture && what.size > 24 * 1024 * 1024) throw new Error('That picture is over 24 MB.');
    if (one.gone) return;
    const body = await post('/upload?' + (one.picture ? 'title=' : 'name=') + encodeURIComponent(one.label), what, share => { one.share = share; drawOutgoing(); });
    if (!body.name) throw new Error(body.error || 'Could not add ' + one.label + '.');
    one.name = body.name; one.blob = null;
    if (one.picture) pictureViews.set(one.name, one.view);
  } catch (e) { one.failed = e instanceof TypeError ? 'Could not add ' + (one.picture ? 'the picture.' : one.label + '.') : e.message; }
  if (one.gone) return;
  if (!sendingPictures.includes(one)) return flush();  // its message has left the box already
  sendingPictures = sendingPictures.filter(o => o !== one);
  if (one.failed) { $('state').textContent = one.failed; sendWhenReady = false; }
  else if (one.picture) pictures.push(one.name); else files.push({name: one.name, label: one.label});
  chips();
  if (sendWhenReady && !sendingPictures.length) { sendWhenReady = false; $('state').textContent = ''; $('composer').requestSubmit(); }
}

function upload(blob, name) {
  const picture = blob.type.startsWith('image/');
  if ((picture ? pictures : files).length + sendingPictures.filter(o => o.picture === picture).length >= 4) { $('state').textContent = 'Four at most per message.'; return; }
  const film = /\.(mp4|mov|m4v|mkv|webm|avi|mpe?g|wmv|3gp|mp3|m4a|wav|ogg|flac|aac|opus)$/i.test(name);
  if (!picture && blob.size > (film ? 1024 : 24) * 1024 * 1024) { $('state').textContent = name + (film ? ' is over 1 GB.' : ' is over 24 MB.'); return; }
  const one = {blob, picture, label: name, view: picture ? URL.createObjectURL(blob) : ''};
  sendingPictures.push(one);
  chips();
  return bring(one);
}

// Messages that were sent before their pictures were there. Each stands at the end of its chat and goes out by itself.
let outgoing = [];  // {body, shown, waits, sent}
const outHere = () => outgoing.filter(o => o.body.threadId === threadId);
function goes(waits, body) {
  if (!waits.length && !outHere().some(o => !o.sent)) return send(body);
  outgoing.push({body, waits, shown: [...pictures.map(name => ({picture: true, name, view: pictureViews.get(name) || '/image/' + name})), ...files, ...reused.map(f => ({label: f.name})), ...again.map(f => ({label: f.name}))]});
  setTimeout(flush);
  return true;
}
/** Sends what is complete, in the order it was written. */
function flush() {
  const held = new Set();
  for (const o of outgoing) {
    const {body, waits} = o;
    if (o.sent || held.has(body.threadId)) continue;
    if (waits.every(w => w.name) && send({...body, images: [...body.images, ...waits.filter(w => w.picture).map(w => w.name)], files: [...body.files, ...waits.filter(w => !w.picture).map(w => w.name)]})) {
      o.sent = true;
      setTimeout(() => arrived(o), 60000);  // normally the chat shows it long before; one that has to be opened first takes a while
      if (body.threadId === threadId) { busy(true); delete $('log').dataset.seen; }
    } else held.add(body.threadId);
  }
  drawOutgoing();
}
/** The chat itself shows it now. */
function arrived(one) { const before = outgoing.length; outgoing = outgoing.filter(o => one ? o !== one : !(o.sent && o.body.threadId === threadId)); if (outgoing.length !== before) drawOutgoing(); }
function takeOut(o) {
  outgoing = outgoing.filter(x => x !== o);
  o.waits.forEach(w => { w.gone = true; });
  if (!$('text').value) { $('text').value = o.body.text; composerChanged(); }
  flush();
}
function drawOutgoing() {
  const box = $('outgoing'), here = outHere(), seen = JSON.stringify(here.map(o => [o.body.text, o.sent, o.waits.map(w => [w.label, Math.floor(w.share * 100), w.name, w.failed])]));
  box.hidden = !here.length;
  if (box.dataset.seen === seen) return;
  box.dataset.seen = seen;
  box.replaceChildren(...here.map(o => {
    const row = el('div', undefined, 'out'), bubble = el('div', undefined, 'me'), shots = el('div', undefined, 'shots'), foot = el('small'), broken = o.waits.filter(w => w.failed), open = o.waits.filter(w => !w.name);
    for (const w of [...o.shown, ...o.waits]) {
      if (!w.picture) { shots.append(el('span', w.label, 'paper')); continue; }
      const tile = el('div', undefined, 'shot' + (w.name || w.failed ? '' : ' going')), image = el('img');
      image.src = w.view; image.alt = w.label || 'Picture'; tile.append(image);
      if (!w.name && !w.failed) tile.append(loader(22, 'Uploading'));
      shots.append(tile);
    }
    bubble.append(shots); if (o.body.text) bubble.append(el('div', o.body.text.length > 1200 ? o.body.text.slice(0, 1200) + '…' : o.body.text));
    row.append(bubble, foot);
    const act = (words, what) => { const b = el('button', words); b.type = 'button'; b.onclick = what; foot.append(b); };
    if (broken.length) {
      foot.className = 'warn'; foot.append(broken[0].failed + ' ');
      act('Try again', () => { broken.forEach(bring); drawOutgoing(); });
    } else if (open.length) foot.append(`Uploading, ${Math.min(99, Math.floor(100 * o.waits.reduce((all, w) => all + (w.name ? 1 : w.share), 0) / o.waits.length))}% `);
    else if (!o.sent) foot.append(ws && ws.readyState === 1 ? 'Waiting for the message before it ' : 'Waiting for the connection ');
    if (!o.sent) act('Cancel', () => takeOut(o));
    return row;
  }));
}

for (const id of ['file', 'camera', 'anyFile']) $(id).onchange = async () => {
  const chosen = [...$(id).files];
  $(id).value = '';  // so that the same one can be picked again
  await Promise.all(chosen.map(file => upload(file, file.name)));
};

// the iPhone app hands chosen items back through here
window.nativeFile = async (name, type, data) => {
  await upload(new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))], {type}), name);
};
$('stop').onclick = () => {
  if (held) { held = false; return; }  // letting go after the question
  if (paused.has(threadId)) pauseChat(threadId, false); else send({op: 'stop', threadId});
};
const askPause = () => { held = true; sheet('This chat', pauseChoices(threadId)); };
$('stop').onpointerdown = e => { held = false; if (e.button === 0) holding = setTimeout(askPause, 450); };
for (const over of ['pointerup', 'pointerleave', 'pointercancel']) $('stop').addEventListener(over, () => clearTimeout(holding));
document.addEventListener('pointerup', () => setTimeout(() => { held = false; }, 50));
$('stop').oncontextmenu = e => { e.preventDefault(); clearTimeout(holding); if (!held) { askPause(); held = false; } };
// the access choice is remembered for each chat
function savedMode(id) {
  try { return JSON.parse(localStorage.modes || '{}')[id] || 'safe'; } catch { return 'safe'; }
}
function showMode(value) {
  $('mode').value = value;
  $('mode').classList.toggle('full', value === 'full');
}
$('mode').onchange = () => {
  showMode($('mode').value);
  let all = {};
  try { all = JSON.parse(localStorage.modes || '{}'); } catch { }
  all[threadId] = $('mode').value;
  localStorage.modes = JSON.stringify(all);
  send({op: 'mode', threadId, mode: $('mode').value});  // the other devices show it too
};
// Speech stays on this device: the button only shows where the browser can promise that. The keyboard's own dictation works everywhere.
const Speech = window.SpeechRecognition || window.webkitSpeechRecognition;
const speech = {langs: [navigator.language || 'en-US'], processLocally: true};
if (Speech && Speech.available && 'processLocally' in Speech.prototype)
  Speech.available(speech).then(state => { $('mic').hidden = state === 'unavailable'; }, () => {});
// The microphone opens and closes with a sound of its own.
const cues = Object.fromEntries(['listen', 'heard'].map(name => [name, Object.assign(new Audio('/onyx-' + name + '.wav'), {preload: 'auto'})]));
function cue(name) {
  cues[name].currentTime = 0;
  cues[name].play().catch(() => {});
}
$('mic').onclick = async () => {
  if (recorder) return recorder.stop();
  try {
    if (await Speech.available(speech) !== 'available') {
      $('state').textContent = 'Getting the speech model for this device…';
      if (!await Speech.install(speech)) throw new Error('the speech model could not be added to this device');
    }
    const before = $('text').value;
    recorder = new Speech();
    Object.assign(recorder, {lang: speech.langs[0], processLocally: true, continuous: true, interimResults: true});
    const mine = recorder;
    recorder.onresult = e => {
      if (recorder !== mine) return;  // it was sent already; late words would bring it back
      $('text').value = [before.trim(), [...e.results].map(r => r[0].transcript).join('').trim()].filter(Boolean).join(' ');
      composerChanged();
    };
    recorder.onerror = e => { if (recorder === mine) $('state').textContent = 'Microphone: ' + e.error; };
    recorder.onend = () => {
      if (recorder && recorder !== mine) return;
      recorder = null;
      cue('heard');
      $('mic').classList.remove('on');
      if ($('state').textContent.startsWith('Listening')) $('state').textContent = '';
    };
    recorder.start();
    cue('listen');
    $('mic').classList.add('on');
    $('state').textContent = 'Listening… tap the mic again to finish';
  } catch (e) { recorder = null; $('state').textContent = 'Microphone: ' + e.message; }
};
document.addEventListener('visibilitychange', () => {
  send({op: 'visible', on: !document.hidden});
  if (document.hidden || $('app').hidden) return;
  if (!ws || ws.readyState > 1) start();
  else if (threadId) send(openOp(threadId));
});
start();

// The library: every upload and every generated picture
const bytes = n => n < 1e6 ? Math.max(1, Math.round(n / 1e3)) + ' KB' : (n / 1e6).toFixed(1) + ' MB';

$('libraryButton').onclick = () => {
  $('drawer').hidden = true;
  const find = el('input'), tabs = el('div', undefined, 'tabs'), grid = el('div', undefined, 'grid');
  find.type = 'search'; find.placeholder = 'Search names, words or what a picture shows'; find.id = 'shelfFind';
  found = null;
  find.oninput = () => {
    drawShelf();  // names at once, what is inside a moment later
    clearTimeout(searchTimer);
    const query = find.value.trim();
    if (query.length < 2) { searchSeq++; return; }
    searchTimer = setTimeout(() => send({op: 'librarySearch', query, seq: ++searchSeq}), 250);
  };
  tabs.append(...[['all', 'All'], ['image', 'Pictures'], ['file', 'Files']].map(([kind, label]) => {
    const b = el('button', label);
    b.type = 'button';
    b.dataset.kind = kind;
    b.onclick = () => { shelfKind = kind; drawShelf(); };
    return b;
  }));
  grid.id = 'shelf';
  sheet('Library', [find, tabs, grid]);
  drawShelf();
  send({op: 'library'});
};

let shelfNow = [];  // the library as it is shown, for going from one picture to the next
function drawShelf() {
  const want = $('shelfFind').value.trim().toLowerCase();
  document.querySelectorAll('.tabs button').forEach(b => b.classList.toggle('on', b.dataset.kind === shelfKind));
  const hits = found && found.query.toLowerCase() === want ? new Map(found.items.map((r, n) => [r.id, {...r, n}])) : null;
  const shown = (shelf || []).filter(i => (shelfKind === 'all' || i.kind === shelfKind) &&
    (i.name.toLowerCase().includes(want) || (hits && hits.has(i.id))));
  const top = i => pins.files.indexOf(i.id) + 1 || Infinity;
  if (!want) shown.sort((a, b) => top(a) === top(b) ? 0 : top(a) - top(b));
  if (hits) shown.sort((a, b) => (hits.has(a.id) ? hits.get(a.id).n : 1e6) - (hits.has(b.id) ? hits.get(b.id).n : 1e6));
  shelfNow = shown;
  $('shelf').replaceChildren(...shown.map(item => {
    const b = el('button', undefined, 'thing');
    b.type = 'button';
    if (item.kind === 'image') {
      const img = el('img');
      img.loading = 'lazy'; img.alt = ''; img.src = '/library/' + item.id + '?thumb=1';
      b.append(img);
    } else b.append(el('strong', (item.name.split('.').pop() || 'file').slice(0, 5).toUpperCase()));
    b.append(el('span', item.name));
    if (top(item) < Infinity) b.classList.add('pinned');
    const hit = hits && hits.get(item.id);
    if (hit && hit.snippet) b.append(el('span', hit.snippet, 'snippet'));
    b.onclick = () => shelfItem(item);
    return b;
  }));
  if (!shown.length) $('shelf').append(shelf ? el('p', want ? 'Nothing found.' : 'Nothing here yet.', 'note') : wideLoader(40));
  if (want && found && found.indexing) $('shelf').append(el('p', found.indexing + ' items are still being looked at, so more may turn up.', 'note wideNote'));
}

function shelfItem(item) {
  const about = [item.source === 'generated' ? 'Generated' : 'Uploaded', new Date(item.at * 1000).toLocaleString(),
                 bytes(item.size), item.width ? item.width + ' × ' + item.height : ''].filter(Boolean).join(' · ');
  const nodes = [];
  if (item.kind === 'image') {
    const img = el('img', undefined, 'large'), all = shelfNow.filter(i => i.kind === 'image'), n = all.findIndex(i => i.id === item.id);
    img.alt = item.name; img.src = '/library/' + item.id; img.style.cursor = 'zoom-in';
    img.onclick = () => gallery((n < 0 ? [item] : all).map(i => ({src: '/library/' + i.id, small: '/library/' + i.id + '?thumb=1', name: i.name})), Math.max(0, n));
    nodes.push(img);
  }
  const link = el('a', 'Download', 'pick');
  link.href = '/library/' + item.id; link.download = item.name;
  nodes.push(el('p', item.name), el('p', about, 'note'), link,
    pick('Use in this chat', () => {
      if (reused.length >= 8) { $('state').textContent = 'Eight at most per message.'; return closeSheet(); }
      if (!reused.some(i => i.id === item.id)) reused.push(item);
      chips(); closeSheet(); $('text').focus();
    }));
  if (item.kind === 'image') nodes.push(pick('Change this picture', () => pictureView({
    src: '/library/' + item.id, title: item.name.replace(/\.\w+$/, ''), about: item.width + ' × ' + item.height, from: {library: [item.id]}})));
  if (item.threadId) nodes.push(pick('Open its chat', () => { closeSheet(); openChat(item.threadId); }));
  if (canPin) nodes.push(pick(pins.files.includes(item.id) ? 'Unpin' : 'Pin to the top', () => { send({op: 'pin', kind: 'file', id: item.id, on: !pins.files.includes(item.id)}); $('libraryButton').onclick(); }));
  nodes.push(pick('Remove', () => sheet('Remove from the library?', [
    el('p', item.name + ' leaves the library on every device. The file is kept on your PC in a folder named removed.', 'note'),
    pick('Remove', () => { send({op: 'libraryRemove', id: item.id}); $('libraryButton').onclick(); }, 'danger'),
    pick('Keep it', () => shelfItem(item))]), 'danger'),
    pick('Back to the library', () => $('libraryButton').onclick()));
  sheet(item.kind === 'image' ? 'Picture' : 'File', nodes);
}

function wideLoader(size = 56) {
  const box = el('div', undefined, 'wideLoader');
  box.append(loader(size));
  return box;
}
{
  const sky = el('canvas', undefined, 'bigOrb');
  if (window.orb) { $('boot').append(sky); orb(sky); } else $('boot').append(loader(72));
}

function chips() {
  const chip = (label, remove) => {
    const b = el('button', label + '  ×');
    b.type = 'button';
    b.onclick = () => { remove(); chips(); };
    return b;
  };
  const tile = (view, going, remove) => {
    const b = chip('', remove), image = el('img');
    image.src = view; image.alt = '';
    b.className = going ? 'shot going' : 'shot';
    b.setAttribute('aria-label', going ? 'Adding the picture. Remove' : 'Remove picture');
    b.replaceChildren(image, ...(going ? [loader(18, 'Adding')] : [el('span', '×')]));
    return b;
  };
  $('chips').replaceChildren(
    ...(research ? [chip('Deep research', () => { research = false; })] : []),
    ...picked.map((name, i) => chip('Skill: ' + name, () => picked.splice(i, 1))),
    ...pictures.map((p, i) => tile(pictureViews.get(p) || '/image/' + p, false, () => pictures.splice(i, 1))),
    ...sendingPictures.map(p => (p.picture ? remove => tile(p.view, true, remove) : remove => { const b = chip(p.label, remove); b.prepend(loader(14, 'Adding')); return b; })(() => { p.gone = true; sendingPictures = sendingPictures.filter(o => o !== p); })),
    ...files.map((f, i) => chip(f.label, () => files.splice(i, 1))),
    ...reused.map((f, i) => chip(f.name, () => reused.splice(i, 1))),
    ...again.map((f, i) => chip(f.name.slice(0, 40), () => again.splice(i, 1))));
  sendButtons();
}

function showDirs(msg) {
  dirPath = msg.path;
  $('picker').hidden = false;
  $('where').textContent = msg.path || 'Choose a drive or folder';
  $('useDir').hidden = !msg.path;
  const button = (label, path) => {
    const b = el('button', label);
    b.type = 'button';
    b.onclick = () => send({op: 'dirs', path});
    return b;
  };
  $('pinDir').hidden = !canPin || !msg.path;
  $('pinDir').textContent = pins.folders.includes(msg.path) ? 'Unpin' : 'Pin';
  const pinned = msg.path ? [] : pins.folders.map(p => {
    const b = button(p.split(String.fromCharCode(92)).pop() || p, p);
    b.append(el('small', p));
    b.classList.add('pinned');
    return b;
  });
  const up = msg.parent === null ? [] : [button('‹ Back', msg.parent)];
  $('dirList').replaceChildren(...up, ...pinned,
    ...msg.shortcuts.filter(p => !pinned.length || !pins.folders.includes(p)).map(p => button(p, p)),
    ...msg.folders.map(p => button(msg.path ? p.split(String.fromCharCode(92)).pop() : p, p)));
}

// The / menu. These are handled by the app; the text is not sent to the model.
const COMMANDS = {
  new: ['Start a new chat', () => $('newChat').onclick()],
  temporary: ['A chat that is not saved', newTemporary],
  resume: ['Open an earlier chat', () => { $('drawer').hidden = false; relist(); }],
  permissions: ['Choose what Codex may access', arg => {
    if (/full/i.test(arg || '')) return setMode('full');
    if (/folder|safe/i.test(arg || '')) return setMode('safe');
    choose([['Folder', 'Edits stay in the chat folder', () => setMode('safe')],
            ['Full PC', 'No sandbox, never asks', () => setMode('full')]]);
  }],
  picture: ['Make a picture: /picture a red fox in snow', wish => { if (wish) picturePrompt = wish; picturesPage(); }],
  library: ['Every file and picture', () => $('libraryButton').onclick()],
  stats: ['Tokens, speed and PC load', () => statsSheet()],
  restart: ['Restart Onyx on the PC, for example when the model stands still', () => shutdownSheet(true)],
  shutdown: ['Shut down Onyx to free the PC, for games for example', () => shutdownSheet()],
  theme: ['Change the colors', () => themeSheet()],
  default: ['Which model new chats use', () => defaultSheet()],
  model: ['Switch the model for all chats', () => choose(Object.entries(models).map(([name, label]) =>
    [label, name === model ? 'in use' : '', () => send({op: 'model', name})]))],
  status: ['Show this chat\'s folder, model and access', () => {
    $('state').textContent = [cwd, models[model] || model, $('mode').selectedOptions[0].text,
                              working ? 'working' : 'idle'].filter(Boolean).join(' | ');
  }],
  transfer: ['Continue in a new chat: /transfer chat or coding', arg => {
    const to = Object.keys(models).find(name => name === (arg || '').trim().toLowerCase());
    if (to) return moveOn(threadId, to);
    choose(Object.entries(models).map(([name, label]) => ['/transfer ' + name, 'With ' + label, () => moveOn(threadId, name)]));
  }],
  fork: ['Make an exact copy of this chat', () => send({op: 'fork', threadId})],
  instant: ['Answer at once, chat model', () => chooseThink('instant')],
  quick: ['Think briefly, chat model', () => chooseThink('quick')],
  deep: ['Take its time, chat model', () => chooseThink('deep')],
  memory: ['What Onyx remembers', () => memorySheet()],
  instructions: ['Your name and your own instructions', () => personalSheet()],
  compact: ['Summarize the chat to make room', () => {
    if (send({op: 'compact', threadId})) $('state').textContent = 'Making room…';
  }],
  rename: ['Rename this chat: /rename new name', name => {
    if (name) return send({op: 'rename', threadId, name});
    $('text').value = '/rename ';
    $('text').focus();
  }],
  stop: ['Stop the current reply', () => send({op: 'stop', threadId})]
};

function setMode(value) {
  $('mode').value = value;
  $('mode').onchange();
  $('state').textContent = 'Access: ' + $('mode').selectedOptions[0].text;
}

// rows are [title, description, action]
function choose(rows) {
  $('commands').replaceChildren(...rows.map(([title, about, action]) => {
    const b = el('button', title);
    b.type = 'button';
    b.append(el('small', about));
    b.onclick = () => { $('commands').hidden = true; action(); };
    return b;
  }));
  $('commands').hidden = !rows.length;
}

function command(text) {
  const match = /^\/([a-z]*)(?: +([^\n]*))?$/i.exec(text);
  if (!match) return false;
  $('text').value = '';
  composerChanged();
  $('commands').hidden = true;
  if (Object.hasOwn(COMMANDS, match[1].toLowerCase())) COMMANDS[match[1].toLowerCase()][1](match[2]);
  else $('state').textContent = 'Unknown command. Type / to see the list.';
  return true;
}

$('text').addEventListener('input', () => {
  const value = $('text').value;
  if (/^\/permissions +[a-z ]*$/i.test(value)) return COMMANDS.permissions[1]();
  const match = /^\/([a-z]*) *$/i.exec(value);
  if (!match) { $('commands').hidden = true; return; }
  choose(Object.entries(COMMANDS).filter(([name]) => name.startsWith(match[1].toLowerCase()))
    .map(([name, [about]]) => ['/' + name, about, () => command('/' + name)]));
});

// Three ways to think, for the chat model. Kept per chat on the PC.
let defaultThink = '';
function showThink(value) {
  think = value;
  $('think').value = value;
  $('think').hidden = !value || model !== 'chat';
}
function chooseThink(value) {
  if (!defaultThink || model !== 'chat') { $('state').textContent = 'This is for the chat model.'; return; }
  showThink(value);
  // every device shows the same at once; before a chat has begun it is the choice for new ones
  if (threadId) send({op: 'think', threadId, think: value}); else { defaultThink = value; send({op: 'settings', think: value}); }
  $('state').textContent = $('think').selectedOptions[0].text + ' from the next message on.';
}
$('think').onchange = () => chooseThink($('think').value);

// What all chats share. Kept on the PC.
let memory = null;
function memoryNews(msg) {
  memory = msg;
  if (!$('sheet').hidden && $('sheetTitle').textContent === 'Memory' && !$('sheetBody').querySelector('.noteEdit')) memorySheet(true);
}
function memorySheet(known) {
  if (!defaultThink) { $('state').textContent = 'The memory comes with the next version of the server.'; return; }
  if (!known) send({op: 'memory'});
  if (!memory) { sheet('Memory', [wideLoader(40)]); return; }
  const list = el('div'), find = el('input', undefined, 'name');
  find.type = 'search'; find.placeholder = 'Search notes'; find.value = known && $('noteFind') ? $('noteFind').value : ''; find.id = 'noteFind';
  const draw = () => {
    const want = find.value.trim().toLowerCase(), rows = memory.notes.filter(n => n.text.toLowerCase().includes(want));
    list.replaceChildren(...rows.map(n => {
      const b = pick(n.text, () => noteSheet(n), 'noteRow');
      b.append(el('small', [n.by === 'you' ? 'Written by you' : n.chat ? 'From “' + n.chat + '”' : 'From a chat', new Date(n.at * 1000).toLocaleDateString()].join(' · ')));
      return b;
    }));
    if (!rows.length) list.append(el('p', want ? 'Nothing found.' : 'Nothing is remembered yet.', 'note'));
  };
  find.oninput = draw;
  draw();
  sheet('Memory', [el('p', memory.on ? 'Every chat and both models can use these notes. They stay on your PC.' : 'Switched off. The notes are kept, but no chat uses them.', 'note'),
    pick(memory.on ? 'Switch the memory off' : 'Switch the memory on', () => send({op: 'memorySwitch', on: !memory.on})), pick('Add a note', () => noteSheet({text: ''})), find, list,
    ...(memory.notes.length ? [pick('Delete all notes', () => sheet('Delete all notes?', [el('p', 'All ' + memory.notes.length + ' notes are deleted for every device. This cannot be undone.', 'note'),
      pick('Delete all', () => { send({op: 'memoryClear'}); memorySheet(); }, 'danger'), pick('Keep them', () => memorySheet(true))]), 'danger')] : [])]);
}
function noteSheet(n) {
  const field = el('textarea', undefined, 'wish noteEdit');
  field.value = n.text; field.maxLength = 300;
  setTimeout(() => { field.focus(); field.setSelectionRange(field.value.length, field.value.length); });
  sheet(n.id ? 'Note' : 'New note', [field, pick('Save', () => { if (field.value.trim()) send({op: 'memorySet', id: n.id, text: field.value}); memorySheet(); }),
    ...(n.id ? [pick('Delete', () => { send({op: 'memoryForget', id: n.id}); memorySheet(); }, 'danger')] : []), pick('Back', () => memorySheet(true))]);
}
// Under the message it belongs to, so it moves up with the chat
function remembered(msg) {
  if (msg.threadId !== threadId) return;  // it is there when that chat is opened
  const line = el('div', (msg.type === 'forgot' ? 'Removed from memory: ' : '✓ Saved to memory: ') + msg.text + ' ', 'keptLine'), undo = el('button', 'Undo'), follow = atBottom();
  undo.type = 'button';
  undo.onclick = () => { if (send(msg.type === 'forgot' ? {op: 'memorySet', text: msg.text} : {op: 'memoryForget', id: msg.id})) line.remove(); };
  line.append(undo);
  line.dataset.note = msg.id;
  for (const old of $('log').querySelectorAll('.keptLine')) if (old.dataset.note === msg.id) old.remove();
  const asked = [...$('log').querySelectorAll('[data-turn]')].filter(n => n.matches('.me, .mine')), own = msg.turnId ? asked.find(n => n.dataset.turn === msg.turnId) : asked.at(-1);
  if (!own) { if (msg.turnId) return; newestPage().append(line); }  // its message is further up and not loaded
  else {
    if (own.dataset.turn) line.dataset.turn = own.dataset.turn;
    let last = own;
    while (last.nextElementSibling && last.nextElementSibling.classList.contains('keptLine')) last = last.nextElementSibling;
    last.after(line);
  }
  if (follow) toBottom();
}

function showModel(msg) {
  const select = $('model');
  models = msg.available;
  model = msg.switching || msg.current || '';
  select.hidden = Object.keys(msg.available).length < 2;
  select.replaceChildren(...Object.entries(msg.available).map(([value, label]) => new Option(label, value)));
  select.value = msg.switching || msg.current || '';
  select.disabled = !!msg.switching;
  showThink(think || defaultThink);
  if (ideasFor !== (msg.current || ideasFor)) { ideasFor = msg.current; send({op: 'ideas'}); }
  // the message box waits too; what is typed in it stays
  $('composer').classList.toggle('loading', !!msg.switching);
  $('text').placeholder = msg.switching ? 'Loading ' + msg.available[msg.switching] + '…' + (msg.percent != null ? ` ${msg.percent}%` : '') : 'Ask anything';
  $('send').disabled = !!msg.switching;
  $('send').setAttribute('aria-label', msg.switching ? 'Loading the model' : 'Send');
  sendButtons();
  if (!msg.switching) $('sendWait').replaceChildren(); else if (!$('sendWait').childElementCount) $('sendWait').append(loader(20));
}

// Notifications: only the Home Screen web version can receive them on a free Apple account
const canNotify = !shell && 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;

const keyBytes = text => Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));

async function enableAlerts(note) {
  try {
    if (await Notification.requestPermission() !== 'granted') {
      note.textContent = 'Not allowed. Turn it on in iPhone Settings, Notifications, Onyx.';
      return;
    }
    note.textContent = 'Turning on…';
    const registration = await navigator.serviceWorker.ready;
    const {key} = await (await fetch('/push/key')).json();
    const subscription = await registration.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: keyBytes(key)});
    const reply = await fetch('/push/subscribe', {method: 'POST', headers: {'Content-Type': 'application/json'},
                                                  body: JSON.stringify(subscription)});
    note.textContent = reply.ok ? 'On. A test notification is on its way.' : 'The PC did not accept it.';
  } catch (e) { note.textContent = 'Could not turn on: ' + e.message; }
}

$('alertsButton').onclick = () => {
  $('drawer').hidden = true;
  if (shell) return sheet('Notifications', [el('p', 'This app tells you when a chat finishes or needs your approval while you are not looking at it. The system settings of this device turn that off.', 'note')]);
  const note = el('p', canNotify ? 'You will hear when a chat finishes or needs your approval.'
    : 'To get notifications: open this site in Safari, tap Share, then Add to Home Screen, and open it from that icon.', 'note');
  sheet('Notifications', canNotify ? [note, pick('Turn on notifications', () => enableAlerts(note))] : [note]);
};

function openChat(id) {
  pages = []; following = true; delete $('log').dataset.seen;  // the old chat's pages must not ask for more of this one
  threadId = id;
  localStorage.thread = id;
  drawOutgoing();
  send(openOp(id));
}

if (canNotify) {
  navigator.serviceWorker.register('/sw.js').catch(() => {});
  navigator.serviceWorker.addEventListener('message', e => { if (e.data && e.data.chat) openChat(e.data.chat); });
}
const wanted = new URLSearchParams(location.search).get('chat');
if (wanted) {
  threadId = localStorage.thread = wanted;
  history.replaceState(null, '', '/');
}
