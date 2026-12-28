#!/usr/bin/env python3
"""techmusic_settings_helper.py - Drop-in TechApps Settings plugin helper for Tech-Music."""

from __future__ import annotations

import json
import os
import urllib.request
from pathlib import Path
from typing import Any, Dict, List

TM_DATA = Path.home() / ".local" / "share" / "harbour-tech-music"
TM_SETTINGS = TM_DATA / "settings.json"
TM_CHANNEL = TM_DATA / "update_channel"
TM_SYS = Path("/usr/share/harbour-tech-music")

EQ_PRESETS: Dict[str, List[float]] = {
    "flat":          [0.0,  0.0,  0.0,  0.0,  0.0],
    "deep_bass":     [6.5,  4.0, -1.0,  1.0,  2.5],
    "vocal_crystal": [-2.0, -0.5,  3.5,  4.5,  2.0],
    "club":          [5.5,  3.0, -1.5,  3.0,  4.5],
    "acoustic":      [2.0,  1.0,  1.5,  2.5,  3.0],
    "late_night":    [3.5,  2.0,  0.0, -2.5, -3.5],
    "lofi_vinyl":    [2.5,  3.5,  1.0, -3.0, -6.5],
}

TM_DEFAULTS: Dict[str, Any] = {
    "dspEnabled": True,
    "preset": "flat",
    "eq": [0.0, 0.0, 0.0, 0.0, 0.0],
    "vibeMode": "normal",
    "spatialAmount": 0.0,
    "normalizer": False,
    "audioOnly": False,
    "antiInterrupt": True,
    "adSkip": True,
    "gpuMode": "auto",
    "sleepTimerDefaultMin": 30,
}


def _read_json(path: Path, default: Any) -> Any:
    try:
        if path.is_file():
            with open(path, "r", encoding="utf-8") as f:
                return json.load(f)
    except Exception:
        pass
    return default


def _write_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def _read_ver() -> str:
    for p in (TM_DATA / "runtime" / "VERSION", TM_SYS / "VERSION"):
        try:
            if p.is_file():
                v = p.read_text(encoding="utf-8").strip()
                if v:
                    return v
        except Exception:
            pass
    return "0.2.0"


def _read_channel() -> str:
    try:
        if TM_CHANNEL.is_file():
            v = TM_CHANNEL.read_text(encoding="utf-8").strip().lower()
            if v in ("stable", "alpha"):
                return v
    except Exception:
        pass
    return "stable"


def _write_channel(channel: str) -> str:
    ch = "alpha" if str(channel).strip().lower() == "alpha" else "stable"
    TM_CHANNEL.parent.mkdir(parents=True, exist_ok=True)
    TM_CHANNEL.write_text(ch + "\n", encoding="utf-8")
    meta = TM_DATA / "update_check.json"
    if meta.is_file():
        try:
            meta.unlink()
        except OSError:
            pass
    return ch


def _is_bridge_alive() -> bool:
    try:
        with urllib.request.urlopen("http://127.0.0.1:19401/state", timeout=0.4) as r:
            return r.status == 200
    except Exception:
        return False


def get_settings() -> Dict[str, Any]:
    raw = _read_json(TM_SETTINGS, {})
    cfg = dict(TM_DEFAULTS)
    cfg["eq"] = list(TM_DEFAULTS["eq"])
    if isinstance(raw, dict):
        if "dspEnabled" in raw:
            cfg["dspEnabled"] = bool(raw["dspEnabled"])
        p = str(raw.get("preset") or "flat").strip().lower()
        if p in EQ_PRESETS or p == "custom":
            cfg["preset"] = p
        eq = raw.get("eq")
        if isinstance(eq, list) and len(eq) == 5:
            cfg["eq"] = [round(max(-12.0, min(12.0, float(x))), 1) for x in eq]
        elif cfg["preset"] in EQ_PRESETS:
            cfg["eq"] = list(EQ_PRESETS[cfg["preset"]])
        vibe = str(raw.get("vibeMode") or "normal").strip().lower()
        if vibe in ("normal", "slowed_reverb", "nightcore", "spatial_3d", "lofi_tape"):
            cfg["vibeMode"] = vibe
        try:
            cfg["spatialAmount"] = round(max(0.0, min(1.0, float(raw.get("spatialAmount", 0.0)))), 2)
        except Exception:
            pass
        for bk in ("normalizer", "audioOnly", "antiInterrupt", "adSkip"):
            if bk in raw:
                cfg[bk] = bool(raw[bk])
        gpu = str(raw.get("gpuMode") or "auto").strip().lower()
        if gpu in ("auto", "accelerated", "safe_gles", "software"):
            cfg["gpuMode"] = gpu
        try:
            cfg["sleepTimerDefaultMin"] = max(5, min(180, int(raw.get("sleepTimerDefaultMin", 30))))
        except Exception:
            pass
    cfg["updateChannel"] = _read_channel()
    cfg["version"] = _read_ver()
    cfg["running"] = _is_bridge_alive()
    return cfg


def save_settings(patch: Dict[str, Any]) -> Dict[str, Any]:
    cur = get_settings()
    for drop in ("version", "running", "updateChannel"):
        cur.pop(drop, None)
    if isinstance(patch, dict):
        if "updateChannel" in patch:
            _write_channel(str(patch["updateChannel"]))
        if "preset" in patch and "eq" not in patch:
            p = str(patch["preset"]).strip().lower()
            if p in EQ_PRESETS:
                cur["preset"] = p
                cur["eq"] = list(EQ_PRESETS[p])
        for k, v in patch.items():
            if k in TM_DEFAULTS:
                if k == "preset" and "eq" not in patch and str(v).strip().lower() in EQ_PRESETS:
                    continue
                cur[k] = v
        if "eq" in patch and "preset" not in patch:
            cur["preset"] = "custom"
    _write_json(TM_SETTINGS, cur)

    try:
        req = urllib.request.Request(
            "http://127.0.0.1:19401/dsp/update",
            data=json.dumps(cur).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        urllib.request.urlopen(req, timeout=0.6).read()
    except Exception:
        pass
    return get_settings()


def get_summary() -> Dict[str, str]:
    tm = get_settings()
    vibe_labels = {
        "normal": "Normal",
        "slowed_reverb": "Slowed+Reverb",
        "nightcore": "Nightcore",
        "spatial_3d": "Spatial 3D",
        "lofi_tape": "Lo-Fi Tape",
    }
    dsp_tag = f"DSP ON • {vibe_labels.get(tm['vibeMode'], 'Normal')}" if tm["dspEnabled"] else "DSP Bypass"
    return {
        "version": tm["version"],
        "summary": dsp_tag + (" • ECO" if tm["audioOnly"] else ""),
    }
