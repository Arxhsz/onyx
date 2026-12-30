// Pictures: describe one, watch it appear, tap spots to say what should change. Uses the helpers of app.js.
let studio = null, shape = 'square', picturePrompt = '', fresh = new Set();
const SHAPES = [['square', 'Square'], ['portrait', 'Tall'], ['landscape', 'Wide']];
const picturesOpen = () => !$('sheet').hidden && $('sheetTitle').textContent === 'Pictures';

$('picturesButton').onclick = () => { $('drawer').hidden = true; picturesPage(); };

function picturesPage() {
  const text = el('textarea', undefined, 'wish'), tabs = el('div', undefined, 'tabs'), go = el('button', 'Make picture', 'make');
  text.rows = 3;
  text.placeholder = 'Describe a picture';
  text.value = picturePrompt;
  text.oninput = () => { picturePrompt = text.value; };
  tabs.append(...SHAPES.map(([name, label]) => {
    const b = el('button', label, name === shape ? 'on' : '');
    b.type = 'button';
    b.onclick = () => { shape = name; for (const other of tabs.children) other.classList.toggle('on', other === b); };
    return b;
  }));
  go.type = 'button';
  go.onclick = () => {
    if (!text.value.trim()) return text.focus();
    if (send({op: 'imagine', prompt: text.value.trim(), shape})) { text.value = picturePrompt = ''; note(''); }
  };
  const jobs = el('div'), grid = el('div', undefined, 'grid'), info = el('p', undefined, 'note');
  jobs.id = 'jobs'; grid.id = 'gallery'; info.id = 'pictureNote';
  sheet('Pictures', [text, tabs, go, info, jobs, grid]);
  drawPictures();
  send({op: 'images'});
}

function note(text) { if ($('pictureNote')) $('pictureNote').textContent = text; }

function pictureNews(msg) {
  if (msg.type === 'images') studio = msg;
  else if (msg.type === 'imageJob' && studio) {
    const job = studio.jobs.find(j => j.id === msg.id);
    if (job) Object.assign(job, {percent: msg.percent, stage: msg.stage, preview: msg.preview});
  } else if (msg.type === 'imageDone') fresh.add(msg.id);  // the new list follows by itself
  else if (msg.type === 'imageFailed') {
    if (picturesOpen()) note(msg.message);
    else $('state').textContent = msg.message;
  }
  if (picturesOpen()) drawPictures();
}

function drawPictures() {
  if (!studio) return;
  if (!studio.ready) note('The picture model is not on your PC yet.');
  const cards = new Map([...$('jobs').children].map(c => [c.dataset.id, c]));
  $('jobs').replaceChildren(...studio.jobs.map(job => {
    let card = cards.get(job.id);
    if (!card) {
      card = el('div', undefined, 'job');
      card.dataset.id = job.id;
      const stop = el('button', 'Stop'), bar = el('progress'), view = el('div', undefined, 'view');
      stop.type = 'button';
      stop.onclick = () => { stop.disabled = true; send({op: 'imagineStop', id: job.id}); };
      bar.max = 100;
      view.style.aspectRatio = job.width + ' / ' + job.height;
      const line = el('div', undefined, 'row');
      line.append(el('span', '', 'stage'), stop);
      if (job.from) { const sent = el('img', undefined, 'sent'); sent.src = '/image/' + job.from; sent.alt = 'The picture you sent'; card.append(sent); }
      card.append(view, el('p', job.prompt || 'Changing a picture'), bar, line);
    }
    card.querySelector('progress').value = job.percent;
    card.querySelector('.stage').textContent = job.stage + (job.percent ? ' · ' + job.percent + '%' : '');
    if (job.preview && card.dataset.preview !== String(job.preview)) {
      card.dataset.preview = job.preview;
      const img = el('img');
      img.alt = '';
      // each preview is a little sharper and fades in over the one before
      img.style.filter = 'blur(' + Math.max(2, 14 - job.preview * 3) + 'px)';
      img.onload = () => { const old = [...card.querySelectorAll('.view img')].slice(0, -1); setTimeout(() => old.forEach(o => o.remove()), 900); };
      img.onerror = () => img.remove();
      img.src = '/image/' + job.id + '-preview?n=' + job.preview;
      card.querySelector('.view').append(img);
    }
    return card;
  }));
  const shown = [...studio.pictures].reverse(), key = shown.map(p => p.id).join();
  if ($('gallery').dataset.key === key) return;
  $('gallery').dataset.key = key;
  $('gallery').replaceChildren(...shown.map(p => {
    const b = el('button', undefined, 'thing' + (fresh.delete(p.id) ? ' fresh' : '')), img = el('img');
    b.type = 'button';
    img.loading = 'lazy'; img.alt = p.prompt || 'Picture'; img.src = '/image/' + p.id;
    b.append(img);
    b.onclick = () => pictureView({src: '/image/' + p.id, title: p.prompt || 'Changed picture', about: p.width + ' × ' + p.height +
      (p.seconds ? ' · made in ' + p.seconds + ' s' : '') + (p.looked ? ' · looked up “' + p.looked + '”' : ''), from: {parent: p.id}, remove: {op: 'imageRemove', id: p.id}});
    return b;
  }));
}

// One picture, large. Tapping it puts a numbered pin there with a field for what should change.
function pictureView(item) {
  const marks = [], stage = el('div', undefined, 'pins'), img = el('img', undefined, 'large'), list = el('div', undefined, 'marks');
  const all = el('textarea', undefined, 'wish'), go = el('button', 'Make the change', 'make');
  img.src = item.src; img.alt = item.title;
  stage.append(img);
  const draw = focus => {
    stage.querySelectorAll('.pin').forEach(p => p.remove());
    list.replaceChildren(...marks.map((m, i) => {
      const pin = el('span', String(i + 1), 'pin'), row = el('div', undefined, 'mark'), field = el('input'), drop = el('button', '×');
      pin.style.left = m.x * 100 + '%'; pin.style.top = m.y * 100 + '%';
      stage.append(pin);
      field.value = m.text; field.placeholder = 'What should change here?'; field.maxLength = 300;
      field.oninput = () => { m.text = field.value; };
      drop.type = 'button'; drop.setAttribute('aria-label', 'Remove this comment');
      drop.onclick = () => { marks.splice(i, 1); draw(); };
      row.append(el('span', String(i + 1), 'number'), field, drop);
      return row;
    }));
    if (focus) list.lastChild.querySelector('input').focus();
  };
  img.onclick = e => {
    if (marks.length >= 12) return;
    const box = img.getBoundingClientRect();
    marks.push({x: (e.clientX - box.left) / box.width, y: (e.clientY - box.top) / box.height, text: ''});
    draw(true);
  };
  all.rows = 2; all.placeholder = 'Or describe a change to the whole picture';
  go.type = 'button';
  go.onclick = () => {
    const asked = marks.filter(m => m.text.trim());
    if (!asked.length && !all.value.trim()) return all.focus();
    if (send({op: 'imagine', prompt: all.value.trim(), marks: asked, ...item.from})) picturesPage();
  };
  const save = el('a', 'Download', 'pick');
  save.href = item.src; save.download = (item.title.replace(/[^\p{L}\p{N} ]/gu, '').trim().slice(0, 50) || 'Picture') + '.png';
  const nodes = [stage, el('p', item.title), el('p', item.about + ' · Tap the picture to comment on a spot', 'note'), list, all, go, save];
  if (item.remove) nodes.push(pick('Remove', () => sheet('Remove this picture?', [
    el('p', 'It leaves every device. The file is kept on your PC in a folder named removed.', 'note'),
    pick('Remove', () => { send(item.remove); picturesPage(); }), pick('Keep it', () => pictureView(item))])));
  nodes.push(pick('Back to pictures', picturesPage));
  sheet('Change picture', nodes);
}
