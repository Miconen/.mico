// Friends map: a world map (equirectangular, 720x360 = 2 px per degree) with
// a dot per city, labelled with names and local time, and the night side
// shaded from the sun's position. Opened by the bar's clock; closes on Esc or
// when it loses focus. Data: `m friend`, via mico-stats.

import * as zebar from './zebar.js';

const MICO_BIN = '__MICO_BIN__';
const W = 720, H = 360;
const SVG = 'http://www.w3.org/2000/svg';
const x = lon => (lon + 180) * 2;
const y = lat => (90 - lat) * 2;
const node = (tag, attrs = {}, text) => {
  const n = document.createElementNS(SVG, tag);
  for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v);
  if (text != null) n.textContent = text;
  return n;
};

const close = () => zebar.currentWidget().close();
window.addEventListener('blur', close);
window.addEventListener('keydown', e => e.key === 'Escape' && close());

// Night polygon: for each longitude, the latitude where the sun is on the
// horizon (tan lat = -cos(lon - subsolar lon) / tan(declination)).
function nightPath(now) {
  const start = Date.UTC(now.getUTCFullYear(), 0, 0);
  const day = (now - start) / 864e5;
  const decl = (-23.44 * Math.cos(((2 * Math.PI) / 365) * (day + 10)) * Math.PI) / 180;
  const utcHours = now.getUTCHours() + now.getUTCMinutes() / 60;
  const sunLon = -15 * (utcHours - 12);
  const pts = [];
  for (let lon = -180; lon <= 180; lon += 2) {
    const h = ((lon - sunLon) * Math.PI) / 180;
    const lat = (Math.atan(-Math.cos(h) / Math.tan(decl)) * 180) / Math.PI;
    pts.push(`${x(lon)},${y(lat)}`);
  }
  // Northern winter (decl < 0): the night is north of the line.
  const edge = decl < 0 ? 0 : H;
  return `M0,${edge} L${pts.join(' L')} L${W},${edge} Z`;
}

function timeIn(zone, now) {
  try {
    return new Intl.DateTimeFormat('fi-FI', { timeZone: zone, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(now);
  } catch {
    return '?';
  }
}

async function render() {
  const now = new Date();
  document.getElementById('now').textContent = `here ${timeIn(Intl.DateTimeFormat().resolvedOptions().timeZone, now)}`;

  const [world, stats] = await Promise.all([
    fetch('./world.svg').then(r => r.text()),
    zebar.shellExec(`${MICO_BIN}/mico-stats.exe`, '').then(r => JSON.parse(r.stdout)).catch(() => ({})),
  ]);

  // One dot per place; friends in the same city share a label.
  const places = new Map();
  for (const f of stats.friends ?? []) {
    if (f.lat == null || f.lon == null) continue;
    const key = `${f.lat.toFixed(1)},${f.lon.toFixed(1)}`;
    const p = places.get(key) ?? { lat: f.lat, lon: f.lon, zone: f.zone, names: [] };
    p.names.push(f.name);
    places.set(key, p);
  }
  const list = [...places.values()];

  // Zoom to the friends: their bounding box plus margin, at the map's 2:1
  // aspect, never narrower than 80 degrees of longitude.
  const box = { x0: 0, y0: 0, w: W, h: H };
  if (list.length) {
    const xs = list.map(p => x(p.lon)), ys = list.map(p => y(p.lat));
    const x0 = Math.min(...xs) - 40, x1 = Math.max(...xs) + 120; // labels run right
    const y0 = Math.min(...ys) - 30, y1 = Math.max(...ys) + 30;
    let w = Math.max(x1 - x0, 160);
    const h = Math.max(y1 - y0, w / 2);
    w = Math.max(w, h * 2);
    const cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
    box.w = Math.min(w, W);
    box.h = Math.min(box.w / 2, H);
    box.x0 = Math.min(Math.max(cx - box.w / 2, 0), W - box.w);
    box.y0 = Math.min(Math.max(cy - box.h / 2, 0), H - box.h);
  }
  // Screen pixels per map unit, so text and dots keep one on-screen size.
  const mapEl = document.getElementById('map');
  const k = (mapEl.clientWidth || 860) / box.w;
  const fontSize = 13 / k, r = 4 / k, lineH = fontSize * 1.35;

  const svg = node('svg', { viewBox: `${box.x0} ${box.y0} ${box.w} ${box.h}`, preserveAspectRatio: 'xMidYMid meet' });
  svg.append(node('rect', { class: 'ocean', x: box.x0, y: box.y0, width: box.w, height: box.h }));
  const land = node('g', { class: 'land' });
  land.innerHTML = world.replace(/^[\s\S]*?<svg[^>]*>|<\/svg>\s*$/g, '');
  svg.append(land, node('path', { class: 'night', d: nightPath(now) }));

  // Labels right of their dot; one that would overlap a placed label moves
  // down and gets a thin leader line back to its dot.
  const placed = [];
  const overlaps = (a, b) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
  for (const p of list.sort((a, b) => y(a.lat) - y(b.lat))) {
    const cx = x(p.lon), cy = y(p.lat);
    const text = `${p.names.join(', ')}  ${timeIn(p.zone, now)}`;
    const rect = { x: cx + r * 2, y: cy - lineH / 2, w: text.length * fontSize * 0.62, h: lineH };
    while (placed.some(q => overlaps(rect, q))) rect.y += lineH;
    placed.push(rect);
    if (Math.abs(rect.y - (cy - lineH / 2)) > 0.1) {
      svg.append(node('line', { class: 'leader', x1: cx, y1: cy, x2: rect.x - r * 0.5, y2: rect.y + lineH / 2, 'stroke-width': 1 / k }));
    }
    svg.append(node('circle', { class: 'dot', cx, cy, r, 'stroke-width': 1.5 / k }));
    const label = node('text', { class: 'label', x: rect.x, y: rect.y + lineH * 0.72, 'font-size': fontSize, 'stroke-width': 3 / k });
    // SVG collapses spaces, so the gap before the time is an offset.
    label.append(node('tspan', {}, p.names.join(', ')), node('tspan', { class: 't', dx: fontSize * 0.6 }, timeIn(p.zone, now)));
    svg.append(label);
  }
  document.getElementById('map').replaceChildren(svg);
}

render();
setInterval(render, 60000);
