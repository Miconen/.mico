// Long-running helpers feeding the widgets. Each is started once and prints a
// JSON line per update: launching a program every second instead flashes
// Windows' busy cursor every time.

// Runs `program args` and calls onLine with each non-empty stdout line;
// restarts it 2 s after it exits (e.g. `mico windows` replaced the exe).
export function streamLines(zebar, program, args, onLine) {
  let buf = '';
  async function start() {
    try {
      const p = await zebar.shellSpawn(program, args);
      p.onStdout(chunk => {
        buf += chunk;
        const lines = buf.split('\n');
        buf = lines.pop();
        for (const l of lines) if (l.trim()) onLine(l.trim());
      });
      p.onExit(() => setTimeout(start, 2000));
    } catch {
      setTimeout(start, 10000);
    }
  }
  start();
}

// Media sessions straight from Windows via `mediakey players --watch`.
// Zebar's own media provider reports song changes up to ~10 s late. Output
// has that provider's shape (allSessions, currentSession).
export function watchPlayers(zebar, binDir, onChange) {
  streamLines(zebar, `${binDir}/mediakey.exe`, 'players --watch', raw => {
    let list;
    try {
      list = JSON.parse(raw);
    } catch {
      return;
    }
    const allSessions = list.map(p => ({
      sessionId: p.id,
      title: p.title,
      artist: p.artist,
      site: p.site,
      isPlaying: p.state === 'playing',
    }));
    onChange({ allSessions, currentSession: allSessions.find(s => s.isPlaying) ?? allSessions[0] ?? null });
  });
}
