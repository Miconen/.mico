// GeoGuessr daily popup: my friends' results for today's daily challenge and a
// button to play it. Opened by the bar's globe; closes on Esc or when it loses
// focus. Data: `mico-stats geoguessr` (mico-stats/src/geo.rs).

import * as zebar from './zebar.js';

const MICO_BIN = '__MICO_BIN__';
const EXPLORER = 'C:/Windows/explorer.exe';
const DAILY = 'https://www.geoguessr.com/daily-challenges';

const $ = id => document.getElementById(id);
const el = (tag, cls, text) => Object.assign(document.createElement(tag), { className: cls ?? '', textContent: text ?? '' });

const close = () => zebar.currentWidget().close();
window.addEventListener('blur', close);
window.addEventListener('keydown', e => {
  if (e.key === 'Escape') close();
  if (e.key === 'Enter') play();
});

let url = DAILY;
async function play() {
  // explorer.exe hands a URL to the default browser.
  await zebar.shellExec(EXPLORER, url).catch(() => {});
  close();
}
$('play').onclick = play;

const mmss = s => (s == null ? '' : `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`);

function resetIn(endTime) {
  const ms = Date.parse(endTime ?? '') - Date.now();
  if (!(ms > 0)) return '';
  const h = Math.floor(ms / 36e5), m = Math.floor((ms % 36e5) / 6e4);
  return `new in ${h ? `${h}h ` : ''}${m}m`;
}

const HOWTO = 'copy <code>_ncfa</code> from geoguessr.com (F12 → Storage → Cookies) into <code>windows/.env.local</code> as <code>GEOGUESSR_NCFA=…</code>, then <code>mico windows</code>.';
const ERRORS = {
  'no-cookie': `Not signed in: ${HOWTO}`,
  expired: `The GeoGuessr cookie has expired: ${HOWTO}`,
  offline: 'Couldn’t reach geoguessr.com.',
};

function render(d) {
  const body = $('body');
  if (d.error) {
    const note = el('div', 'note');
    note.innerHTML = ERRORS[d.error] ?? `GeoGuessr: ${d.error}`;
    return body.replaceChildren(note);
  }
  if (d.token) url = `https://www.geoguessr.com/challenge/${d.token}`;
  $('reset').textContent = resetIn(d.endTime);
  if (d.played) {
    $('play').textContent = 'See your results';
    $('play').classList.add('done');
  }
  const rows = (d.entries ?? []).map(e => {
    const row = el('div', `row${e.me ? ' me' : ''}`);
    const nick = el('span', 'nick', e.nick);
    if (e.streak > 1) {
      const streak = el('span', 'streak', e.streak);
      streak.prepend(el('span', 'fire', '\u{F0238}'));
      nick.append(streak);
    }
    row.append(
      el('span', 'rank', e.rank),
      nick,
      el('span', 'score', (e.score ?? 0).toLocaleString('fi-FI')),
      el('span', 'time', mmss(e.time)),
    );
    row.title = `${e.nick}: ${e.score} points in ${mmss(e.time)}, ${Math.round((e.distance ?? 0) / 1000)} km off in total`;
    return row;
  });
  body.replaceChildren(...(rows.length ? rows : [el('div', 'note', 'None of your friends have played yet.')]));
}

zebar
  .shellExec(`${MICO_BIN}/mico-stats.exe`, 'geoguessr')
  .then(r => render(JSON.parse(r.stdout)))
  .catch(() => render({ error: 'mico-stats failed' }));
