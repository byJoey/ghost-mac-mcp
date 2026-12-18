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

async function handleCommand(action, params) {
  const mutating = new Set(["open_tab", "close_tab", "click", "fill", "eval"]);
  if (paused && mutating.has(action)) {
    throw new Error("Paused by user in GhostMac Chrome extension");
  }

  flashActive(action);

  switch (action) {
    case "list_tabs": {
      const tabs = await chrome.tabs.query({});
      return {
        count: tabs.length,
        tabs: tabs.map((t) => ({
          tab_id: t.id,
          window_id: t.windowId,
          title: t.title || "",
          url: t.url || "",
          active: Boolean(t.active)
        }))
      };
    }

    case "open_tab": {
      const tab = await chrome.tabs.create({
        url: params.url,
        active: Boolean(params.active)
      });
      return { tab_id: tab.id, window_id: tab.windowId, url: params.url, active: Boolean(params.active) };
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
    sendResponse({ connected, paused, lastAction, wsUrl: WS_URL });
  } else if (req.type === "toggle_pause") {
    paused = !paused;
    chrome.storage.local.set({ paused });
    refreshBadge(false);
    sendResponse({ connected, paused, lastAction, wsUrl: WS_URL });
  } else if (req.type === "reconnect") {
    connect();
    setTimeout(() => sendResponse({ connected, paused, lastAction, wsUrl: WS_URL }), 250);
    return true;
  }
});

connect();
