// SPDX-FileCopyrightText: 2026 lpreimesberger
// SPDX-License-Identifier: MIT
//
// Draws a program graph as an isometric city. One tower per function, one window per
// operation. Data comes from tools/build_site.py: n name, h hash, o one letter per
// operation ('.' is pure), c indexes of called functions, e effects including callees',
// r exported, s from a signed package.

const css = getComputedStyle(document.documentElement);
const HUE = Object.fromEntries([...'nfctis'].map(k => [k, css.getPropertyValue('--' + k).trim()]));
HUE.x = '#eaf6f3';
const CAN = { n: 'use the network', f: 'read or write files', c: 'use keys and hashing', t: 'read the clock', i: 'print output', s: 'start tasks' };
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
const PER_FLOOR = 4, FOOT = 0.74;

const mix = (a, b, t) => a.map((v, i) => Math.round(v + (b[i] - v) * t));
const rgb = (c, a = 1) => `rgba(${c[0]},${c[1]},${c[2]},${a})`;
const HAZE = [24, 78, 88], LEFT = [6, 36, 47], RIGHT = [13, 62, 76], ROOF = [27, 95, 110];

/** Put each district on its own rectangle; rows run from the back of the city to the front. */
function layout(cells, rows) {
  const towers = [], plates = [];
  let y = 0;
  const widths = rows.map(({ depth, groups }) =>
    groups.reduce((w, g) => w + Math.ceil(g.ids.length / depth) + 0.8, -0.8));
  const full = Math.max(...widths);
  rows.forEach(({ depth, groups }, r) => {
    let x = (full - widths[r]) / 2;
    for (const g of groups) {
      const w = Math.ceil(g.ids.length / depth);
      // tall ones towards the back so short ones stay visible, but shuffled by hash
      // (stable between visits) so the skyline isn't a staircase
      const jitter = id => parseInt(cells[id].h.slice(0, 4), 16) / 65535;
      const rank = id => Math.sqrt(cells[id].o.length) * (0.45 + jitter(id));
      const ids = [...g.ids].sort((a, b) => rank(b) - rank(a));
      const order = ids.map((id, k) => ({ id, row: Math.floor(k / w), j: parseInt(cells[id].h.slice(4, 8), 16) }));
      for (let row = 0; row * w < ids.length; row++) {
        order.filter(o => o.row === row).sort((a, b) => a.j - b.j)
          .forEach((o, col) => towers.push({ id: o.id, x: x + col, y: y + row }));
      }
      plates.push({ x, y, w, d: Math.ceil(ids.length / w), label: g.label });
      x += w + 0.8;
    }
    y += depth + 0.8;
  });
  towers.sort((a, b) => a.x + a.y - b.x - b.y);
  return { towers, plates, w: full, d: y - 0.8 };
}

class City {
  constructor(canvas, cells, rows, opts = {}) {
    Object.assign(this, { canvas, cells, opts, lit: cells.map(() => 1), hover: -1 });
    this.map = layout(cells, rows);
    this.at = [];
    this.map.towers.forEach(t => { this.at[t.id] = t; });
    this.callers = cells.map(() => []);
    cells.forEach((c, i) => c.c.forEach(j => this.callers[j].push(i)));
    new ResizeObserver(() => this.resize()).observe(canvas);
  }

  resize() {
    const { canvas, map, opts, cells } = this;
    const W = canvas.clientWidth, H = canvas.clientHeight;
    if (!W || !H) return;
    const dpr = Math.min(devicePixelRatio || 1, 2);
    canvas.width = W * dpr; canvas.height = H * dpr;
    this.g = canvas.getContext('2d');
    this.dpr = dpr;
    const span = map.w + map.d;
    const tallest = Math.max(...cells.map(c => Math.ceil(c.o.length / PER_FLOOR)));
    // tile half-width; ground is half as deep as it is wide
    const k = opts.fit ? opts.fit(W, H, span) : Math.min(W / span * 0.98, H / (span * 0.5 + tallest * (opts.floor || 0.2) + 0.8), 24);
    this.k = k;
    this.floor = k * (opts.floor || 0.2);
    this.ox = opts.ox ? opts.ox(W, k, map) : W / 2 + (map.d - map.w) * k / 2;
    this.oy = H - span * k * 0.5 - k * (opts.base ?? 0.3);
    this.W = W; this.H = H;
    this.draw();
  }

  p(x, y, z = 0) { return [this.ox + (x - y) * this.k, this.oy + (x + y) * this.k * 0.5 - z]; }

  height(id) { return (Math.ceil(this.cells[id].o.length / PER_FLOOR) + 0.5) * this.floor; }

  quad(a, b, c, d) {
    const g = this.g;
    g.beginPath(); g.moveTo(...a); g.lineTo(...b); g.lineTo(...c); g.lineTo(...d); g.closePath();
  }

  outline({ id, x, y }) {
    const h = this.height(id), m = (1 - FOOT) / 2, a = x + m, b = y + m, A = a + FOOT, B = b + FOOT;
    return [this.p(a, B, h), this.p(a, b, h), this.p(A, b, h), this.p(A, b), this.p(A, B), this.p(a, B)];
  }

  draw() {
    const { g, map } = this;
    if (!g) return;
    g.setTransform(this.dpr, 0, 0, this.dpr, 0, 0);
    g.clearRect(0, 0, this.W, this.H);
    for (const pl of map.plates) this.plate(pl);
    for (const t of map.towers) this.pool(t);
    for (const t of map.towers) this.tower(t);
    if (this.hover >= 0) this.wires(this.hover);
  }

  plate({ x, y, w, d, label }) {
    const g = this.g, e = 0.12;
    this.quad(this.p(x - e, y - e), this.p(x + w + e, y - e), this.p(x + w + e, y + d + e), this.p(x - e, y + d + e));
    g.fillStyle = 'rgba(3,24,32,.72)'; g.fill();
    g.strokeStyle = 'rgba(77,160,172,.28)'; g.lineWidth = 1; g.stroke();
    if (!label) return;
    // painted on the street along the front-left edge
    const k = this.k, [px, py] = this.p(x, y + d + 0.62);
    g.save();
    g.transform(1, 0.5, -1, 0.5, px, py);
    g.font = `600 ${k * 0.62}px Tektur`;
    g.fillStyle = 'rgba(169,201,203,.85)';
    g.fillText(label, 0, 0);
    g.restore();
  }

  hues(id) {
    const n = {};
    for (const l of this.cells[id].o) if (l !== '.') n[l] = (n[l] || 0) + 1;
    return Object.keys(n).sort((a, b) => n[b] - n[a]);
  }

  /** Neon spilling onto the street. */
  pool(t) {
    const lit = this.lit[t.id], hue = this.hues(t.id)[0];
    if (!hue || lit < 0.05) return;
    const g = this.g, r = this.k * 2.8, [x, y] = this.p(t.x + 0.5, t.y + 0.5);
    g.save();
    g.translate(x, y); g.scale(1, 0.5);
    const gr = g.createRadialGradient(0, 0, 0, 0, 0, r);
    gr.addColorStop(0, HUE[hue]); gr.addColorStop(1, 'transparent');
    g.globalAlpha = 0.6 * lit; g.globalCompositeOperation = 'lighter';
    g.fillStyle = gr; g.fillRect(-r, -r, 2 * r, 2 * r);
    g.restore();
  }

  tower(t) {
    const { g, map } = this, { id, x, y } = t, cell = this.cells[id], lit = this.lit[id];
    const h = this.height(id), m = (1 - FOOT) / 2, a = x + m, b = y + m, A = a + FOOT, B = b + FOOT;
    const far = 1 - (x + y) / (map.w + map.d);
    const fog = this.opts.fog ? Math.min(0.72, far * 0.85) * (1 - lit * 0.35) : 0;
    const on = 0.45 + 0.55 * lit, dim = c => rgb(mix(mix([3, 24, 32], c, on), HAZE, fog));
    const hot = id === this.hover;

    this.quad(this.p(a, B), this.p(A, B), this.p(A, B, h), this.p(a, B, h));
    g.fillStyle = dim(cell.s ? mix(LEFT, [3, 14, 20], 0.55) : LEFT); g.fill();
    this.quad(this.p(A, B), this.p(A, b), this.p(A, b, h), this.p(A, B, h));
    g.fillStyle = dim(cell.s ? mix(RIGHT, [3, 14, 20], 0.55) : RIGHT); g.fill();
    this.quad(this.p(a, b, h), this.p(A, b, h), this.p(A, B, h), this.p(a, B, h));
    g.fillStyle = hot ? '#eaf6f3' : dim(cell.s ? mix(ROOF, [3, 14, 20], 0.5) : ROOF); g.fill();

    const hue = this.hues(id)[0];
    if (hue && lit > 0.05) {
      g.save();
      g.globalAlpha = lit; g.strokeStyle = HUE[hue]; g.lineWidth = Math.max(1, this.k * 0.05);
      g.shadowColor = HUE[hue]; g.shadowBlur = this.k * 0.5 * this.dpr;
      this.quad(this.p(a, b, h), this.p(A, b, h), this.p(A, B, h), this.p(a, B, h)); g.stroke();
      g.restore();
    }

    // windows: two columns on each visible face, filled from the top floor down
    const f = this.floor, col = FOOT / 2, win = col * 0.56, gap = (col - win) / 2;
    const plain = rgb(mix([255, 232, 190], HAZE, fog * 0.8), (0.1 + 0.62 * lit) * (1 - fog * 0.5));
    for (let i = 0; i < cell.o.length; i++) {
      const l = cell.o[i], c = i % PER_FLOOR, z = h - f * (Math.floor(i / PER_FLOOR) + 0.95), top = z + f * 0.55;
      let q;
      if (c < 2) { const s = a + c * col + gap; q = [this.p(s, B, z), this.p(s + win, B, z), this.p(s + win, B, top), this.p(s, B, top)]; }
      else { const s = B - (c - 2) * col - gap; q = [this.p(A, s, z), this.p(A, s - win, z), this.p(A, s - win, top), this.p(A, s, top)]; }
      this.quad(...q);
      if (l === '.') { g.fillStyle = plain; g.fill(); continue; }
      g.save();
      g.globalAlpha = 0.25 + 0.75 * lit;
      g.fillStyle = HUE[l];
      if (lit > 0.3) { g.shadowColor = HUE[l]; g.shadowBlur = this.k * 0.9 * this.dpr; g.fill(); g.fill(); }
      g.fill();
      g.restore();
    }
    if (this.opts.signs && cell.r) this.sign(t, h, lit);
  }

  /** Exported functions get their name in neon above the roof. */
  sign(t, h, lit) {
    const g = this.g, name = this.cells[t.id].n, size = Math.max(11, this.k * 0.72);
    // a second sign close by goes on a taller pole
    const pole = this.k * (this.cells[t.id].n === 'serve_http' ? 4.6 : 1.1);
    const [x, y] = this.p(t.x + 0.5, t.y + 0.5, h + pole);
    g.save();
    g.font = `700 ${size}px Tektur`; g.textAlign = 'center';
    const w = g.measureText(name).width + size, on = lit > 0.5;
    g.strokeStyle = g.fillStyle = on ? HUE.f : 'rgba(169,201,203,.7)';
    g.lineWidth = 1.5;
    g.beginPath(); g.moveTo(x, y + size * 0.45); g.lineTo(x, y + pole); g.stroke();
    g.fillStyle = 'rgba(2,18,25,.88)'; g.fillRect(x - w / 2, y - size, w, size * 1.45);
    if (on) { g.shadowColor = HUE.f; g.shadowBlur = 14 * this.dpr; }
    g.strokeRect(x - w / 2, y - size, w, size * 1.45);
    g.fillStyle = on ? HUE.f : 'rgba(169,201,203,.8)';
    g.fillText(name, x, y);
    g.restore();
  }

  roof(id) { const t = this.at[id]; return this.p(t.x + 0.5, t.y + 0.5, this.height(id)); }

  wire(i, j, color, end = 1) {
    const g = this.g, [x, y] = this.roof(i), [X, Y] = this.roof(j);
    const cx = (x + X) / 2, cy = Math.min(y, Y) - Math.hypot(X - x, Y - y) * 0.28 - 12;
    g.beginPath(); g.moveTo(x, y);
    for (let s = 1; s <= 24 * end; s++) {
      const u = s / 24, v = 1 - u;
      g.lineTo(v * v * x + 2 * u * v * cx + u * u * X, v * v * y + 2 * u * v * cy + u * u * Y);
    }
    g.strokeStyle = color; g.stroke();
  }

  wires(id) {
    const g = this.g;
    g.save(); g.lineWidth = 1.75;
    for (const j of this.callers[id]) this.wire(j, id, 'rgba(234,246,243,.55)');
    for (const j of this.cells[id].c) this.wire(id, j, HUE.f);
    g.restore();
  }

  hit(px, py) {
    for (let i = this.map.towers.length - 1; i >= 0; i--) {
      const poly = this.outline(this.map.towers[i]);
      let inside = false;
      for (let a = 0, b = poly.length - 1; a < poly.length; b = a++) {
        const [x, y] = poly[a], [X, Y] = poly[b];
        if ((y > py) !== (Y > py) && px < (X - x) * (py - y) / (Y - y) + x) inside = !inside;
      }
      if (inside) return this.map.towers[i].id;
    }
    return -1;
  }

  /** Fade every tower to its target; `delay` staggers them. */
  fade(target, delay = () => 0, after) {
    cancelAnimationFrame(this.raf);
    if (calm) { this.lit = target; this.draw(); after?.(); return; }
    const from = [...this.lit], t0 = performance.now(), D = 450;
    const last = D + Math.max(...target.map((_, i) => delay(i)));
    const step = now => {
      const dt = now - t0;
      this.lit = target.map((v, i) => from[i] + (v - from[i]) * Math.min(1, Math.max(0, (dt - delay(i)) / D)));
      this.draw();
      if (dt < last) this.raf = requestAnimationFrame(step); else after?.();
    };
    this.raf = requestAnimationFrame(step);
  }
}

const json = async url => {
  const r = await fetch(url);
  if (!r.ok) throw new Error(`${url}: ${r.status}`);
  return r.json();
};
const plural = (n, w) => `${n} ${w}${n === 1 ? '' : 's'}`;
const list = a => a.length < 2 ? a.join('') : a.slice(0, -1).join(', ') + ' and ' + a.at(-1);

async function hero() {
  const cells = await json('/data/bhttpd.json');
  const canvas = document.getElementById('city'), card = document.getElementById('card');

  // how many calls away from serve_https each function is
  const depth = cells.map(() => -1), entry = cells.findIndex(c => c.n === 'serve_https');
  depth[entry] = 0;
  for (const queue = [entry]; queue.length;) {
    const i = queue.shift();
    for (const j of cells[i].c) if (depth[j] < 0) { depth[j] = depth[i] + 1; queue.push(j); }
  }

  const groups = {};
  cells.forEach((c, i) => {
    const pkg = c.n.includes('/') ? c.n.split('/')[0] : null;
    const key = pkg || (depth[i] >= 0 ? 'https' : c.n.includes('plain') || /serve_|redirect/.test(c.n) ? 'https' : 'renewal');
    (groups[key] ||= []).push(i);
  });
  const block = (key, label = key) => ({ ids: groups[key] || [], label });
  const rows = [
    { depth: 4, groups: [block('x509', ''), block('acme', '')] },
    { depth: 4, groups: [block('client', ''), block('renewal', '')] },
    { depth: 4, groups: [block('https', 'web server'), block('prims'), block('http')] },
  ].map(r => ({ ...r, groups: r.groups.filter(g => g.ids.length) }));

  await document.fonts.load('600 16px Tektur').catch(() => {});
  const city = new City(canvas, cells, rows, {
    fog: true, signs: true, floor: 0.27, base: 0.8,
    fit: (W, H, span) => W < 896 ? W / span * 0.93 : Math.min(W * 0.68 / span, H / (span * 0.5) * 0.76),
    ox: (W, k, map) => W < 896 ? W / 2 + (map.d - map.w) * k / 2 : W - map.w * k - W * 0.015,
  });
  city.lit = cells.map(() => 0);

  const answer = document.getElementById('answer');
  const serving = cells.map((_, i) => depth[i] >= 0 ? 1 : 0);
  function show(kind, first) {
    const target = kind ? cells.map(c => c.e.includes(kind) ? 1 : 0) : serving;
    const n = target.filter(Boolean).length;
    answer.textContent = kind
      ? `${n} of ${cells.length} functions can ${CAN[kind]}. The other ${cells.length - n} can't, and the compiler proves it.`
      : `${n} of ${cells.length} functions make up the HTTPS server. The dark ones serve plain HTTP and renew the certificate.`;
    city.fade(target, first ? i => Math.max(0, depth[i]) * 260 + 250 : undefined);
  }
  document.getElementById('filters').addEventListener('change', e => show(e.target.value));
  show(document.querySelector('#filters input:checked').value, true);

  let pinned = -1;
  function point(id, pin = false) {
    if (id === city.hover && !pin) return;
    city.hover = id; city.draw();
    card.hidden = id < 0;
    card.classList.toggle('pinned', pin && id >= 0);
    if (id < 0) return;
    const c = cells[id], can = [...c.e].filter(l => CAN[l]).map(l => CAN[l]);
    const name = document.createElement('strong'), what = document.createElement('div'), link = document.createElement('a');
    name.textContent = c.n;
    what.textContent = `${plural(c.o.length, 'operation')}, calls ${c.c.length}, called by ${city.callers[id].length}. `
      + (can.length ? `Can ${list(can)}.` : 'Pure: it can only compute.');
    link.href = `/topos/#/cell/${encodeURIComponent(c.n)}@${c.h}`;
    link.textContent = 'Open in Topos';
    card.replaceChildren(name, what);
    if (pin) card.append(link);
    card.style.borderColor = HUE[city.hues(id)[0]] || HUE.x;
    const [x, y] = city.roof(id), w = card.offsetWidth, h = card.offsetHeight, W = canvas.clientWidth;
    card.style.left = Math.max(8, Math.min(W - w - 8, x + 28 + w > W ? x - w - 28 : x + 28)) + 'px';
    card.style.top = Math.max(70, Math.min(canvas.clientHeight - h - 8, y - h / 2)) + 'px';
  }
  const where = e => { const r = canvas.getBoundingClientRect(); return city.hit(e.clientX - r.left, e.clientY - r.top); };
  canvas.addEventListener('pointermove', e => { if (e.pointerType === 'mouse' && pinned < 0) point(where(e)); });
  canvas.addEventListener('pointerleave', () => { if (pinned < 0) point(-1); });
  canvas.addEventListener('click', e => { pinned = where(e); point(pinned, true); });
  addEventListener('keydown', e => { if (e.key === 'Escape') { pinned = -1; point(-1); } });
  document.getElementById('find').addEventListener('input', e => {
    const id = cells.findIndex(c => c.n === e.target.value.trim());
    if (id < 0) return;
    pinned = id; point(id, true);
    canvas.scrollIntoView({ block: 'center', behavior: calm ? 'auto' : 'smooth' });
  });
}

async function packages() {
  const data = await json('/data/packages.json');
  const seen = new IntersectionObserver(entries => {
    for (const { isIntersecting, target } of entries) {
      if (!isIntersecting) continue;
      seen.unobserve(target);
      const cells = data[target.dataset.pkg];
      if (cells) new City(target, cells, [{ depth: Math.max(1, Math.round(Math.sqrt(cells.length))), groups: [{ ids: cells.map((_, i) => i) }] }],
        { floor: 0.17, ox: (W, k, map) => (map.d + 0.3) * k });
    }
  }, { rootMargin: '300px' });
  document.querySelectorAll('canvas[data-pkg]').forEach(c => seen.observe(c));
}

const all = [...document.querySelectorAll('.pkg')];
document.getElementById('search').addEventListener('input', e => {
  const words = e.target.value.toLowerCase().split(/\s+/).filter(Boolean);
  let n = 0;
  for (const p of all) {
    p.hidden = !words.every(w => p.dataset.find.includes(w));
    if (!p.hidden) n++;
  }
  document.getElementById('found').textContent = words.length ? plural(n, 'match').replace('matchs', 'matches') : '';
  document.getElementById('none').hidden = n > 0;
});

hero().catch(console.error);
packages().catch(console.error);
