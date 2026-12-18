const t = key => chrome.i18n.getMessage(key);
document.documentElement.lang = chrome.i18n.getUILanguage().replace('_', '-');
for (const el of document.querySelectorAll('[data-i18n]')) el.textContent = t(el.dataset.i18n);

const dot = document.getElementById('dot');
const statusLabel = document.getElementById('status');
const last = document.getElementById('last');
const aiTabs = document.getElementById('aiTabs');
const tabUnit = document.getElementById('tabUnit');
const error = document.getElementById('error');
const pauseBtn = document.getElementById('pauseBtn');
const reconnectBtn = document.getElementById('reconnectBtn');
const closeAiBtn = document.getElementById('closeAiBtn');
const tasks = document.getElementById('tasks');
const empty = document.getElementById('empty');
const taskGroups = document.getElementById('taskGroups');
let state;
let refreshTimer, groupTimer;
let revision = 0;
let updating = false, groupsChanged = false;
let pressedIds;

function unit(count) {
  return t(count === 1 ? 'oneTab' : 'manyTabs');
}

function showTasks(groups, count) {
  aiTabs.textContent = String(count);
  tabUnit.textContent = unit(count);
  tasks.hidden = !groups.length;
  empty.hidden = !tasks.hidden;
  closeAiBtn.disabled = tasks.hidden || !count;
  taskGroups.replaceChildren(...groups.map(group => {
    const row = document.createElement('li');
    row.className = 'task-row';
    const name = document.createElement('bdi');
    name.className = 'task-name';
    name.textContent = group.title;
    name.title = group.title;
    const total = document.createElement('span');
    total.className = 'task-count';
    total.textContent = `${group.count} ${unit(group.count)}`;
    row.append(name, total);
    return row;
  }));
}

// 只在弹窗打开且归属可能变化时重新枚举标签页，不依赖两次操作的名称不同。
function refreshGroups() {
  groupsChanged = true;
  if (updating || groupTimer) return;
  groupTimer = setTimeout(() => update(), 100);
}
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'session' && Object.keys(changes).some(key => key.startsWith('owned:'))) refreshGroups();
});
chrome.tabGroups.onUpdated.addListener(refreshGroups);
chrome.tabs.onUpdated.addListener((id, changes) => {
  if (state?.tabIds.includes(id) && ('pinned' in changes || 'groupId' in changes)) refreshGroups();
});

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
  clearTimeout(groupTimer);
  groupTimer = null;
  updating = true;
  groupsChanged = false;
  const current = ++revision;
  const response = await chrome.runtime.sendMessage(request).catch(() => ({ error: t('popupUnavailable') }));
  if (current !== revision) return;
  updating = false;
  if (groupsChanged) refreshGroups();
  error.textContent = response?.error || (response ? '' : t('popupUnavailable'));
  error.hidden = !error.textContent;
  if (!response?.tabIds) {
    dot.className = 'dot';
    statusLabel.textContent = t('disconnected');
    pauseBtn.disabled = true;
    showTasks([], 0);
    reconnectBtn.disabled = reconnectBtn.hidden = false;
    refreshTimer = setTimeout(update, 2000);
    return;
  }
  state = response;
  dot.className = state.paused ? 'dot paused' : state.connected ? 'dot on' : 'dot';
  statusLabel.textContent = t(state.paused ? 'paused' : state.connected ? 'connected' : state.connecting ? 'connecting' : 'disconnected');
  pauseBtn.textContent = t(state.paused ? 'resume' : 'pause');
  pauseBtn.disabled = false;
  reconnectBtn.hidden = state.connected;
  reconnectBtn.disabled = state.connected || state.connecting;
  last.textContent = state.lastAction === 'None' ? t('noAction') : t(`operation_${state.lastAction}`) || t('unknownAction');
  showTasks(state.groups || [], state.tabIds.length);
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
// 按下到松开之间可能又开了页面。只提交按下时已展示、现在仍归属本扩展的交集。
function snapshot() { pressedIds = new Set(state.tabIds); }
closeAiBtn.addEventListener('pointerdown', snapshot);
closeAiBtn.addEventListener('keydown', event => {
  if (!event.repeat && (event.key === ' ' || event.key === 'Enter')) snapshot();
});
closeAiBtn.addEventListener('click', () => {
  if (closeAiBtn.disabled) return;
  closeAiBtn.disabled = true;
  const tabIds = state.tabIds.filter(id => !pressedIds || pressedIds.has(id));
  pressedIds = null;
  update({ type: 'close_ai_tabs', tabIds });
});
update();
