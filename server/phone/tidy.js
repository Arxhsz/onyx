// What models write besides plain Markdown (formulas, HTML, footnotes, source marks) becomes plain Markdown before it is read.
// tidy.rs and Tidy.swift do the same; change all three together.
const Tidy = (() => {
  const SIGNS = new Map(), HIGH = new Map(), LOW = new Map();
  const signs = 'alpha α beta β gamma γ delta δ epsilon ε varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι kappa κ lambda λ mu μ nu ν xi ξ pi π rho ρ sigma σ tau τ upsilon υ phi φ varphi φ chi χ psi ψ omega ω Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Phi Φ Psi Ψ Omega Ω times × cdot · div ÷ pm ± mp ∓ leq ≤ le ≤ geq ≥ ge ≥ neq ≠ ne ≠ approx ≈ equiv ≡ sim ∼ cong ≅ propto ∝ infty ∞ partial ∂ nabla ∇ sum ∑ prod ∏ int ∫ iint ∬ oint ∮ to → rightarrow → longrightarrow → leftarrow ← Rightarrow ⇒ Leftarrow ⇐ leftrightarrow ↔ Leftrightarrow ⇔ implies ⇒ iff ⇔ mapsto ↦ uparrow ↑ downarrow ↓ in ∈ notin ∉ ni ∋ subset ⊂ subseteq ⊆ supset ⊃ supseteq ⊇ cup ∪ cap ∩ setminus ∖ emptyset ∅ varnothing ∅ forall ∀ exists ∃ neg ¬ land ∧ wedge ∧ lor ∨ vee ∨ oplus ⊕ otimes ⊗ angle ∠ degree ° circ ∘ bullet • star ⋆ ast ∗ ldots … dots … cdots ⋯ vdots ⋮ prime ′ ell ℓ hbar ℏ Re ℜ Im ℑ langle ⟨ rangle ⟩ lfloor ⌊ rfloor ⌋ lceil ⌈ rceil ⌉ mid | perp ⊥ parallel ∥ therefore ∴ because ∵ checkmark ✓ ll ≪ gg ≫'.split(' ');
  for (let i = 0; i < signs.length; i += 2) SIGNS.set(signs[i], signs[i + 1]);
  for (const [map, pairs] of [[HIGH, [...'0⁰1¹2²3³4⁴5⁵6⁶7⁷8⁸9⁹+⁺-⁻=⁼(⁽)⁾aᵃbᵇcᶜdᵈeᵉiⁱkᵏmᵐnⁿoᵒpᵖrʳsˢtᵗuᵘvᵛwʷxˣyʸzᶻTᵀ′′∘°']], [LOW, [...'0₀1₁2₂3₃4₄5₅6₆7₇8₈9₉+₊-₋=₌(₍)₎aₐeₑiᵢjⱼkₖlₗmₘnₙoₒpₚrᵣsₛtₜuᵤvᵥxₓ']]])
    for (let i = 0; i < pairs.length; i += 2) map.set(pairs[i], pairs[i + 1]);
  const BARE = new Set('left right big Big bigg Bigg bigl bigr Bigl Bigr displaystyle textstyle limits nolimits text mathrm mathbf mathit mathsf mathtt mathcal mathfrak boldsymbol bm operatorname textbf textit textrm boxed mbox overline bar hat vec tilde underline notag nonumber'.split(' '));
  const SETS = {R: 'ℝ', N: 'ℕ', Z: 'ℤ', Q: 'ℚ', C: 'ℂ', P: 'ℙ'};
  const ENTITIES = {nbsp: ' ', ensp: ' ', emsp: ' ', lt: '\\<', gt: '\\>', amp: '&', quot: '"', apos: "'", mdash: '—', ndash: '–', hellip: '…', copy: '©', reg: '®', trade: '™', deg: '°', bull: '•', middot: '·', times: '×', divide: '÷', plusmn: '±', le: '≤', ge: '≥', ne: '≠', rarr: '→', larr: '←', euro: '€', pound: '£', lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”'};
  const guarded = words => words.replace(/[*_~`[\]<]/g, '\\$&');

  function raise(words, high) {
    const map = high ? HIGH : LOW, all = [...words];
    if (all.every(c => map.has(c))) return all.map(c => map.get(c)).join('');
    return (high ? '^' : '_') + (all.length < 2 ? words : '(' + words + ')');
  }

  function formula(source) {
    const s = [...source];
    let i = 0;
    const whole = t => [...t].length > 1 && !/^[\p{L}\p{N}]+$/u.test(t) ? '(' + t + ')' : t;
    const group = () => {
      while (s[i] === ' ') i++;
      if (i >= s.length) return '';
      if (s[i] === '{') { i++; const r = run('}'); i++; return r; }
      return s[i] === '\\' ? command() : s[i++];
    };
    const command = () => {
      let name = '';
      i++;
      while (i < s.length && /[A-Za-z]/.test(s[i])) name += s[i++];
      if (!name) {
        const c = s[i++] || '';
        return c === '\\' ? '\n' : c && ',;: '.includes(c) ? ' ' : c === '!' ? '' : c;
      }
      if (/^[dtc]?frac$/.test(name)) { const above = group(), below = group(); return whole(above) + '/' + whole(below); }
      if (name === 'binom') { const above = group(); return 'C(' + above + ', ' + group() + ')'; }
      if (name === 'sqrt') {
        let root = '';
        if (s[i] === '[') { i++; root = raise(run(']'), true); i++; }
        return root + '√' + whole(group());
      }
      if (name === 'mathbb') { const set = group(); return SETS[set] || set; }
      if (name === 'begin' || name === 'end') { group(); return ''; }
      if (name === 'quad' || name === 'qquad') return '  ';
      return BARE.has(name) ? '' : SIGNS.get(name) || name;
    };
    const run = end => {
      let out = '';
      while (i < s.length && s[i] !== end) {
        const c = s[i];
        if (c === '\\') out += command();
        else if (c === '^' || c === '_') { i++; out += raise(group(), c === '^'); }
        else if (c === '{') { i++; out += run('}'); i++; }
        else { if (c !== '}' && c !== '&') out += c; i++; }
      }
      return out;
    };
    return run(null).split('\n').map(l => l.split(/\s+/).filter(Boolean).join(' ')).filter(Boolean).join('\n');
  }

  // What stands between two dollar signs is a formula, and not two prices
  const isFormula = s => !!s && !/\n|^ | $/.test(s) && (/[\\^_={]/.test(s) || /^\p{L}$/u.test(s) || (/[-+*/<>()]/.test(s) && /^[\p{L}0-9 +\-*/<>().,]+$/u.test(s) && !/\p{L}{2}/u.test(s)));
  const attribute = (tag, name) => { const m = new RegExp(name + '=(?:"([^"]*)"|\'([^\']*)\'|([^ >]*))', 'i').exec(tag); return m ? m[1] || m[2] || m[3] || '' : ''; };

  function soft(source) {
    let out = '', rest = source, count = 0, first = false;
    const links = [];
    const tag = text => {
      const m = /^<(\/?)([a-z][a-z0-9]*)(?=[ /\n>])/i.exec(text);
      if (!m) return null;
      const closing = !!m[1];
      switch (m[2].toLowerCase()) {
        case 'br': return count > 0 ? ' ' : '\n';
        case 'hr': return '\n\n---\n\n';
        case 'b': case 'strong': case 'mark': return '**';
        case 'i': case 'em': case 'cite': case 'var': case 'dfn': return '*';
        case 's': case 'del': case 'strike': return '~~';
        case 'code': case 'kbd': case 'samp': case 'tt': return '`';
        case 'sup': return closing ? '' : '\u0001';
        case 'sub': return closing ? '' : '\u0002';
        case 'summary': return closing ? '**\n\n' : '\n\n**';
        case 'h1': case 'h2': case 'h3': case 'h4': case 'h5': case 'h6': return closing ? '\n\n' : '\n\n### ';
        case 'li': return closing ? '' : '\n- ';
        case 'tr': {
          if (!closing) { count = 0; return '\n|'; }
          const line = first ? '\n|' + '---|'.repeat(count) : '';
          first = false; count = 0;
          return line;
        }
        case 'th': case 'td': if (closing) count++; return closing ? ' |' : ' ';
        case 'table': if (!closing) first = true; return '\n\n';
        case 'a': if (!closing) { links.push(attribute(text, 'href')); return '['; } return links.length ? '](' + links.pop() + ')' : null;
        case 'img': return '[' + (attribute(text, 'alt') || 'Picture') + '](' + attribute(text, 'src') + ')';
        case 'p': case 'div': case 'section': case 'article': case 'center': case 'details': case 'blockquote': case 'ul': case 'ol': return '\n\n';
        case 'thead': case 'tbody': case 'tfoot': case 'span': case 'font': case 'u': case 'ins': case 'small': case 'big': case 'abbr': case 'think': case 'thinking': case 'answer': return '';
      }
      return null;
    };
    while (rest) {
      const c = rest[0];
      let m;
      if (c === '`') {
        const ticks = /^`+/.exec(rest)[0], end = rest.indexOf(ticks, ticks.length), n = end < 0 ? ticks.length : end + ticks.length;
        out += rest.slice(0, n); rest = rest.slice(n);
        continue;
      }
      if (c === '$' || rest.startsWith('\\[') || rest.startsWith('\\(')) {
        const open = rest.startsWith('$$') ? '$$' : c === '$' ? '$' : rest.slice(0, 2), close = {'\\[': '\\]', '\\(': '\\)'}[open] || open;
        const end = rest.indexOf(close, open.length);
        if (end >= 0) {
          const inner = rest.slice(open.length, end), after = rest.slice(end + close.length);
          if (open !== '$' || (isFormula(inner) && !/^\d/.test(after))) {
            const words = formula(inner);
            out += open === '$$' || open === '\\[' ? '\n```math\n' + words + '\n```\n' : guarded(words.replace(/\n/g, ' '));
            rest = after;
            continue;
          }
        }
        if (c === '$') { out += open; rest = rest.slice(open.length); continue; }
      }
      if (c === '\\') { out += rest.slice(0, 2); rest = rest.slice(2); continue; }
      if (c === '<') {
        if (rest.startsWith('<!--')) { const end = rest.indexOf('-->'); rest = end < 0 ? '' : rest.slice(end + 3); continue; }
        const end = rest.indexOf('>'), words = end > 0 && end < 600 ? tag(rest.slice(0, end + 1)) : null;
        if (words !== null) {
          rest = rest.slice(end + 1);
          if (words === '\u0001' || words === '\u0002') {
            const high = words === '\u0001', stop = Math.max(0, rest.indexOf(high ? '</sup>' : '</sub>'));
            out += guarded(raise(rest.slice(0, stop), high)).replace('^(', '(');
            rest = rest.slice(stop ? stop + 6 : 0);
          } else out += words;
          continue;
        }
      }
      if (c === '&' && (m = /^&(#x?[0-9a-f]+|[a-z]+);/i.exec(rest)) && m[0].length < 10) {
        const n = m[1][0] !== '#' ? 0 : /^#x/i.test(m[1]) ? parseInt(m[1].slice(2), 16) : parseInt(m[1].slice(1), 10);
        const sign = n > 31 && n < 0x110000 ? guarded(String.fromCodePoint(n)) : Object.hasOwn(ENTITIES, m[1]) ? ENTITIES[m[1]] : null;
        if (sign !== null) { out += sign; rest = rest.slice(m[0].length); continue; }
      }
      if (c === '【' && (m = /^【[^】]*[†:][^】]*】/.exec(rest))) { rest = rest.slice(m[0].length); continue; }
      if ((m = /^\[\^([^\]]{1,21})\]/.exec(rest))) {
        const note = rest[m[0].length] === ':' && (!out || out.endsWith('\n'));
        out += /^\d+$/.test(m[1]) ? raise(m[1], true) : '(' + m[1] + ')';
        rest = rest.slice(m[0].length + (note ? 1 : 0));
        continue;
      }
      if (rest.startsWith('![')) { rest = rest.slice(1); continue; }  // a picture from the web is shown as its link
      if ((m = /^==(?![ =])([^\n=]*[^\n= ])==/.exec(rest))) { out += '**' + m[1] + '**'; rest = rest.slice(m[0].length); continue; }
      m = /^[^`$\\<&【[!=]+/.exec(rest);
      const n = m ? m[0].length : 1;
      out += rest.slice(0, n); rest = rest.slice(n);
    }
    return out;
  }

  /// [sign, how many, words after it] when a line opens or closes a block of code
  function fence(line) {
    const m = /^\s*(`{3,}|~{3,})(.*)$/.exec(line.trimEnd());
    return m && !(m[1][0] === '`' && m[2].includes('`')) ? [m[1][0], m[1].length, m[2].trim()] : null;
  }
  const closes = (open, line) => { const f = fence(line); return !!f && f[0] === open[0] && f[1] >= open[1] && !f[2]; };

  function tidy(source) {
    const out = [];
    let plain = [], open = null;
    const flush = () => { if (plain.length) out.push(soft(plain.join('\n'))); plain = []; };
    for (const line of source.split('\n')) {
      if (open) { out.push(line); if (closes(open, line)) open = null; }
      else if ((open = fence(line))) { flush(); out.push(line); }
      else plain.push(line);
    }
    flush();
    return out.join('\n');
  }
  return {tidy, formula, fence, closes};
})();
if (typeof module !== 'undefined') module.exports = Tidy;
