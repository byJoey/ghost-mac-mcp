const test = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const path = require('node:path');
const { readFileSync } = require('node:fs');
const { File } = require('node:buffer');
const source = file => readFileSync(path.join(__dirname, '../../chrome-extension', file), 'utf8');
const tick = () => new Promise(resolve => setImmediate(resolve));
const url = 'https://example.test/';

function event() {
  const listeners = [];
  return {
    addListener: listener => listeners.push(listener),
    removeListener(listener) {
      const index = listeners.indexOf(listener);
      if (index !== -1) listeners.splice(index, 1);
    },
    emit: (...args) => [...listeners].forEach(listener => listener(...args))
  };
}

function i18n(locale) {
  const strings = JSON.parse(source(`_locales/${locale}/messages.json`));
  return {
    getUILanguage: () => locale.replace('_', '-'),
    getMessage(key, value) {
      const item = strings[key];
      assert.ok(item, `Missing ${locale}: ${key}`);
      if (!item.placeholders) return item.message;
      assert.equal(item.placeholders.field.content, '$1');
      assert.equal(typeof value, 'string');
      return item.message.replace('$FIELD$', value);
    }
  };
}

function popupDocument() {
  const nodes = {};
  function createElement(tag) {
    return {
      tag, children: [],
      addEventListener(type, handler) { this[type] = handler; },
      append(...children) { this.children.push(...children); },
      replaceChildren(...children) { this.children = children; }
    };
  }
  const document = {
    documentElement: {}, createElement, querySelectorAll: () => [],
    getElementById(id) { return nodes[id] ??= createElement('div'); }
  };
  return { document, nodes };
}

function fixture(loadSettings = async () => ({}), locale = 'en') {
  const ports = [], alarms = [], timers = new Map(), records = {}, scripts = [];
  const tabs = [
    { id: 1, groupId: 9, windowId: 4, active: false, url },
    { id: 2, groupId: -1, windowId: 4, active: true, url }
  ];
  const groups = [{ id: 9, title: 'example.test', windowId: 4 }];
  let nextTab = 3, nextGroup = 10, seq = 0;
  const get = id => tabs.find(tab => tab.id === id);
  const chrome = {
    i18n: i18n(locale),
    action: { setBadgeText() {}, setBadgeBackgroundColor() {} },
    alarms: {
      create: (name, when) => alarms.push({ name, ...when }),
      clear() {}, onAlarm: event()
    },
    runtime: {
      id: 'test', getURL: file => `chrome-extension://test/${file}`, onMessage: event(), onStartup: event(),
      connectNative(name) {
        assert.equal(name, 'com.ghostmac.bridge');
        const port = {
          messages: [], onMessage: event(), onDisconnect: event(),
          postMessage(msg) { this.messages.push(structuredClone(msg)); },
          disconnect() { this.onDisconnect.emit(); }
        };
        ports.push(port);
        return port;
      }
    },
    storage: {
      onChanged: event(),
      local: { get: loadSettings, set: async () => {} },
      session: {
        get: async key => key ? { [key]: records[key] } : structuredClone(records),
        set: async items => Object.assign(records, items),
        remove: async key => { delete records[key]; }
      }
    },
    tabs: {
      query: async filter => structuredClone(tabs.filter(tab => !filter.active || tab.active)),
      get: async id => {
        if (!get(id)) throw new Error('Tab not found.');
        return structuredClone(get(id));
      },
      create: async options => {
        const tab = { id: nextTab++, groupId: -1, windowId: 4, ...options };
        tabs.push(tab);
        return structuredClone(tab);
      },
      group: async ({ tabIds, groupId }) => {
        if (groupId === undefined) {
          groupId = nextGroup++;
          groups.push({ id: groupId, windowId: 4 });
        }
        for (const id of tabIds) get(id).groupId = groupId;
        return groupId;
      },
      remove: async id => {
        assert.ok(get(id));
        tabs.splice(tabs.findIndex(t => t.id === id), 1);
        chrome.tabs.onRemoved.emit(id);
      },
      onRemoved: event(), onUpdated: event(), onDetached: event()
    },
    tabGroups: {
      onUpdated: event(),
      get: async id => structuredClone(groups.find(g => g.id === id)),
      query: async () => structuredClone(groups),
      update: async (id, changes) => Object.assign(groups.find(g => g.id === id), changes)
    },
    scripting: {
      async executeScript({ target, args, func, world }) {
        scripts.push({ target, args, world });
        // 与 Service Worker 隔离，防止意外引用扩展作用域。
        const inject = vm.runInContext(`(${func.toString()})`, page);
        if (target.documentIds && !target.documentIds.includes('doc')) throw Error('No document with id');
        return [{ frameId: 0, documentId: 'doc', result: await inject(...args) }];
      }
    }
  };
  const page = vm.createContext({
    location: new URL(url), Event,
    document: { body: { innerText: 'alphabet' }, title: 'test', querySelectorAll: () => [] }
  });
  const ctx = vm.createContext({
    chrome, URL, TextEncoder,
    setTimeout(fn, delay) { timers.set(fn, delay); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
    importScripts: file => vm.runInContext(source(file), ctx)
  });
  vm.runInContext(source('background.js'), ctx);
  async function ready() {
    await tick();
    ports.at(-1).onMessage.emit({ type: 'ready' });
  }
  async function call(action, params = {}) {
    const id = String(++seq), port = ports.at(-1);
    port.onMessage.emit({ action, params, id });
    await tick();
    const reply = port.messages.find(m => m.id === id);
    assert.ok(reply, `Missing response for ${action}`);
    return reply;
  }
  function popup(type = 'get_state', data = {}) {
    return new Promise(resolve => {
      const sender = { id: chrome.runtime.id, url: chrome.runtime.getURL('popup.html') };
      chrome.runtime.onMessage.emit({ type, ...data }, sender, state => resolve(structuredClone(state)));
    });
  }
  return { chrome, ports, timers, alarms, tabs, groups, get, scripts, records, page, ready, call, popup };
}

test('安装权限只包含 HTTP/HTTPS 页面和 Native Messaging', () => {
  const manifest = JSON.parse(source('manifest.json'));
  assert.ok(manifest.permissions.includes('nativeMessaging'));
  assert.ok(!manifest.permissions.includes('debugger'));
  assert.deepEqual(manifest.host_permissions, ['http://*/*', 'https://*/*']);
});

test('握手前不执行命令，掉线重连不并发，不接收旧端口消息', async () => {
  const { chrome, ports, alarms, tabs, popup } = fixture();
  await tick();
  const first = ports[0];
  const request = { id: 'once', action: 'open_tab', params: { url } };
  first.onMessage.emit(request);
  assert.equal((await popup()).connected, false);
  assert.equal(tabs.length, 2);
  first.onMessage.emit({ type: 'ready' });
  assert.equal((await popup()).connected, true);
  first.onMessage.emit(request);
  first.onMessage.emit(request);
  await tick();
  assert.equal(tabs.length, 3);
  chrome.runtime.lastError = { message: 'Native host unavailable' };
  first.disconnect();
  delete chrome.runtime.lastError;
  assert.match((await popup()).error, /unavailable/);
  assert.equal(alarms[0].delayInMinutes, 0.5);
  chrome.alarms.onAlarm.emit(alarms[0]);
  await Promise.all([popup('reconnect'), popup('reconnect')]);
  assert.equal(ports.length, 2);
  first.onMessage.emit({ type: 'ready' });
  assert.equal((await popup()).connected, false);
  ports[1].onMessage.emit({ type: 'ready' });
  first.onMessage.emit({ ...request, id: 'stale' });
  assert.equal((await popup()).connected, true);
  assert.equal(tabs.length, 3);
});

test('宿主启动超时后丢弃迟到的 ready', async () => {
  const { ports, timers, popup } = fixture();
  await tick();
  const [expire] = [...timers].find(([, delay]) => delay === 30000);
  expire();
  ports[0].onMessage.emit({ type: 'ready' });
  assert.match((await popup()).error, /30 seconds/);
  assert.equal((await popup()).connected, false);
});

test('急停恢复前不连接，读取状态失败也按暂停处理', async () => {
  let restore;
  const f = fixture(() => new Promise(resolve => { restore = resolve; }));
  await tick();
  assert.equal(f.ports.length, 0);
  restore({ paused: true });
  await f.ready();
  assert.match((await f.call('open_tab', { url })).error, /paused/);
  assert.equal((await f.call('list_tabs')).result.count, 2);
  const offline = fixture(async () => { throw new Error('Storage offline'); });
  await offline.ready();
  assert.equal((await offline.popup()).paused, true);
  assert.match((await offline.call('close_tab', { tab_id: 1 })).error, /paused/);
});

test('查找标签期间按下急停，即使立即恢复也不执行旧操作', async () => {
  const { ready, call, popup, scripts, chrome, get } = fixture();
  await ready();
  chrome.tabs.get = async id => {
    await popup('set_paused', { paused: true });
    await popup('set_paused', { paused: false });
    return get(id);
  };
  assert.match((await call('click', { tab_id: 2, text: 'send' })).error, /paused/);
  assert.equal(scripts.length, 0);
});

test('不复用同名用户分组，清理仅限弹窗列出的、仍在原组的自建标签', async () => {
  const { ready, call, get, popup, groups, chrome } = fixture();
  await ready();
  const open = async options => (await call('open_tab', { url, ...options })).result.tab_id;
  const first = await open(), moved = await open(), pinned = await open(), renamed = await open({ group_name: 'Research' });
  const ungrouped = await open({ grouped: false });
  assert.notEqual(get(first).groupId, get(1).groupId);
  assert.equal(get(first).groupId, get(moved).groupId);
  assert.equal(get(ungrouped).groupId, -1);
  get(2).groupId = get(first).groupId;
  const { tabIds } = await popup();
  assert.deepEqual(tabIds, [first, moved, pinned, renamed]);
  const later = await open();
  get(moved).groupId = -1;
  chrome.tabs.onUpdated.emit(moved, { groupId: -1 });
  get(pinned).pinned = true;
  groups.find(g => g.id === get(renamed).groupId).title = 'Personal';
  await popup('close_ai_tabs', { tabIds: [1, 2, ...tabIds] });
  assert.equal(get(first), undefined);
  for (const id of [1, 2, moved, pinned, renamed, ungrouped, later]) assert.ok(get(id));
  assert.deepEqual((await popup()).tabIds, [later]);
});

test('操作必须给整数 tab_id，只读允许省略但没有活动页时不回退到第一张', async () => {
  const { ready, call, get, scripts, page } = fixture();
  await ready();
  for (const tab_id of [undefined, null, false, '2', 0, 1.5, -1, 2 ** 31]) {
    for (const action of ['click', 'fill', 'close_tab', 'eval']) {
      assert.match((await call(action, { tab_id })).error, /tab_id/);
    }
  }
  for (const max_chars of [0, -1, 1.5, '4', 50001]) {
    assert.match((await call('read_page', { max_chars })).error, /max_chars/);
  }
  assert.equal(scripts.length, 0);
  assert.equal((await call('read_page', { max_chars: 1 })).result.text, 'a');
  assert.equal((await call('read_page', { max_chars: 50000 })).result.tab_id, 2);
  page.document.body.innerText = '\u{20000}abc';
  assert.equal((await call('read_page', { max_chars: 1 })).result.text, '\u{20000}');
  get(2).active = false;
  assert.match((await call('read_page')).error, /active tab/);
});

test('拒绝非网页地址、导航中的目标及注入前刚跳转的页面', async () => {
  const { ready, call, get, scripts, page } = fixture();
  await ready();
  for (const value of ['file:///tmp/local', 'data:,text', 'chrome://settings/', 'about:blank']) {
    get(2).url = value;
    assert.ok((await call('open_tab', { url: value })).error);
    assert.ok((await call('read_page', { tab_id: 2 })).error);
    assert.ok((await call('eval', { tab_id: 2, expression: '1' })).error);
  }
  get(2).url = url;
  get(2).pendingUrl = url + 'next';
  assert.match((await call('read_page')).error, /navigating/);
  assert.equal(scripts.length, 0);
  delete get(2).pendingUrl;
  page.location = new URL(url + 'next');
  assert.match((await call('eval', { tab_id: 2, expression: '1' })).error, /navigated/);
});

test('点击拒绝空串、含糊文本、重复选择器、隐藏或禁用按钮，用户标签保持未分组', async () => {
  const { ready, call, page, get } = fixture();
  await ready();
  let clicks = 0;
  const button = {
    getBoundingClientRect: () => ({ width: 12, height: 12 }), checkVisibility: () => true,
    matches: () => false, closest: () => null, click: () => clicks++,
    localName: 'button', innerText: 'Send'
  };
  const click = options => call('click', { tab_id: 2, ...options });
  page.document.querySelectorAll = () => [button];
  for (const params of [{}, { text: '  ' }, { selector: '#x', text: 'Send' }, { text: 'Sen' }]) {
    assert.ok((await click(params)).error);
  }
  page.document.querySelectorAll = () => [button, button];
  assert.match((await click({ text: 'send' })).error, /Multiple/);
  assert.match((await click({ selector: 'button' })).error, /Multiple/);
  page.document.querySelectorAll = () => [{ ...button, checkVisibility: () => false }];
  assert.match((await click({ selector: '#send' })).error, /hidden/);
  page.document.querySelectorAll = () => [{ ...button, matches: () => true }];
  assert.match((await click({ selector: '#send' })).error, /disabled/);
  page.document.querySelectorAll = () => [button];
  assert.equal((await click({ text: ' SeNd ' })).result.ok, true);
  assert.equal(clicks, 1);
  assert.equal(get(2).groupId, -1);
});

test('只给可写输入框赋值，派发 input 和 change，响应不带输入内容', async () => {
  const { ready, call, page, get } = fixture();
  await ready();
  const events = [];
  class Input {
    localName = 'input'; type = 'text'; readOnly = true;
    getBoundingClientRect() { return { width: 120, height: 20 }; }
    checkVisibility() { return true; }
    matches(selector) { return selector === 'input,textarea'; }
    closest() { return null; }
    cloneNode() { return new Input(); }
    set value(v) { this.text = v; }
    get value() { return this.text; }
    dispatchEvent(evt) { events.push(evt.type); }
  }
  const field = new Input();
  page.HTMLInputElement = Input;
  page.document.querySelectorAll = () => [field];
  const fill = () => call('fill', { tab_id: 2, selector: '#name', value: 'sample' });
  assert.match((await fill()).error, /editable/);
  field.readOnly = false;
  const { result } = await fill();
  assert.equal(result.length, 6);
  assert.ok(!JSON.stringify(result).includes('sample'));
  assert.equal(field.value, 'sample');
  assert.deepEqual(events, ['input', 'change']);
  assert.equal(get(2).groupId, -1);
});

test('eval 运行抛错只执行一次，保留表达式与函数体语法，过大返回明确错误', async () => {
  const { ready, call, page, scripts, get } = fixture();
  await ready();
  const run = expression => call('eval', { tab_id: 2, expression });
  page.count = 0;
  assert.match((await run('(() => { count++; throw new SyntaxError("failed"); })()')).error, /failed/);
  assert.equal(page.count, 1);
  assert.equal((await run('1 + 2')).result.value, 3);
  assert.equal((await run('return 4;')).result.value, 4);
  assert.equal((await run('Promise.resolve(5)')).result.value, 5);
  assert.match((await run('Promise.reject(new Error("failed"))')).error, /failed/);
  assert.match((await run('"x".repeat(930000)')).error, /too large/);
  assert.ok(scripts.every(script => script.world === 'MAIN'));
  assert.equal(get(2).groupId, -1);
});

test('扩展名称、描述、工具栏标题及三份文案键完全一致', () => {
  const manifest = JSON.parse(source('manifest.json'));
  assert.equal(manifest.default_locale, 'en');
  assert.equal(manifest.action.default_title, manifest.name);
  const keys = Object.keys(JSON.parse(source('_locales/en/messages.json'))).sort();
  for (const locale of ['en', 'zh_CN', 'zh_TW']) {
    const strings = JSON.parse(source(`_locales/${locale}/messages.json`));
    assert.deepEqual(Object.keys(strings).sort(), keys);
    for (const field of [manifest.name, manifest.description, manifest.action.default_title]) {
      const [, key] = /^__MSG_(\w+)__$/.exec(field);
      const text = strings[key].message;
      if (locale === 'en') assert.match(text, /GhostMac/);
      else assert.match(text, /[\u4e00-\u9fff]/);
    }
    for (const action of ['list_tabs', 'open_tab', 'close_tab', 'read_page', 'click', 'fill', 'upload', 'eval']) {
      assert.ok(strings[`operation_${action}`].message);
      assert.ok(strings[`badge_${action}`].message);
    }
    for (const [, key] of source('popup.html').matchAll(/data-i18n="(\w+)"/g)) assert.ok(strings[key]);
    for (const [, key] of source('page.js').matchAll(/error: '(\w+)'/g)) assert.ok(strings[key]);
    for (const [, key] of source('upload.js').matchAll(/'((?:upload|page)[A-Z]\w+)'/g)) assert.ok(strings[key], key);
  }
});

for (const [locale, connected, read, paused, resume] of [
  ['en', 'Connected', 'Read page', 'Paused', 'Resume'],
  ['zh_CN', '已连接', '读取页面', '已暂停', '恢复操控'],
  ['zh_TW', '已連線', '讀取網頁', '已暫停', '恢復操控']
]) {
  test(`${locale} 弹窗状态、动作和恢复按钮跟随 Chrome 语言`, async () => {
    const { chrome, ready, call, popup } = fixture(undefined, locale);
    await ready();
    await call('read_page');
    const { document, nodes } = popupDocument();
    chrome.runtime.sendMessage = request => popup(request.type, request);
    vm.runInNewContext(source('popup.js'), { document, chrome, clearTimeout, setTimeout: () => 0 });
    await tick();
    assert.equal(document.documentElement.lang, locale.replace('_', '-'));
    assert.equal(nodes.status.textContent, connected);
    assert.equal(nodes.last.textContent, read);
    assert.equal((await popup()).lastAction, 'read_page');
    nodes.pauseBtn.click();
    await tick();
    assert.equal(nodes.status.textContent, paused);
    assert.equal(nodes.pauseBtn.textContent, resume);
    assert.equal(nodes.closeAiBtn.disabled, true);
  });
}

test('简繁两种语言都能翻译宿主错误、参数错误和页面错误，不翻译原始异常', async () => {
  for (const locale of ['zh_CN', 'zh_TW']) {
    const { chrome, ports, ready, call, popup } = fixture(undefined, locale);
    await ready();
    const empty = await call('click', { tab_id: 2, text: '   ' });
    assert.match(empty.error, /text 不(能|可)/);
    const missing = await call('click', { tab_id: 2, text: 'Send' });
    assert.match(missing.error, /找不到/);
    const failure = await call('eval', { tab_id: 2, expression: 'throw Error("specific failure")' });
    assert.match(failure.error, /JavaScript .*specific failure/);
    chrome.runtime.lastError = { message: 'Specified native messaging host not found.' };
    ports[0].disconnect();
    assert.match((await popup()).error, /找不到 GhostMac .*--install-chrome-host/);
  }
});

test('Chrome 启动与闹钟同时触发时只连一次，12 秒后仍能完成握手', async () => {
  const { chrome, ports, timers, popup } = fixture();
  chrome.runtime.onStartup.emit();
  chrome.alarms.onAlarm.emit({ name: 'ghostmac-reconnect' });
  await tick();
  assert.equal(ports.length, 1);
  for (const [fire, delay] of timers) if (delay <= 12000) fire();
  const waiting = await popup('get_connection');
  assert.equal(waiting.connecting, true);
  assert.equal(waiting.tabIds, undefined);
  ports[0].onMessage.emit({ type: 'ready' });
  assert.equal((await popup('get_connection')).connected, true);
  assert.equal(timers.size, 0);
});

test('开着的弹窗能识别断连和自动恢复，刷新时不会重放关页指令', async () => {
  const { chrome, ports, ready, popup, alarms, tabs } = fixture(undefined, 'zh_CN');
  const { document, nodes } = popupDocument();
  const requests = [];
  let refresh;
  chrome.runtime.sendMessage = request => { requests.push(request.type); return popup(request.type, request); };
  await ready();
  vm.runInNewContext(source('popup.js'), { document, chrome, clearTimeout() {}, setTimeout(fn) { refresh = fn; } });
  await tick();
  assert.equal(nodes.status.textContent, '已连接');
  assert.equal(nodes.reconnectBtn.disabled, true);
  await refresh();
  assert.deepEqual(requests, ['get_state', 'get_connection']);
  ports[0].disconnect();
  await refresh();
  assert.equal(nodes.status.textContent, '未连接');
  assert.equal(nodes.reconnectBtn.disabled, false);
  chrome.alarms.onAlarm.emit(alarms[0]);
  await tick();
  await refresh();
  assert.equal(nodes.status.textContent, '连接中');
  ports[1].onMessage.emit({ type: 'ready' });
  await refresh();
  assert.equal(nodes.status.textContent, '已连接');
  assert.equal(nodes.error.hidden, true);
  assert.equal(nodes.reconnectBtn.disabled, true);
  assert.ok(requests.every(type => ['get_connection', 'get_state'].includes(type)));
  assert.equal(tabs.length, 2);
});

test('任务名跨站复用，重名任务和同名用户分组互不混用', async () => {
  const { ready, call, groups, get, tabs } = fixture();
  await ready();
  groups[0].title = '对比东京机票';
  async function open(site, session, title = '对比东京机票') {
    const { result } = await call('open_tab', { url: site, group_name: title, session_id: session });
    assert.equal(result.group, title);
    return get(result.tab_id).groupId;
  }
  const first = await open(url, 'one');
  assert.notEqual(first, 9);
  assert.equal(await open('https://second.test/prices', 'one'), first);
  assert.notEqual(await open(url, 'two'), first);
  assert.notEqual(await open(url, 'one', '查行李额度'), first);
  tabs[1].groupId = first;
  assert.notEqual(await open(url, 'one'), first);
  assert.equal(tabs[1].groupId, first);
});

test('省略任务名只显示站点，不含账号、端口、查询词和路径，旧占位符也不会显示', async () => {
  const { ready, call, get } = fixture();
  await ready();
  const first = (await call('open_tab', { url: 'https://www.example.test:443/invoice?demo=test#note' })).result;
  assert.equal(first.group, 'example.test');
  const next = (await call('open_tab', { url, group_name: ' AI ' })).result;
  assert.equal(next.group, 'example.test');
  assert.equal(get(first.tab_id).groupId, get(next.tab_id).groupId);
  const other = (await call('open_tab', { url: 'https://shop.example.test/detail' })).result;
  assert.equal(other.group, 'shop.example.test');
  assert.notEqual(get(other.tab_id).groupId, get(next.tab_id).groupId);
  const named = (await call('open_tab', { url, group_name: 'example.test' })).result;
  assert.notEqual(get(named.tab_id).groupId, get(first.tab_id).groupId);
  const ungrouped = (await call('open_tab', { url, grouped: false, group_name: '不分组' })).result;
  assert.equal(ungrouped.group, '');
  assert.equal(get(ungrouped.tab_id).groupId, -1);
});

test('用户改名再改回或共享分组后，不再复用或批量关闭', async () => {
  const { ready, call, chrome, groups, get, popup } = fixture();
  await ready();
  const open = async () => (await call('open_tab', { url, group_name: '查资料', session_id: 'test' })).result.tab_id;
  const a = await open();
  const old = groups.find(g => g.id === get(a).groupId);
  chrome.tabGroups.onUpdated.emit({ ...old, title: '我的资料' });
  await tick();
  chrome.tabGroups.onUpdated.emit({ ...old });
  await tick();
  const b = await open();
  assert.notEqual(get(a).groupId, get(b).groupId);
  const shared = groups.find(g => g.id === get(b).groupId);
  shared.shared = true;
  chrome.tabGroups.onUpdated.emit({ ...shared });
  await tick();
  await popup('close_ai_tabs', { tabIds: [a, b] });
  assert.ok(get(a)); assert.ok(get(b));
  assert.deepEqual((await popup()).tabIds, []);
});

test('弹窗分组按真实 ID 汇总，用户混入的标签、未分组页和网址不进展示数据', async () => {
  const { ready, call, popup, get } = fixture();
  await ready();
  const open = async (session_id, grouped = true) => (await call('open_tab', {
    url: `${url}?private`, session_id, group_name: '对比机票', grouped
  })).result.tab_id;
  const a = await open('first'), b = await open('first'), c = await open('second');
  await open('third', false);
  get(2).groupId = get(a).groupId;
  const state = await popup();
  assert.deepEqual(state.tabIds, [a, b, c]);
  assert.deepEqual(state.groups, [
    { groupId: get(a).groupId, title: '对比机票', count: 2 },
    { groupId: get(c).groupId, title: '对比机票', count: 1 }
  ]);
  assert.equal((await popup('get_connection')).groups, undefined);
});

test('弹窗按纯文本显示任务名，连续开页、改名实时更新，按下时未显示的页面不参与关闭', async () => {
  const { ready, call, chrome, get, popup, groups } = fixture(undefined, 'zh_CN');
  const { document, nodes } = popupDocument();
  const timers = new Map(), closes = [];
  const title = '<b>查天气</b>';
  const refresh = async () => {
    const [callback] = [...timers].find(([, ms]) => ms === 100);
    timers.delete(callback);
    await callback();
  };
  const open = async session_id => {
    const id = (await call('open_tab', { url, session_id, group_name: title })).result.tab_id;
    chrome.storage.onChanged.emit({ [`owned:${id}`]: {} }, 'session');
    return id;
  };
  chrome.runtime.sendMessage = request => {
    if (request.type === 'close_ai_tabs') closes.push(structuredClone(request.tabIds));
    return popup(request.type, request);
  };
  await ready();
  vm.runInNewContext(source('popup.js'), {
    document, chrome,
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); }
  });
  await tick();
  assert.equal(nodes.tasks.hidden, true);
  assert.equal(nodes.empty.hidden, false);
  const first = await open('one');
  await refresh();
  assert.equal(nodes.tasks.hidden, false);
  assert.equal(nodes.aiTabs.textContent, '1');
  const firstLabel = nodes.taskGroups.children[0].children[0];
  assert.equal(firstLabel.textContent, title);
  assert.equal(firstLabel.innerHTML, undefined);
  assert.equal(firstLabel.title, title);
  const second = await open('one');
  const userTab = await open('two');
  await refresh();
  assert.equal(nodes.aiTabs.textContent, '3');
  assert.deepEqual(nodes.taskGroups.children.map(row => row.children[1].textContent), ['2 页', '1 页']);
  const renamed = groups.find(group => group.id === get(userTab).groupId);
  renamed.title = '个人收藏';
  chrome.tabGroups.onUpdated.emit(renamed);
  await tick();
  await refresh();
  assert.equal(nodes.taskGroups.children.length, 1);
  assert.equal(nodes.aiTabs.textContent, '2');
  nodes.closeAiBtn.pointerdown();
  const later = await open('one');
  await refresh();
  assert.equal(nodes.aiTabs.textContent, '3');
  assert.equal(closes.length, 0);
  nodes.closeAiBtn.click();
  await tick();
  assert.deepEqual(closes, [[first, second]]);
  assert.ok(get(userTab));
  assert.ok(get(later));
  assert.equal(nodes.aiTabs.textContent, '1');
});

async function uploadFixture() {
  const f = fixture();
  const { chrome, page, call } = f;
  const events = [], messages = [], listener = event();
  class Input {
    id = 'upload'; type = 'file'; localName = 'input'; multiple = true; files = [];
    webkitdirectory = false; accept = '.txt'; disabled = false;
    getBoundingClientRect() { return { width: 0, height: 0 }; }
    getAttribute() { return ''; }
    matches(s) { return s === ':disabled' && this.disabled; }
    closest() { return null; }
    dispatchEvent(e) { events.push([e.type, e.bubbles]); }
  }
  const input = new Input();
  class Transfer {
    files = []; items = { add: file => this.files.push(file) };
  }
  Object.assign(page, {
    HTMLInputElement: Input, DataTransfer: Transfer, Blob, File, atob, CSS: { escape: id => id },
    chrome: { runtime: { id: chrome.runtime.id, onMessage: listener } },
    setTimeout: fn => fn, clearTimeout() {}
  });
  page.window = page.top = page;
  page.document.querySelectorAll = () => [input];
  chrome.tabs.sendMessage = async (tab, message, target) => {
    assert.equal(tab, 1);
    assert.equal(target.documentId, 'doc');
    messages.push(message.phase);
    let reply;
    listener.emit(message, { id: chrome.runtime.id }, result => { reply = result; });
    return reply;
  };
  await f.ready();
  const file = { name: '试试.txt', size: 3, type: 'text/plain', lastModified: 123456 };
  const upload = (phase, params = {}) => call('upload', { upload_id: 'one', phase, ...params });
  const begin = (more = {}) => upload('begin', { tab_id: 1, document_id: 'doc', selector: '#upload', files: [file], ...more });
  const chunk = (more = {}) => upload('chunk', { index: 0, offset: 0, data: 'YQBi', ...more });
  return { ...f, begin, chunk, file, events, input, messages, upload, Input, listener };
}

test('读取隐藏文件框，指定文档分块上传，提交之前页面看不到选中的文件', async () => {
  const { call, begin, chunk, upload, input, file, events, scripts, get, popup } = await uploadFixture();
  const { result: read } = await call('read_page', { tab_id: 1 });
  assert.equal(read.document_id, 'doc');
  assert.deepEqual(read.interactive, []);
  assert.deepEqual(read.file_inputs, [{ selector: '#upload', text: '', hidden: true, disabled: false,
    directory: false, accept: '.txt', multiple: true }]);
  const empty = { ...file, name: '空.txt', size: 0 };
  assert.ok((await begin({ files: [file, empty] })).result.ok);
  assert.equal(scripts.at(-1).world, 'ISOLATED');
  assert.deepEqual([...scripts.at(-1).target.documentIds], ['doc']);
  assert.ok((await chunk({ data: 'YQ==' })).result.ok);
  assert.ok((await chunk({ offset: 1, data: 'AGI=' })).result.ok);
  assert.deepEqual(input.files, []);
  assert.deepEqual(events, []);
  const result = (await upload('commit')).result;
  assert.deepEqual(result.files, [{ name: file.name, size: 3, type: 'text/plain' }, { name: empty.name, size: 0, type: 'text/plain' }]);
  assert.equal(await input.files[0].text(), 'a\0b');
  assert.equal(input.files[0].lastModified, file.lastModified);
  assert.equal(get(1).active, false);
  assert.equal(get(2).active, true);
  assert.equal((await popup()).lastAction, 'upload');
  assert.ok((await upload('commit')).error);
  assert.deepEqual(events, [['input', true], ['change', true]]);
});

test('拒绝旧文档、非文件框、目录、禁用、重复目标及单选框接收多文件', async () => {
  const { begin, input, file, page, events, messages } = await uploadFixture();
  assert.ok((await begin({ document_id: 'previous' })).error);
  assert.ok((await begin({ tab_id: 0 })).error);
  assert.ok((await begin({ files: [{ ...file, name: '/private/secret' }] })).error);
  input.type = 'text';
  assert.ok((await begin()).error);
  input.type = 'file'; input.webkitdirectory = true;
  assert.ok((await begin()).error);
  input.webkitdirectory = false; input.disabled = true;
  assert.match((await begin()).error, /disabled/);
  input.disabled = false; input.multiple = false;
  assert.match((await begin({ files: [file, file] })).error, /one file/);
  page.document.querySelectorAll = () => [input, input];
  assert.match((await begin()).error, /Multiple/);
  assert.deepEqual(messages, []);
  assert.deepEqual(events, []);
});

test('拒绝丢块、越界、重复块、非 Base64、乱序和冒充提交的页面消息', async () => {
  for (const bad of [null, { offset: 1 }, { index: 1 }, { data: '==' }, { data: 'YWFhYQ==' }, { data: '' }, 'repeat']) {
    const { begin, chunk, upload, listener, events, input } = await uploadFixture();
    await begin();
    listener.emit({ upload_id: 'one', phase: 'commit' }, { id: 'other' }, () => assert.fail());
    if (bad === 'repeat') { await chunk(); assert.ok((await chunk()).error); }
    else if (bad) assert.ok((await chunk(bad)).error);
    assert.ok((await upload('commit')).error);
    assert.deepEqual(events, []);
    assert.deepEqual(input.files, []);
  }
});

test('准备后换控件、用户改选文件、跳转或刷新，都不把文件交给网页', async () => {
  for (const action of ['replace', 'selection', 'disabled', 'navigate', 'reload']) {
    const { begin, chunk, upload, page, Input, input, events, chrome } = await uploadFixture();
    assert.ok((await begin()).result.ok);
    assert.ok((await chunk()).result.ok);
    if (action === 'replace') page.document.querySelectorAll = () => [new Input()];
    if (action === 'selection') input.files = ['other'];
    if (action === 'disabled') input.disabled = true;
    if (action === 'navigate') page.location = new URL(url + 'elsewhere');
    if (action === 'reload') chrome.tabs.onUpdated.emit(1, { status: 'loading' });
    assert.ok((await upload('commit')).error, action);
    assert.deepEqual(events, []);
    assert.deepEqual(input.files, action === 'selection' ? ['other'] : []);
  }
});

test('暂停再恢复、断线重连、主动取消和超时都销毁在途分块', async () => {
  for (const action of ['pause', 'disconnect', 'abort', 'timeout']) {
    const { begin, chunk, upload, popup, ready, ports, messages, timers, input, events } = await uploadFixture();
    await begin();
    await chunk();
    if (action === 'pause') {
      await popup('set_paused', { paused: true });
      await popup('set_paused', { paused: false });
    } else if (action === 'disconnect') {
      ports[0].disconnect();
      await popup('reconnect');
      await ready();
    } else if (action === 'abort') await upload('abort');
    else for (const [expire, ms] of timers) if (ms === 30000) expire();
    assert.deepEqual(messages, ['chunk', 'abort']);
    assert.ok((await upload('commit')).error);
    assert.deepEqual(input.files, []);
    assert.deepEqual(events, []);
  }
});
