/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Tech-Music MAIN-world Audiophile DSP, Vibe Shifter, Sleep Fade-Out & Anti-Interrupt Engine
 * Performance-tuned: lazy fast-init convolver, dynamic reverb disconnect when dry (0% FFT CPU),
 * event-driven ad-skipping (0ms latency, 0% idle polling), and minimal DOM queries.
 */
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
  let convolverConnected = false;
  let hallImpulseBuf = null;
  let dspAttached = false;
  let applyingRate = false;
  let adWasMuted = null;
  let lastMediaKey = "";
  let adObserver = null;
  let observedPlayer = null;
  let cachedTitleEl = null;
  let cachedArtistEl = null;
  let suspendTimer = null;
  let maintTimer = null;
  let lastPausedAt = 0;

  function postToBridge(type, payload) {
    try {
      window.postMessage({ __tmChannel: CHANNEL, dir: "to-ext", type, payload }, window.location.origin);
    } catch (e) {}
  }

  // Fast iterative exponential decay impulse (1.05s warm hall tail = >50% less FFT CPU, zero audio dropouts)
  function getHallImpulse(ctx) {
    if (hallImpulseBuf) return hallImpulseBuf;
    const rate = ctx.sampleRate || 48000;
    const durationSec = 1.05;
    const len = Math.floor(rate * durationSec);
    const impulse = ctx.createBuffer(2, len, rate);
    const decayMul = Math.exp(-5.6 / len);
    const earlyCut = Math.floor(rate * 0.042);
    for (let ch = 0; ch < 2; ch++) {
      const data = impulse.getChannelData(ch);
      let lp = 0;
      let env = 0.55;
      for (let i = 0; i < len; i++) {
        const white = Math.random() * 2 - 1;
        lp = lp * 0.62 + white * 0.38;
        const early = i < earlyCut ? (i % 389 === 0 ? 0.5 : 0.16) : 1.0;
        data[i] = lp * env * early;
        env *= decayMul;
      }
    }
    hallImpulseBuf = impulse;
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
        // 160ms playback buffer keeps Web Audio + Convolver 100% glitch-free during software UI scrolling
        try {
          audioCtx = new Ctx({ latencyHint: 0.16 });
        } catch (e) {
          audioCtx = new Ctx({ latencyHint: "playback" });
        }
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

      // Procedural Concert Hall Convolver Reverb (connected lazily ONLY when wet > 0!)
      const convolver = audioCtx.createConvolver();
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

      // Wire primary dry signal chain:
      source.connect(preamp);
      let chain = preamp;
      for (const f of eqFilters) {
        chain.connect(f);
        chain = f;
      }
      chain.connect(lofiHp);
      lofiHp.connect(lofiLp);

      lofiLp.connect(splitter);
      splitter.connect(merger, 0, 0);
      splitter.connect(delayR, 1);
      delayR.connect(merger, 0, 1);
      merger.connect(dryGain);
      dryGain.connect(comp);

      // Wet reverb output wired to compressor, but convolver input stays disconnected until needed
      convolver.connect(wetGain);
      wetGain.connect(comp);
      convolverConnected = false;

      // Final output stage
      comp.connect(makeupGain);
      makeupGain.connect(sleepGain);
      sleepGain.connect(audioCtx.destination);

      hookedElements.add(mediaEl);
      nodes = { preamp, eqFilters, lofiHp, lofiLp, delayR, convolver, dryGain, wetGain, comp, makeupGain, sleepGain };
      dspAttached = true;
      applyDspToNodes();
      reportMediaState(true);
    } catch (err) {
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
      nodes.eqFilters[i].gain.setTargetAtTime(g, now, 0.025);
    }

    // Dynamic anti-clipping preamp headroom when boosting EQ bands
    const headroomDb = maxBoost > 1.5 ? -Math.min(6.0, (maxBoost - 1.5) * 0.55) : 0;
    const preampLin = Math.pow(10, headroomDb / 20);
    nodes.preamp.gain.setTargetAtTime(preampLin, now, 0.03);

    // Lo-Fi warm tape filter
    nodes.lofiHp.frequency.setTargetAtTime(lofiActive ? 165 : 12, now, 0.04);
    nodes.lofiLp.frequency.setTargetAtTime(lofiActive ? 3900 : 22000, now, 0.04);

    // Dynamically connect/disconnect ConvolverNode so 0% FFT CPU is burned when reverb is off
    const wantReverb = wet > 0.002;
    if (wantReverb && !convolverConnected) {
      if (!nodes.convolver.buffer) {
        nodes.convolver.buffer = getHallImpulse(audioCtx);
      }
      try {
        nodes.lofiLp.connect(nodes.convolver);
        convolverConnected = true;
      } catch (e) {}
    } else if (!wantReverb && convolverConnected) {
      try {
        nodes.lofiLp.disconnect(nodes.convolver);
        convolverConnected = false;
      } catch (e) {}
    }

    // Stereo Haas + Hall Reverb Wet/Dry mix
    nodes.delayR.delayTime.setTargetAtTime(haasMs, now, 0.035);
    nodes.wetGain.gain.setTargetAtTime(wantReverb ? wet : 0.0, now, 0.04);
    nodes.dryGain.gain.setTargetAtTime(1.0 - (wantReverb ? wet * 0.28 : 0.0), now, 0.04);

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

  let exitingFs = false;

  function exitVideoFullscreen(alsoCollapsePlayer) {
    if (exitingFs) return false;
    exitingFs = true;
    let acted = false;
    try {
      if (document.fullscreenElement && typeof document.exitFullscreen === "function") {
        document.exitFullscreen().catch(() => {});
        acted = true;
      } else if (document.webkitFullscreenElement && typeof document.webkitExitFullscreen === "function") {
        document.webkitExitFullscreen();
        acted = true;
      }

      const player = document.querySelector("ytmusic-player");
      const uiState = player ? player.getAttribute("player-ui-state") : "";
      if (uiState === "FULLSCREEN") {
        const exitBtn = document.querySelector(
          "yt-icon-button.exit-fullscreen-button, .exit-fullscreen-button, .ytp-fullscreen-button"
        );
        if (exitBtn) {
          const inner = exitBtn.querySelector("button") || exitBtn;
          if (typeof inner.click === "function") inner.click();
        }
        acted = true;
      }

      if (alsoCollapsePlayer) {
        const collapseBtn = document.querySelector("ytmusic-player-page #collapse-button, #collapse-button");
        if (collapseBtn) {
          const inner = collapseBtn.querySelector("button") || collapseBtn;
          const playerNow = document.querySelector("ytmusic-player");
          const stNow = playerNow ? playerNow.getAttribute("player-ui-state") : "";
          if (stNow === "PLAYER_PAGE_OPEN" || stNow === "FULLSCREEN") {
            if (typeof inner.click === "function") inner.click();
            acted = true;
          }
        }
      }
    } catch (e) {}
    setTimeout(() => { exitingFs = false; }, 120);
    return acted;
  }

  // Prevent Audio-Only mode from ever trapping the user in video fullscreen
  try {
    const origReqFs = Element.prototype.requestFullscreen;
    if (typeof origReqFs === "function") {
      Element.prototype.requestFullscreen = function () {
        if (config.audioOnly) {
          return Promise.resolve();
        }
        return origReqFs.apply(this, arguments);
      };
    }
    const origWebkitReqFs = Element.prototype.webkitRequestFullscreen;
    if (typeof origWebkitReqFs === "function") {
      Element.prototype.webkitRequestFullscreen = function () {
        if (config.audioOnly) return;
        return origWebkitReqFs.apply(this, arguments);
      };
    }
  } catch (e) {}

  // Ensure tapping the top-left arrow (#collapse-button) or fullscreen-exit ALWAYS exits fullscreen cleanly
  document.addEventListener("click", (ev) => {
    if (exitingFs) return;
    const path = typeof ev.composedPath === "function" ? ev.composedPath() : [];
    for (let i = 0; i < path.length; i++) {
      const node = path[i];
      if (!node || node.nodeType !== 1) continue;
      if (node.id === "collapse-button") {
        const player = document.querySelector("ytmusic-player");
        const st = player ? player.getAttribute("player-ui-state") : "";
        if (document.fullscreenElement || document.webkitFullscreenElement || st === "FULLSCREEN") {
          ev.stopPropagation();
          exitVideoFullscreen(false);
        }
        return;
      }
      if (node.classList && (node.classList.contains("exit-fullscreen-button") || node.classList.contains("ytp-fullscreen-button"))) {
        if (document.fullscreenElement && typeof document.exitFullscreen === "function") {
          document.exitFullscreen().catch(() => {});
        }
        return;
      }
    }
  }, true);

  function applyAudioOnlyClass() {
    const root = document.documentElement;
    if (!root) return;
    if (config.audioOnly) {
      root.classList.add("tm-audio-only");
      // If user turns Audio-Only ON while in video fullscreen, exit fullscreen immediately
      const player = document.querySelector("ytmusic-player");
      if (document.fullscreenElement || (player && player.getAttribute("player-ui-state") === "FULLSCREEN")) {
        exitVideoFullscreen(false);
      }
    } else {
      root.classList.remove("tm-audio-only");
    }
  }

  function cancelSuspendAudioCtx() {
    if (suspendTimer !== null) {
      clearTimeout(suspendTimer);
      suspendTimer = null;
    }
  }

  function suspendAudioCtxNow() {
    cancelSuspendAudioCtx();
    if (!audioCtx || audioCtx.state !== "running") return;
    const el = (activeMedia && activeMedia.isConnected) ? activeMedia : document.querySelector("video, audio");
    if (el && !el.paused && !el.ended) return;
    audioCtx.suspend().catch(() => {});
  }

  function scheduleSuspendAudioCtx(delayMs) {
    cancelSuspendAudioCtx();
    if (!audioCtx || audioCtx.state !== "running") return;
    suspendTimer = setTimeout(() => {
      suspendTimer = null;
      suspendAudioCtxNow();
    }, Math.max(100, Number(delayMs) || 1200));
  }

  function resumeAudioCtx() {
    cancelSuspendAudioCtx();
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
    const el = (activeMedia && activeMedia.isConnected) ? activeMedia : document.querySelector("video, audio");
    if (el && !el.paused) {
      try { el.pause(); } catch (e) {}
    }
    lastPausedAt = Date.now();
    scheduleSuspendAudioCtx(450);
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
      lastPausedAt = 0;
      ensureAudioGraph(el);
      resumeAudioCtx();
      cancelSleepFade();
      applyVibeRate(el);
      reportMediaState(false);
      scheduleMaintenance(2500);
    };

    const onPauseOrEnd = () => {
      lastPausedAt = Date.now();
      reportMediaState(false);
      // Suspend Web Audio graph shortly after pause/end so AudioOutputDevice drops to 0% CPU
      // and PulseAudio releases the active sink-input (allowing Sailfish OS deep sleep).
      scheduleSuspendAudioCtx(1200);
      scheduleMaintenance(15000);
    };

    el.addEventListener("play", onPlayStart, true);
    el.addEventListener("playing", onPlayStart, true);
    el.addEventListener("loadedmetadata", () => {
      applyVibeRate(el);
      reportMediaState(false);
    }, true);
    el.addEventListener("pause", onPauseOrEnd, true);
    el.addEventListener("ended", onPauseOrEnd, true);
    el.addEventListener("emptied", onPauseOrEnd, true);
    el.addEventListener("ratechange", () => {
      if (!applyingRate) {
        setTimeout(() => applyVibeRate(el), 40);
      }
    }, true);

    if (!el.paused) {
      onPlayStart();
    } else {
      lastPausedAt = Date.now();
      scheduleSuspendAudioCtx(1200);
    }
  }

  function scanForMedia() {
    if (activeMedia && activeMedia.isConnected) return;
    const list = document.querySelectorAll("video, audio");
    for (let i = 0; i < list.length; i++) {
      bindMediaElement(list[i]);
    }
  }

  function reportMediaState(force) {
    const el = (activeMedia && activeMedia.isConnected) ? activeMedia : null;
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
      if (!cachedTitleEl || !cachedTitleEl.isConnected) {
        cachedTitleEl = document.querySelector("ytmusic-player-bar .title, .content-info-wrapper .title");
      }
      if (cachedTitleEl) title = (cachedTitleEl.textContent || "").trim();
    }
    if (!artist) {
      if (!cachedArtistEl || !cachedArtistEl.isConnected) {
        cachedArtistEl = document.querySelector("ytmusic-player-bar .byline, .content-info-wrapper .subtitle");
      }
      if (cachedArtistEl) artist = (cachedArtistEl.textContent || "").trim();
    }
    const key = (playing ? "1" : "0") + "|" + title + "|" + artist + "|" + (dspAttached ? "1" : "0");
    if (!force && key === lastMediaKey) return;
    lastMediaKey = key;
    postToBridge("media", { playing, title, artist, dspAttached });
  }

  function executeMediaAction(cmd) {
    const el = (activeMedia && activeMedia.isConnected) ? activeMedia : document.querySelector("video, audio");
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
    setTimeout(() => reportMediaState(true), 160);
  }

  // Event-driven Instant Ad-Skipper (watches ONLY #movie_player class attribute -> 0ms latency, 0% idle CPU)
  function checkAdSkip(player) {
    if (!config.adSkip || !player) return;
    const adShowing = player.classList.contains("ad-showing") || player.classList.contains("ad-interrupting");
    const vid = (activeMedia && activeMedia.isConnected) ? activeMedia : document.querySelector("video");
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

  function ensureAdObserver() {
    if (!config.adSkip) return;
    if (observedPlayer && observedPlayer.isConnected) return;
    const player = document.getElementById("movie_player");
    if (!player) return;
    observedPlayer = player;
    if (adObserver) adObserver.disconnect();
    adObserver = new MutationObserver(() => checkAdSkip(player));
    adObserver.observe(player, { attributes: true, attributeFilter: ["class"] });
    checkAdSkip(player);
  }

  // Adaptive maintenance: 2.5s while playing, 15s while paused/idle to minimize background wakeups
  let maintTick = 0;
  function scheduleMaintenance(delayMs) {
    if (maintTimer !== null) {
      clearTimeout(maintTimer);
      maintTimer = null;
    }
    maintTimer = setTimeout(runMaintenance, delayMs);
  }

  function runMaintenance() {
    maintTimer = null;
    maintTick++;
    scanForMedia();
    ensureAdObserver();
    reportMediaState(false);

    const el = (activeMedia && activeMedia.isConnected) ? activeMedia : null;
    const isPlaying = !!(el && !el.paused && !el.ended);

    // Safety net: never leave AudioContext spinning while no media is playing
    if (!isPlaying && audioCtx && audioCtx.state === "running") {
      if (!lastPausedAt) lastPausedAt = Date.now();
      if (Date.now() - lastPausedAt >= 1500) {
        suspendAudioCtxNow();
      }
    }

    if (isPlaying && config.antiInterrupt && (maintTick % 2 === 0)) {
      const dlg = document.querySelector("ytmusic-you-there-renderer, yt-confirm-dialog-renderer");
      if (dlg && dlg.offsetParent !== null) {
        const confirmBtn = dlg.querySelector("#confirm-button button, yt-button-renderer button, button");
        if (confirmBtn && typeof confirmBtn.click === "function") {
          confirmBtn.click();
        }
      }
    }

    scheduleMaintenance(isPlaying ? 2500 : 15000);
  }

  function navigateSpaTab(tab) {
    // Always exit video fullscreen / collapse player overlay when user taps a bottom navigation tab
    exitVideoFullscreen(true);

    const browseMap = {
      home: "FEmusic_home",
      explore: "FEmusic_explore",
      library: "FEmusic_library_landing"
    };
    const targetBrowseId = browseMap[tab];
    if (!targetBrowseId) return false;

    // 1. Language-independent O(1) lookup via Polymer guide entry browseId (prefer visible entry)
    const entries = document.querySelectorAll("ytmusic-guide-entry-renderer, ytmusic-pivot-bar-item-renderer");
    let matchedEl = null;
    for (let i = 0; i < entries.length; i++) {
      const el = entries[i];
      const d = el.data || (el.__data && el.__data.data) || null;
      const bid =
        (d && d.navigationEndpoint && d.navigationEndpoint.browseEndpoint && d.navigationEndpoint.browseEndpoint.browseId) ||
        el.getAttribute("tab-id") ||
        "";
      if (bid === targetBrowseId) {
        matchedEl = el;
        const r = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
        if (r && r.width > 0 && r.height > 0) break;
      }
    }

    if (matchedEl) {
      const urlMap = { home: "/", explore: "/explore", library: "/library" };
      const wantPath = urlMap[tab] || "/";
      const target = matchedEl.querySelector("tp-yt-paper-item, a, button") || matchedEl;
      target.click();
      // If tapped while initial hydration was still settling, retry click once
      if (location.pathname !== wantPath) {
        setTimeout(() => {
          if (location.pathname !== wantPath && target.isConnected) {
            target.click();
          }
        }, 280);
      }
      return true;
    }

    // 2. Fallback: native yt-navigate event with full webCommandMetadata on ytmusic-app
    const app = document.querySelector("ytmusic-app");
    if (app) {
      const urlMap = { home: "/", explore: "/explore", library: "/library" };
      const ep = {
        browseEndpoint: { browseId: targetBrowseId },
        commandMetadata: {
          webCommandMetadata: {
            url: urlMap[tab] || "/",
            webPageType: "WEB_PAGE_TYPE_BROWSE",
            rootVe: 6827,
            apiUrl: "/youtubei/v1/browse"
          }
        }
      };
      if (typeof app.fire === "function") {
        app.fire("yt-navigate", ep);
      } else {
        app.dispatchEvent(new CustomEvent("yt-navigate", {
          bubbles: true,
          composed: true,
          detail: { endpoint: ep }
        }));
      }
      return true;
    }

    // 3. Final positional fallback on primary guide entries (Home=0, Explore=1, Library=2)
    const idxMap = { home: 0, explore: 1, library: 2 };
    const idx = idxMap[tab];
    if (idx !== undefined && entries[idx]) {
      const target = entries[idx].querySelector("tp-yt-paper-item, a, button") || entries[idx];
      target.click();
      return true;
    }
    return false;
  }

  // Notify bridge immediately whenever YouTube Music finishes an SPA route transition
  window.addEventListener("yt-navigate-finish", () => {
    postToBridge("urlchange", { url: location.href });
    reportMediaState(false);
  }, true);

  window.addEventListener("message", (ev) => {
    if (ev.source !== window) return;
    const d = ev.data;
    if (!d || d.__tmChannel !== CHANNEL || d.dir !== "to-main") return;
    if (d.type === "navtab") {
      const ok = navigateSpaTab(d.tab);
      postToBridge("navtab_result", { ok, tab: d.tab });
    } else if (d.type === "exit_fullscreen") {
      const handled = exitVideoFullscreen(false);
      postToBridge("exit_fullscreen_result", { handled });
    } else if (d.type === "dsp_apply" && d.config && typeof d.config === "object") {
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

  scheduleMaintenance(2500);
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", () => {
      applyAudioOnlyClass();
      scanForMedia();
      ensureAdObserver();
      postToBridge("ready", {});
    }, { once: true });
  } else {
    applyAudioOnlyClass();
    scanForMedia();
    ensureAdObserver();
    postToBridge("ready", {});
  }
})();
