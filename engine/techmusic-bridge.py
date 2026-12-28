#!/usr/bin/env python3
"""techmusic-bridge.py - Low-latency event-driven local HTTP/1.1 bridge for Tech-Music (Sailfish OS).

Binds strictly to 127.0.0.1:19401 (separate from Tech-Web browser).
Handles:
- Wayland compositor <-> MV3 extension command/state/focus sync over persistent HTTP/1.1 + TCP_NODELAY
- Persistent Audiophile DSP & Vibe Shifter settings (~/.local/share/harbour-tech-music/settings.json)
  with async debounced flash writes so EQ/Spatial drags respond in <1ms
- Live settings.json file watcher (changes from Sailfish Settings > TechApps apply live without restart!)
- Sleep Timer with smooth 10-second Web Audio fade-out
- Hardened one-tap Tech-Message SMS OTP handoff
"""

from __future__ import annotations

import atexit
import http.server
import json
import os
import re
import signal
import socket
import stat
import sys
import threading
import time
import urllib.parse
from typing import Any, Dict, List, Optional

# Immutable Tech Suite package identifier — DO NOT CHANGE across releases
TECH_APP_ID = "tech.music.com.pl"

DATA_DIR = os.path.expanduser("~/.local/share/harbour-tech-music")
SETTINGS_PATH = os.path.join(DATA_DIR, "settings.json")

OTP_HANDOFF_PATH = os.path.expanduser("~/.local/share/harbour-tech-message/otp_handoff.json")
OTP_HANDOFF_LEGACY_PATH = os.path.expanduser("~/.local/share/harbour-fishmessage/otp_handoff.json")
OTP_HANDOFF_PATHS = (OTP_HANDOFF_PATH, OTP_HANDOFF_LEGACY_PATH)
OTP_MAX_BYTES = 512
OTP_MAX_TTL_SECONDS = 120
_OTP_STRICT_RE = re.compile(r"^[0-9]{4,8}$")
_OTP_SENDER_CLEAN_RE = re.compile(r"[^A-Za-z0-9 ._-]+")

EQ_PRESETS: Dict[str, List[float]] = {
    "flat":          [0.0,  0.0,  0.0,  0.0,  0.0],
    "deep_bass":     [6.5,  4.0, -1.0,  1.0,  2.5],
    "vocal_crystal": [-2.0, -0.5,  3.5,  4.5,  2.0],
    "club":          [5.5,  3.0, -1.5,  3.0,  4.5],
    "acoustic":      [2.0,  1.0,  1.5,  2.5,  3.0],
    "late_night":    [3.5,  2.0,  0.0, -2.5, -3.5],
    "lofi_vinyl":    [2.5,  3.5,  1.0, -3.0, -6.5],
}

VALID_VIBES = ("normal", "slowed_reverb", "nightcore", "spatial_3d", "lofi_tape")
VALID_GPU_MODES = ("auto", "accelerated", "safe_gles", "software")

DEFAULT_SETTINGS: Dict[str, Any] = {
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


def sanitize_settings(raw: Any) -> Dict[str, Any]:
    out = dict(DEFAULT_SETTINGS)
    out["eq"] = list(DEFAULT_SETTINGS["eq"])
    if not isinstance(raw, dict):
        return out

    if "dspEnabled" in raw:
        out["dspEnabled"] = bool(raw["dspEnabled"])

    preset = str(raw.get("preset") or out["preset"]).strip().lower()
    if preset in EQ_PRESETS or preset == "custom":
        out["preset"] = preset

    eq_raw = raw.get("eq")
    if isinstance(eq_raw, list) and len(eq_raw) == 5:
        cleaned_eq: List[float] = []
        for v in eq_raw:
            try:
                fv = float(v)
            except Exception:
                fv = 0.0
            cleaned_eq.append(round(max(-12.0, min(12.0, fv)), 1))
        out["eq"] = cleaned_eq
    elif out["preset"] in EQ_PRESETS:
        out["eq"] = list(EQ_PRESETS[out["preset"]])

    vibe = str(raw.get("vibeMode") or out["vibeMode"]).strip().lower()
    if vibe in VALID_VIBES:
        out["vibeMode"] = vibe

    try:
        sp = float(raw.get("spatialAmount", out["spatialAmount"]))
        out["spatialAmount"] = round(max(0.0, min(1.0, sp)), 2)
    except Exception:
        pass

    for bk in ("normalizer", "audioOnly", "antiInterrupt", "adSkip"):
        if bk in raw:
            out[bk] = bool(raw[bk])

    gpu = str(raw.get("gpuMode") or out["gpuMode"]).strip().lower()
    if gpu in VALID_GPU_MODES:
        out["gpuMode"] = gpu

    try:
        st_def = int(raw.get("sleepTimerDefaultMin", out["sleepTimerDefaultMin"]))
        out["sleepTimerDefaultMin"] = max(5, min(180, st_def))
    except Exception:
        pass

    return out


def load_settings_from_disk() -> Dict[str, Any]:
    try:
        if os.path.isfile(SETTINGS_PATH):
            with open(SETTINGS_PATH, "r", encoding="utf-8") as f:
                return sanitize_settings(json.load(f))
    except Exception:
        pass
    return sanitize_settings({})


def save_settings_to_disk(cfg: Dict[str, Any]) -> float:
    os.makedirs(DATA_DIR, exist_ok=True)
    tmp = SETTINGS_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=2)
    os.replace(tmp, SETTINGS_PATH)
    try:
        return os.path.getmtime(SETTINGS_PATH)
    except OSError:
        return time.time()


def _unlink_otp_safely() -> None:
    for path in OTP_HANDOFF_PATHS:
        try:
            if os.path.lexists(path):
                os.unlink(path)
        except OSError:
            pass


def read_validated_otp() -> Optional[Dict[str, Any]]:
    for otp_path in OTP_HANDOFF_PATHS:
        try:
            st = os.lstat(otp_path)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode) or stat.S_ISLNK(st.st_mode):
            continue
        if st.st_uid != os.getuid() or st.st_size <= 0 or st.st_size > OTP_MAX_BYTES:
            continue
        try:
            with open(otp_path, "rb") as f:
                raw = f.read(OTP_MAX_BYTES + 1)
            if len(raw) > OTP_MAX_BYTES:
                continue
            data = json.loads(raw.decode("ascii"))
        except Exception:
            continue
        if not isinstance(data, dict) or data.get("v") != 1:
            continue
        code = data.get("code")
        if not isinstance(code, str) or not _OTP_STRICT_RE.fullmatch(code):
            continue
        try:
            ts = int(data.get("ts") or 0)
            ttl = min(OTP_MAX_TTL_SECONDS, max(10, int(data.get("ttl") or OTP_MAX_TTL_SECONDS)))
        except Exception:
            continue
        age = int(time.time()) - ts
        if age < -10 or age > ttl:
            continue
        sender = _OTP_SENDER_CLEAN_RE.sub("", str(data.get("sender") or "")).strip()[:24] or "SMS"
        return {"code": code, "sender": sender, "ts": ts, "remainingSec": max(0, ttl - max(0, age))}
    return None


class MusicControlState:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.cmd_cond = threading.Condition(self.lock)
        self.ui_cond = threading.Condition(self.lock)
        self.ui_ver = 1
        self.commands: List[Dict[str, Any]] = []
        self.state: Dict[str, Any] = {
            "ok": True,
            "url": "https://music.youtube.com/",
            "title": "Tech-Music",
            "activeTab": "home",
            "raiseSeq": 0,
        }
        self.focus: Dict[str, Any] = {
            "ok": True,
            "focused": False,
            "placeholder": "",
            "isPassword": False,
            "seq": 0,
        }
        self.media: Dict[str, Any] = {
            "ok": True,
            "playing": False,
            "title": "",
            "artist": "",
            "dspAttached": False,
        }
        self.dsp: Dict[str, Any] = load_settings_from_disk()
        self._settings_mtime: float = 0.0
        self._disk_dirty: bool = False
        self._save_timer: Optional[threading.Timer] = None
        try:
            if os.path.isfile(SETTINGS_PATH):
                self._settings_mtime = os.path.getmtime(SETTINGS_PATH)
            else:
                self._settings_mtime = save_settings_to_disk(self.dsp)
        except OSError:
            pass

        self.sleep_ends_at: float = 0.0
        self.sleep_total_min: int = 0
        self._sleep_fade_sent: bool = False
        self._last_sleep_bucket: int = -1

        self._last_otp_sig = ""
        self._otp_cached: Dict[str, Any] = {"ok": True, "hasOtp": False, "code": "", "sender": ""}
        atexit.register(self.flush_settings_sync)
        threading.Thread(target=self._background_watcher, daemon=True).start()

    def _notify_ui_locked(self) -> None:
        self.ui_ver += 1
        self.ui_cond.notify_all()

    def _schedule_disk_save_locked(self) -> None:
        self._disk_dirty = True
        if self._save_timer is not None:
            self._save_timer.cancel()
        t = threading.Timer(0.35, self.flush_settings_sync)
        t.daemon = True
        self._save_timer = t
        t.start()

    def flush_settings_sync(self) -> None:
        with self.lock:
            if not self._disk_dirty:
                return
            snapshot = dict(self.dsp)
            self._disk_dirty = False
            self._save_timer = None
        try:
            mt = save_settings_to_disk(snapshot)
            with self.lock:
                self._settings_mtime = mt
        except OSError:
            pass

    def _sleep_snapshot_locked(self, now: Optional[float] = None) -> Dict[str, Any]:
        t = time.time() if now is None else now
        if self.sleep_ends_at <= 0:
            return {"active": False, "remainingSec": 0, "totalMin": 0}
        rem = max(0, int(round(self.sleep_ends_at - t)))
        return {"active": rem > 0, "remainingSec": rem, "totalMin": self.sleep_total_min}

    def _background_watcher(self) -> None:
        while True:
            # 1. Watch Tech-Message OTP handoff
            otp = read_validated_otp()
            if otp:
                sig = f"{otp['code']}|{otp['sender']}|{otp['ts']}"
                obj: Dict[str, Any] = {"ok": True, "hasOtp": True, **otp}
            else:
                sig = ""
                obj = {"ok": True, "hasOtp": False, "code": "", "sender": ""}
            with self.lock:
                if sig != self._last_otp_sig:
                    self._last_otp_sig = sig
                    self._otp_cached = obj
                    self._notify_ui_locked()

            # 2. Watch settings.json for external edits (e.g. from Sailfish Settings > TechApps!)
            try:
                if not self._disk_dirty and os.path.isfile(SETTINGS_PATH):
                    mt = os.path.getmtime(SETTINGS_PATH)
                    if mt > self._settings_mtime + 0.01:
                        new_cfg = load_settings_from_disk()
                        with self.cmd_cond:
                            self._settings_mtime = mt
                            if new_cfg != self.dsp:
                                self.dsp = new_cfg
                                self.commands.append({"action": "dsp_apply", "config": dict(self.dsp)})
                                if len(self.commands) > 64:
                                    self.commands = self.commands[-64:]
                                self.cmd_cond.notify_all()
                                self._notify_ui_locked()
            except OSError:
                pass

            # 3. Manage Sleep Timer countdown & smooth 10-second fade-out
            now = time.time()
            sleep_interval = 1.5
            with self.cmd_cond:
                if self.sleep_ends_at > 0:
                    rem = self.sleep_ends_at - now
                    sleep_interval = 0.5 if rem <= 65.0 else 1.5
                    if rem <= 10.0 and rem > 0.0 and not self._sleep_fade_sent:
                        self._sleep_fade_sent = True
                        self.commands.append({"action": "sleep_fade", "durationSec": max(2.0, round(rem, 1))})
                        self.cmd_cond.notify_all()
                    if rem <= 0.0:
                        self.sleep_ends_at = 0.0
                        self.sleep_total_min = 0
                        self._sleep_fade_sent = False
                        self._last_sleep_bucket = -1
                        self.commands.append({"action": "sleep_pause"})
                        self.cmd_cond.notify_all()
                        self._notify_ui_locked()
                    else:
                        bucket = int(rem) if rem <= 60 else int(rem // 5)
                        if bucket != self._last_sleep_bucket:
                            self._last_sleep_bucket = bucket
                            self._notify_ui_locked()

            time.sleep(sleep_interval)

    def wait_ui_snapshot(self, since_ver: int, timeout: float = 25.0) -> Dict[str, Any]:
        with self.ui_cond:
            if since_ver >= self.ui_ver:
                self.ui_cond.wait(timeout=timeout)
            return {
                "ok": True,
                "ver": self.ui_ver,
                "state": dict(self.state),
                "focus": dict(self.focus),
                "otp": dict(self._otp_cached),
                "dsp": dict(self.dsp),
                "media": dict(self.media),
                "sleep": self._sleep_snapshot_locked(),
            }

    def clear_otp_cache(self) -> None:
        with self.lock:
            self._last_otp_sig = ""
            self._otp_cached = {"ok": True, "hasOtp": False, "code": "", "sender": ""}
            self._notify_ui_locked()

    def push_command(self, cmd: Dict[str, Any]) -> None:
        with self.cmd_cond:
            self.commands.append(cmd)
            if len(self.commands) > 64:
                self.commands = self.commands[-64:]
            self.cmd_cond.notify_all()

    def poll_commands(self, timeout: float = 15.0) -> List[Dict[str, Any]]:
        with self.cmd_cond:
            if not self.commands:
                self.cmd_cond.wait(timeout=timeout)
            out = list(self.commands)
            self.commands.clear()
            return out

    def update_dsp(self, patch: Dict[str, Any]) -> Dict[str, Any]:
        with self.cmd_cond:
            merged = dict(self.dsp)
            merged["eq"] = list(self.dsp.get("eq") or [0.0, 0.0, 0.0, 0.0, 0.0])

            if "preset" in patch and "eq" not in patch:
                p = str(patch.get("preset") or "flat").strip().lower()
                if p in EQ_PRESETS:
                    merged["preset"] = p
                    merged["eq"] = list(EQ_PRESETS[p])
            for k, v in patch.items():
                if k == "preset" and "eq" not in patch and str(v).strip().lower() in EQ_PRESETS:
                    continue
                merged[k] = v
            if "eq" in patch and "preset" not in patch:
                merged["preset"] = "custom"

            cleaned = sanitize_settings(merged)
            changed = cleaned != self.dsp
            self.dsp = cleaned
            if changed:
                self._schedule_disk_save_locked()
            self.commands.append({"action": "dsp_apply", "config": dict(cleaned)})
            if len(self.commands) > 64:
                self.commands = self.commands[-64:]
            self.cmd_cond.notify_all()
            if changed:
                self._notify_ui_locked()
            return dict(cleaned)

    def get_dsp(self) -> Dict[str, Any]:
        with self.lock:
            return dict(self.dsp)

    def set_sleep_timer(self, minutes: int) -> Dict[str, Any]:
        mins = max(0, min(240, int(minutes)))
        with self.cmd_cond:
            if mins <= 0:
                self.sleep_ends_at = 0.0
                self.sleep_total_min = 0
                self._sleep_fade_sent = False
                self._last_sleep_bucket = -1
                self.commands.append({"action": "sleep_cancel"})
            else:
                self.sleep_ends_at = time.time() + mins * 60.0
                self.sleep_total_min = mins
                self._sleep_fade_sent = False
                self._last_sleep_bucket = -1
                self.commands.append({"action": "sleep_cancel"})
            self.cmd_cond.notify_all()
            self._notify_ui_locked()
            return self._sleep_snapshot_locked()

    def update_media(self, data: Dict[str, Any]) -> None:
        with self.lock:
            nxt = {
                "ok": True,
                "playing": bool(data.get("playing")),
                "title": str(data.get("title") or "")[:120],
                "artist": str(data.get("artist") or "")[:120],
                "dspAttached": bool(data.get("dspAttached")),
            }
            if nxt != self.media:
                self.media = nxt
                self._notify_ui_locked()

    def update_state(self, data: Dict[str, Any]) -> None:
        url = str(data.get("url") or self.state.get("url") or "")
        tab = str(data.get("activeTab") or "")
        if tab not in ("home", "explore", "library", "search"):
            low = url.lower()
            if "/search" in low:
                tab = "search"
            elif "/library" in low or "/playlist" in low:
                tab = "library"
            elif "/explore" in low or "/moods" in low or "/charts" in low:
                tab = "explore"
            else:
                tab = "home"
        title = str(data.get("title") or "Tech-Music")
        with self.lock:
            if (
                self.state.get("url") == url
                and self.state.get("title") == title
                and self.state.get("activeTab") == tab
            ):
                return
            self.state = {
                "ok": True,
                "url": url,
                "title": title,
                "activeTab": tab,
                "raiseSeq": int(self.state.get("raiseSeq") or 0),
            }
            self._notify_ui_locked()

    def bump_raise(self) -> int:
        with self.lock:
            nxt = int(self.state.get("raiseSeq") or 0) + 1
            self.state["raiseSeq"] = nxt
            self._notify_ui_locked()
            return nxt

    def update_focus(self, data: Dict[str, Any]) -> None:
        focused = bool(data.get("focused"))
        placeholder = str(data.get("placeholder") or "")[:60]
        is_pwd = bool(data.get("isPassword"))
        with self.lock:
            if (
                self.focus.get("focused") == focused
                and self.focus.get("placeholder") == placeholder
                and self.focus.get("isPassword") == is_pwd
            ):
                return
            seq = int(self.focus.get("seq") or 0) + 1
            self.focus = {
                "ok": True,
                "focused": focused,
                "placeholder": placeholder,
                "isPassword": is_pwd,
                "seq": seq,
            }
            self._notify_ui_locked()

    def get_state(self) -> Dict[str, Any]:
        with self.lock:
            return dict(self.state)


class FastHTTPServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def get_request(self):
        conn, addr = super().get_request()
        try:
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass
        return conn, addr


def make_handler(ctrl: MusicControlState):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt: str, *args: Any) -> None:
            return

        def _send_json(self, obj: Dict[str, Any], code: int = 200) -> None:
            raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Connection", "keep-alive")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers", "Content-Type")
            self.end_headers()
            try:
                self.wfile.write(raw)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass

        def _read_json(self) -> Dict[str, Any]:
            n = int(self.headers.get("Content-Length") or "0")
            if n <= 0 or n > 65536:
                return {}
            try:
                return json.loads(self.rfile.read(n).decode("utf-8", errors="replace"))
            except Exception:
                return {}

        def do_OPTIONS(self) -> None:
            self._send_json({"ok": True})

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/ui/events":
                qs = urllib.parse.parse_qs(parsed.query)
                try:
                    since = int((qs.get("since") or ["0"])[0])
                except Exception:
                    since = 0
                self._send_json(ctrl.wait_ui_snapshot(since, timeout=25.0))
            elif parsed.path == "/state":
                self._send_json(ctrl.get_state())
            elif parsed.path == "/dsp/state":
                self._send_json({"ok": True, "dsp": ctrl.get_dsp()})
            elif parsed.path == "/ext/poll":
                self._send_json({"ok": True, "commands": ctrl.poll_commands(timeout=15.0)})
            else:
                self._send_json({"ok": False, "error": "Not found"}, 404)

        def do_POST(self) -> None:
            path = urllib.parse.urlparse(self.path).path
            body = self._read_json()
            if path == "/ext/state":
                ctrl.update_state(body)
                self._send_json({"ok": True})
            elif path == "/ext/focus":
                ctrl.update_focus(body)
                self._send_json({"ok": True})
            elif path == "/ext/media":
                ctrl.update_media(body)
                self._send_json({"ok": True})
            elif path == "/ext/ready":
                ctrl.push_command({"action": "dsp_apply", "config": ctrl.get_dsp()})
                self._send_json({"ok": True, "dsp": ctrl.get_dsp()})
            elif path == "/dsp/update":
                updated = ctrl.update_dsp(body if isinstance(body, dict) else {})
                self._send_json({"ok": True, "dsp": updated})
            elif path == "/sleep/set":
                try:
                    mins = int(body.get("minutes") or 0)
                except Exception:
                    mins = 0
                slp = ctrl.set_sleep_timer(mins)
                self._send_json({"ok": True, "sleep": slp})
            elif path == "/media/action":
                act = str(body.get("action") or "toggle")
                if act in ("toggle", "next", "prev"):
                    ctrl.push_command({"action": "media_action", "cmd": act})
                self._send_json({"ok": True})
            elif path == "/nav-tab":
                tab = str(body.get("tab") or "home")
                if tab in ("home", "explore", "library", "search"):
                    ctrl.push_command({"action": "navtab", "tab": tab})
                    with ctrl.lock:
                        ctrl.state["activeTab"] = tab
                        ctrl._notify_ui_locked()
                self._send_json({"ok": True})
            elif path == "/back":
                ctrl.push_command({"action": "back"})
                self._send_json({"ok": True})
            elif path == "/forward":
                ctrl.push_command({"action": "forward"})
                self._send_json({"ok": True})
            elif path == "/reload":
                ctrl.push_command({"action": "reload"})
                self._send_json({"ok": True})
            elif path == "/text":
                ctrl.push_command({"action": "text", "text": str(body.get("text") or ""), "enter": bool(body.get("enter"))})
                self._send_json({"ok": True})
            elif path == "/key":
                ctrl.push_command({
                    "action": "key",
                    "key": str(body.get("key") or "Enter"),
                    "blurAfter": bool(body.get("blurAfter")),
                })
                if body.get("blurAfter"):
                    ctrl.update_focus({"focused": False, "placeholder": "", "isPassword": False})
                self._send_json({"ok": True})
            elif path == "/blur":
                ctrl.push_command({"action": "blur"})
                ctrl.update_focus({"focused": False, "placeholder": "", "isPassword": False})
                self._send_json({"ok": True})
            elif path == "/raise":
                self._send_json({"ok": True, "raiseSeq": ctrl.bump_raise()})
            elif path == "/otp/consume":
                otp = read_validated_otp()
                _unlink_otp_safely()
                ctrl.clear_otp_cache()
                if otp and _OTP_STRICT_RE.fullmatch(otp["code"]):
                    ctrl.push_command({"action": "otp", "code": otp["code"]})
                    self._send_json({"ok": True, "code": otp["code"]})
                else:
                    self._send_json({"ok": False, "error": "no_valid_otp"})
            elif path == "/otp/dismiss":
                _unlink_otp_safely()
                ctrl.clear_otp_cache()
                self._send_json({"ok": True})
            else:
                self._send_json({"ok": False, "error": "Not found"}, 404)

    return Handler


def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 19401
    ctrl = MusicControlState()

    def _on_term(_sig, _frame):
        ctrl.flush_settings_sync()
        os._exit(0)

    signal.signal(signal.SIGTERM, _on_term)
    signal.signal(signal.SIGINT, _on_term)

    srv = FastHTTPServer(("127.0.0.1", port), make_handler(ctrl))
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        ctrl.flush_settings_sync()


if __name__ == "__main__":
    main()
