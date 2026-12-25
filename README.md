# Tech-Music

Standalone OLED-first Sailfish OS Music Client powered by Tech-Web's Chromium Ozone-Wayland engine, featuring a real-time **Audiophile DSP & Vibe Shifter** audio processor and unified **Sailfish OS Settings → System → TechApps** integration.

## Key Features

- **Frameless Native OLED Shell (`--kiosk` Wayland Compositor):** Zero desktop chrome, zero *"Press Esc to exit full screen"* overlay, 1:1 touch coordinate scaling, and a 5-tab OLED bottom bar (*Home • Explore • Library • Search • DSP*).
- **Audiophile DSP & Vibe Shifter (`dsp.js`):**
  - Real-time 5-band parametric equalizer (`60 Hz`, `230 Hz`, `910 Hz`, `3.6 kHz`, `14 kHz`) with 7 presets (*Flat*, *Deep Bass*, *Vocal Crystal*, *Club*, *Acoustic*, *Late Night*, *Lo-Fi Vinyl*) and dynamic anti-clipping headroom.
  - **Vibe Shifter:** *Normal*, *Slowed + Reverb (0.85x)*, *Nightcore (1.20x)*, *Spatial 3D Hall* (Haas stereo widener + procedural concert hall convolver), and *Lo-Fi Tape (0.94x)*.
  - Loudness normalizer / soft-limiter (`DynamicsCompressorNode`).
  - Sleep Timer (`15 / 30 / 45 / 60 min`) with smooth 10-second audio fade-out.
  - Audio-Only OLED battery saver mode, automatic dismissal of idle *"Continue watching?"* prompts, and automatic ad skipping.
- **Unified Sailfish OS Settings (`Settings → System → TechApps`):** Automatically installs the pluggable TechApps System Settings hub (with custom Silica microchip icon) and registers Tech-Music's live-synced settings plugin. Other Tech suite apps (*Tech-Web*, *Tech-Calendar*, etc.) plug into the same hub automatically.
- **Adaptive Performance:** Reads GPU profile with automatic crash recovery (`accelerated → safe_gles → software`), RAM-aware V8 heap sizing, and automatic MV3 Service Worker cache invalidation.

## Installation

Requires **Tech-Web** Chromium engine installed on your Sailfish OS device.

```sh
# Directly on phone
devel-su ./install.sh

# Or from PC over SSH
./install.sh root@192.168.100.121
```

## License

GPL-3.0-or-later
