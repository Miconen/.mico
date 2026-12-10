// Moon clock: time + date, nothing else. Refreshes every 10 s.
import * as zebar from './zebar.js';

const providers = zebar.createProviderGroup({
  time: { type: 'date', formatting: 'HH:mm', refreshInterval: 10000 },
  date: { type: 'date', formatting: 'EEEE d.M.', refreshInterval: 10000 },
});

function render() {
  const out = providers.outputMap;
  document.getElementById('time').textContent = out.time?.formatted ?? '';
  document.getElementById('date').textContent = out.date?.formatted ?? '';
}

providers.onOutput(render);
render();
