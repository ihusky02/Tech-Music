#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# uninstall.sh - Complete, clean uninstaller for Tech-Music (harbour-tech-music)
#
# By default, performs a COMPLETE clean uninstall: removes both system files
# (/usr/share, launcher binary, desktop entries, icons, TechApps Settings plugin)
# AND all per-user Tech-Music profiles, logins, DSP settings, and cache.
#
# Usage:
#   Directly on phone (complete clean uninstall):
#     devel-su sh uninstall.sh
#     devel-su sh /usr/share/harbour-tech-music/uninstall.sh
#
#   Keep user login profile & DSP settings:
#     devel-su sh uninstall.sh --keep-data
#
#   From PC over SSH:
#     sh uninstall.sh defaultuser@192.168.2.15
#     sh uninstall.sh defaultuser@192.168.2.15 --keep-data
set -eu

APP_NAME="harbour-tech-music"
APP_TITLE="Tech-Music"
LOCAL_MODE=0
KEEP_DATA=0
REMOTE=""

for arg in "$@"; do
    case "$arg" in
        --local)      LOCAL_MODE=1 ;;
        --keep-data)  KEEP_DATA=1 ;;
        --purge|-y|--yes) ;;
        -h|--help)
            sed -n '3,20p' "$0"
            exit 0
            ;;
        *)
            if [ -z "$REMOTE" ]; then
                REMOTE="$arg"
            else
                echo "Unknown argument: $arg" >&2
                exit 1
            fi
            ;;
    esac
done

# Remote SSH mode
if [ "$LOCAL_MODE" -eq 0 ] && [ -n "$REMOTE" ]; then
    case "$REMOTE" in
        *@*) ;;
        *)   REMOTE="defaultuser@${REMOTE}" ;;
    esac
    REMOTE_USER="${REMOTE%@*}"
    EXTRA="--local"
    [ "$KEEP_DATA" -eq 1 ] && EXTRA="$EXTRA --keep-data"

    echo "[1/3] Uploading ${APP_TITLE} uninstaller to ${REMOTE}..."
    ssh "$REMOTE" "cat > /tmp/${APP_NAME}-uninstall.sh && chmod 0755 /tmp/${APP_NAME}-uninstall.sh" < "$0"

    echo "[2/3] Running uninstaller on device..."
    if [ "$REMOTE_USER" = "root" ]; then
        ssh "$REMOTE" "sh /tmp/${APP_NAME}-uninstall.sh ${EXTRA}"
    else
        echo "      (Enter your Sailfish OS Developer Mode password when prompted by devel-su)"
        ssh -t "$REMOTE" "devel-su sh /tmp/${APP_NAME}-uninstall.sh ${EXTRA}"
    fi

    echo "[3/3] Cleaning up temporary files..."
    ssh "$REMOTE" "rm -f /tmp/${APP_NAME}-uninstall.sh" >/dev/null 2>&1 || true
    exit 0
fi

# Auto-elevate with devel-su on device
if [ "$(id -u)" -ne 0 ]; then
    if command -v devel-su >/dev/null 2>&1; then
        echo "Elevating with devel-su (enter your Sailfish OS Developer Mode password)..."
        if [ "$KEEP_DATA" -eq 1 ]; then
            exec devel-su sh "$0" --local --keep-data
        else
            exec devel-su sh "$0" --local
        fi
    fi
    echo "ERROR: Please run as root (devel-su sh uninstall.sh)" >&2
    exit 1
fi

# If invoked from inside /usr/share/${APP_NAME}, re-exec from /tmp so self-removal is clean
case "$0" in
    /usr/share/${APP_NAME}/*)
        TMP_SELF="/tmp/${APP_NAME}-uninstall-$$.sh"
        cp -f "$0" "$TMP_SELF"
        chmod 0755 "$TMP_SELF"
        if [ "$KEEP_DATA" -eq 1 ]; then
            exec sh "$TMP_SELF" --local --keep-data
        else
            exec sh "$TMP_SELF" --local
        fi
        ;;
    /tmp/${APP_NAME}-uninstall-*.sh)
        trap 'rm -f "$0"' EXIT INT TERM
        ;;
esac

DEF_USER="defaultuser"
[ -d /home/defaultuser ] || DEF_USER="nemo"
DEF_HOME="/home/${DEF_USER}"
DEF_UID="$(id -u "$DEF_USER" 2>/dev/null || echo 100000)"

echo "Uninstalling ${APP_TITLE} (${APP_NAME})..."

# 1. Stop any running Tech-Music processes
if [ -f "${DEF_HOME}/.local/share/${APP_NAME}/run.pids" ]; then
    for pid in $(cat "${DEF_HOME}/.local/share/${APP_NAME}/run.pids" 2>/dev/null || true); do
        kill "$pid" 2>/dev/null || true
    done
fi
pkill -f "harbour-tech-music" 2>/dev/null || true
pkill -f "techmusic-launch" 2>/dev/null || true
pkill -f "comp-techmusic" 2>/dev/null || true
sleep 0.3

# 2. Remove system application files, launcher symlinks, desktop entries, and icons
rm -rf "/usr/share/${APP_NAME}"
rm -f \
    "/usr/bin/${APP_NAME}-view" \
    "/usr/share/applications/${APP_NAME}.desktop" \
    "/usr/share/applications/${APP_NAME}-view.desktop"

for sz in 86 108 128 172; do
    rm -f "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
done

# 3. Remove Tech-Music plugin from TechApps Settings Hub
APPS_D="/usr/share/techapps-settings/apps.d"
rm -f \
    "${APPS_D}/10-tech-music.json" \
    "${APPS_D}/TechMusicSettingsPage.qml" \
    "${APPS_D}/techmusic_settings_helper.py" \
    "${APPS_D}/__pycache__/techmusic_settings_helper"*.pyc

# Remove shared TechApps Settings Hub ONLY if no other TechApps plugins remain
if [ -d "${APPS_D}" ] && ! ls "${APPS_D}"/*.json >/dev/null 2>&1; then
    echo "No other TechApps plugins remaining — removing shared TechApps Settings Hub..."
    rm -rf /usr/share/techapps-settings
    rm -f /usr/share/jolla-settings/entries/techapps.json
    for d in icons-monochrome z1.0/icons-monochrome z1.25/icons-monochrome z1.5/icons-monochrome z1.75/icons-monochrome z2.0/icons-monochrome z2.5/icons-monochrome; do
        rm -f "/usr/share/themes/sailfish-default/silica/${d}/icon-m-techapps.png"
    done
fi

# 4. Clean stale Wayland runtime sockets
rm -f "/run/user/${DEF_UID}/wayland-techmusic"* 2>/dev/null || true

# 5. Remove all per-user data, profile, DSP settings, and cache (unless --keep-data)
if [ "$KEEP_DATA" -eq 0 ]; then
    echo "Purging all per-user ${APP_TITLE} profile, settings, and cache..."
    rm -rf \
        "${DEF_HOME}/.local/share/${APP_NAME}" \
        "${DEF_HOME}/.local/share/org.techmusic" \
        "${DEF_HOME}/.config/${APP_NAME}" \
        "${DEF_HOME}/.config/org.techmusic" \
        "${DEF_HOME}/.cache/${APP_NAME}" \
        "${DEF_HOME}/.cache/org.techmusic"
else
    echo "Preserving per-user data (--keep-data)."
fi

# 6. Refresh Sailfish OS desktop & icon caches
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true

if [ "$KEEP_DATA" -eq 0 ]; then
    echo "Done! ${APP_TITLE} and all of its user data/settings/cache have been completely removed."
else
    echo "Done! ${APP_TITLE} system files removed (user profile & settings preserved)."
fi
