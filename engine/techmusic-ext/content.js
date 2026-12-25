/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Tech-Music MV3 Content Script:
 * - Instant SPA navigation for native bottom Music tabs (Home / Explore / Library / Search)
 * - Bridges Audiophile DSP & Vibe Shifter config/commands to MAIN-world dsp.js
 * - Auto-hides Android "Open app" / "Otwórz aplikację" upsell banners cleanly
 * - Live direct typing into Shadow DOM search & sign-in inputs + atomic Enter+blur + OTP autofill
 * - Passive two-finger horizontal swipe for Back / Forward
 */
(() => {
  if (window.__techmusicInjected) return;
  window.__techmusicInjected = true;

  const DSP_CHANNEL = "techmusic-dsp-v1";

  let keepalivePort = null;
  function connectKeepalive() {
    try {
      keepalivePort = chrome.runtime.connect({ name: "techmusic-keepalive" });
      keepalivePort.onDisconnect.addListener(() => {
        keepalivePort = null;
        setTimeout(connectKeepalive, 1500);
      });
    } catch (e) {}
  }
  if (window === window.top) {
    connectKeepalive();
    // Ask bridge for current saved DSP config right after content script initializes
    setTimeout(() => {
      try { chrome.runtime.sendMessage({ type: "dsp_ready" }); } catch (e) {}
    }, 350);
  }

  // Forward messages between MAIN-world dsp.js and MV3 background service worker
  if (window === window.top && location.hostname === "music.youtube.com") {
    window.addEventListener("message", (ev) => {
      if (ev.source !== window) return;
      const d = ev.data;
      if (!d || d.__tmChannel !== DSP_CHANNEL || d.dir !== "to-ext") return;
      if (d.type === "media") {
        try { chrome.runtime.sendMessage({ type: "media", payload: d.payload || {} }); } catch (e) {}
      } else if (d.type === "ready") {
        try { chrome.runtime.sendMessage({ type: "dsp_ready" }); } catch (e) {}
      }
    });
  }

  function postToMainDsp(type, extra) {
    try {
      window.postMessage(Object.assign({ __tmChannel: DSP_CHANNEL, dir: "to-main", type }, extra || {}), window.location.origin);
    } catch (e) {}
  }

  function deepActiveElement(root = document) {
    let el = root.activeElement;
    let guard = 0;
    while (el && el.shadowRoot && el.shadowRoot.activeElement && guard < 8) {
      el = el.shadowRoot.activeElement;
      guard++;
    }
    return el;
  }

  function isEditable(el) {
    if (!el || el.nodeType !== 1) return false;
    const tag = (el.tagName || "").toUpperCase();
    if (tag === "TEXTAREA") return !el.disabled && !el.readOnly;
    if (tag === "INPUT") {
      const t = (el.type || "text").toLowerCase();
      if (["button", "submit", "reset", "checkbox", "radio", "file", "image", "range", "color", "hidden"].includes(t)) return false;
      return !el.disabled && !el.readOnly;
    }
    return !!el.isContentEditable;
  }

  let lastFocusedEl = null;
  let lastStateKey = "";

  function reportFocus() {
    const active = deepActiveElement();
    const ok = isEditable(active);
    if (ok) lastFocusedEl = active;
    const ph = ok ? String(active.getAttribute("placeholder") || active.getAttribute("aria-label") || "").slice(0, 60) : "";
    const isPwd = ok && (active.tagName || "").toUpperCase() === "INPUT" && (active.type || "").toLowerCase() === "password";
    const key = (ok ? "1" : "0") + "|" + ph + "|" + (isPwd ? "1" : "0");
    if (key === lastStateKey) return;
    lastStateKey = key;
    try {
      chrome.runtime.sendMessage({ type: "focus", focused: ok, placeholder: ph, isPassword: isPwd });
    } catch (e) {}
  }

  document.addEventListener("focusin", () => setTimeout(reportFocus, 25), true);
  document.addEventListener("focusout", () => setTimeout(reportFocus, 120), true);
  document.addEventListener("click", () => setTimeout(reportFocus, 60), true);
  document.addEventListener("touchend", () => setTimeout(reportFocus, 80), true);

  function setNativeValue(el, val) {
    const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const desc = Object.getOwnPropertyDescriptor(proto, "value");
    if (desc && desc.set) desc.set.call(el, val);
    else el.value = val;
  }

  function insertTextInto(el, text) {
    if (!el || !text) return;
    el.focus();
    if (el.tagName === "INPUT" || el.tagName === "TEXTAREA") {
      const before = el.value;
      let inserted = false;
      try { inserted = document.execCommand("insertText", false, text); } catch (e) { inserted = false; }
      if (!inserted || el.value === before) {
        const s = typeof el.selectionStart === "number" ? el.selectionStart : el.value.length;
        const e = typeof el.selectionEnd === "number" ? el.selectionEnd : el.value.length;
        const cur = el.value || "";
        setNativeValue(el, cur.slice(0, s) + text + cur.slice(e));
        try { el.setSelectionRange(s + text.length, s + text.length); } catch (err) {}
        try {
          el.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, data: text, inputType: "insertText" }));
        } catch (err) {
          el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
        }
      }
      el.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
    } else if (el.isContentEditable) {
      document.execCommand("insertText", false, text);
    }
  }

  function sendBackspaceTo(el) {
    if (!el) return;
    el.focus();
    if (el.tagName === "INPUT" || el.tagName === "TEXTAREA") {
      const before = el.value;
      let ok = false;
      try { ok = document.execCommand("delete", false, null); } catch (e) { ok = false; }
      if (!ok || el.value === before) {
        const cur = el.value || "";
        const s = typeof el.selectionStart === "number" ? el.selectionStart : cur.length;
        const e = typeof el.selectionEnd === "number" ? el.selectionEnd : cur.length;
        if (s !== e) {
          setNativeValue(el, cur.slice(0, s) + cur.slice(e));
          try { el.setSelectionRange(s, s); } catch (err) {}
        } else if (s > 0) {
          setNativeValue(el, cur.slice(0, s - 1) + cur.slice(s));
          try { el.setSelectionRange(s - 1, s - 1); } catch (err) {}
        }
        el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
      }
    } else if (el.isContentEditable) {
      document.execCommand("delete", false, null);
    }
  }

  function sendEnterTo(el, blurAfter) {
    if (!el) return;
    el.focus();
    const finishBlur = () => {
      if (!blurAfter) return;
      setTimeout(() => {
        try { if (el && el.isConnected && typeof el.blur === "function") el.blur(); } catch (e) {}
        lastFocusedEl = null;
        lastStateKey = "0||0";
      }, 160);
    };
    const evOpts = { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
    el.dispatchEvent(new KeyboardEvent("keydown", evOpts));
    el.dispatchEvent(new KeyboardEvent("keypress", evOpts));
    el.dispatchEvent(new KeyboardEvent("keyup", evOpts));
    if (el.form && typeof el.form.requestSubmit === "function") {
      try { el.form.requestSubmit(); finishBlur(); return; } catch (e) {}
    }
    const gNext = document.querySelector("#identifierNext button, #passwordNext button, button[type='submit']");
    if (gNext && typeof gNext.click === "function") {
      try { gNext.click(); } catch (e) {}
    }
    finishBlur();
  }

  function fillOtpCode(code, el) {
    if (!/^[0-9]{4,8}$/.test(code)) return;
    const target = el || document.querySelector("input[autocomplete='one-time-code'], input[inputmode='numeric'], input[type='tel'], input[type='text']");
    if (!target) return;
    target.focus();
    setNativeValue(target, code);
    target.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
    target.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
  }

  // Deep-query helper for Polymer/Shadow DOM on music.youtube.com
  function queryDeep(selector, root = document) {
    let found = root.querySelector(selector);
    if (found) return found;
    const all = root.querySelectorAll("*");
    for (let i = 0; i < all.length; i++) {
      if (all[i].shadowRoot) {
        found = queryDeep(selector, all[i].shadowRoot);
        if (found) return found;
      }
    }
    return null;
  }

  function openMusicTab(tab) {
    if (tab === "search") {
      const searchBtn =
        queryDeep("ytmusic-search-box #icon, ytmusic-search-box button, button[aria-label*='Szukaj'], button[aria-label*='Search'], .search-button, yt-icon-button.search-icon");
      if (searchBtn && typeof searchBtn.click === "function") {
        searchBtn.click();
      }
      setTimeout(() => {
        const inp = queryDeep("ytmusic-search-box input, input[type='search'], input[placeholder*='Szukaj'], input[placeholder*='Search'], input.ytmusic-search-box");
        if (inp) {
          inp.focus();
          lastFocusedEl = inp;
          reportFocus();
        } else {
          window.location.href = "https://music.youtube.com/search";
        }
      }, 120);
      return true;
    }

    const pathMap = {
      home: "/",
      explore: "/explore",
      library: "/library"
    };
    const targetPath = pathMap[tab] || "/";

    const navLink =
      queryDeep(`a[href="${targetPath}"]`) ||
      queryDeep(`ytmusic-pivot-bar-item-renderer[tab-id="FEmusic_${tab}"]`) ||
      queryDeep(`ytm-pivot-bar-item-renderer a[href="${targetPath}"]`);
    if (navLink && typeof navLink.click === "function") {
      navLink.click();
      setTimeout(() => {
        try { chrome.runtime.sendMessage({ type: "urlchange" }); } catch (e) {}
      }, 150);
      return true;
    }
    if (window.location.pathname !== targetPath) {
      window.location.assign("https://music.youtube.com" + targetPath);
    }
    return true;
  }

  // Hide Play Store / "Open app" upsell buttons dynamically rendered by SPA
  function scrubUpsellBanners() {
    if (window !== window.top || location.hostname !== "music.youtube.com") return;
    const btns = document.querySelectorAll("button, a");
    for (let i = 0; i < btns.length; i++) {
      const txt = (btns[i].textContent || "").trim().toLowerCase();
      if (txt === "otwórz aplikację" || txt === "open app" || txt === "pobierz aplikację") {
        btns[i].style.display = "none";
      }
    }
  }
  if (window === window.top && location.hostname === "music.youtube.com") {
    setTimeout(scrubUpsellBanners, 600);
    setTimeout(scrubUpsellBanners, 2200);
    const mo = new MutationObserver(() => scrubUpsellBanners());
    const startObs = () => {
      if (document.body) mo.observe(document.body, { childList: true, subtree: true });
    };
    if (document.body) startObs();
    else window.addEventListener("DOMContentLoaded", startObs, { once: true });
  }

  chrome.runtime.onMessage.addListener((cmd, _sender, sendResponse) => {
    if (!cmd || !cmd.action) return;
    if (window === window.top) {
      if (cmd.action === "navtab") {
        const ok = openMusicTab(cmd.tab || "home");
        sendResponse({ ok });
        return;
      }
      if (cmd.action === "dsp_apply") {
        postToMainDsp("dsp_apply", { config: cmd.config || {} });
        return;
      }
      if (cmd.action === "media_action") {
        postToMainDsp("media_action", { cmd: cmd.cmd || "toggle" });
        return;
      }
      if (cmd.action === "sleep_fade") {
        postToMainDsp("sleep_fade", { durationSec: cmd.durationSec || 10 });
        return;
      }
      if (cmd.action === "sleep_cancel") {
        postToMainDsp("sleep_cancel", {});
        return;
      }
      if (cmd.action === "sleep_pause") {
        postToMainDsp("sleep_pause", {});
        return;
      }
    }

    const active = deepActiveElement();
    const el = isEditable(active) ? active : (lastFocusedEl && lastFocusedEl.isConnected && isEditable(lastFocusedEl) ? lastFocusedEl : null);
    if (cmd.action === "otp") {
      fillOtpCode(String(cmd.code || ""), el);
      return;
    }
    if (!el) return;
    if (cmd.action === "text") {
      if (cmd.text) insertTextInto(el, cmd.text);
      if (cmd.enter) sendEnterTo(el, true);
    } else if (cmd.action === "key") {
      if (cmd.key === "Backspace") sendBackspaceTo(el);
      else if (cmd.key === "Enter") sendEnterTo(el, !!cmd.blurAfter);
    } else if (cmd.action === "blur") {
      if (typeof el.blur === "function") el.blur();
      lastFocusedEl = null;
      lastStateKey = "0||0";
    }
  });

  // Passive two-finger horizontal swipe for Back / Forward (zero conflict with Sailfish edges or 1-finger scroll)
  if (window === window.top) {
    let g2 = null;
    window.addEventListener("touchstart", (e) => {
      if (e.touches && e.touches.length === 2) {
        const t0 = e.touches[0], t1 = e.touches[1];
        g2 = {
          x0: t0.clientX, y0: t0.clientY,
          x1: t1.clientX, y1: t1.clientY,
          d0: Math.hypot(t1.clientX - t0.clientX, t1.clientY - t0.clientY),
          dir: ""
        };
      } else {
        g2 = null;
      }
    }, { capture: true, passive: true });

    window.addEventListener("touchmove", (e) => {
      if (!g2 || !e.touches || e.touches.length !== 2) return;
      const t0 = e.touches[0], t1 = e.touches[1];
      const dx0 = t0.clientX - g2.x0, dy0 = t0.clientY - g2.y0;
      const dx1 = t1.clientX - g2.x1, dy1 = t1.clientY - g2.y1;
      const avgDx = (dx0 + dx1) * 0.5, avgDy = (dy0 + dy1) * 0.5;
      const d1 = Math.hypot(t1.clientX - t0.clientX, t1.clientY - t0.clientY);
      const sameDir = (dx0 > 18 && dx1 > 18) || (dx0 < -18 && dx1 < -18);
      const notPinch = Math.abs(d1 - g2.d0) < Math.max(42, Math.abs(avgDx) * 0.55);
      const horizontal = Math.abs(avgDx) > Math.abs(avgDy) * 1.45;
      g2.dir = (sameDir && notPinch && horizontal && Math.abs(avgDx) >= 52) ? (avgDx > 0 ? "back" : "forward") : "";
    }, { capture: true, passive: true });

    window.addEventListener("touchend", () => {
      if (g2 && g2.dir) {
        const dir = g2.dir;
        g2 = null;
        try { chrome.runtime.sendMessage({ type: "nav", dir }); } catch (e) {}
      } else {
        g2 = null;
      }
    }, { capture: true, passive: true });
    window.addEventListener("touchcancel", () => { g2 = null; }, { capture: true, passive: true });
  }
})();
