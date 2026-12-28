<p align="center">
  <img src="icons/harbour-tech-music-512.png" alt="Tech-Music Icon" width="128" />
</p>

<h1 align="center">Tech-Music (Alpha)</h1>

<p align="center">
  <strong>Standalone OLED Sailfish OS Music Client with Audiophile DSP &amp; Vibe Shifter — Alpha Test Channel</strong><br/>
  Frameless Kiosk Wayland Shell &bull; 5-Band Parametric EQ &bull; Vibe Shifter &bull; Sleep Fade-Out &bull; Unified TechApps System Settings
</p>

> **Alpha Channel Notice (`v0.2.2-alpha.1`):** This repository hosts early test builds and critical engineering work for **Tech-Music**. For verified stable releases, see [ihusky02/Tech-Music](https://github.com/ihusky02/Tech-Music).

> [!IMPORTANT]
> ### Critical Fixes in `v0.2.2-alpha.1` — Battery Drain, 100% Idle Audio CPU & Clean Chromium Shutdown
> - **Fixed Critical 100% Idle CPU Burn & Blocked Deep Sleep in DSP Engine (`dsp.js`):** Previously, the Web Audio `AudioContext` remained `"running"` indefinitely after playback was paused or ended, causing Chromium's `AudioOutputDevice` thread to spin ~100% of a CPU core continuously on silent IIR filter buffers while holding an active uncorked PulseAudio stream (`mce_cpu_keepalive` / no deep sleep). `dsp.js` now automatically calls `audioCtx.suspend()` 1.2 s after `pause` / `ended` / `emptied` (and 450 ms after Sleep Timer pause), dropping idle audio CPU to **0%** and releasing PulseAudio immediately while resuming seamlessly on `play`, plus slowing background maintenance from 2.5 s to 15 s when paused.
> - **Guaranteed Clean Window Shutdown (`hostWin.onClosing`):** Added an explicit `onClosing` handler in `techmusic-compositor.qml` that forwards `sendClose()` to Chromium and calls `Qt.quit()`, preventing hidden background sessions after closing Tech-Music in Sailfish OS Lipstick.
> - **Zero-Polling Compositor Exit Watcher & Full Mount-Namespace Process Teardown (`techmusic-launch.sh`):** Added a zero-polling compositor-exit watcher and complete per-session mount-namespace (`unshare -m` / `/proc/<pid>/ns/mnt`) cleanup (`SIGTERM` with 2 s graceful profile flush -> `SIGKILL`), terminating **100% of Chromium processes** (browser, renderers, zygotes, GPU, `AudioService`, and reparented `chrome_crashpad_handler`) immediately on exit, and guarding GPU crash fallback when the compositor is already closed.
> - **Bridge Stability & Alpha Channel Selector:** Silenced `BrokenPipeError` tracebacks in `techmusic-bridge.py` to prevent log-file disk wakeups and added a Stable / Alpha update-channel selector in **Settings → System → TechApps → Tech-Music**.

---

## Overview

**Tech-Music** (`harbour-tech-music`) is a standalone, OLED-first music client for Sailfish OS powered by **Tech-Web**'s sandboxed Chromium Ozone-Wayland runtime. It delivers a frameless mobile player shell with zero desktop chrome, zero *"Press Esc to exit full screen"* overlays, a real-time **Audiophile DSP & Vibe Shifter** audio engine, and seamless integration into Sailfish OS System Settings via **TechApps**.

## Key Features

- **Frameless Native OLED Shell (`--kiosk` Wayland Compositor):** Eliminates Chromium's *"Press Esc to exit full screen"* bubble (double-layered with Wayland subsurface toast filtering), maps touch coordinates 1:1, and provides a 5-tab OLED bottom navigation bar (*Home • Explore • Library • Search • DSP*).
- **Audiophile DSP & Vibe Shifter (`dsp.js`):**
  - Real-time 5-band parametric equalizer (`60 Hz`, `230 Hz`, `910 Hz`, `3.6 kHz`, `14 kHz`) with 7 presets (*Flat*, *Deep Bass*, *Vocal Crystal*, *Club*, *Acoustic*, *Late Night*, *Lo-Fi Vinyl*) and dynamic anti-clipping headroom.
  - **Vibe Shifter:** Switch live between *Normal*, *Slowed + Reverb (0.85x)*, *Nightcore (1.20x)*, *Spatial 3D Hall* (Haas stereo widener + procedural concert hall convolver), and *Lo-Fi Tape (0.94x)*.
  - Loudness normalizer and peak soft-limiter (`DynamicsCompressorNode`).
  - Sleep Timer (`15 / 30 / 45 / 60 min`) with smooth 10-second audio fade-out.
  - Audio-Only OLED battery saver mode, automatic dismissal of idle *"Continue watching?"* prompts, and automatic ad skipping.
- **Adaptive Performance & Smoothness:**
  - Single-pass consolidated launcher bootstrap with incremental extension/QML sync and high-resolution Wayland socket readiness (cutting cold startup time by ~50%).
  - Bounded `500×1032 @ 2x` Retina Wayland surface sizing with one-shot initial sync, lazy-loaded DSP Studio sheet, and persistent `HTTP/1.1` (`TCP_NODELAY`) bridge with debounced disk writes.
  - Native SPA bottom-tab navigation (`Home • Explore • Library • Search`) without full page reloads, idle-throttled incremental DOM scrubbing, event-driven ad skipping, and CSS containment / off-screen shelf skipping (`content-visibility: auto`) with software-friendly OLED styling.
  - Glitch-free audio pipeline tuned for mobile CPU loads (`160 ms` PulseAudio & Web Audio playback buffering, dynamic lazy `ConvolverNode` disconnect when reverb is inactive, and balanced software raster threading), plus reliable fullscreen exit and Audio-Only fullscreen protection.
  - Adaptive GPU profile with automatic crash recovery (`accelerated → safe_gles → software`), RAM-aware V8 heap sizing, atomic keyboard Enter submission, Backspace hold-to-repeat, and automatic MV3 Service Worker cache invalidation.

## Unified Sailfish OS Settings (`Settings → System → TechApps`)

All apps in the Tech suite share a single, modular Sailfish OS System Settings hub (**Settings → System → TechApps**) featuring a custom Ambience-aware Silica microchip and circuit-trace icon — avoiding separate cluttered settings entries for every app.

- **Installed automatically with any Tech app:** Regardless of which Tech suite application you install first (**Tech-Music**, **Tech-Web**, **Tech-Calendar**, or future Tech apps), the installer automatically deploys the shared **TechApps** System Settings hub (`HUB_VERSION`-guarded so older packages never downgrade a newer hub).
- **Automatic plug-in registration:** Each Tech app registers its own drop-in manifest and dedicated Silica settings page inside `/usr/share/techapps-settings/apps.d/`. Every subsequent Tech app you install plugs straight into the same **TechApps** hub automatically.
- **Live DSP synchronization:** Changes made inside **Settings → System → TechApps → Tech-Music** apply live to a running Tech-Music session without restarting playback.
- **Complete Clean Uninstaller ([`uninstall.sh`](uninstall.sh)):** Built-in one-command uninstaller that cleanly removes all system files, TechApps plugin, Wayland runtime sockets, and per-user profiles/settings/cache, with an optional `--keep-data` mode.

## Installation

Requires **Tech-Web** Chromium engine installed on your Sailfish OS device.

```bash
# Directly on phone
devel-su ./install.sh

# Or from PC over SSH
./install.sh root@192.168.100.121
```

## Complete Uninstall (`uninstall.sh`)

Every installation includes a built-in clean uninstaller ([`uninstall.sh`](uninstall.sh)) installed to `/usr/share/harbour-tech-music/uninstall.sh`. By default it stops any running Tech-Music processes and removes **everything** — system files, launcher symlink, desktop entries, icons, the TechApps Settings plugin (plus the shared TechApps hub if no other TechApps remain), and all per-user login profiles, DSP settings, and cache (`~/.local/share/harbour-tech-music`, `~/.config/*`, `~/.cache/*`).

```bash
# Complete clean uninstall directly on Sailfish OS (removes app + all user profiles/settings/cache):
devel-su sh /usr/share/harbour-tech-music/uninstall.sh

# Or from the cloned repository (local or remote over SSH):
devel-su sh uninstall.sh
sh uninstall.sh defaultuser@192.168.2.15

# Remove only system files while preserving your login profile and DSP settings:
devel-su sh /usr/share/harbour-tech-music/uninstall.sh --keep-data
```

## Built with AI & Vibe Coding

**Tech-Music** is built collaboratively through human-guided vibe coding with **Antigravity (Google DeepMind)** and tested directly on real Sailfish OS hardware.

## License

Licensed under **GPL-3.0-or-later** — see [`LICENSE`](LICENSE).
