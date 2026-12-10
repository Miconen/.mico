// Media sessions straight from Windows, polled through `mediakey players`.
// Zebar's own media provider reports song changes up to ~10 s late; Windows
// itself knows within a fraction of a second. Output has the media provider's
// shape (allSessions, currentSession), so callers render it the same way.
//
//   watchPlayers(zebar, binDir, media => ..., everyMs)

export function watchPlayers(zebar, binDir, onChange, everyMs = 1000) {
  let last = '';
  async function poll() {
    let raw = '[]';
    try {
      raw = (await zebar.shellExec(`${binDir}/mediakey.exe`, 'players')).stdout.trim() || '[]';
    } catch {}
    if (raw === last) return;
    last = raw;
    let list = [];
    try {
      list = JSON.parse(raw);
    } catch {}
    const allSessions = list.map(p => ({
      sessionId: p.id,
      title: p.title,
      artist: p.artist,
      isPlaying: p.state === 'playing',
    }));
    onChange({ allSessions, currentSession: allSessions.find(s => s.isPlaying) ?? allSessions[0] ?? null });
  }
  poll();
  return setInterval(poll, everyMs);
}
