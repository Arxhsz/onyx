// The orb of the voice mode and of the big loading screens: 900 dots in space that melt from one shape into the next.
// The same shapes as in the iPhone and Mac apps (Orb.swift) and in the Windows app (orb.rs). Change them together.
const ORB = 900, ORB_SHAPES = {gather: 0, listen: 1, think: 2, speak: 3};
const spin = (a, b, angle) => { const c = Math.cos(angle), s = Math.sin(angle); return [a * c - b * s, a * s + b * c]; };

/** Where a dot is, from -1 to 1 in three directions, and how bright it is. */
function orbDot(shape, i, t, loud) {
  const share = (i + .5) / ORB, one = i * .618034 % 1 - .5, two = i * .754878 % 1 - .5;
  if (shape === 0) {  // a small galaxy
    const far = Math.sqrt(share), a = far * 5.2 + (i % 3) * Math.PI * 2 / 3 + one * .9 - t * (2.1 - far);
    let x = Math.cos(a) * far * .98, y = Math.sin(a) * far * .98, z = two * .26 * (1 - far);
    [y, z] = spin(y, z, 1.02 + .16 * Math.sin(t * .6));
    [x, y] = spin(x, y, -.32);
    return [x, y, z, .35 + .65 * (1 - far)];
  }
  if (shape === 2) {  // a ball of dots in which every belt turns at its own speed, with waves of light running through it
    const h = 1 - 2 * share, flat = Math.sqrt(1 - h * h), a = i * 2.399963 + t * .55 + .9 * Math.sin(h * 2.4 + t * .7);
    const wave = Math.sin(h * 5 - t * 2.1 + 1.6 * Math.sin(a * 2 + t * .8)), far = .8 * (1 + .09 * wave + .05 * Math.sin(a * 3 - t * 1.3) * flat);
    let x = Math.cos(a) * flat * far, y = h * far, z = Math.sin(a) * flat * far;
    [x, y] = spin(x, y, .38 + .2 * Math.sin(t * .35));
    [y, z] = spin(y, z, .3 * Math.sin(t * .27));
    return [x, y, z, .24 + .76 * (.5 + .5 * wave) ** 3];
  }
  const h = 1 - 2 * share, flat = Math.sqrt(1 - h * h), a = i * 2.399963;
  let x = Math.cos(a) * flat, y = h, z = Math.sin(a) * flat;
  if (shape === 1) {  // a ball that swells where the sound goes through it
    [x, z] = spin(x, z, t * .35);
    const swell = Math.sin(2.9 * x + 1.7 * t) * Math.sin(2.6 * y - 1.3 * t) + .5 * Math.sin(3.7 * z + 2.3 * t);
    const far = .74 * (1 + .05 * swell + loud * .42 * Math.max(0, swell + .3));
    return [x * far, y * far, z * far, .62 + .38 * Math.min(1, Math.max(0, swell)) * (.35 + loud)];
  }
  [x, z] = spin(x, z, -t * .5);  // speaking: rings of sound run over it from the front
  const wave = Math.sin(7 * Math.acos(Math.max(-1, Math.min(1, z * .94 + y * .34))) - 9 * t), far = .77 * (1 + (.025 + .2 * loud) * wave);
  return [x * far, y * far, z * far, .5 + .5 * (.5 + .5 * wave) * (.4 + .6 * loud)];
}

/** Draws on a canvas until it leaves the page. `state()` gives {shape, loud}; without a shape it goes through the shapes by itself. */
function orb(canvas, state = () => ({})) {
  const pen = canvas.getContext('2d'), weights = [1, 0, 0, 0], still = matchMedia('(prefers-reduced-motion: reduce)');
  let last = performance.now(), t = Math.random() * 20, loud = 0;
  const draw = now => {
    if (!canvas.isConnected) return;
    const step = Math.min(.05, (now - last) / 1000), side = canvas.clientWidth, sharp = Math.min(3, devicePixelRatio || 1);
    last = now;
    if (side) {
      if (canvas.width !== Math.round(side * sharp)) canvas.width = canvas.height = Math.round(side * sharp);
      const {shape, loud: want = 0} = state();
      t += step * (still.matches ? .25 : 1);
      loud += (want - loud) * Math.min(1, step * (want > loud ? 18 : 7));
      const goal = shape === undefined ? [0, 2, 1][Math.floor(t / 3.2) % 3] : ORB_SHAPES[shape];
      weights.forEach((w, n) => { weights[n] = w + ((n === goal ? 1 : 0) - w) * Math.min(1, step * 4.5); });
      paintOrb(pen, side * sharp, t, loud, weights, getComputedStyle(canvas).color);
    }
    requestAnimationFrame(draw);
  };
  requestAnimationFrame(draw);
}

function paintOrb(pen, size, t, loud, weights, color) {
  pen.clearRect(0, 0, size, size);
  const mid = size / 2, scale = size * .36, all = weights.reduce((a, b) => a + b), levels = Array.from({length: 10}, () => []);
  pen.fillStyle = color;
  const glow = pen.createRadialGradient(mid, mid, 0, mid, mid, size / 2);
  for (let n = 0; n <= 6; n++) glow.addColorStop(n / 6, color.replace(/rgba?\(([^,]+),([^,]+),([^,)]+).*/, `rgba($1,$2,$3,${(.13 + .16 * loud) * (1 - n / 6) ** 2})`));
  pen.fillStyle = glow; pen.fillRect(0, 0, size, size);
  for (let i = 0; i < ORB; i++) {
    let x = 0, y = 0, z = 0, light = 0;
    weights.forEach((w, n) => { if (w > .004) { const d = orbDot(n, i, t, loud); x += d[0] * w; y += d[1] * w; z += d[2] * w; light += d[3] * w; } });
    x /= all; y /= all; z /= all; light /= all;
    const near = 2.6 / (2.6 - z), depth = Math.min(1, Math.max(0, .5 + z * .55));
    levels[Math.min(9, Math.floor(light * (.16 + .84 * depth) * 10))].push([mid + x * scale * near, mid - y * scale * near, scale * (.0085 + .0125 * depth) * near * (.8 + .4 * light) * .8]);
  }
  pen.fillStyle = color;
  levels.forEach((dots, n) => {
    pen.globalAlpha = (n + 1) / 10;
    pen.beginPath();
    for (const [x, y, r] of dots) { pen.moveTo(x + r, y); pen.arc(x, y, r, 0, Math.PI * 2); }
    pen.fill();
  });
  pen.globalAlpha = 1;
}
