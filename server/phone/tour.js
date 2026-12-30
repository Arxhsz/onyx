// A short walk through Onyx, for the first visit and whenever it is asked for in the menu. The same pages as in the apps.
const TOUR = [
  ['Ask anything', 'Write in the box below, or press the microphone and talk. Everything runs on your own computer: no account, and no words that leave it unless the AI looks something up on the web.', 'M4 6.500h16v10H11l-4 3.500v-3.500H4z'],
  ['Chat, Coding, Images', 'The menu at the top left of a chat changes what it is for. Chat talks and looks things up, Coding works in a folder on your computer, and Images draws and changes pictures.', 'M5 6h14M5 12h14M5 18h9'],
  ['Folder or Full PC', 'In Folder the AI only changes files in the folder of the chat and asks before anything else. Full PC lets it use the whole computer without asking. You choose that for each chat.', 'M3.500 7.500h6l2 2h9v9h-17z'],
  ['Write while it works', 'A message you send during a reply joins what it is doing. Press stop to end it, or hold stop to pause it. Three chats can run at once, and the rest wait in line.', 'M7 5v14M17 5v14'],
  ['Keep things tidy', 'Put chats into projects with their own files and notes. Select marks many chats at once to rename, move, archive or delete them. Search also finds words from inside chats.', 'M4 7h9M4 12h9M4 17h9M16 12l2 2 3.500-4'],
  ['It remembers, and it keeps secrets', 'Say “remember that…” and it knows it in every chat; Memory shows and changes all of it. Passwords stay in the vault. The AI can use one when you allow it, but it never sees it.', 'M7 11V8a5 5 0 0 1 10 0v3M5 11h14v9H5z'],
  ['On all your devices', 'Your chats are the same on your phone, tablet and other computers. Any of them can also shut Onyx down or start it again, which gives your computer its memory back for games.', 'M4 5h12v9H4zM18 9h3v10h-5v-2M8 18h5'],
];

function tour() {
  let n = 0;
  const box = el('dialog', undefined, 'tour'), page = el('div', undefined, 'tourPage'), dots = el('div', undefined, 'tourDots'), acts = el('div', undefined, 'tourActs');
  const end = () => { localStorage.toured = '1'; box.close(); box.remove(); $('text').focus({preventScroll: true}); };
  const draw = () => {
    const [title, words, shape] = TOUR[n], head = el('h2', title);
    head.tabIndex = -1;
    page.replaceChildren(icon(shape), head, el('p', words));
    page.style.animation = 'none'; void page.offsetWidth; page.style.animation = '';
    dots.replaceChildren(...TOUR.map((_, i) => el('i', undefined, i === n ? 'on' : '')));
    dots.setAttribute('aria-label', `Page ${n + 1} of ${TOUR.length}`); dots.setAttribute('role', 'img');
    const skip = el('button', n ? 'Back' : 'Skip', 'tourSkip'), next = el('button', n === TOUR.length - 1 ? 'Start' : 'Next', 'tourNext');
    skip.type = next.type = 'button';
    skip.onclick = () => { if (n) { n--; draw(); } else end(); };
    next.onclick = () => { if (n === TOUR.length - 1) end(); else { n++; draw(); } };
    acts.replaceChildren(skip, dots, next); next.focus({preventScroll: true});
  };
  box.onkeydown = e => { if (e.key === 'ArrowRight' && n < TOUR.length - 1) { n++; draw(); } if (e.key === 'ArrowLeft' && n) { n--; draw(); } };
  box.oncancel = e => { e.preventDefault(); end(); };
  let from = null;
  box.ontouchstart = e => { from = e.touches[0].clientX; };
  box.ontouchend = e => { const way = e.changedTouches[0].clientX - from; if (way < -50 && n < TOUR.length - 1) { n++; draw(); } if (way > 50 && n) { n--; draw(); } };
  box.append(page, acts); document.body.append(box); box.showModal(); draw();
}

{
  const foot = document.querySelector('#drawer .foot');
  const add = (words, action) => { const b = el('button', words); b.type = 'button'; b.onclick = () => { $('drawer').hidden = true; action(); }; foot.append(b); };
  add('Models and setup', () => { location.href = '/setup'; });
  add('Look for updates', () => { closeSheet(); updateSheet(true); });
  add('Tour', tour);
  if (new URLSearchParams(location.search).has('tour')) { history.replaceState(null, '', '/'); if (!localStorage.toured) tour(); }
}
