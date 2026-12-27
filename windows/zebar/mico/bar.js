// mico status bar (Zebar). One instance per monitor.
//   left    this monitor's komorebi workspaces, labelled with their key
//           (Caps + y u i o p); click to switch. Then the windows on the
//           current workspace and, dimmed, minimized ones; click to focus or
//           restore
//   center  the current media session, prev / play-pause / next; click the
//           title for the players picker (same as holding the media button)
//   right   tray icons, CPU/GPU temps and load, RAM, mouse battery, the
//           GeoGuessr daily reminder, weather, clock
// Paths with __MICO_BIN__ are filled in by `mico windows` at install time.

import * as zebar from './zebar.js';
import { streamLines, watchPlayers } from './players.js';

const MICO_BIN = '__MICO_BIN__';
const KOMOREBIC = 'C:/Program Files/komorebi/bin/komorebic.exe';
const WS_KEYS = ['y', 'u', 'i', 'o', 'p'];

// Nerd Font glyphs (Maple Mono NF).
const ICON = {
  prev: '\u{F04AE}',
  play: '\u{F040A}',
  pause: '\u{F03E4}',
  next: '\u{F04AD}',
  mouse: '\u{F037D}',
  bolt: '\u{F140B}',
};
// What the bar shows for a media session. Zebar's sessionId is the app's id
// ("Spotify.exe", "308046B0AF4A39CB" = Firefox, "Chrome", "MSEdge"). Browsers
// don't say which site is playing; mediakey finds it from the window title
// (site), else it's just "Browser". The full title goes in the tooltip.
const BROWSERS = /308046B0AF4A39CB|firefox|chrome|msedge|edge/i;
const SITES = {
  youtube: { glyph: '\u{F05C3}', cls: 'youtube' },
  twitch: { glyph: '\u{F0543}', cls: 'twitch' },
};
function mediaLabel(s) {
  const id = s.sessionId ?? '';
  const full = [s.title, s.artist].filter(Boolean).join(' \u2014 ');
  if (/spotify/i.test(id)) {
    return { glyph: '\u{F1BC}', cls: 'spotify', text: [s.artist, s.title].filter(Boolean).join(' \u2014 '), full };
  }
  if (BROWSERS.test(id)) {
    const site = s.site || 'Browser';
    const known = SITES[site.toLowerCase()] ?? { glyph: '\u{F059F}', cls: '' };
    return { ...known, text: site, full };
  }
  return { glyph: '\u{F075A}', cls: '', text: full || 'Unknown', full };
}

const WEATHER = {
  clear_day: '\u{E30D}', clear_night: '\u{E32B}',
  cloudy_day: '\u{E302}', cloudy_night: '\u{E37E}',
  light_rain_day: '\u{E30B}', light_rain_night: '\u{E32C}',
  heavy_rain_day: '\u{E308}', heavy_rain_night: '\u{E325}',
  snow_day: '\u{E30A}', snow_night: '\u{E327}',
  thunder_day: '\u{E30E}', thunder_night: '\u{E32A}',
};

const $ = id => document.getElementById(id);
const el = (tag, props = {}, ...children) => {
  const n = Object.assign(document.createElement(tag), props);
  n.append(...children.filter(c => c != null));
  return n;
};

const providers = zebar.createProviderGroup({
  komorebi: { type: 'komorebi' },
  media: { type: 'media' },
  memory: { type: 'memory' },
  cpu: { type: 'cpu' },
  weather: { type: 'weather' },
  systray: { type: 'systray' },
  date: { type: 'date', formatting: 'HH:mm  EEE d.M.' },
});


// ---- workspaces -------------------------------------------------------------

function renderWorkspaces(k) {
  const box = $('workspaces');
  if (!k?.currentMonitor) return box.replaceChildren();
  const mon = k.currentMonitor;
  const monIndex = k.allMonitors.findIndex(m => m.id === mon.id);
  box.replaceChildren(
    ...mon.workspaces.map((ws, i) => {
      const busy = ws.tilingContainers.length + ws.floatingWindows.length > 0 || ws.monocleContainer;
      const classes = ['ws', busy && 'busy', i === mon.focusedWorkspaceIndex && 'focused'];
      return el('button', {
        className: classes.filter(Boolean).join(' '),
        textContent: WS_KEYS[i] ?? ws.name ?? String(i + 1),
        title: `Workspace ${ws.name ?? i + 1}`,
        onclick: () => zebar.shellExec(KOMOREBIC, `focus-monitor-workspace ${monIndex} ${i}`),
      });
    }),
  );
}

// ---- windows ----------------------------------------------------------------

// App glyphs by exe (Nerd Font). Anything else gets a generic window.
const EXE_GLYPHS = [
  [/^firefox/i, '\u{F269}'],
  [/^chrome/i, '\u{F268}'],
  [/^msedge/i, '\u{F01E9}'],
  [/^discord/i, '\u{F066F}'],
  [/^spotify/i, '\u{F1BC}'],
  [/^(windowsterminal|wt|openconsole)/i, '\u{F120}'],
  [/^steam/i, '\u{F1B6}'],
  [/^code/i, '\u{F0A1E}'],
  [/^explorer/i, '\u{F07B}'],
  [/^thunderbird/i, '\u{F0E0}'],
  [/^obs/i, '\u{F03D}'],
  [/^mpv/i, '\u{F144}'],
  [/^notepad/i, '\u{F15C}'],
];
const exeGlyph = exe => EXE_GLYPHS.find(([re]) => re.test(exe ?? ''))?.[1] ?? '\u{F2D0}';
const shortTitle = t => (t && t.length > 24 ? `${t.slice(0, 23)}\u2026` : t ?? '');

// komorebi's titles only refresh on its own events; mico-stats watches the
// focused one.
const liveTitle = w => (hw.fg && hw.fg.hwnd === w.hwnd ? hw.fg.title : w.title);

function windowButton(w, { focused = false, minimized = false } = {}) {
  return el(
    'button',
    {
      className: ['win', focused && 'focused', minimized && 'min'].filter(Boolean).join(' '),
      title: `${liveTitle(w) ?? ''}${minimized ? '  (minimized: click to restore)' : ''}`,
      onclick: () => zebar.shellExec(`${MICO_BIN}/mediakey.exe`, `activate ${w.hwnd}`),
    },
    el('span', { className: 'glyph', textContent: exeGlyph(w.exe) }),
    focused ? el('span', { className: 'wtitle', textContent: shortTitle(liveTitle(w)) }) : null,
  );
}

// komorebi can hold on to a window whose app already quit; mico-stats lists
// the windows that exist (hw.alive), and the bar leaves out the rest.
const exists = w => !hw.alive || hw.alive.includes(w.hwnd);

function renderWindows(k) {
  const box = $('windows');
  const mon = k?.currentMonitor;
  const ws = mon?.workspaces?.[mon.focusedWorkspaceIndex];
  const parts = [];
  if (ws) {
    const containers = ws.monocleContainer ? [ws.monocleContainer] : ws.tilingContainers;
    containers.forEach((c, i) =>
      c.windows.filter(exists).forEach(w =>
        parts.push(windowButton(w, { focused: !ws.monocleContainer && i === ws.focusedContainerIndex })),
      ),
    );
    ws.floatingWindows.filter(exists).forEach(w => parts.push(windowButton(w)));
  }
  // Minimized windows: komorebi forgets those, mico-stats lists them.
  const minimized = hw.minimized ?? [];
  if (minimized.length) {
    parts.push(el('span', { className: 'sep', textContent: '\u2502' }));
    minimized.forEach(w => parts.push(windowButton(w, { minimized: true })));
  }
  box.replaceChildren(...parts);
}

// ---- media ------------------------------------------------------------------

// What's playing comes from watchPlayers (fast); the buttons still go through
// Zebar's media provider, which can control a session by id.
let players = null;

function renderMedia(media) {
  const box = $('media');
  const sessions = players?.allSessions ?? [];
  const s =
    sessions.find(x => x.isPlaying) ?? players?.currentSession ?? sessions[0];
  if (!s) return box.replaceChildren();
  const opt = { sessionId: s.sessionId };
  const label = mediaLabel(s);
  const others = sessions.length - 1;
  box.replaceChildren(
    el(
      'div',
      { className: `media ${s.isPlaying ? '' : 'paused'}` },
      el('button', { className: 'ctl', textContent: ICON.prev, onclick: () => media?.previous(opt) }),
      el('button', {
        className: 'ctl',
        textContent: s.isPlaying ? ICON.pause : ICON.play,
        onclick: () => media?.togglePlayPause(opt),
      }),
      el('button', { className: 'ctl', textContent: ICON.next, onclick: () => media?.next(opt) }),
      el('button', {
        className: 'title',
        title: `${label.full}\nClick: all players (same as holding the media button)`,
        onclick: () => zebar.shellExec(`${MICO_BIN}/mediakey.exe`, 'picker'),
      },
        el('span', { className: `app ${label.cls}`, textContent: label.glyph }),
        ' ',
        label.text,
      ),
      others > 0 ? el('span', { className: 'more', textContent: `+${others}` }) : null,
      volumeControl(sessionExe(s.sessionId)),
    ),
  );
}

// ---- app volume -------------------------------------------------------------

// A media session's app, as the exe name Windows' volume mixer uses.
function sessionExe(sessionId = '') {
  if (/spotify/i.test(sessionId)) return 'spotify.exe';
  if (/308046B0AF4A39CB|firefox/i.test(sessionId)) return 'firefox.exe';
  if (/chrome/i.test(sessionId)) return 'chrome.exe';
  if (/msedge/i.test(sessionId)) return 'msedge.exe';
  return /\.exe$/i.test(sessionId) ? sessionId.split('\\').pop().toLowerCase() : null;
}

// The app's own volume in the Windows mixer (not the system volume); scroll
// over it to change by 5. Keep Spotify's in-app slider at 100.
function volumeControl(exe) {
  const level = hw.volumes?.[exe];
  if (level == null) return null;
  const glyph = level === 0 ? '\u{F075F}' : level < 50 ? '\u{F057F}' : '\u{F057E}';
  return el('span', {
    className: 'volume',
    textContent: `${glyph}${pad(level, 4)}%`,
    title: `${exe} volume: scroll to change`,
    onwheel: e => {
      e.preventDefault();
      const delta = e.deltaY < 0 ? 5 : -5;
      hw.volumes[exe] = Math.min(100, Math.max(0, level + delta));
      render();
      zebar.shellExec(`${MICO_BIN}/mico-stats.exe`, `volume ${exe} ${delta}`);
    },
  });
}

// ---- tray -------------------------------------------------------------------

// Tray icons kept out of the bar, matched on their tooltip. The \u2026 button at
// the end shows them while it's toggled on.
const HIDDEN_TRAY = [
  /zebar/i,
  /copilot/i,
  /medal/i,
  /sharex/i,
  /jagex/i,
  /libre ?hardware ?monitor|^CPU|^GPU/i,
  /motu|m series/i,
  /^everything/i,
  /flow ?launcher/i,
  /altsnap/i,
  /windows security|defender/i,
];
let showHiddenTray = false;
// Icons hidden by their image (iconHash) too: an icon can come back without a
// tooltip (after Zebar restarts, apps re-add theirs bare), and Ctrl+click
// hides or unhides one by hand. Kept per machine in localStorage; the bar
// still works without it.
const TRAY_KEY = 'mico.tray';
let trayHashes = { hidden: [], shown: [] };
// Each monitor's bar is its own page: read again on every render, and redraw
// when another bar changes it.
function loadTray() {
  try {
    trayHashes = { hidden: [], shown: [], ...JSON.parse(localStorage.getItem(TRAY_KEY) ?? '{}') };
  } catch {}
}
loadTray();
window.addEventListener('storage', e => {
  if (e.key === TRAY_KEY) render();
});
function saveTray() {
  try {
    localStorage.setItem(TRAY_KEY, JSON.stringify(trayHashes));
  } catch {}
}
// Windows' own volume icon; its tooltip names the output device and level.
const SPEAKER_TRAY = /speakers|headphones|headset|volume|kaiutin|\d+\s*%/i;

function trayHidden(icon) {
  const h = icon.iconHash;
  if (h && trayHashes.shown.includes(h)) return false;
  if (h && trayHashes.hidden.includes(h)) return true;
  const byTip = HIDDEN_TRAY.some(re => re.test(icon.tooltip ?? ''));
  // Remember it, for when it comes back without its tooltip.
  if (byTip && h) {
    trayHashes.hidden.push(h);
    saveTray();
  }
  return byTip;
}

function toggleTray(icon) {
  const h = icon.iconHash;
  if (!h) return;
  const hide = !trayHidden(icon);
  trayHashes.hidden = trayHashes.hidden.filter(x => x !== h);
  trayHashes.shown = trayHashes.shown.filter(x => x !== h);
  (hide ? trayHashes.hidden : trayHashes.shown).push(h);
  saveTray();
  render();
}

function renderTray(systray) {
  const box = $('tray');
  if (!systray) return box.replaceChildren();
  loadTray();
  const icons = systray.icons.filter(icon => showHiddenTray || !trayHidden(icon));
  const anyHidden = systray.icons.some(trayHidden);
  box.replaceChildren(
    ...icons.map(icon =>
      el(
        'button',
        {
          title: `${icon.tooltip ?? ''}\nCtrl+click: ${trayHidden(icon) ? 'show in the bar' : 'hide behind \u2026'}`.trim(),
          // The speaker icon opens the per-app volume mixer instead of
          // Windows' small volume flyout.
          onclick: e =>
            e.ctrlKey
              ? toggleTray(icon)
              : SPEAKER_TRAY.test(icon.tooltip ?? '')
              ? zebar.shellExec('C:/Windows/System32/SndVol.exe', '')
              : systray.onLeftClick(icon.id),
          oncontextmenu: e => {
            e.preventDefault();
            systray.onRightClick(icon.id);
          },
          onmouseenter: () => systray.onHoverEnter(icon.id),
          onmouseleave: () => systray.onHoverLeave(icon.id),
        },
        el('img', { src: icon.iconUrl, alt: '' }),
      ),
    ),
    anyHidden
      ? el('button', {
          className: 'tray-more',
          textContent: showHiddenTray ? '\u2039' : '\u2026',
          title: showHiddenTray ? 'Hide the extra tray icons' : 'Show hidden tray icons',
          onclick: () => {
            showHiddenTray = !showHiddenTray;
            render();
          },
        })
      : null,
  );
}

// ---- stats ------------------------------------------------------------------

let hw = {};

// Full stats every 3 s; between them, {"fg"} alone when the focused window's
// title changes (merged in, so the rest stays).
function onStats(line) {
  try {
    hw = { ...hw, ...JSON.parse(line) };
  } catch {
    return;
  }
  render();
}

// Fixed-width numbers so the bar doesn't shift as values change (the font is
// monospace and .stat keeps the spaces).
const pad = (n, width) => String(Math.round(n)).padStart(width);

function heat(temp, warn, hot) {
  if (temp == null) return '';
  return temp >= hot ? 'hot' : temp >= warn ? 'warn' : '';
}

function stat(label, value, cls = '', title = '') {
  // Glyph labels (mouse, weather) need more room than CPU/GPU/RAM text.
  const isIcon = label && /[\u{E000}-\u{F8FF}\u{F0000}-\u{FFFFD}]/u.test(label);
  return el(
    'span',
    { className: 'stat', title },
    el('span', { className: isIcon ? 'label icon' : 'label', textContent: label }),
    el('span', { className: cls, textContent: value }),
  );
}

function renderStats(out) {
  const parts = [];
  const cpuPct = out.cpu ? `${pad(out.cpu.usage, 2)}%` : '';
  if (hw.cpuTemp != null || out.cpu) {
    const t = hw.cpuTemp != null ? `${pad(hw.cpuTemp, 2)}\u00B0 ` : '';
    parts.push(stat('CPU', `${t}${cpuPct}`, heat(hw.cpuTemp, 70, 80),
      hw.cpuTemp == null ? 'CPU temperature needs LibreHardwareMonitor running' : ''));
  }
  if (hw.gpu) {
    const g = hw.gpu;
    parts.push(stat('GPU', `${pad(g.temp, 2)}\u00B0 ${pad(g.util, 2)}% ${(g.vramUsed / 1024).toFixed(1)}G`,
      heat(g.temp, 72, 82), `VRAM ${Math.round(g.vramUsed)} / ${Math.round(g.vramTotal)} MiB`));
  }
  if (out.memory) {
    const used = (out.memory.usedMemory / 2 ** 30).toFixed(1);
    const total = (out.memory.totalMemory / 2 ** 30).toFixed(0);
    parts.push(stat('RAM', `${pad(out.memory.usage, 2)}%`, out.memory.usage > 90 ? 'hot' : '',
      `${used} / ${total} GiB`));
  }
  if (hw.mouse) {
    const m = hw.mouse;
    const cls = m.percent <= 15 ? 'low' : m.percent <= 30 ? 'warn' : '';
    parts.push(stat(ICON.mouse, `${m.charging ? ICON.bolt : ''}${pad(m.percent, 3)}%`, cls,
      m.charging ? 'Mouse charging' : 'Mouse battery'));
  }
  $('stats').replaceChildren(...parts);
}

// ---- geoguessr daily ---------------------------------------------------------

// A globe on the clock's pill: accent until today's daily is played, grey
// after, warn colour when the cookie needs replacing; hidden if GeoGuessr was
// never set up. Click it (or right-click the clock) for your friends' results
// (geo.html). hw.geo comes from mico-stats --watch (geo.rs: at most one fetch
// per 15 min across all bars, none once played).
// Drawn, not a Nerd Font glyph: those draw wider than their cell, so they
// never sit centred in a box.
const GLOBE =
  '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" ' +
  'stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="10"/>' +
  '<path d="M2 12h20M12 2a15 15 0 0 1 0 20M12 2a15 15 0 0 0 0 20"/></svg>';

function renderGeo() {
  const g = hw.geo;
  const box = $('geo');
  if (!g || g.error === 'no-cookie') return box.replaceChildren();
  const state = g.error ? 'warn' : g.played ? 'done' : 'todo';
  if (!box.firstChild) box.innerHTML = GLOBE;
  box.className = `geo ${state}`;
  box.title = {
    warn: `GeoGuessr: ${g.error === 'expired' ? 'cookie expired, click for how to fix' : g.error}`,
    done: `GeoGuessr daily: played \u00B7 ${g.count} of your friends`,
    todo: `GeoGuessr daily: not played yet \u00B7 ${g.count} of your friends have`,
  }[state];
}

// ---- weather & clock --------------------------------------------------------

function renderWeather(w) {
  $('weather').replaceChildren(
    w ? stat(WEATHER[w.status] ?? '', `${Math.round(w.celsiusTemp)}\u00B0C`, '', `Wind ${Math.round(w.windSpeed)} km/h`) : '',
  );
}

// Clicking the bar focuses it, and that focus change re-renders the bar
// (komorebi and mico-stats both report it) between mousedown and mouseup. The
// buttons are rebuilt, so the click lands on none and is lost: the first click
// only took focus. Hold renders while a button is down; draw after the click.
let held = false;
let pending = false;
addEventListener('pointerdown', () => (held = true), true);
const release = () => {
  held = false;
  if (pending) {
    pending = false;
    setTimeout(draw); // after the click, which follows pointerup in the same task
  }
};
addEventListener('pointerup', release, true);
addEventListener('pointercancel', release, true);
addEventListener('blur', release);

function render() {
  if (held) pending = true;
  else draw();
}

function draw() {
  const out = providers.outputMap;
  renderWorkspaces(out.komorebi);
  renderWindows(out.komorebi);
  renderMedia(out.media);
  renderTray(out.systray);
  renderStats(out);
  renderGeo();
  renderWeather(out.weather);
  $('clock').textContent = out.date?.formatted ?? '';
  $('clock').title = 'Click: friends map\nRight-click: GeoGuessr daily';
}

// Start last: render() reads constants and state declared throughout this
// file, and touching a `let`/`const` before its line runs throws, which would
// stop the whole module.
// The clock opens the friends map (friends.html), a popup that closes itself
// on Esc or when it loses focus.
$('clock').onclick = () => zebar.startWidgetPreset('friends-map', 'default');
const openGeo = () => zebar.startWidgetPreset('geo-daily', 'default');
$('geo').onclick = openGeo;
$('clock').oncontextmenu = e => {
  e.preventDefault();
  openGeo();
};

providers.onOutput(render);
render();
watchPlayers(zebar, MICO_BIN, m => {
  players = m;
  render();
});
streamLines(zebar, `${MICO_BIN}/mico-stats.exe`, '--watch', onStats);
