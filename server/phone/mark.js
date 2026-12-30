// The moving parts of Onyx: the thinking mark (eight dots that keep changing their dance) and the loading ring.
const calm = matchMedia('(prefers-reduced-motion: reduce)');
const TAU = Math.PI * 2, smooth = v => v <= 0 ? 0 : v >= 1 ? 1 : v * v * (3 - 2 * v);

// The same eight dances as in the Windows app (mark.rs) and the iPhone app (Motion.swift). Change them together.
// Every dance places piece i at time t: x and y from -1 to 1, r = half its thickness, a = opacity,
// len and turn = a dot stretched into a facet of the octagon.
const facet = (at, a) => ({x: Math.cos(at) * .76, y: Math.sin(at) * .76, turn: at + TAU / 4, len: .54, r: .12, a});
const part = v => v - Math.floor(v);
const spot = p => [(p % 3 - 1) * .68, (Math.floor(p / 3) - 1) * .68];
function shuffled(i, t) {  // eight dots on a grid of nine places: each step one slides into the gap
  const place = [0, 1, 2, 3, 5, 6, 7, 8], beat = Math.max(0, t) / .34, steps = Math.floor(beat);
  for (let n = 0, gap = 4, last = 9; ; n++) {
    const near = [0, 1, 2, 3, 4, 5, 6, 7, 8].filter(p => p !== last && Math.abs(Math.floor(p / 3) - Math.floor(gap / 3)) + Math.abs(p % 3 - gap % 3) === 1);
    const from = near[(n * 7 + Math.floor(n / 3) + 1) % near.length], who = place.indexOf(from);
    if (n === steps) {
      const [x, y] = spot(place[i]);
      if (i !== who) return {x, y, r: .18, a: .85};
      const go = 1 - Math.pow(1 - Math.min(1, (beat - steps) * 1.3), 3), to = spot(gap);
      return {x: x + (to[0] - x) * go, y: y + (to[1] - y) * go, r: .18, a: 1};
    }
    place[who] = gap; last = gap; gap = from;
  }
}
const DANCES = {
  orbit: (i, t) => {
    const at = t * 2.6 + TAU * i / 8 * .75 + .8 * Math.sin(t * 1.7 + i * .6);
    return {x: .78 * Math.cos(at), y: .78 * Math.sin(at), r: .15, a: .45 + .07 * i};
  },
  ring: (i, t) => facet(TAU * i / 8, .14 + .86 * Math.pow(1 - part(t / 1.1 - i / 8), 2)),
  wave: (i, t) => ({x: -.88 + .251 * i, y: .5 * Math.sin(t * 5 - i * .75), r: .12, a: .65 + .35 * Math.cos(t * 5 - i * .75)}),
  bloom: (i, t) => {
    const out = .5 - .5 * Math.cos(t * 2.7), at = TAU * i / 8 + t * .6;
    return {x: (.14 + .7 * out) * Math.cos(at), y: (.14 + .7 * out) * Math.sin(at), r: .17 - .04 * out, a: .6 + .4 * out};
  },
  snake: (i, t) => {
    const at = t * 2.5 - i * .24;
    return {x: .88 * Math.sin(at), y: .5 * Math.sin(2 * at), r: .18 - .0125 * i, a: 1 - .09 * i};
  },
  shuffle: shuffled,
  gem: (i, t) => {
    const at = TAU * i / 8 + t * .8;
    return facet(at, .25 + .75 * Math.pow(.5 + .5 * Math.sin(at * 2 - t * 4), 2));
  },
  bounce: (i, t) => {
    const hop = Math.abs(Math.sin(t * 3.4 - i * .36));
    return {x: -.88 + .251 * i, y: .55 - .95 * hop, r: .12, a: .6 + .4 * hop};
  }
};
function thinkingMark(canvas) {
  const names = Object.keys(DANCES), pen = canvas.getContext('2d');
  const FULL = {x: 0, y: 0, r: .12, a: 1, len: 0, turn: 0};
  let running = false, frame = 0, drawn = 0, now, before, since, until, ending = 0, color = '#fff';

  const next = time => {
    before = now;
    let pick;
    do pick = names[Math.floor(Math.random() * names.length)]; while (now && pick === now.name);
    now = {name: pick, start: time};
    since = time;
    until = time + 3000 + Math.random() * 3000;
  };
  const place = (dance, i, time) => ({...FULL, ...DANCES[dance.name](i, (time - dance.start) / 1000)});

  function draw(time) {
    frame = 0;
    if (!running || document.hidden) return;
    frame = requestAnimationFrame(draw);
    if (time - drawn < 15) return;  // at most 60 pictures a second
    drawn = time;
    const size = canvas.clientWidth * (devicePixelRatio || 1);
    if (!size) return;
    if (canvas.width !== Math.round(size)) canvas.width = canvas.height = Math.round(size);
    pen.setTransform(size / 2.4, 0, 0, size / 2.4, size / 2, size / 2);
    pen.clearRect(-2, -2, 4, 4);
    pen.strokeStyle = color;
    pen.lineCap = 'round';
    if (!now || time > until) next(time);
    const mix = before ? smooth((time - since) / 600) : 1, gone = ending ? Math.min(1, (time - ending) / 450) : 0, gather = 1 - Math.pow(1 - gone, 3);
    if (ending && time - ending > 520) { running = false; canvas.parentNode.hidden = true; pen.clearRect(-2, -2, 4, 4); return; }
    for (let i = 0; i < 8; i++) {
      const d = calm.matches ? {...FULL, ...facet(TAU * i / 8, .6 + .3 * Math.sin(time / 625))} : place(now, i, time);
      if (mix < 1 && !calm.matches) {
        const o = place(before, i, time);
        // a facet looks the same after half a turn, so it never spins the long way round
        const bend = ((d.turn - o.turn + TAU / 4) % (TAU / 2) + TAU / 2) % (TAU / 2) - TAU / 4;
        d.turn = o.turn + bend * mix;
        for (const k of ['x', 'y', 'r', 'a', 'len']) d[k] = o[k] + (d[k] - o[k]) * mix;
      }
      const keep = 1 - gather, x = d.x * keep, y = d.y * keep, half = d.len * keep / 2;
      pen.globalAlpha = Math.max(0, d.a) * (1 - gone * gone);
      pen.lineWidth = d.r * 2;
      pen.lineCap = d.len > d.r * 2 ? 'butt' : 'round';
      pen.beginPath();
      pen.moveTo(x - Math.cos(d.turn) * half, y - Math.sin(d.turn) * half);
      pen.lineTo(x + Math.cos(d.turn) * half + .0001, y + Math.sin(d.turn) * half);
      pen.stroke();
    }
  }
  const wake = () => { if (running && !frame && !document.hidden) frame = requestAnimationFrame(draw); };
  document.addEventListener('visibilitychange', wake);
  return {
    start() {
      color = getComputedStyle(document.documentElement).getPropertyValue('--accent').trim() || '#fff';
      ending = 0;
      canvas.parentNode.hidden = false;
      if (!running) { running = true; now = before = undefined; }
      wake();
    },
    stop() { if (running && !ending) ending = performance.now(); if (document.hidden) { running = false; canvas.parentNode.hidden = true; } }
  };
}

// The octagon of the icon, facet after facet. Only opacity is animated, so the graphics chip does it alone.
function loader(size, label) {
  const NS = 'http://www.w3.org/2000/svg', svg = document.createElementNS(NS, 'svg');
  svg.setAttribute('viewBox', '-12 -12 24 24');
  svg.setAttribute('class', 'onyxLoader');
  svg.setAttribute('role', 'img');
  svg.setAttribute('aria-label', label || 'Loading');
  svg.style.width = svg.style.height = size + 'px';
  const at = (k, r) => (Math.sin(TAU * k / 8) * r).toFixed(2) + ' ' + (-Math.cos(TAU * k / 8) * r).toFixed(2);
  for (let i = 0; i < 8; i++) {
    const p = document.createElementNS(NS, 'path');
    p.setAttribute('d', `M${at(i + .05, 11)}L${at(i + .95, 11)}L${at(i + .92, 6)}L${at(i + .08, 6)}Z`);
    p.style.animationDelay = (i * 1.1 / 8 - 1.1) + 's';
    svg.append(p);
  }
  return svg;
}
