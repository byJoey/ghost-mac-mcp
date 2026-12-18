importScripts('page.js');

const t = (key, value) => chrome.i18n.getMessage(key, value);
const HOST = 'com.ghostmac.bridge';
const RETRY = 'ghostmac-reconnect';
// 首次启动时系统校验可能尚未结束。只给握手留时间，不延长网页写操作的超时。
const STARTUP_TIMEOUT_MS = 30000;
const MAX_REPLY_BYTES = 900 * 1024;
let port = null;
let connected = false;
let connectionError = '';
let paused = true;
let pauseGeneration = 0;
let pauseError = '';
let lastAction = 'None';
let badgeTimer;

// 恢复上一次急停状态前不接入宿主。存储故障时保留暂停状态。
const initialized = chrome.storage.local.get('paused').then(data => {
  paused = data.paused !== undefined && data.paused !== false;
}, () => {
  pauseError = t('loadPauseError');
});

function refreshBadge(active = false) {
  const text = paused ? t('badgeOff') : !connected ? '' : active ? 'AI' : t('badgeOn');
  chrome.action.setBadgeText({ text });
  chrome.action.setBadgeBackgroundColor({ color: paused ? '#6b7280' : active ? '#2563eb' : '#16a34a' });
}

class ExtensionError extends Error {
  constructor(key, value) {
    super(t(key, value));
  }
}

function messageOf(error, fallback = 'chromeError') {
  if (error instanceof ExtensionError) return error.message;
  const detail = String(error?.message || error || '').slice(0, 500);
  if (/native messaging host not found/i.test(detail)) return t('hostNotFound');
  if (/native messaging host is forbidden/i.test(detail)) return t('hostForbidden');
  if (/no tab with id/i.test(detail)) return t('tabMissing');
  if (/cannot access (?:contents|a chrome)|extensions gallery cannot be scripted/i.test(detail)) return t('tabRestricted');
  return detail ? `${t(fallback)} ${detail}` : t(fallback);
}

function retryLater(error) {
  connected = false;
  port = null;
  connectionError = messageOf(error, 'hostFailed');
  refreshBadge();
  chrome.alarms.create(RETRY, { delayInMinutes: 0.5 });
}

function connect() {
  if (port) return;
  let current;
  try {
    current = chrome.runtime.connectNative(HOST);
  } catch (error) {
    retryLater(error);
    return;
  }
  port = current;
  connectionError = '';
  const timeout = setTimeout(() => {
    if (current !== port || connected) return;
    retryLater(new ExtensionError('hostTimeout'));
    current.disconnect();
  }, STARTUP_TIMEOUT_MS);
  current.onDisconnect.addListener(() => {
    const error = chrome.runtime.lastError;
    clearTimeout(timeout);
    if (current === port) retryLater(error || new ExtensionError('hostDisconnected'));
  });
  const seen = new Set();
  current.onMessage.addListener(msg => {
    if (current !== port || !msg) return;
    if (msg.type === 'ready') {
      clearTimeout(timeout);
      connected = true;
      chrome.alarms.clear(RETRY);
      refreshBadge();
      return;
    }
    if (!connected || !msg.id || typeof msg.action !== 'string' || seen.has(msg.id)) return;
    seen.add(msg.id);
    if (seen.size > 512) seen.delete(seen.values().next().value);
    respond(current, msg);
  });
}

async function respond(current, { id, action, params = {} }) {
  const generation = pauseGeneration;
  // 任一 await 之后，原连接可能已失效。暂停再恢复也不能重新激活旧指令。
  function guard() {
    if (!connected || current !== port) throw new ExtensionError('disconnectedError');
    if (action !== 'list_tabs' && action !== 'read_page' && (paused || generation !== pauseGeneration)) {
      throw new ExtensionError('controlPaused');
    }
  }
  let reply;
  try {
    guard();
    lastAction = action;
    refreshBadge(true);
    clearTimeout(badgeTimer);
    badgeTimer = setTimeout(() => refreshBadge(), 2000);
    const result = await handleCommand(action, params, guard);
    reply = { id, result };
    if (new TextEncoder().encode(JSON.stringify(reply)).length > MAX_REPLY_BYTES) {
      throw new ExtensionError('resultTooLarge');
    }
  } catch (error) {
    reply = { id, error: messageOf(error) };
  }
  if (current !== port) return;
  try {
    current.postMessage(reply);
  } catch (error) {
    retryLater(error);
    current.disconnect();
  }
}

function validId(id) {
  return Number.isInteger(id) && id > 0 && id <= 2147483647;
}

function requireText(value, field) {
  if (typeof value !== 'string' || !value.trim()) throw new ExtensionError('emptyField', field);
  return value;
}

function checkURL(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    throw new ExtensionError('invalidURL');
  }
  if (!['http:', 'https:'].includes(url.protocol)) throw new ExtensionError('unsupportedURL');
}

const ownerKey = id => `owned:${id}`;

// 归属只在当前浏览器会话内有效。分组标题相同、由用户手动拖入的标签都不算。
async function ownedTabs() {
  const [records, tabs, groups] = await Promise.all([
    chrome.storage.session.get(null), chrome.tabs.query({}), chrome.tabGroups.query({})
  ]);
  const titles = new Map(groups.map(group => [group.id, group.title]));
  return tabs.filter(tab => {
    const record = records[ownerKey(tab.id)];
    return record && !tab.pinned && record.windowId === tab.windowId &&
      record.groupId === tab.groupId && record.title === titles.get(tab.groupId);
  }).map(tab => ({ id: tab.id, windowId: tab.windowId, groupId: tab.groupId, groupTitle: titles.get(tab.groupId) }));
}

async function groupNewTab(created, title, guard) {
  const owned = await ownedTabs();
  const tab = await chrome.tabs.get(created.id);
  if (tab.pinned || tab.groupId !== -1 || tab.windowId !== created.windowId) return false;
  const existing = owned.find(t => t.windowId === tab.windowId && t.groupTitle === title);
  const options = { tabIds: [tab.id] };
  if (existing) options.groupId = existing.groupId;
  guard();
  const groupId = await chrome.tabs.group(options);
  if (!existing) {
    guard();
    await chrome.tabGroups.update(groupId, { title, color: 'blue', collapsed: false });
  }
  await chrome.storage.session.set({ [ownerKey(tab.id)]: { groupId, windowId: tab.windowId, title } });
  return true;
}

async function closeOwnedTabs(shownIds) {
  if (!Array.isArray(shownIds)) throw new ExtensionError('refreshPopup');
  const shown = new Set(shownIds);
  const tabs = await ownedTabs();
  for (const entry of tabs) {
    if (!shown.has(entry.id)) continue;
    const tab = await chrome.tabs.get(entry.id).catch(() => null);
    if (!tab || tab.pinned || entry.windowId !== tab.windowId || entry.groupId !== tab.groupId) continue;
    await chrome.tabs.remove(tab.id);
  }
}

async function handleCommand(action, params, guard) {
  if (action === 'list_tabs') {
    const [tabs, groups] = await Promise.all([chrome.tabs.query({}), chrome.tabGroups.query({})]);
    const titles = new Map(groups.map(g => [g.id, g.title]));
    return {
      count: tabs.length,
      tabs: tabs.map(tab => ({ tab_id: tab.id, window_id: tab.windowId, title: tab.title || '',
        url: tab.url || '', active: Boolean(tab.active), group: titles.get(tab.groupId) || '' }))
    };
  }
  if (action === 'open_tab') {
    checkURL(requireText(params.url, 'URL'));
    const tab = await chrome.tabs.create({ url: params.url, active: params.active === true });
    const result = { tab_id: tab.id, window_id: tab.windowId, url: params.url, active: tab.active, group: '' };
    if (params.grouped !== false) {
      const title = typeof params.group_name === 'string' && params.group_name.trim() || 'AI';
      // 标签已创建，后续失败不能把它报成创建失败以免客户端重试。
      try {
        if (await groupNewTab(tab, title, guard)) result.group = title;
      } catch {
        result.warning = t('groupFailed');
      }
    }
    return result;
  }

  let id = params.tab_id;
  if (action === 'read_page' && id === undefined) {
    const active = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
    if (active.length !== 1) throw new ExtensionError('noActiveTab');
    id = active[0].id;
  }
  if (!validId(id)) throw new ExtensionError('invalidTabID');
  if (action === 'close_tab') {
    await chrome.tabs.remove(id);
    return { ok: true, tab_id: id };
  }

  const options = {};
  switch (action) {
    case 'read_page':
      options.max_chars = params.max_chars === undefined ? 4000 : params.max_chars;
      if (!Number.isInteger(options.max_chars) || options.max_chars < 1 || options.max_chars > 50000) {
        throw new ExtensionError('invalidMaxChars');
      }
      break;
    case 'click':
      if ((params.text === undefined) === (params.selector === undefined)) {
        throw new ExtensionError('clickTarget');
      }
      if (params.selector !== undefined) options.selector = requireText(params.selector, 'selector');
      else options.text = requireText(params.text, 'text');
      break;
    case 'fill':
      options.selector = requireText(params.selector, 'selector');
      if (typeof params.value !== 'string') throw new ExtensionError('invalidValue');
      options.value = params.value;
      break;
    case 'eval':
      requireText(params.expression, 'expression');
      break;
    default:
      throw new ExtensionError('unknownAction');
  }
  const tab = await chrome.tabs.get(id);
  checkURL(tab.url);
  if (tab.pendingUrl && tab.pendingUrl !== tab.url) throw new ExtensionError('navigating');
  guard();
  const script = action === 'eval'
    ? { world: 'MAIN', func: evaluateInPage, args: [params.expression, tab.url] }
    : { func: inspectOrEdit, args: [action, options, tab.url] };
  const [frame] = await chrome.scripting.executeScript({ target: { tabId: id }, ...script });
  if (!frame?.result) throw new ExtensionError('noResult');
  // 页面脚本不依赖扩展 API，错误代码回到这里才翻译；保留 JavaScript 的原始异常细节。
  if (frame.result.error === 'pageEvalError' && frame.result.detail) {
    const error = new ExtensionError('pageEvalError');
    error.message += ` ${String(frame.result.detail).slice(0, 500)}`;
    throw error;
  }
  if (frame.result.error) throw new ExtensionError(frame.result.error);
  return { tab_id: id, ...frame.result };
}

function forget(id) {
  chrome.storage.session.remove(ownerKey(id)).catch(() => {});
}
chrome.tabs.onRemoved.addListener(forget);
chrome.tabs.onDetached.addListener(forget);
chrome.tabs.onUpdated.addListener((id, changes) => {
  if (changes.pinned || changes.groupId !== undefined) {
    chrome.storage.session.get(ownerKey(id)).then(records => {
      const record = records[ownerKey(id)];
      if (record && (changes.pinned || changes.groupId !== record.groupId)) forget(id);
    }).catch(() => {});
  }
});

function connectionState() {
  return { connected, connecting: !!port && !connected, paused, lastAction, error: pauseError || connectionError };
}

async function popupState() {
  let tabIds = [], tabError = '';
  try {
    tabIds = (await ownedTabs()).map(t => t.id);
  } catch (error) {
    tabError = messageOf(error);
  }
  const state = connectionState();
  return { ...state, tabIds, error: state.error || tabError };
}

async function handlePopup(req) {
  await initialized;
  if (req.type === 'get_connection') return connectionState();
  if (req.type === 'set_paused' && typeof req.paused === 'boolean') {
    if (req.paused) {
      paused = true;
      pauseGeneration++;
      refreshBadge();
    }
    const generation = pauseGeneration;
    try {
      await chrome.storage.local.set({ paused: req.paused });
      if (generation !== pauseGeneration) return popupState();
      paused = req.paused;
      pauseError = '';
    } catch {
      paused = true;
      pauseError = t('savePauseError');
    }
    refreshBadge();
  } else if (req.type === 'close_ai_tabs') {
    await closeOwnedTabs(req.tabIds);
  } else if (req.type === 'reconnect') {
    connect();
  }
  return popupState();
}

chrome.runtime.onMessage.addListener((req, sender, sendResponse) => {
  if (sender.id !== chrome.runtime.id || sender.url !== chrome.runtime.getURL('popup.html')) return;
  handlePopup(req).then(sendResponse, error => sendResponse({ error: messageOf(error) }));
  return true;
});
// 重启浏览器也要唤醒服务，不依赖用户先打开扩展弹窗。
chrome.runtime.onStartup.addListener(() => initialized.then(connect));
chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === RETRY) initialized.then(connect);
});
initialized.then(() => { refreshBadge(); connect(); });
