const WS_URL = "ws://127.0.0.1:18765";

let socket = null;
let connected = false;
let paused = false;
let lastAction = "None";
let badgeTimer = null;

chrome.storage.local.get(["paused"], (data) => {
  paused = Boolean(data.paused);
  refreshBadge();
});

function refreshBadge(active = false) {
  if (paused) {
    chrome.action.setBadgeText({ text: "OFF" });
    chrome.action.setBadgeBackgroundColor({ color: "#6b7280" });
  } else if (active) {
    chrome.action.setBadgeText({ text: "AI" });
    chrome.action.setBadgeBackgroundColor({ color: "#2563eb" });
  } else if (connected) {
    chrome.action.setBadgeText({ text: "ON" });
    chrome.action.setBadgeBackgroundColor({ color: "#16a34a" });
  } else {
    chrome.action.setBadgeText({ text: "" });
  }
}

function flashActive(actionName) {
  lastAction = actionName;
  refreshBadge(true);
  if (badgeTimer) clearTimeout(badgeTimer);
  badgeTimer = setTimeout(() => refreshBadge(false), 2000);
}

function connect() {
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) {
    return;
  }
  try {
    const ws = new WebSocket(WS_URL);
    socket = ws;

    ws.onopen = () => {
      connected = true;
      refreshBadge(false);
    };

    ws.onclose = () => {
      if (socket === ws) {
        socket = null;
        connected = false;
        refreshBadge(false);
      }
    };

    ws.onerror = () => {
      // onclose handles cleanup
    };

    ws.onmessage = async (event) => {
      let msg;
      try {
        msg = JSON.parse(event.data);
      } catch {
        return;
      }
      if (msg.type === "pong") return;
      if (!msg.id || !msg.action) return;

      try {
        const result = await handleCommand(msg.action, msg.params || {});
        ws.send(JSON.stringify({ id: msg.id, result }));
      } catch (err) {
        ws.send(JSON.stringify({ id: msg.id, error: String(err && err.message ? err.message : err) }));
      }
    };
  } catch {
    connected = false;
    refreshBadge(false);
  }
}

async function resolveTabId(tabId) {
  if (typeof tabId === "number") return tabId;
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (tabs.length > 0 && typeof tabs[0].id === "number") return tabs[0].id;
  const all = await chrome.tabs.query({});
  if (all.length > 0 && typeof all[0].id === "number") return all[0].id;
  throw new Error("No open Chrome tab found");
}

async function assignToAIGroup(tabId, groupTitle = "AI") {
  if (!chrome.tabGroups || typeof tabId !== "number") return null;
  try {
    const tab = await chrome.tabs.get(tabId);
    if (!tab) return null;
    // Respect existing user-created groups unless it's already the AI group
    if (typeof tab.groupId === "number" && tab.groupId !== -1) {
      return tab.groupId;
    }
    const existing = await chrome.tabGroups.query({ windowId: tab.windowId, title: groupTitle });
    let groupId;
    if (existing.length > 0) {
      groupId = await chrome.tabs.group({ tabIds: [tabId], groupId: existing[0].id });
    } else {
      groupId = await chrome.tabs.group({ tabIds: [tabId] });
      await chrome.tabGroups.update(groupId, { title: groupTitle, color: "blue", collapsed: false });
    }
    return groupId;
  } catch {
    return null;
  }
}

async function countAITabs() {
  if (!chrome.tabGroups) return 0;
  try {
    const groups = await chrome.tabGroups.query({ title: "AI" });
    if (groups.length === 0) return 0;
    let total = 0;
    for (const g of groups) {
      const tabs = await chrome.tabs.query({ groupId: g.id });
      total += tabs.length;
    }
    return total;
  } catch {
    return 0;
  }
}

async function closeAllAITabs() {
  if (!chrome.tabGroups) return 0;
  const groups = await chrome.tabGroups.query({ title: "AI" });
  const ids = [];
  for (const g of groups) {
    const tabs = await chrome.tabs.query({ groupId: g.id });
    for (const t of tabs) {
      if (typeof t.id === "number") ids.push(t.id);
    }
  }
  if (ids.length > 0) {
    await chrome.tabs.remove(ids);
  }
  return ids.length;
}

async function handleCommand(action, params) {
  const mutating = new Set(["open_tab", "close_tab", "click", "fill", "eval"]);
  if (paused && mutating.has(action)) {
    throw new Error("Paused by user in GhostMac Chrome extension");
  }

  flashActive(action);

  switch (action) {
    case "list_tabs": {
      const tabs = await chrome.tabs.query({});
      const groupTitleMap = new Map();
      if (chrome.tabGroups) {
        const groups = await chrome.tabGroups.query({});
        for (const g of groups) {
          groupTitleMap.set(g.id, g.title || "");
        }
      }
      return {
        count: tabs.length,
        tabs: tabs.map((t) => ({
          tab_id: t.id,
          window_id: t.windowId,
          title: t.title || "",
          url: t.url || "",
          active: Boolean(t.active),
          group: (typeof t.groupId === "number" && t.groupId !== -1) ? (groupTitleMap.get(t.groupId) || "") : ""
        }))
      };
    }

    case "open_tab": {
      const tab = await chrome.tabs.create({
        url: params.url,
        active: Boolean(params.active)
      });
      const shouldGroup = params.grouped !== false;
      const groupTitle = typeof params.group_name === "string" && params.group_name.trim() ? params.group_name.trim() : "AI";
      let groupId = null;
      if (shouldGroup && typeof tab.id === "number") {
        groupId = await assignToAIGroup(tab.id, groupTitle);
      }
      return {
        tab_id: tab.id,
        window_id: tab.windowId,
        url: params.url,
        active: Boolean(params.active),
        group: groupId !== null ? groupTitle : ""
      };
    }

    case "close_tab": {
      await chrome.tabs.remove(params.tab_id);
      return { ok: true, tab_id: params.tab_id };
    }

    case "read_page": {
      const tabId = await resolveTabId(params.tab_id);
      const maxChars = typeof params.max_chars === "number" ? params.max_chars : 4000;
      const [{ result }] = await chrome.scripting.executeScript({
        target: { tabId },
        args: [maxChars],
        func: (limit) => {
          const text = (document.body ? document.body.innerText : "").trim().slice(0, limit);
          const interactive = [];
          const nodes = document.querySelectorAll("a, button, input, textarea, select, [role='button']");
          for (const el of nodes) {
            if (interactive.length >= 60) break;
            const rect = el.getBoundingClientRect();
            if (rect.width < 2 || rect.height < 2) continue;
            const label = (el.innerText || el.getAttribute("aria-label") || el.getAttribute("placeholder") || el.getAttribute("name") || "").trim().slice(0, 80);
            let selector = el.tagName.toLowerCase();
            if (el.id) {
              selector = `#${CSS.escape(el.id)}`;
            } else if (el.getAttribute("name")) {
              selector = `${selector}[name="${el.getAttribute("name")}"]`;
            } else if (el.getAttribute("aria-label")) {
              selector = `${selector}[aria-label="${el.getAttribute("aria-label").replace(/"/g, '\\"')}"]`;
            }
            interactive.push({ tag: el.tagName.toLowerCase(), selector, text: label });
          }
          return { title: document.title, url: location.href, text, interactive };
        }
      });
      return { tab_id: tabId, ...result };
    }

    case "click": {
      const tabId = await resolveTabId(params.tab_id);
      await assignToAIGroup(tabId);
      const [{ result }] = await chrome.scripting.executeScript({
        target: { tabId },
        args: [params.selector || "", params.text || ""],
        func: (selector, text) => {
          let target = selector ? document.querySelector(selector) : null;
          if (!target && text) {
            const needle = text.trim().toLowerCase();
            const candidates = document.querySelectorAll("a, button, input[type='submit'], [role='button'], [role='tab'], [role='menuitem']");
            for (const el of candidates) {
              const t = (el.innerText || el.getAttribute("aria-label") || el.value || "").trim().toLowerCase();
              if (t === needle) { target = el; break; }
            }
            if (!target) {
              for (const el of candidates) {
                const t = (el.innerText || el.getAttribute("aria-label") || el.value || "").trim().toLowerCase();
                if (t.includes(needle)) { target = el; break; }
              }
            }
          }
          if (!target) return { ok: false, error: "Element not found" };
          target.click();
          return {
            ok: true,
            tag: target.tagName.toLowerCase(),
            text: (target.innerText || target.getAttribute("aria-label") || "").trim().slice(0, 80)
          };
        }
      });
      if (!result.ok) throw new Error(result.error || "Click failed");
      return { tab_id: tabId, ...result };
    }

    case "fill": {
      const tabId = await resolveTabId(params.tab_id);
      await assignToAIGroup(tabId);
      const [{ result }] = await chrome.scripting.executeScript({
        target: { tabId },
        args: [params.selector, params.value],
        func: (selector, value) => {
          const el = document.querySelector(selector);
          if (!el) return { ok: false, error: `Selector not found: ${selector}` };
          const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
          if (setter) {
            setter.call(el, value);
          } else {
            el.value = value;
          }
          el.dispatchEvent(new Event("input", { bubbles: true }));
          el.dispatchEvent(new Event("change", { bubbles: true }));
          return { ok: true, selector, length: String(value).length };
        }
      });
      if (!result.ok) throw new Error(result.error || "Fill failed");
      return { tab_id: tabId, ...result };
    }

    case "eval": {
      const tabId = await resolveTabId(params.tab_id);
      await assignToAIGroup(tabId);
      const [{ result }] = await chrome.scripting.executeScript({
        target: { tabId },
        world: "MAIN",
        args: [params.expression],
        func: (expr) => {
          try {
            const fn = new Function(`return (${expr})`);
            return { ok: true, value: fn() };
          } catch (e1) {
            try {
              const fn2 = new Function(expr);
              return { ok: true, value: fn2() };
            } catch (e2) {
              return { ok: false, error: String(e2 && e2.message ? e2.message : e2) };
            }
          }
        }
      });
      if (!result.ok) throw new Error(result.error || "Eval failed");
      return { tab_id: tabId, value: result.value ?? null };
    }

    default:
      throw new Error(`Unsupported action: ${action}`);
  }
}

// Keep MV3 service worker alive and reconnect automatically
chrome.alarms.create("ghostmac-keepalive", { periodInMinutes: 0.4 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name !== "ghostmac-keepalive") return;
  if (socket && socket.readyState === WebSocket.OPEN) {
    try {
      socket.send(JSON.stringify({ type: "ping" }));
    } catch {
      connect();
    }
  } else {
    connect();
  }
});

chrome.runtime.onMessage.addListener((req, _sender, sendResponse) => {
  if (req.type === "get_state") {
    countAITabs().then((aiTabs) => {
      sendResponse({ connected, paused, lastAction, wsUrl: WS_URL, aiTabs });
    });
    return true;
  } else if (req.type === "toggle_pause") {
    paused = !paused;
    chrome.storage.local.set({ paused });
    refreshBadge(false);
    countAITabs().then((aiTabs) => {
      sendResponse({ connected, paused, lastAction, wsUrl: WS_URL, aiTabs });
    });
    return true;
  } else if (req.type === "close_ai_tabs") {
    closeAllAITabs().then(() => countAITabs()).then((aiTabs) => {
      sendResponse({ connected, paused, lastAction, wsUrl: WS_URL, aiTabs });
    });
    return true;
  } else if (req.type === "reconnect") {
    connect();
    setTimeout(() => {
      countAITabs().then((aiTabs) => {
        sendResponse({ connected, paused, lastAction, wsUrl: WS_URL, aiTabs });
      });
    }, 250);
    return true;
  }
});

connect();
