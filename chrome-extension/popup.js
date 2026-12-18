const t = key => chrome.i18n.getMessage(key);
document.documentElement.lang = chrome.i18n.getUILanguage().replace('_', '-');
for (const el of document.querySelectorAll('[data-i18n]')) el.textContent = t(el.dataset.i18n);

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

// 弹窗开着时，后台掉线、重连也要刷新。只读连接状态，不反复枚举用户标签页。
async function refreshConnection() {
  const current = revision;
  const status = await chrome.runtime.sendMessage({ type: 'get_connection' }).catch(() => null);
  if (current !== revision) return;
  if (!status || ['connected', 'connecting', 'paused', 'lastAction', 'error'].some(key => state[key] !== status[key])) {
    return update();
  }
  refreshTimer = setTimeout(refreshConnection, state.connecting ? 500 : 2000);
}

async function update(request = { type: 'get_state' }) {
  clearTimeout(refreshTimer);
  const current = ++revision;
  const response = await chrome.runtime.sendMessage(request).catch(() => ({ error: t('popupUnavailable') }));
  if (current !== revision) return;
  error.textContent = response?.error || (response ? '' : t('popupUnavailable'));
  error.hidden = !error.textContent;
  if (!response?.tabIds) {
    dot.className = 'dot';
    statusLabel.textContent = t('disconnected');
    pauseBtn.disabled = true;
    closeAiBtn.disabled = true;
    reconnectBtn.disabled = false;
    refreshTimer = setTimeout(update, 2000);
    return;
  }
  state = response;
  dot.className = state.paused ? 'dot paused' : state.connected ? 'dot on' : 'dot';
  statusLabel.textContent = t(state.paused ? 'paused' : state.connected ? 'connected' : state.connecting ? 'connecting' : 'disconnected');
  pauseBtn.textContent = t(state.paused ? 'resume' : 'pause');
  pauseBtn.disabled = false;
  reconnectBtn.disabled = state.connected || state.connecting;
  last.textContent = state.lastAction === 'None' ? t('noAction') : t(`operation_${state.lastAction}`) || t('unknownAction');
  aiTabs.textContent = String(state.tabIds.length);
  closeAiBtn.disabled = !state.tabIds.length;
  refreshTimer = setTimeout(refreshConnection, state.connecting ? 500 : 2000);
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
