/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Tech-Music MV3 Service Worker */
const BRIDGE = "http://127.0.0.1:19401";
let polling = false;
let lastPushedStateKey = "";

async function postJson(path, body) {
  try {
    await fetch(BRIDGE + path, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body || {})
    });
  } catch (e) {}
}

function tabFromUrl(url) {
  const low = String(url || "").toLowerCase();
  if (low.includes("/search")) return "search";
  if (low.includes("/library") || low.includes("/playlist")) return "library";
  if (low.includes("/explore") || low.includes("/moods") || low.includes("/charts")) return "explore";
  return "home";
}

async function getActiveTab() {
  const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
  return tabs && tabs.length ? tabs[0] : null;
}

async function pushState(force = false) {
  try {
    const tab = await getActiveTab();
    if (!tab) return;
    const url = String(tab.url || "");
    const title = String(tab.title || "Tech-Music");
    const activeTab = tabFromUrl(url);
    const key = url + "|" + title + "|" + activeTab;
    if (!force && key === lastPushedStateKey) return;
    lastPushedStateKey = key;
    await postJson("/ext/state", { url, title, activeTab });
  } catch (e) {}
}

async function executeCommand(cmd) {
  if (!cmd || !cmd.action) return;
  const tab = await getActiveTab();
  try {
    switch (cmd.action) {
      case "navtab": {
        const t = cmd.tab || "home";
        const targetMap = {
          home: "https://music.youtube.com/",
          explore: "https://music.youtube.com/explore",
          library: "https://music.youtube.com/library",
          search: "https://music.youtube.com/search"
        };
        if (tab) {
          const curUrl = String(tab.url || "");
          if (curUrl.startsWith("https://music.youtube.com/")) {
            const handled = await chrome.tabs.sendMessage(tab.id, { action: "navtab", tab: t }).catch(() => null);
            if (!handled || !handled.ok) {
              await chrome.tabs.update(tab.id, { url: targetMap[t] || targetMap.home });
            }
          } else {
            await chrome.tabs.update(tab.id, { url: targetMap[t] || targetMap.home });
          }
        }
        return;
      }
      case "back":
        if (tab) {
          const curUrl = String(tab.url || "");
          if (curUrl.startsWith("https://music.youtube.com/")) {
            const res = await chrome.tabs.sendMessage(tab.id, { action: "exit_fullscreen" }).catch(() => null);
            if (res && res.handled) return;
          }
          await chrome.tabs.goBack(tab.id).catch(() => {});
        }
        return;
      case "forward":
        if (tab) await chrome.tabs.goForward(tab.id).catch(() => {});
        return;
      case "reload":
        if (tab) await chrome.tabs.reload(tab.id);
        return;
      case "dsp_apply":
      case "media_action":
      case "sleep_fade":
      case "sleep_cancel":
      case "sleep_pause":
      case "text":
      case "key":
      case "blur":
      case "otp":
        if (tab) {
          await chrome.tabs.sendMessage(tab.id, cmd).catch(() => {});
        }
        return;
    }
  } catch (e) {}
}

async function pollLoop() {
  if (polling) return;
  polling = true;
  while (polling) {
    try {
      const resp = await fetch(BRIDGE + "/ext/poll", { cache: "no-store" });
      if (resp.ok) {
        const data = await resp.json();
        if (data && Array.isArray(data.commands)) {
          for (const cmd of data.commands) {
            await executeCommand(cmd);
          }
        }
      } else {
        await new Promise((r) => setTimeout(r, 400));
      }
    } catch (e) {
      await new Promise((r) => setTimeout(r, 500));
    }
  }
}

chrome.tabs.onUpdated.addListener((_id, info) => {
  if (info.status === "complete" || info.title || info.url) pushState();
});
chrome.tabs.onActivated.addListener(() => pushState());

chrome.runtime.onMessage.addListener((msg) => {
  if (!msg) return;
  if (msg.type === "focus") {
    postJson("/ext/focus", {
      focused: !!msg.focused,
      placeholder: String(msg.placeholder || ""),
      isPassword: !!msg.isPassword
    });
  } else if (msg.type === "media") {
    postJson("/ext/media", msg.payload || {});
  } else if (msg.type === "dsp_ready") {
    postJson("/ext/ready", {});
  } else if (msg.type === "nav") {
    executeCommand({ action: msg.dir === "forward" ? "forward" : "back" });
  } else if (msg.type === "urlchange") {
    pushState();
  }
});

chrome.runtime.onConnect.addListener((port) => {
  if (port && port.name === "techmusic-keepalive") pollLoop();
});

if (chrome.alarms) {
  chrome.alarms.create("techmusic-keepalive", { periodInMinutes: 0.5 });
  chrome.alarms.onAlarm.addListener(() => pollLoop());
}

pushState(true);
pollLoop();
