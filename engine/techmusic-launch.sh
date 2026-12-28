#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# techmusic-launch.sh - Standalone Sailfish OS Music Client powered by Tech-Web's Chromium engine
#
# Reuses Tech-Web's installed Chromium rootfs + Widevine L3 CDM (read-only) with its own
# dedicated Wayland window (--kiosk frameless mode, zero "Press Esc to exit full screen" bubble),
# adaptive GPU acceleration with automatic crash fallback, Audiophile DSP & Vibe Shifter,
# and safe one-time Google session seed from Tech-Web (via SQLite online backup API).
set -euo pipefail

PATH="/usr/sbin:/sbin:${PATH}"
export PATH

UNSHARE_RUN_ARGS="-U -r -m"
if unshare -U -c --keep-caps -m true >/dev/null 2>&1; then
    UNSHARE_RUN_ARGS="-U -c --keep-caps -m"
elif unshare -U -r --map-auto -m true >/dev/null 2>&1; then
    UNSHARE_RUN_ARGS="-U -r --map-auto -m"
fi

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
TECHWEB_DATA="${HOME}/.local/share/harbour-tech-web"
ROOTFS="${TECHWEB_DATA}/engine/rootfs"
WIDEVINE_HOST="${TECHWEB_DATA}/engine/widevine"
TECHWEB_PROF="${TECHWEB_DATA}/profiles/default"
TECHWEB_GPU_JSON="${TECHWEB_DATA}/gpu_profile.json"
TECHWEB_SETTINGS_JSON="${TECHWEB_DATA}/settings.json"

DATA_DIR="${HOME}/.local/share/harbour-tech-music"
USER_DATA_HOST="${DATA_DIR}/profile"
SETTINGS_JSON="${DATA_DIR}/settings.json"
CRASH_STATE="${DATA_DIR}/gpu_crash_count"
EXT_DIR="${DATA_DIR}/ext"
LOG_FILE="${DATA_DIR}/music_last.log"
PID_FILE="${DATA_DIR}/run.pids"
NS_FILE="${DATA_DIR}/run.mntns"
COMP_QML="${DATA_DIR}/comp-techmusic.qml"
SOCK_NAME="wayland-techmusic"
BRIDGE_PORT=19401
HOST_XDG_RT="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
START_URL="${1:-https://music.youtube.com/}"

mkdir -p "$DATA_DIR" "$USER_DATA_HOST"

if [ ! -x "${ROOTFS}/usr/bin/chromium" ]; then
    echo "ERROR: Tech-Web Chromium engine is required. Open Tech-Web and install the Chromium engine first." >&2
    exit 2
fi

# Ensure WAYLAND_DISPLAY is set when launched from CLI or desktop entry
if [ -z "${WAYLAND_DISPLAY:-}" ]; then
    if [ -S /run/display/wayland-0 ]; then
        WAYLAND_DISPLAY="../../display/wayland-0"
        export WAYLAND_DISPLAY
    elif [ -S "${HOST_XDG_RT}/wayland-0" ]; then
        WAYLAND_DISPLAY="wayland-0"
        export WAYLAND_DISPLAY
    fi
fi

kill_chromium_tree() {
    target_pid="${1:-}"
    ns_path="${2:-$NS_FILE}"
    python3 - "$target_pid" "$ns_path" << 'PY' 2>/dev/null || true
import os, signal, sys, time

raw_pid = sys.argv[1].strip() if len(sys.argv) > 1 else ""
ns_file = sys.argv[2].strip() if len(sys.argv) > 2 else ""
root_pid = int(raw_pid) if raw_pid.isdigit() else 0
my_uid = os.getuid()
me = os.getpid()

try:
    self_ns = os.readlink(f"/proc/{me}/ns/mnt")
except OSError:
    self_ns = ""

target_ns = ""
if root_pid > 0:
    try:
        ns = os.readlink(f"/proc/{root_pid}/ns/mnt")
        if ns and ns != self_ns:
            target_ns = ns
    except OSError:
        pass
if not target_ns and ns_file and os.path.isfile(ns_file):
    try:
        ns = open(ns_file, "r", encoding="utf-8").read().strip()
        if ns and ns != self_ns:
            target_ns = ns
    except OSError:
        pass

def collect_targets():
    found = set()
    parent_map = {}
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        if pid == me:
            continue
        try:
            if os.stat(f"/proc/{pid}").st_uid != my_uid:
                continue
        except OSError:
            continue
        if target_ns:
            try:
                if os.readlink(f"/proc/{pid}/ns/mnt") == target_ns:
                    found.add(pid)
            except OSError:
                pass
        if root_pid > 0:
            try:
                for line in open(f"/proc/{pid}/status", "r", encoding="utf-8", errors="ignore"):
                    if line.startswith("PPid:"):
                        parent_map[pid] = int(line.split()[1])
                        break
            except OSError:
                pass
    if root_pid > 0:
        if os.path.isdir(f"/proc/{root_pid}"):
            found.add(root_pid)
        children_of = {}
        for p, pp in parent_map.items():
            children_of.setdefault(pp, []).append(p)
        stack = [root_pid]
        while stack:
            cur = stack.pop()
            for ch in children_of.get(cur, ()):
                if ch not in found:
                    found.add(ch)
                    stack.append(ch)
    return found

targets = collect_targets()
if not targets:
    sys.exit(0)

# Ask Chromium browser process first for clean profile flush, then entire mount namespace
if root_pid in targets:
    try:
        os.kill(root_pid, signal.SIGTERM)
    except OSError:
        pass
for pid in list(targets):
    if pid != root_pid:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    alive = collect_targets()
    if not alive:
        sys.exit(0)
    time.sleep(0.1)

for pid in collect_targets():
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass
PY
}

# If Tech-Music is ALREADY running, raise its existing window immediately without interrupting playback!
if [ -f "$PID_FILE" ]; then
    ALIVE_COMP="$(sed -n '2p' "$PID_FILE" 2>/dev/null || true)"
    if [ -n "$ALIVE_COMP" ] && kill -0 "$ALIVE_COMP" 2>/dev/null && [ -S "${HOST_XDG_RT}/${SOCK_NAME}" ]; then
        REUSED="$(python3 - "$BRIDGE_PORT" << 'PY'
import json, sys, urllib.request
bport = int(sys.argv[1])
base = f"http://127.0.0.1:{bport}"
try:
    st = json.loads(urllib.request.urlopen(f"{base}/state", timeout=1.0).read().decode())
    if st.get("ok"):
        req = urllib.request.Request(f"{base}/raise", data=b"{}", headers={"Content-Type": "application/json"}, method="POST")
        urllib.request.urlopen(req, timeout=1.0).read()
        print("REUSED")
    else:
        print("DEAD")
except Exception:
    print("DEAD")
PY
        )"
        if [ "$REUSED" = "REUSED" ]; then
            exit 0
        fi
    fi

    OLD_CHROME="$(sed -n '4p' "$PID_FILE" 2>/dev/null || true)"
    kill_chromium_tree "$OLD_CHROME" "$NS_FILE"
    while IFS= read -r old_pid; do
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            kill "$old_pid" 2>/dev/null || true
        fi
    done < "$PID_FILE"
    sleep 0.25
    while IFS= read -r old_pid; do
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            kill -9 "$old_pid" 2>/dev/null || true
        fi
    done < "$PID_FILE"
    rm -f "$PID_FILE" "$NS_FILE"
fi

# Single consolidated fast Python bootstrap (replaces 5 sequential Python startups):
# 1) One-time safe Google cookie seed from Tech-Web (only if needed)
# 2) Display geometry, GPU/RAM profile, locale, Chromium Preferences (write-on-change only) & Widevine
# 3) Incremental MV3 extension sync + Service Worker cache invalidation only on actual file changes
# 4) Incremental compositor QML generation (write-on-change only)
# 5) Orphaned bridge port cleanup
eval "$(python3 - \
    "$TECHWEB_PROF" "$USER_DATA_HOST" "$TECHWEB_GPU_JSON" "$TECHWEB_SETTINGS_JSON" \
    "$SETTINGS_JSON" "$WIDEVINE_HOST" "$SCRIPT_DIR" "$EXT_DIR" "$COMP_QML" \
    "$SOCK_NAME" "$BRIDGE_PORT" << 'PY'
import hashlib, json, os, re, shlex, shutil, signal, sys

(
    src_prof, prof_dir, gpu_file, tw_settings_file,
    tm_settings_file, wv_dir, script_dir, ext_dir, comp_qml,
    sock_name, bridge_port_str,
) = sys.argv[1:12]

# 1. One-time safe Google session seed from Tech-Web (uses SQLite online backup API)
dst_def = os.path.join(prof_dir, "Default")
dst_cookies = os.path.join(dst_def, "Cookies")
src_cookies = os.path.join(src_prof, "Default", "Cookies")
if (not os.path.isfile(dst_cookies) or os.path.getsize(dst_cookies) <= 24576) and os.path.isfile(src_cookies):
    os.makedirs(dst_def, exist_ok=True)
    try:
        import sqlite3
        scon = sqlite3.connect(f"file:{src_cookies}?mode=ro", uri=True, timeout=2.0)
        dcon = sqlite3.connect(dst_cookies)
        scon.backup(dcon)
        dcon.close()
        scon.close()
        os.chmod(dst_cookies, 0o600)
    except Exception:
        pass
    sp = os.path.join(src_prof, "Local State")
    dp = os.path.join(prof_dir, "Local State")
    if os.path.isfile(sp) and not os.path.isfile(dp):
        try:
            shutil.copy2(sp, dp)
        except Exception:
            pass

# 2. Hardware / GPU / RAM profile & settings
cfg = {}
if os.path.isfile(gpu_file):
    try:
        cfg = json.load(open(gpu_file, "r", encoding="utf-8"))
    except Exception:
        cfg = {}

tm_cfg = {}
if os.path.isfile(tm_settings_file):
    try:
        tm_cfg = json.load(open(tm_settings_file, "r", encoding="utf-8"))
    except Exception:
        tm_cfg = {}

scale = float(cfg.get("scaleFactor", 3.0) or 3.0)
w = int(cfg.get("screenWidth", 1224) or 1224)
h = int(cfg.get("screenHeight", 2700) or 2700)
ui_scale = max(1, min(4, int(round(scale))))
render_scale = 2 if ui_scale >= 2 else 1

dip_w = max(500, int(round(w / ui_scale)))
vp_px = max(240 * ui_scale, h - 58 * ui_scale)
dip_h = max(480, int(round(vp_px * (dip_w / max(1, w)))))

ram_mb = int(cfg.get("ramTotalMb", 0) or 0)
if ram_mb <= 0 and os.path.isfile("/proc/meminfo"):
    try:
        for line in open("/proc/meminfo", "r", encoding="utf-8"):
            if line.startswith("MemTotal:"):
                ram_mb = int(line.split()[1]) // 1024
                break
    except Exception:
        ram_mb = 4096
if ram_mb <= 0:
    ram_mb = 4096
renderer_limit = 2 if ram_mb < 3500 else (3 if ram_mb < 6000 else 4)
js_heap = 512 if ram_mb < 3500 else (768 if ram_mb < 6000 else 1024)

tm_gpu = str(tm_cfg.get("gpuMode") or "auto").strip()
if tm_gpu in ("accelerated", "safe_gles", "software"):
    resolved_gpu = tm_gpu
else:
    resolved_gpu = str(cfg.get("effectiveMode") or "software").strip()
    if resolved_gpu not in ("accelerated", "safe_gles", "software"):
        resolved_gpu = "software"

# System locale detection
def detect_raw_locale():
    for var in ("LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"):
        val = (os.environ.get(var) or "").strip()
        if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
            return val.split(":")[0].strip()
    for p in (os.path.expanduser("~/.config/locale.conf"), "/etc/locale.conf"):
        if os.path.isfile(p):
            try:
                for line in open(p, "r", encoding="utf-8", errors="ignore"):
                    line = line.strip()
                    for key in ("LC_ALL=", "LC_MESSAGES=", "LANG="):
                        if line.startswith(key):
                            val = line.split("=", 1)[1].strip().strip('"').strip("'")
                            if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
                                return val
            except OSError:
                pass
    return "en_US.UTF-8"

raw = detect_raw_locale()
base = re.split(r"[.@]", raw)[0]
parts = re.split(r"[_-]", base)
lang = parts[0].lower() if parts and parts[0].isalpha() else "en"
region = parts[1].upper() if len(parts) > 1 and len(parts[1]) == 2 and parts[1].isalpha() else ""
bcp47 = f"{lang}-{region}" if region else lang
posix_loc = f"{lang}_{region}.UTF-8" if region else f"{lang}.UTF-8"
langs = []
for item in (bcp47, lang, "en-US", "en"):
    if item and item not in langs:
        langs.append(item)
accept_langs = ",".join(langs)
lang_env = ":".join([f"{lang}_{region}" if region else lang, lang, "en_US", "en"])

# Sync Accept-Language and clean frameless preferences ONLY when changed (saves flash I/O)
pref_path = os.path.join(dst_def, "Preferences")
try:
    os.makedirs(dst_def, exist_ok=True)
    pdata = json.load(open(pref_path, "r", encoding="utf-8")) if os.path.isfile(pref_path) else {}
    if not isinstance(pdata, dict):
        pdata = {}
    changed = not os.path.isfile(pref_path)
    intl = pdata.get("intl")
    if not isinstance(intl, dict):
        intl = {}
        pdata["intl"] = intl
        changed = True
    if intl.get("accept_languages") != accept_langs or intl.get("selected_languages") != accept_langs:
        intl["accept_languages"] = accept_langs
        intl["selected_languages"] = accept_langs
        changed = True

    bbar = pdata.get("bookmark_bar")
    if not isinstance(bbar, dict):
        bbar = {}
        pdata["bookmark_bar"] = bbar
        changed = True
    if bbar.get("show_on_all_tabs") is not False:
        bbar["show_on_all_tabs"] = False
        changed = True

    bpref = pdata.get("browser")
    if not isinstance(bpref, dict):
        bpref = {}
        pdata["browser"] = bpref
        changed = True
    if bpref.get("custom_chrome_frame") is not False:
        bpref["custom_chrome_frame"] = False
        changed = True

    if changed:
        tmp = pref_path + ".tmtmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(pdata, f, ensure_ascii=False, separators=(",", ":"))
        os.replace(tmp, pref_path)
except Exception:
    pass

# Widevine DRM (reuse verified opt-in Widevine L3 CDM if installed and enabled)
drm_enabled = False
if os.path.isfile(tw_settings_file):
    try:
        drm_enabled = bool(json.load(open(tw_settings_file, "r", encoding="utf-8")).get("drmEnabled", False))
    except Exception:
        drm_enabled = False

mf = os.path.join(wv_dir, "manifest.json")
so = os.path.join(wv_dir, "_platform_specific", "linux_arm64", "libwidevinecdm.so")
wv_ver = ""
if drm_enabled and os.path.isfile(mf) and os.path.isfile(so):
    try:
        v = str(json.load(open(mf, "r", encoding="utf-8")).get("version") or "").strip()
        if re.match(r"^[0-9]+(\.[0-9]+){1,4}$", v):
            wv_ver = v
    except Exception:
        wv_ver = ""

hint_dir = os.path.join(prof_dir, "WidevineCdm")
hint_file = os.path.join(hint_dir, "latest-component-updated-widevine-cdm")
if drm_enabled and wv_ver:
    desired_hint = json.dumps({"LastBundledVersion": wv_ver, "Path": "/usr/lib/chromium/WidevineCdm"}, separators=(",", ":"))
    cur_hint = open(hint_file, "r", encoding="utf-8").read() if os.path.isfile(hint_file) else ""
    if cur_hint != desired_hint:
        os.makedirs(hint_dir, exist_ok=True)
        with open(hint_file, "w", encoding="utf-8") as f:
            f.write(desired_hint)
    wv_mount = wv_dir
else:
    if os.path.exists(hint_file):
        try:
            os.unlink(hint_file)
        except OSError:
            pass
    wv_mount = ""

# 3. Incremental MV3 extension sync + SW cache invalidation only when source actually changes
ext_src = os.path.join(script_dir, "techmusic-ext")
ver_path = os.path.join(script_dir, "..", "VERSION")
ver_str = open(ver_path, "r", encoding="utf-8").read().strip() if os.path.isfile(ver_path) else "0.2.0"
h_ext = hashlib.sha256()
h_ext.update(ver_str.encode("utf-8"))
src_files = sorted(f for f in os.listdir(ext_src) if os.path.isfile(os.path.join(ext_src, f)))
for fname in src_files:
    fpath = os.path.join(ext_src, fname)
    h_ext.update(fname.encode("utf-8"))
    h_ext.update(open(fpath, "rb").read())
sig = h_ext.hexdigest()
sig_file = os.path.join(prof_dir, ".techmusic_ext_sig")
prev_sig = open(sig_file, "r", encoding="utf-8").read().strip() if os.path.isfile(sig_file) else ""

if sig != prev_sig or not os.path.isfile(os.path.join(ext_dir, "manifest.json")):
    if os.path.isdir(ext_dir):
        shutil.rmtree(ext_dir, ignore_errors=True)
    os.makedirs(ext_dir, exist_ok=True)
    for fname in src_files:
        shutil.copy2(os.path.join(ext_src, fname), os.path.join(ext_dir, fname))
    mf_dst = os.path.join(ext_dir, "manifest.json")
    if os.path.isfile(mf_dst):
        data = json.load(open(mf_dst, "r", encoding="utf-8"))
        nums = [0, 2, 0, 0]
        found = re.findall(r"[0-9]+", ver_str)
        for i in range(min(4, len(found))):
            nums[i] = min(65535, int(found[i]))
        data["version"] = ".".join(str(x) for x in nums)
        json.dump(data, open(mf_dst, "w", encoding="utf-8"), indent=2)
    sw_dir = os.path.join(dst_def, "Service Worker")
    for sub in ("ScriptCache", "Database"):
        p = os.path.join(sw_dir, sub)
        if os.path.isdir(p):
            shutil.rmtree(p, ignore_errors=True)
    with open(sig_file, "w", encoding="utf-8") as fh:
        fh.write(sig + "\n")

# 4. Incremental compositor QML generation (write only when template or params changed)
comp_src = os.path.join(script_dir, "techmusic-compositor.qml")
txt = open(comp_src, "r", encoding="utf-8").read()
txt = txt.replace('socketName: "wayland-techmusic"', f'socketName: {json.dumps(sock_name)}')
txt = txt.replace('property int uiScale: 3', f'property int uiScale: {int(ui_scale)}')
txt = txt.replace('property int renderScale: 2', f'property int renderScale: {int(render_scale)}')
txt = txt.replace('property int bridgePort: 19401', f'property int bridgePort: {int(bridge_port_str)}')
txt = txt.replace('property string uiLang: "pl"', f'property string uiLang: {json.dumps(lang)}')
cur_qml = open(comp_qml, "r", encoding="utf-8").read() if os.path.isfile(comp_qml) else ""
if cur_qml != txt:
    tmp_qml = comp_qml + ".tmp"
    with open(tmp_qml, "w", encoding="utf-8") as f:
        f.write(txt)
    os.replace(tmp_qml, comp_qml)

# 5. Clear any orphaned bridge still holding BRIDGE_PORT after an abnormal shutdown
me = os.getpid()
for entry in os.listdir("/proc"):
    if not entry.isdigit():
        continue
    pid = int(entry)
    if pid == me:
        continue
    try:
        args = open(f"/proc/{pid}/cmdline", "rb").read().decode("utf-8", "ignore").split("\0")
    except Exception:
        continue
    if any("techmusic-bridge.py" in a for a in args) and bridge_port_str in args:
        try:
            os.kill(pid, signal.SIGKILL)
        except Exception:
            pass

print(f"RESOLVED_GPU={shlex.quote(resolved_gpu)}")
print(f"RESOLVED_UI_SCALE={ui_scale}")
print(f"RESOLVED_RENDER_SCALE={render_scale}")
print(f"RESOLVED_W={dip_w}")
print(f"RESOLVED_H={dip_h}")
print(f"RENDERER_LIMIT={renderer_limit}")
print(f"JS_HEAP_MB={js_heap}")
print(f"RESOLVED_BCP47={shlex.quote(bcp47)}")
print(f"RESOLVED_ACCEPT_LANGS={shlex.quote(accept_langs)}")
print(f"RESOLVED_POSIX_LOCALE={shlex.quote(posix_loc)}")
print(f"RESOLVED_LANGUAGE_ENV={shlex.quote(lang_env)}")
print(f"RESOLVED_UI_LANG={shlex.quote(lang)}")
print(f"WIDEVINE_MOUNT_HOST={shlex.quote(wv_mount)}")
PY
)"

# Sync Sailfish DNS into rootfs only if changed
if ! cmp -s /etc/resolv.conf "${ROOTFS}/etc/resolv.conf" 2>/dev/null; then
    rm -f "${ROOTFS}/etc/resolv.conf" 2>/dev/null || true
    cp -L /etc/resolv.conf "${ROOTFS}/etc/resolv.conf" 2>/dev/null || true
fi

rm -f "${USER_DATA_HOST}/SingletonLock" "${USER_DATA_HOST}/SingletonCookie" "${USER_DATA_HOST}/SingletonSocket" 2>/dev/null || true
rm -f "${HOST_XDG_RT}/${SOCK_NAME}" "${HOST_XDG_RT}/${SOCK_NAME}.lock" 2>/dev/null || true

COMPOSITOR_PID=""
COMP_WATCHER_PID=""
BRIDGE_PID=""
CHROME_PID=""
COMP_PID_TMP="${DATA_DIR}/.comp-pid-$$"
CLEANUP_DONE=0
LAUNCHER_PID="$$"

cleanup() {
    [ "$CLEANUP_DONE" = "1" ] && return 0
    CLEANUP_DONE=1
    trap - EXIT INT TERM HUP
    kill_chromium_tree "$CHROME_PID" "$NS_FILE"
    if [ -n "$BRIDGE_PID" ]; then
        kill "$BRIDGE_PID" 2>/dev/null || true
    fi
    if [ -n "$COMPOSITOR_PID" ]; then
        kill "$COMPOSITOR_PID" 2>/dev/null || true
    fi
    if [ -n "$COMP_WATCHER_PID" ]; then
        kill "$COMP_WATCHER_PID" 2>/dev/null || true
    fi
    rm -f "$COMP_PID_TMP" 2>/dev/null || true
    if [ -f "$PID_FILE" ] && grep -qx "$$" "$PID_FILE" 2>/dev/null; then
        rm -f "$PID_FILE" "$NS_FILE" "${HOST_XDG_RT}/${SOCK_NAME}" "${HOST_XDG_RT}/${SOCK_NAME}.lock" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 0' INT TERM HUP

# Start local loopback bridge
python3 "${SCRIPT_DIR}/techmusic-bridge.py" "$BRIDGE_PORT" >>"$LOG_FILE" 2>&1 &
BRIDGE_PID=$!

QML_VIEW_BIN="/opt/qt5/bin/qmlscene"
[ -x /usr/bin/harbour-tech-music-view ] && QML_VIEW_BIN="/usr/bin/harbour-tech-music-view"

OPT_QT5_QML="/opt/qt5/lib64/qt5/qml"
[ -d "$OPT_QT5_QML" ] || OPT_QT5_QML="/opt/qt5/lib/qt5/qml"
rm -f "$COMP_PID_TMP"
(
    env -u QMLSCENE_DEVICE -u QT_QUICK_BACKEND -u QT_IM_MODULE \
        -u QT_WAYLAND_RESIZE_AFTER_SWAP -u QT_WAYLAND_COMPOSITOR_NO_THROTTLE \
        LD_LIBRARY_PATH="/opt/qt5/lib64:/opt/qt5/lib:${LD_LIBRARY_PATH:-}" \
        QML2_IMPORT_PATH="/opt/qt5/lib64/qt5/qml:/opt/qt5/lib/qt5/qml:/opt/qt5/qml" \
        QT_PLUGIN_PATH="/opt/qt5/lib64/qt5/plugins:/opt/qt5/lib/qt5/plugins:/opt/qt5/plugins" \
        QT_LOGGING_RULES="*.debug=false;qt.network.ssl.warning=false" \
        QT_BEARER_POLL_TIMEOUT="600000" \
        QSG_RENDER_LOOP="basic" \
        QT_QPA_PLATFORM="wayland" \
        QT_WAYLAND_SHELL_INTEGRATION="wl-shell" \
        QT_WAYLAND_DISABLE_WINDOWDECORATION="1" \
        WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-../../display/wayland-0}" \
        "$QML_VIEW_BIN" -I "$OPT_QT5_QML" "$COMP_QML" >>"$LOG_FILE" 2>&1 &
    c_pid=$!
    printf "%s\n" "$c_pid" > "$COMP_PID_TMP"
    wait "$c_pid" 2>/dev/null || true
    # Zero-polling teardown trigger: as soon as the Sailfish OS compositor exits, terminate launcher & Chromium
    kill -TERM "$LAUNCHER_PID" 2>/dev/null || true
) &
COMP_WATCHER_PID=$!

i=0
while [ "$i" -lt 100 ]; do
    if [ -s "$COMP_PID_TMP" ]; then
        COMPOSITOR_PID="$(cat "$COMP_PID_TMP" 2>/dev/null || true)"
        [ -n "$COMPOSITOR_PID" ] && break
    fi
    sleep 0.02
    i=$((i + 1))
done
rm -f "$COMP_PID_TMP" 2>/dev/null || true
printf "%s\n%s\n%s\n" "$$" "$COMPOSITOR_PID" "$BRIDGE_PID" > "$PID_FILE"

# High-resolution wait (30ms ticks instead of 250ms) so Chromium launches immediately on socket creation
i=0
while [ "$i" -lt 130 ]; do
    [ -S "${HOST_XDG_RT}/${SOCK_NAME}" ] && break
    sleep 0.03
    i=$((i + 1))
done

run_chromium_once() {
    mode="$1"
    UA_STR="Mozilla/5.0 (Linux; Android 14; SailfishOS; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36 TechMusic/0.2"
    USE_PIVOT=0
    command -v pivot_root >/dev/null 2>&1 && USE_PIVOT=1

    # Keep CPU raster threads moderate in software mode so Web Audio DSP & PulseAudio never starve
    RASTER_THREADS=4
    if [ "$mode" = "software" ]; then
        RASTER_THREADS=2
    fi

    set -- \
        "--ozone-platform=wayland" \
        "--lang=${RESOLVED_BCP47}" \
        "--accept-lang=${RESOLVED_ACCEPT_LANGS}" \
        "--enable-features=UseOzonePlatform,OverlayScrollbar,MediaSessionService,BackForwardCache" \
        "--disable-features=Translate,OptimizationHints,MediaRouter,DialMediaRouteProvider,InterestFeedContentSuggestions,OnDeviceModel,SitePerProcess,IsolateOrigins,CalculateNativeWinOcclusion,LensOverlay,TabHoverCardImages,PreloadMediaEngagementData,AutofillServerCommunication,LiveCaption,SpellCheck" \
        "--process-per-site" \
        "--disable-background-networking" \
        "--disable-component-update" \
        "--disable-domain-reliability" \
        "--disable-sync" \
        "--disable-extensions-http-throttling" \
        "--disable-renderer-accessibility" \
        "--disk-cache-size=83886080" \
        "--enable-viewport" \
        "--enable-smooth-scrolling" \
        "--num-raster-threads=${RASTER_THREADS}" \
        "--touch-events=enabled" \
        "--window-size=${RESOLVED_W},${RESOLVED_H}" \
        "--user-data-dir=/techmusic-profile" \
        "--no-first-run" \
        "--no-default-browser-check" \
        "--disable-session-crashed-bubble" \
        "--hide-crash-restore-bubble" \
        "--disable-notifications" \
        "--disable-background-media-suspend" \
        "--autoplay-policy=no-user-gesture-required" \
        "--renderer-process-limit=${RENDERER_LIMIT}" \
        "--js-flags=--max-old-space-size=${JS_HEAP_MB}" \
        "--user-agent=${UA_STR}" \
        "--class=harbour-tech-music" \
        "--load-extension=/techmusic-ext"

    if [ ! -w /dev/shm ]; then
        set -- "$@" "--disable-dev-shm-usage"
    fi
    if [ "$USE_PIVOT" -ne 1 ]; then
        set -- "$@" "--no-sandbox"
    fi

    case "$mode" in
        accelerated)
            set -- "$@" \
                "--use-gl=egl" \
                "--enable-gpu-rasterization" \
                "--enable-zero-copy" \
                "--ignore-gpu-blocklist" \
                "--enable-accelerated-video-decode"
            ;;
        safe_gles)
            set -- "$@" \
                "--use-gl=angle" \
                "--use-angle=gles-egl" \
                "--disable-gpu-vsync" \
                "--disable-zero-copy"
            ;;
        software|*)
            set -- "$@" \
                "--disable-gpu" \
                "--disable-gpu-compositing"
            ;;
    esac

    # Frameless --kiosk mode eliminates Chromium's "Press Esc to exit full screen" toast
    # and removes all desktop chrome (titlebar, tab strip, URL bar, window buttons).
    set -- "$@" "--kiosk" "${START_URL}"

    unshare ${UNSHARE_RUN_ARGS} /bin/sh -c '
        set -e
        PATH=/usr/sbin:/sbin:/usr/bin:/bin
        ROOTFS="$1"; HOST_RT="$2"; PROF="$3"; SOCK="$4"; EXT="$5"; PIVOT="$6"; WV="$7"; LOC_POSIX="$8"; LOC_ENV="$9"; shift 9
        mount --make-rprivate / 2>/dev/null || true
        mkdir -p "$ROOTFS/oldroot" "$ROOTFS/techmusic-profile" "$ROOTFS/techmusic-ext" "$ROOTFS/run/techmusic-rt" "$ROOTFS/run/pulse"
        if [ "$PIVOT" = "1" ]; then
            mount --bind "$ROOTFS" "$ROOTFS"
        fi
        mount --rbind /proc "$ROOTFS/proc" 2>/dev/null || mount -t proc proc "$ROOTFS/proc" || true
        mount --rbind /sys "$ROOTFS/sys" 2>/dev/null || true
        mount --rbind /dev "$ROOTFS/dev" 2>/dev/null || true
        [ -d /tmp ] && mount --bind /tmp "$ROOTFS/tmp" 2>/dev/null || true
        mount --bind "$PROF" "$ROOTFS/techmusic-profile"
        mount --bind "$EXT" "$ROOTFS/techmusic-ext"
        mount --bind "$HOST_RT" "$ROOTFS/run/techmusic-rt"
        if [ -n "$WV" ] && [ -d "$WV" ]; then
            mkdir -p "$ROOTFS/usr/lib/chromium/WidevineCdm"
            mount --bind "$WV" "$ROOTFS/usr/lib/chromium/WidevineCdm"
            mount -o remount,bind,ro "$ROOTFS/usr/lib/chromium/WidevineCdm" 2>/dev/null || true
        fi
        if [ -d /run/display ]; then
            mkdir -p "$ROOTFS/run/display"
            mount --bind /run/display "$ROOTFS/run/display" 2>/dev/null || true
        fi
        if [ -d /run/dbus ]; then
            mkdir -p "$ROOTFS/run/dbus"
            mount --bind /run/dbus "$ROOTFS/run/dbus" 2>/dev/null || true
        fi
        CHROMIUM_BIN="/usr/lib/chromium/chromium"
        [ -x "$ROOTFS$CHROMIUM_BIN" ] || CHROMIUM_BIN="/usr/bin/chromium"
        if [ "$PIVOT" = "1" ]; then
            cd "$ROOTFS"
            pivot_root . oldroot
            umount -l /oldroot 2>/dev/null || true
            exec /usr/bin/env -i \
                HOME=/techmusic-profile \
                PATH=/usr/local/bin:/usr/bin:/bin \
                XDG_RUNTIME_DIR=/run/techmusic-rt \
                WAYLAND_DISPLAY="$SOCK" \
                DBUS_SESSION_BUS_ADDRESS="unix:path=/run/techmusic-rt/dbus/user_bus_socket" \
                PULSE_SERVER="unix:/run/techmusic-rt/pulse/native" \
                PULSE_LATENCY_MSEC="160" \
                LANG="$LOC_POSIX" \
                LC_MESSAGES="$LOC_POSIX" \
                LANGUAGE="$LOC_ENV" \
                "$CHROMIUM_BIN" "$@"
        else
            exec chroot "$ROOTFS" /usr/bin/env -i \
                HOME=/techmusic-profile \
                PATH=/usr/local/bin:/usr/bin:/bin \
                XDG_RUNTIME_DIR=/run/techmusic-rt \
                WAYLAND_DISPLAY="$SOCK" \
                DBUS_SESSION_BUS_ADDRESS="unix:path=/run/techmusic-rt/dbus/user_bus_socket" \
                PULSE_SERVER="unix:/run/techmusic-rt/pulse/native" \
                PULSE_LATENCY_MSEC="160" \
                LANG="$LOC_POSIX" \
                LC_MESSAGES="$LOC_POSIX" \
                LANGUAGE="$LOC_ENV" \
                "$CHROMIUM_BIN" "$@"
        fi
    ' _ "$ROOTFS" "$HOST_XDG_RT" "$USER_DATA_HOST" "$SOCK_NAME" "$EXT_DIR" "$USE_PIVOT" "$WIDEVINE_MOUNT_HOST" "$RESOLVED_POSIX_LOCALE" "$RESOLVED_LANGUAGE_ENV" "$@" >>"$LOG_FILE" 2>&1 &
    CHROME_PID=$!
    printf "%s\n" "$CHROME_PID" >> "$PID_FILE"
    rm -f "$NS_FILE"
    (
        self_ns="$(readlink "/proc/${LAUNCHER_PID}/ns/mnt" 2>/dev/null || true)"
        n=0
        while [ "$n" -lt 40 ]; do
            c_ns="$(readlink "/proc/${CHROME_PID}/ns/mnt" 2>/dev/null || true)"
            if [ -n "$c_ns" ] && [ "$c_ns" != "$self_ns" ]; then
                printf "%s\n" "$c_ns" > "$NS_FILE"
                break
            fi
            kill -0 "$CHROME_PID" 2>/dev/null || break
            sleep 0.05
            n=$((n + 1))
        done
    ) &
    wait "$CHROME_PID"
    local_rc=$?
    kill_chromium_tree "$CHROME_PID" "$NS_FILE"
    CHROME_PID=""
    return "$local_rc"
}

START_TS="$(date +%s)"
set +e
run_chromium_once "$RESOLVED_GPU"
RC=$?
set -e
ELAPSED=$(( $(date +%s) - START_TS ))

# Automatic GPU crash recovery: ONLY step down if the compositor window is STILL alive!
if [ "$RC" -ne 0 ] && [ "$ELAPSED" -lt 6 ] && [ -n "$COMPOSITOR_PID" ] && kill -0 "$COMPOSITOR_PID" 2>/dev/null; then
    if [ "$RESOLVED_GPU" = "accelerated" ]; then
        echo "Tech-Music: accelerated GPU exited early (rc=$RC, ${ELAPSED}s); falling back to safe_gles" >>"$LOG_FILE"
        echo "1" > "$CRASH_STATE"
        run_chromium_once "safe_gles" || { [ -n "$COMPOSITOR_PID" ] && kill -0 "$COMPOSITOR_PID" 2>/dev/null && run_chromium_once "software"; }
    elif [ "$RESOLVED_GPU" = "safe_gles" ]; then
        echo "Tech-Music: safe_gles exited early (rc=$RC, ${ELAPSED}s); falling back to software" >>"$LOG_FILE"
        echo "2" > "$CRASH_STATE"
        run_chromium_once "software"
    fi
else
    rm -f "$CRASH_STATE" 2>/dev/null || true
fi
