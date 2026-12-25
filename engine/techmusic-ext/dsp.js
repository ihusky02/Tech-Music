/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Tech-Music MAIN-world Audiophile DSP, Vibe Shifter, Sleep Fade-Out & Anti-Interrupt Engine */
(() => {
  if (window !== window.top) return;
  if (window.__techmusicDspLoaded) return;
  window.__techmusicDspLoaded = true;

  const CHANNEL = "techmusic-dsp-v1";
  const BAND_FREQS = [60, 230, 910, 3600, 14000];
  const BAND_TYPES = ["lowshelf", "peaking", "peaking", "peaking", "highshelf"];

  let config = {
    dspEnabled: true,
    preset: "flat",
    eq: [0, 0, 0, 0, 0],
    vibeMode: "normal",
    spatialAmount: 0.0,
    normalizer: false,
    audioOnly: false,
    antiInterrupt: true,
    adSkip: true
  };

  let audioCtx = null;
  let activeMedia = null;
  const hookedElements = new WeakSet();
  let nodes = null;
  let dspAttached = false;
  let applyingRate = false;
  let adWasMuted = null;
  let lastMediaKey = "";

  function postToBridge(type, payload) {
    try {
      window.postMessage({ __tmChannel: CHANNEL, dir: "to-ext", type, payload }, window.location.origin);
    } catch (e) {}
  }

  function buildHallImpulse(ctx, durationSec = 2.1, decay = 2.8) {
    const rate = ctx.sampleRate || 48000;
    const len = Math.floor(rate * durationSec);
    const impulse = ctx.createBuffer(2, len, rate);
    for (let ch = 0; ch < 2; ch++) {
      const data = impulse.getChannelData(ch);
      let lp = 0;
      for (let i = 0; i < len; i++) {
        const t = i / len;
        const env = Math.pow(1 - t, decay);
        const white = Math.random() * 2 - 1;
        // Soft low-pass damping so high frequencies decay naturally like a real concert hall
        lp = lp * 0.62 + white * 0.38;
        // Subtle early reflection sparkle + diffuse tail
        const early = i < rate * 0.045 ? (i % 389 === 0 ? 0.5 : 0.15) : 1.0;
        data[i] = lp * env * early * 0.55;
      }
    }
    return impulse;
  }

  function ensureAudioGraph(mediaEl) {
    if (!mediaEl || hookedElements.has(mediaEl)) return;
    // Never hijack EME DRM-protected media elements (standard YT Music uses unencrypted MSE blob)
    if (mediaEl.mediaKeys) return;
    try {
      const Ctx = window.AudioContext || window.webkitAudioContext;
      if (!Ctx) return;
      if (!audioCtx) {
        audioCtx = new Ctx({ latencyHint: "playback" });
      }
      const source = audioCtx.createMediaElementSource(mediaEl);
      const preamp = audioCtx.createGain();
      preamp.gain.value = 1.0;

      // 5-Band Parametric EQ
      const eqFilters = BAND_FREQS.map((freq, idx) => {
        const f = audioCtx.createBiquadFilter();
        f.type = BAND_TYPES[idx];
        f.frequency.value = freq;
        f.Q.value = idx === 2 ? 1.0 : 1.15;
        f.gain.value = 0;
        return f;
      });

      // Lo-Fi tape band shaping (transparent when inactive)
      const lofiHp = audioCtx.createBiquadFilter();
      lofiHp.type = "highpass";
      lofiHp.frequency.value = 12;
      lofiHp.Q.value = 0.7;

      const lofiLp = audioCtx.createBiquadFilter();
      lofiLp.type = "lowpass";
      lofiLp.frequency.value = 22000;
      lofiLp.Q.value = 0.7;

      // Haas 3D stereo widener (micro-delay on right channel for lush open soundstage)
      const splitter = audioCtx.createChannelSplitter(2);
      const merger = audioCtx.createChannelMerger(2);
      const delayR = audioCtx.createDelay(0.05);
      delayR.delayTime.value = 0.0;

      // Procedural Concert Hall Convolver Reverb
      const convolver = audioCtx.createConvolver();
      convolver.buffer = buildHallImpulse(audioCtx, 2.15, 2.75);
      const dryGain = audioCtx.createGain();
      const wetGain = audioCtx.createGain();
      dryGain.gain.value = 1.0;
      wetGain.gain.value = 0.0;

      // Loudness Normalizer & Peak Soft-Limiter
      const comp = audioCtx.createDynamicsCompressor();
      comp.threshold.value = -1.5;
      comp.knee.value = 8;
      comp.ratio.value = 2.0;
      comp.attack.value = 0.008;
      comp.release.value = 0.16;

      const makeupGain = audioCtx.createGain();
      makeupGain.gain.value = 1.0;

      // Dedicated Sleep Timer Fade-Out Gain
      const sleepGain = audioCtx.createGain();
      sleepGain.gain.value = 1.0;

      // Wire signal chain:
      // source -> preamp -> eq[0..4] -> lofiHp -> lofiLp
      source.connect(preamp);
      let chain = preamp;
      for (const f of eqFilters) {
        chain.connect(f);
        chain = f;
      }
      chain.connect(lofiHp);
      lofiHp.connect(lofiLp);

      // Dry path through Haas stereo widener
      lofiLp.connect(splitter);
      splitter.connect(merger, 0, 0);
      splitter.connect(delayR, 1);
      delayR.connect(merger, 0, 1);
      merger.connect(dryGain);
      dryGain.connect(comp);

      // Wet reverb path
      lofiLp.connect(convolver);
      convolver.connect(wetGain);
      wetGain.connect(comp);

      // Final output stage
      comp.connect(makeupGain);
      makeupGain.connect(sleepGain);
      sleepGain.connect(audioCtx.destination);

      hookedElements.add(mediaEl);
      nodes = { preamp, eqFilters, lofiHp, lofiLp, delayR, dryGain, wetGain, comp, makeupGain, sleepGain };
      dspAttached = true;
      applyDspToNodes();
      reportMediaState(true);
    } catch (err) {
      // Safe fallback: if AudioContext cannot bind, never block native audio playback
      dspAttached = false;
    }
  }

  function applyVibeRate(mediaEl) {
    if (!mediaEl) return;
    let targetRate = 1.0;
    let preservePitch = true;

    if (config.dspEnabled) {
      switch (config.vibeMode) {
        case "slowed_reverb":
          targetRate = 0.85;
          preservePitch = false;
          break;
        case "nightcore":
          targetRate = 1.20;
          preservePitch = false;
          break;
        case "lofi_tape":
          targetRate = 0.94;
          preservePitch = false;
          break;
        default:
          targetRate = 1.0;
          preservePitch = true;
          break;
      }
    }

    applyingRate = true;
    try {
      if ("preservesPitch" in mediaEl) mediaEl.preservesPitch = preservePitch;
      if ("webkitPreservesPitch" in mediaEl) mediaEl.webkitPreservesPitch = preservePitch;
      if (Math.abs(mediaEl.playbackRate - targetRate) > 0.005) {
        mediaEl.playbackRate = targetRate;
      }
    } catch (e) {}
    setTimeout(() => { applyingRate = false; }, 30);
  }

  function applyDspToNodes() {
    applyAudioOnlyClass();
    if (activeMedia) {
      applyVibeRate(activeMedia);
    }
    if (!nodes || !audioCtx) return;

    const now = audioCtx.currentTime;
    const enabled = !!config.dspEnabled;
    const eqVals = Array.isArray(config.eq) && config.eq.length === 5 ? config.eq : [0, 0, 0, 0, 0];

    // Extra subtle tonal polish per Vibe Mode (layered gently with user's EQ)
    const vibeEqOffset = [0, 0, 0, 0, 0];
    let wet = enabled ? Math.max(0, Math.min(1, Number(config.spatialAmount) || 0)) * 0.55 : 0;
    let haasMs = enabled ? Math.max(0, Math.min(1, Number(config.spatialAmount) || 0)) * 0.0095 : 0;
    let lofiActive = false;

    if (enabled) {
      if (config.vibeMode === "slowed_reverb") {
        wet = Math.max(wet, 0.44);
        haasMs = Math.max(haasMs, 0.0065);
        vibeEqOffset[0] += 1.8;
        vibeEqOffset[4] -= 1.2;
      } else if (config.vibeMode === "spatial_3d") {
        wet = Math.max(wet, 0.42);
        haasMs = Math.max(haasMs, 0.0105);
        vibeEqOffset[3] += 1.5;
        vibeEqOffset[4] += 1.8;
      } else if (config.vibeMode === "lofi_tape") {
        wet = Math.max(wet, 0.24);
        lofiActive = true;
        vibeEqOffset[1] += 2.0;
      } else if (config.vibeMode === "nightcore") {
        vibeEqOffset[3] += 1.0;
        vibeEqOffset[4] += 1.5;
      }
    }

    let maxBoost = 0;
    for (let i = 0; i < 5; i++) {
      const g = enabled ? Math.max(-12, Math.min(12, (Number(eqVals[i]) || 0) + vibeEqOffset[i])) : 0;
      if (g > maxBoost) maxBoost = g;
      nodes.eqFilters[i].gain.setTargetAtTime(g, now, 0.03);
    }

    // Dynamic anti-clipping preamp headroom when boosting EQ bands
    const headroomDb = maxBoost > 1.5 ? -Math.min(6.0, (maxBoost - 1.5) * 0.55) : 0;
    const preampLin = Math.pow(10, headroomDb / 20);
    nodes.preamp.gain.setTargetAtTime(preampLin, now, 0.04);

    // Lo-Fi warm tape filter
    nodes.lofiHp.frequency.setTargetAtTime(lofiActive ? 165 : 12, now, 0.05);
    nodes.lofiLp.frequency.setTargetAtTime(lofiActive ? 3900 : 22000, now, 0.05);

    // Stereo Haas + Hall Reverb Wet/Dry mix
    nodes.delayR.delayTime.setTargetAtTime(haasMs, now, 0.04);
    nodes.wetGain.gain.setTargetAtTime(wet, now, 0.05);
    nodes.dryGain.gain.setTargetAtTime(1.0 - wet * 0.28, now, 0.05);

    // Loudness Normalizer / Soft Limiter
    if (enabled && config.normalizer) {
      nodes.comp.threshold.setTargetAtTime(-20.0, now, 0.05);
      nodes.comp.knee.setTargetAtTime(24.0, now, 0.05);
      nodes.comp.ratio.setTargetAtTime(4.2, now, 0.05);
      nodes.comp.attack.setTargetAtTime(0.008, now, 0.05);
      nodes.comp.release.setTargetAtTime(0.18, now, 0.05);
      nodes.makeupGain.gain.setTargetAtTime(1.26, now, 0.05);
    } else {
      nodes.comp.threshold.setTargetAtTime(-1.5, now, 0.05);
      nodes.comp.knee.setTargetAtTime(6.0, now, 0.05);
      nodes.comp.ratio.setTargetAtTime(2.0, now, 0.05);
      nodes.makeupGain.gain.setTargetAtTime(1.0, now, 0.05);
    }
  }

  function applyAudioOnlyClass() {
    const root = document.documentElement;
    if (!root) return;
    if (config.audioOnly) root.classList.add("tm-audio-only");
    else root.classList.remove("tm-audio-only");
  }

  function resumeAudioCtx() {
    if (audioCtx && audioCtx.state === "suspended") {
      audioCtx.resume().catch(() => {});
    }
  }

  function startSleepFade(durationSec) {
    const dur = Math.max(1.5, Math.min(30, Number(durationSec) || 10));
    if (nodes && audioCtx) {
      const now = audioCtx.currentTime;
      nodes.sleepGain.gain.cancelScheduledValues(now);
      nodes.sleepGain.gain.setValueAtTime(nodes.sleepGain.gain.value, now);
      nodes.sleepGain.gain.linearRampToValueAtTime(0.001, now + dur);
    } else if (activeMedia) {
      const startVol = activeMedia.volume;
      const steps = 20;
      let cur = 0;
      const iv = setInterval(() => {
        cur++;
        if (!activeMedia || cur >= steps) {
          clearInterval(iv);
          return;
        }
        activeMedia.volume = Math.max(0.01, startVol * (1 - cur / steps));
      }, (dur * 1000) / steps);
    }
  }

  function cancelSleepFade() {
    if (nodes && audioCtx) {
      const now = audioCtx.currentTime;
      nodes.sleepGain.gain.cancelScheduledValues(now);
      nodes.sleepGain.gain.setTargetAtTime(1.0, now, 0.12);
    }
  }

  function finishSleepPause() {
    const el = activeMedia || document.querySelector("video, audio");
    if (el && !el.paused) {
      try { el.pause(); } catch (e) {}
    }
    setTimeout(() => {
      cancelSleepFade();
      if (el && el.volume < 0.1) el.volume = 1.0;
    }, 350);
  }

  function bindMediaElement(el) {
    if (!el || el.__tmBound) return;
    el.__tmBound = true;
    activeMedia = el;

    const onPlayStart = () => {
      activeMedia = el;
      ensureAudioGraph(el);
      resumeAudioCtx();
      cancelSleepFade();
      applyVibeRate(el);
      reportMediaState(false);
    };

    el.addEventListener("play", onPlayStart, true);
    el.addEventListener("playing", onPlayStart, true);
    el.addEventListener("loadedmetadata", () => applyVibeRate(el), true);
    el.addEventListener("pause", () => reportMediaState(false), true);
    el.addEventListener("ratechange", () => {
      if (!applyingRate) {
        setTimeout(() => applyVibeRate(el), 40);
      }
    }, true);

    if (!el.paused) {
      onPlayStart();
    }
  }

  function scanForMedia() {
    const list = document.querySelectorAll("video, audio");
    for (let i = 0; i < list.length; i++) {
      bindMediaElement(list[i]);
    }
  }

  function reportMediaState(force) {
    const el = activeMedia || document.querySelector("video, audio");
    const playing = !!(el && !el.paused && !el.ended);
    let title = "";
    let artist = "";
    try {
      const md = navigator.mediaSession && navigator.mediaSession.metadata;
      if (md) {
        title = String(md.title || "");
        artist = String(md.artist || "");
      }
    } catch (e) {}
    if (!title) {
      const tEl = document.querySelector("ytmusic-player-bar .title, .content-info-wrapper .title");
      if (tEl) title = (tEl.textContent || "").trim();
    }
    if (!artist) {
      const aEl = document.querySelector("ytmusic-player-bar .byline, .content-info-wrapper .subtitle");
      if (aEl) artist = (aEl.textContent || "").trim();
    }
    const key = (playing ? "1" : "0") + "|" + title + "|" + artist + "|" + (dspAttached ? "1" : "0");
    if (!force && key === lastMediaKey) return;
    lastMediaKey = key;
    postToBridge("media", { playing, title, artist, dspAttached });
  }

  function executeMediaAction(cmd) {
    const el = activeMedia || document.querySelector("video, audio");
    if (cmd === "toggle") {
      const btn = document.querySelector("#play-pause-button, ytmusic-player-bar .play-pause-button, button[aria-label*='Odtwórz'], button[aria-label*='Wstrzymaj'], button[aria-label*='Play'], button[aria-label*='Pause']");
      if (btn && typeof btn.click === "function") {
        btn.click();
      } else if (el) {
        if (el.paused) el.play().catch(() => {});
        else el.pause();
      }
    } else if (cmd === "next") {
      const btn = document.querySelector(".next-button, button[aria-label*='Następny'], button[aria-label*='Next']");
      if (btn && typeof btn.click === "function") btn.click();
    } else if (cmd === "prev") {
      const btn = document.querySelector(".previous-button, button[aria-label*='Poprzedni'], button[aria-label*='Previous']");
      if (btn && typeof btn.click === "function") btn.click();
    }
    setTimeout(() => reportMediaState(true), 180);
  }

  // Anti-Interrupt ("Continue watching?") & Instant Ad-Skip maintenance loop
  function runMaintenance() {
    scanForMedia();
    reportMediaState(false);

    if (config.antiInterrupt) {
      // Dismiss YouTube Music's idle-pause confirmation dialog automatically
      const dlg = document.querySelector("ytmusic-you-there-renderer, yt-confirm-dialog-renderer");
      if (dlg) {
        const cs = window.getComputedStyle ? window.getComputedStyle(dlg) : null;
        if (!cs || (cs.display !== "none" && cs.visibility !== "hidden")) {
          const confirmBtn = dlg.querySelector("#confirm-button button, yt-button-renderer button, button");
          if (confirmBtn && typeof confirmBtn.click === "function") {
            confirmBtn.click();
          }
        }
      }
    }

    if (config.adSkip) {
      const player = document.querySelector("#movie_player");
      const adShowing = !!(player && (player.classList.contains("ad-showing") || player.classList.contains("ad-interrupting")));
      const vid = activeMedia || document.querySelector("video");
      if (adShowing) {
        const skipBtn = document.querySelector(
          ".ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern, button[class*='skip-button']"
        );
        if (skipBtn && typeof skipBtn.click === "function") {
          skipBtn.click();
        }
        if (vid) {
          if (adWasMuted === null) adWasMuted = vid.muted;
          vid.muted = true;
          if (isFinite(vid.duration) && vid.duration > 0 && vid.currentTime < vid.duration - 0.3) {
            try { vid.currentTime = vid.duration - 0.1; } catch (e) {}
          }
        }
      } else if (adWasMuted !== null && vid) {
        vid.muted = adWasMuted;
        adWasMuted = null;
      }
    }
  }

  window.addEventListener("message", (ev) => {
    if (ev.source !== window) return;
    const d = ev.data;
    if (!d || d.__tmChannel !== CHANNEL || d.dir !== "to-main") return;
    if (d.type === "dsp_apply" && d.config && typeof d.config === "object") {
      config = Object.assign({}, config, d.config);
      applyDspToNodes();
      reportMediaState(true);
    } else if (d.type === "media_action") {
      executeMediaAction(d.cmd);
    } else if (d.type === "sleep_fade") {
      startSleepFade(d.durationSec);
    } else if (d.type === "sleep_cancel") {
      cancelSleepFade();
    } else if (d.type === "sleep_pause") {
      finishSleepPause();
    }
  });

  // Periodic scan + DOM ready init
  setInterval(runMaintenance, 900);
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", () => {
      applyAudioOnlyClass();
      scanForMedia();
      postToBridge("ready", {});
    }, { once: true });
  } else {
    applyAudioOnlyClass();
    scanForMedia();
    postToBridge("ready", {});
  }
})();
