#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# install.sh - Install Tech-Music (harbour-tech-music) + unified Sailfish OS Settings > TechApps hub
#
# Usage:
#   From PC over SSH:   ./install.sh root@192.168.100.121
#   Directly on phone:  devel-su ./install.sh
set -euo pipefail

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
APP_NAME="harbour-tech-music"

if [ $# -ge 1 ] && [ "$1" != "--local" ]; then
    REMOTE="$1"
    echo "[1/3] Uploading Tech-Music & TechApps Settings to ${REMOTE}..."
    ssh "$REMOTE" "rm -rf /tmp/${APP_NAME}-install && mkdir -p /tmp/${APP_NAME}-install"
    tar -cf - --exclude='.git' --exclude='__pycache__' --exclude='*.pyc' --exclude='.DS_Store' -C "${APP_DIR}" . \
        | ssh "$REMOTE" "tar -xf - -C /tmp/${APP_NAME}-install"
    echo "[2/3] Running installer on device..."
    ssh "$REMOTE" "chmod +x /tmp/${APP_NAME}-install/install.sh && /tmp/${APP_NAME}-install/install.sh --local"
    echo "[3/3] Cleaning up temporary files..."
    ssh "$REMOTE" "rm -rf /tmp/${APP_NAME}-install"
    exit 0
fi

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Please run as root (devel-su ./install.sh)" >&2
    exit 1
fi

echo "Installing Tech-Music into /usr/share/${APP_NAME}..."
mkdir -p \
    "/usr/share/${APP_NAME}/engine" \
    /usr/share/applications

cp -a "${APP_DIR}/engine/"* "/usr/share/${APP_NAME}/engine/"
cp -a "${APP_DIR}/VERSION" "/usr/share/${APP_NAME}/VERSION"
if [ -f "${APP_DIR}/uninstall.sh" ]; then
    cp -a "${APP_DIR}/uninstall.sh" "/usr/share/${APP_NAME}/uninstall.sh"
fi
cp -a "${APP_DIR}/${APP_NAME}.desktop" "/usr/share/applications/${APP_NAME}.desktop"
cp -a "${APP_DIR}/${APP_NAME}-view.desktop" "/usr/share/applications/${APP_NAME}-view.desktop"

if [ -x /opt/qt5/bin/qmlscene ]; then
    ln -sf /opt/qt5/bin/qmlscene "/usr/bin/${APP_NAME}-view"
fi

for sz in 86 108 128 172; do
    if [ -f "${APP_DIR}/icons/${APP_NAME}-${sz}.png" ]; then
        mkdir -p "/usr/share/icons/hicolor/${sz}x${sz}/apps"
        cp -a "${APP_DIR}/icons/${APP_NAME}-${sz}.png" \
              "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
        chmod 0644 "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
    fi
done

find "/usr/share/${APP_NAME}" -type d -exec chmod 0755 {} +
find "/usr/share/${APP_NAME}" -type f -exec chmod 0644 {} +
chmod 0755 "/usr/share/${APP_NAME}/engine/"*.sh
[ -f "/usr/share/${APP_NAME}/uninstall.sh" ] && chmod 0755 "/usr/share/${APP_NAME}/uninstall.sh"
chown -R root:root "/usr/share/${APP_NAME}"
chmod 0644 "/usr/share/applications/${APP_NAME}.desktop" "/usr/share/applications/${APP_NAME}-view.desktop"
chown root:root "/usr/share/applications/${APP_NAME}.desktop" "/usr/share/applications/${APP_NAME}-view.desktop"

# Install/update shared Sailfish OS Settings > System > TechApps hub and register Tech-Music plugin
if [ -f "${APP_DIR}/techapps-settings/install-techapps-hub.sh" ]; then
    sh "${APP_DIR}/techapps-settings/install-techapps-hub.sh" "${APP_DIR}/techapps-settings"
fi

update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true

echo "Done! Launch Tech-Music from the App Grid, and configure TechApps in Settings -> System -> TechApps."
