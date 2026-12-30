// Pictures large, inside the page: swipe or use the arrow keys for the next one, pinch or tap twice to come closer, pull down to close.
let galleryShut = null;

/** `all` is [{src, small, name, change}], `first` the place of the one that was tapped. */
function gallery(all, first) {
  galleryShut?.();
  const box = el('div', undefined, 'galleryBox'), row = el('div', undefined, 'galleryRow'), bar = el('div', undefined, 'galleryBar');
  const count = el('span', undefined, 'galleryCount'), save = el('a', undefined, 'galleryKnob'), change = el('button', undefined, 'galleryKnob'), shut = el('button', undefined, 'galleryKnob');
  const icon = (node, label, d) => { node.setAttribute('aria-label', label); node.title = label; node.innerHTML = `<svg viewBox="0 0 24 24"><path d="${d}"/></svg>`; };
  icon(shut, 'Close', 'M6 6l12 12M18 6L6 18'); icon(save, 'Save picture', 'M12 4v11M7.500 11l4.500 4.500 4.500-4.500M5 19.500h14'); icon(change, 'Change picture', 'M4.500 19.500l1-4L16 5l3 3L8.500 18.500zM14 7l3 3');
  const side = [-1, 1].map(way => { const b = el('button', undefined, 'galleryKnob gallerySide ' + (way < 0 ? 'before' : 'after')); b.type = 'button'; icon(b, way < 0 ? 'Previous picture' : 'Next picture', way < 0 ? 'M14.500 5.500L8 12l6.500 6.500' : 'M9.500 5.500L16 12l-6.500 6.500'); b.onclick = () => go(at + way); return b; });
  shut.type = change.type = 'button';
  box.setAttribute('role', 'dialog'); box.setAttribute('aria-modal', 'true'); box.setAttribute('aria-label', 'Pictures');
  let at = first, zoom = {scale: 1, x: 0, y: 0};
  const pages = all.map(p => {
    const page = el('div', undefined, 'galleryPage'), img = el('img');
    img.alt = p.name || 'Picture'; img.draggable = false;
    img.onerror = () => page.replaceChildren(el('p', 'No longer on the PC', 'note'));
    page.append(img);
    row.append(page);
    return {page, img, p};
  });
  const load = n => {
    const one = pages[n];
    if (!one || one.asked) return;
    one.asked = true;
    if (one.p.small) one.img.src = one.p.small;
    const whole = new Image();
    whole.onload = () => { one.img.src = whole.src; };
    whole.onerror = () => { if (!one.p.small) one.img.onerror(); };
    whole.src = one.p.src;
  };
  const place = () => { pages[at].img.style.transform = zoom.scale === 1 ? '' : `translate(${zoom.x}px, ${zoom.y}px) scale(${zoom.scale})`; row.classList.toggle('close', zoom.scale > 1); };
  const show = n => {
    if (n !== at) { zoom = {scale: 1, x: 0, y: 0}; place(); }
    at = n;
    count.textContent = all.length > 1 ? `${at + 1} of ${all.length}` : '';
    save.href = all[at].src; save.download = all[at].name || 'picture';
    change.hidden = !all[at].change;
    side[0].hidden = at === 0; side[1].hidden = at === all.length - 1;
    for (const near of [at, at + 1, at - 1]) load(near);
  };
  const go = (n, how = 'smooth') => { if (n >= 0 && n < all.length) row.scrollTo({left: n * row.clientWidth, behavior: how}); };
  row.onscroll = () => { const n = Math.round(row.scrollLeft / Math.max(1, row.clientWidth)); if (n !== at && all[n]) show(n); };

  // fingers: two come closer, one moves an enlarged picture or pulls it down to close
  const fingers = new Map();
  let began = null, tapped = 0;
  const hold = () => {
    const [a, b] = [...fingers.values()];
    began = a && {...zoom, sx: b ? (a.x + b.x) / 2 : a.x, sy: b ? (a.y + b.y) / 2 : a.y, wide: b ? Math.hypot(a.x - b.x, a.y - b.y) : 0, moved: began ? began.moved : false};
  };
  const limit = () => { const w = row.clientWidth * (zoom.scale - 1) / 2, h = row.clientHeight * (zoom.scale - 1) / 2; zoom.x = Math.max(-w, Math.min(w, zoom.x)); zoom.y = Math.max(-h, Math.min(h, zoom.y)); };
  const nearer = (scale, x, y) => {
    const r = row.getBoundingClientRect(), dx = x - r.left - r.width / 2, dy = y - r.top - r.height / 2, by = scale / zoom.scale;
    zoom = scale <= 1.02 ? {scale: 1, x: 0, y: 0} : {scale, x: dx - (dx - zoom.x) * by, y: dy - (dy - zoom.y) * by};
    limit(); place();
  };
  row.onpointerdown = e => { fingers.set(e.pointerId, {x: e.clientX, y: e.clientY}); if (fingers.size === 1) began = null; hold(); if (fingers.size > 1) row.classList.add('close'); };
  row.onpointermove = e => {
    if (!fingers.has(e.pointerId) || !began) return;
    fingers.set(e.pointerId, {x: e.clientX, y: e.clientY});
    const [a, b] = [...fingers.values()], x = b ? (a.x + b.x) / 2 : a.x, y = b ? (a.y + b.y) / 2 : a.y;
    if (Math.hypot(x - began.sx, y - began.sy) > 8) began.moved = true;
    if (b && began.wide) {
      const scale = Math.max(1, Math.min(6, began.scale * Math.hypot(a.x - b.x, a.y - b.y) / began.wide));
      zoom = {scale: began.scale, x: began.x, y: began.y};
      nearer(scale, x, y);
      began.moved = true;
    } else if (zoom.scale > 1) { zoom.x = began.x + x - began.sx; zoom.y = began.y + y - began.sy; limit(); place(); }
    else if (e.pointerType !== 'mouse' && y - began.sy > 12 && y - began.sy > Math.abs(x - began.sx) * 1.5) {
      began.pull = y - began.sy;
      pages[at].img.style.transform = `translateY(${began.pull}px)`;
      box.style.background = `rgb(0 0 0 / ${Math.max(.35, 1 - began.pull / 500)})`;
    }
  };
  const lift = e => {
    if (!fingers.delete(e.pointerId)) return;
    const was = began;
    if (fingers.size) return hold();
    row.classList.toggle('close', zoom.scale > 1);
    if (was && was.pull) { if (was.pull > 90 && e.type === 'pointerup') return close(); box.style.background = ''; place(); return; }
    if (e.type !== 'pointerup' || !was || was.moved || e.target.closest('button, a')) return;
    if (Date.now() - tapped < 300) { tapped = 0; clearTimeout(row.once); nearer(zoom.scale > 1 ? 1 : 2.5, e.clientX, e.clientY); }
    else { tapped = Date.now(); row.once = setTimeout(() => box.classList.toggle('bare'), 300); }
  };
  row.onpointerup = row.onpointercancel = lift;
  row.addEventListener('wheel', e => { if (e.ctrlKey) { e.preventDefault(); nearer(Math.max(1, Math.min(6, zoom.scale * (e.deltaY < 0 ? 1.15 : .87))), e.clientX, e.clientY); } }, {passive: false});

  const before = document.activeElement;
  const keys = e => {
    if (e.key === 'Escape') close(); else if (e.key === 'ArrowLeft') go(at - 1); else if (e.key === 'ArrowRight') go(at + 1);
    else if (e.key === 'Tab') {  // stays inside
      const knobs = [...box.querySelectorAll('button, a')].filter(b => b.offsetParent), n = knobs.indexOf(document.activeElement);
      knobs[(n + (e.shiftKey ? knobs.length - 1 : 1)) % knobs.length]?.focus();
    } else return;
    e.preventDefault(); e.stopPropagation();
  };
  const turned = new ResizeObserver(() => go(at, 'instant'));
  const gone = () => { box.remove(); turned.disconnect(); removeEventListener('popstate', gone); document.removeEventListener('keydown', keys, true); galleryShut = null; before?.focus?.({preventScroll: true}); };
  const close = () => { gone(); if (history.state?.gallery) history.back(); };
  galleryShut = close;
  shut.onclick = close;
  change.onclick = () => { const what = all[at].change; close(); what(); };
  bar.append(shut, count, change, save);
  box.append(row, ...side, bar);
  document.body.append(box);
  history.pushState({...history.state, gallery: true}, '');  // the back button of a phone closes it
  addEventListener('popstate', gone);
  document.addEventListener('keydown', keys, true);
  show(at);
  go(at, 'instant');
  turned.observe(row);
  shut.focus({preventScroll: true});
}
