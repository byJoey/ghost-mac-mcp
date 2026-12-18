const dot = document.getElementById('dot');
const statusLabel = document.getElementById('status');
const last = document.getElementById('last');
const aiTabs = document.getElementById('aiTabs');
const error = document.getElementById('error');
const pauseBtn = document.getElementById('pauseBtn');
const reconnectBtn = document.getElementById('reconnectBtn');
const closeAiBtn = document.getElementById('closeAiBtn');
let state;
let refreshTimer;
let revision = 0;

async function update(request = { type: 'get_state' }) {
  clearTimeout(refreshTimer);
  const current = ++revision;
  const response = await chrome.runtime.sendMessage(request).catch(err => ({ error: err.message }));
  if (current !== revision) return;
  error.textContent = response?.error || '';
  error.hidden = !error.textContent;
  if (!response?.tabIds) {
    closeAiBtn.disabled = true;
    reconnectBtn.disabled = false;
    return;
  }
  state = response;
  dot.className = state.paused ? 'dot paused' : state.connected ? 'dot on' : 'dot';
  statusLabel.textContent = state.paused ? 'Paused' : state.connected ? 'Connected' : state.connecting ? 'Connecting' : 'Disconnected';
  pauseBtn.textContent = state.paused ? 'Resume' : 'Pause';
  pauseBtn.disabled = false;
  reconnectBtn.disabled = state.connected || state.connecting;
  last.textContent = state.lastAction;
  aiTabs.textContent = String(state.tabIds.length);
  closeAiBtn.disabled = !state.tabIds.length;
  if (state.connecting) refreshTimer = setTimeout(update, 500);
}

pauseBtn.addEventListener('click', () => {
  pauseBtn.disabled = true;
  update({ type: 'set_paused', paused: !state.paused });
});
reconnectBtn.addEventListener('click', () => {
  reconnectBtn.disabled = true;
  update({ type: 'reconnect' });
});
closeAiBtn.addEventListener('click', () => {
  closeAiBtn.disabled = true;
  update({ type: 'close_ai_tabs', tabIds: state.tabIds });
});
update();
