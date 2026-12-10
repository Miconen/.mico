// Moon panel: clock and date on the moon; weather now (left) and the next
// days (right) from Open-Meteo (free, no key), for windows/place.local's
// coordinates. The place is never shown.

import * as zebar from './zebar.js';
import { watchPlayers } from './players.js';

const MICO_BIN = '__MICO_BIN__';

// Where the weather is for: "lat lon" that `mico windows` fills in from
// windows/place.local (git-ignored, so the repo doesn't say where you live).
// Never shown on screen. Unset, the IP's rough location is used instead.
const COORDS = '__MOON_COORDS__'.split(' ').map(Number);
const fixed = COORDS.length === 2 && COORDS.every(Number.isFinite);

const providers = zebar.createProviderGroup({
  time: { type: 'date', formatting: 'HH:mm', refreshInterval: 10000 },
  date: { type: 'date', formatting: 'EEEE d.M.', refreshInterval: 10000 },
  ...(fixed ? {} : { ip: { type: 'ip', refreshInterval: 3600000 } }),
});

// Filled by watchPlayers (see players.js); started at the end of the file.
let media = null;

const $ = id => document.getElementById(id);
const el = (tag, cls, text) => Object.assign(document.createElement(tag), { className: cls ?? '', textContent: text ?? '' });

// WMO weather codes (Open-Meteo) -> words and a Nerd Font weather glyph.
function weather(code) {
  if (code === 0) return ['clear', '\u{E30D}'];
  if (code <= 2) return ['partly cloudy', '\u{E302}'];
  if (code === 3) return ['cloudy', '\u{E312}'];
  if (code <= 48) return ['fog', '\u{E313}'];
  if (code <= 57) return ['drizzle', '\u{E30B}'];
  if (code <= 67) return ['rain', '\u{E308}'];
  if (code <= 77) return ['snow', '\u{E30A}'];
  if (code <= 82) return ['showers', '\u{E308}'];
  if (code <= 86) return ['snow showers', '\u{E30A}'];
  return ['thunder', '\u{E30E}'];
}

const deg = t => `${Math.round(t)}°`;
const hhmm = iso => iso.slice(11, 16);
let forecast = null;
let fetchedFor = '';

async function fetchForecast(lat, lon) {
  const url = new URL('https://api.open-meteo.com/v1/forecast');
  Object.entries({
    latitude: lat.toFixed(2),
    longitude: lon.toFixed(2),
    current: 'temperature_2m,apparent_temperature,weather_code,wind_speed_10m',
    daily: 'weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset',
    wind_speed_unit: 'ms',
    timezone: 'auto',
    forecast_days: '5',
  }).forEach(([k, v]) => url.searchParams.set(k, v));
  try {
    forecast = await (await fetch(url)).json();
  } catch {
    forecast = null;
  }
  render();
}

function renderWeather() {
  if (!forecast?.current) return;
  const c = forecast.current, d = forecast.daily;
  const [word, glyph] = weather(c.weather_code);
  const cond = el('div', 'cond');
  cond.append(el('span', 'glyph', glyph), el('span', '', word));
  $('now').replaceChildren(
    el('div', 'head', 'today'),
    el('div', 'big', deg(c.temperature_2m)),
    cond,
    el('div', 'small', `feels ${deg(c.apparent_temperature)} · wind ${Math.round(c.wind_speed_10m)} m/s`),
    el('div', 'small', `\u{E34C}  ${hhmm(d.sunrise[0])} – ${hhmm(d.sunset[0])}`),
  );
  const days = [el('div', 'head', 'next days')];
  for (let i = 1; i < d.time.length; i++) {
    const name = new Date(`${d.time[i]}T12:00`).toLocaleDateString('en-GB', { weekday: 'short' });
    const row = el('div', 'day');
    const hi = el('span', '', deg(d.temperature_2m_max[i]));
    hi.append(el('span', 'lo', ` / ${deg(d.temperature_2m_min[i])}`));
    row.append(el('span', '', name), el('span', '', weather(d.weather_code[i])[1]), hi);
    days.push(row);
  }
  $('days').replaceChildren(...days);
}

// Titles (streams especially) carry colour emoji that break the palette.
const plain = t =>
  (t ?? '')
    .replace(/[\p{Extended_Pictographic}\u{FE0F}\u{200D}\u{20E3}]/gu, '')
    .replace(/\s+/g, ' ')
    .trim();

// Now playing: Spotify only (browsers' tab titles aren't songs); hidden when
// Spotify isn't open or has nothing loaded.
function renderPlaying(media) {
  const box = $('playing');
  const s = (media?.allSessions ?? []).find(x => /spotify/i.test(x.sessionId ?? ''));
  if (!s?.title) return box.replaceChildren();
  box.className = `playing ${s.isPlaying ? 'on' : ''}`;
  const eq = el('span', 'eq');
  eq.append(el('i'), el('i'), el('i'), el('i'));
  const text = el('span', 'song', plain(s.title));
  if (s.artist) text.append(el('span', 'artist', `  \u2014  ${plain(s.artist)}`));
  box.replaceChildren(eq, text);
}

function location() {
  if (fixed) return COORDS;
  const ip = providers.outputMap.ip;
  return ip?.approxLatitude != null ? [ip.approxLatitude, ip.approxLongitude] : [null, null];
}

function render() {
  const out = providers.outputMap;
  renderPlaying(media);
  $('time').textContent = out.time?.formatted ?? '';
  $('date').textContent = out.date?.formatted ?? '';
  const [lat, lon] = location();
  if (lat != null) {
    const key = `${lat.toFixed(2)},${lon.toFixed(2)}`;
    if (key !== fetchedFor) {
      fetchedFor = key;
      fetchForecast(lat, lon);
    }
  }
  renderWeather();
}

providers.onOutput(render);
render();
watchPlayers(zebar, MICO_BIN, m => {
  media = m;
  render();
});
// Refresh the forecast every 30 minutes.
setInterval(() => {
  const [lat, lon] = location();
  if (lat != null) fetchForecast(lat, lon);
}, 30 * 60 * 1000);
