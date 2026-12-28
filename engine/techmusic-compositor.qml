// SPDX-License-Identifier: GPL-3.0-or-later
// techmusic-compositor.qml - Native OLED Sailfish OS Music Client Shell + Audiophile DSP & Vibe Shifter
import QtQuick 2.12
import QtQuick.Window 2.12
import QtWayland.Compositor 1.3

WaylandCompositor {
    id: compositor

    // Immutable Tech Suite package identifier — DO NOT CHANGE across releases
    readonly property string techAppId: "tech.music.com.pl"
    socketName: "wayland-techmusic"
    property int uiScale: 3
    property int renderScale: 2
    property int bridgePort: 19401
    property string uiLang: "pl"

    property string currentUrl: "https://music.youtube.com/"
    property string activeTab: "home"
    property var activeToplevel: null
    property var activeShellItem: null
    property int openPopupCount: 0
    property bool webInputOpen: false
    property bool studioOpen: false
    property bool studioLoaded: false
    onStudioOpenChanged: if (studioOpen && !studioLoaded) studioLoaded = true
    property bool lastWebInputFocused: false
    property string activeFieldPlaceholder: ""
    property bool activeFieldIsPassword: false
    property int lastRaiseSeq: 0
    property int lastUiVer: 0
    property string pendingOtpCode: ""
    property string pendingOtpSender: ""
    property string gesturePreview: ""

    // Live Audiophile DSP & Vibe Shifter state (synced with bridge + ~/.local/share/harbour-tech-music/settings.json)
    property bool dspEnabled: true
    property string dspPreset: "flat"
    property var dspEq: [0.0, 0.0, 0.0, 0.0, 0.0]
    property string dspVibe: "normal"
    property real dspSpatial: 0.0
    property bool dspNormalizer: false
    property bool dspAudioOnly: false
    property bool dspAttached: false

    // Live Now Playing & Sleep Timer state
    property bool mediaPlaying: false
    property string mediaTitle: ""
    property string mediaArtist: ""
    property bool sleepActive: false
    property int sleepRemainingSec: 0
    property int sleepTotalMin: 0

    readonly property bool hasActiveEffect: dspEnabled && (
        dspVibe !== "normal" ||
        dspPreset !== "flat" ||
        dspSpatial > 0.02 ||
        dspNormalizer ||
        dspAudioOnly
    )

    function t(plStr, enStr) {
        return uiLang === "pl" ? plStr : enStr
    }

    function formatCountdown(sec) {
        var s = Math.max(0, Math.floor(sec))
        var m = Math.floor(s / 60)
        var r = s % 60
        return m + ":" + (r < 10 ? "0" + r : "" + r)
    }

    function dspBadgeText() {
        if (sleepActive && sleepRemainingSec > 0) {
            return Math.max(1, Math.ceil(sleepRemainingSec / 60)) + "m"
        }
        if (!dspEnabled) return ""
        if (dspVibe === "slowed_reverb") return "SR"
        if (dspVibe === "nightcore") return "NC"
        if (dspVibe === "spatial_3d") return "3D"
        if (dspVibe === "lofi_tape") return "LF"
        if (dspAudioOnly) return "ECO"
        if (dspPreset !== "flat" || dspNormalizer || dspSpatial > 0.02) return "EQ"
        return ""
    }

    function bridgeRequest(method, path, payload, cb) {
        if (bridgePort <= 0) return
        var xhr = new XMLHttpRequest()
        xhr.open(method, "http://127.0.0.1:" + bridgePort + path, true)
        xhr.setRequestHeader("Content-Type", "application/json")
        xhr.onreadystatechange = function() {
            if (xhr.readyState === XMLHttpRequest.DONE && cb) {
                try { cb(JSON.parse(xhr.responseText || "{}")) } catch (e) { cb({ "ok": false }) }
            }
        }
        xhr.send(payload ? JSON.stringify(payload) : null)
    }

    function patchDsp(patch) {
        bridgeRequest("POST", "/dsp/update", patch, function(res) {
            if (res && res.ok && res.dsp) applyDspObj(res.dsp)
        })
    }

    function applyDspObj(d) {
        if (!d) return
        compositor.dspEnabled = !!d.dspEnabled
        if (d.preset) compositor.dspPreset = String(d.preset)
        if (d.eq && d.eq.length === 5) compositor.dspEq = [
            Number(d.eq[0]) || 0,
            Number(d.eq[1]) || 0,
            Number(d.eq[2]) || 0,
            Number(d.eq[3]) || 0,
            Number(d.eq[4]) || 0
        ]
        if (d.vibeMode) compositor.dspVibe = String(d.vibeMode)
        if (d.spatialAmount !== undefined) compositor.dspSpatial = Math.max(0, Math.min(1, Number(d.spatialAmount) || 0))
        if (d.normalizer !== undefined) compositor.dspNormalizer = !!d.normalizer
        if (d.audioOnly !== undefined) compositor.dspAudioOnly = !!d.audioOnly
    }

    function setEqBand(idx, dbVal) {
        var clamped = Math.round(Math.max(-12, Math.min(12, dbVal)) * 2) / 2
        var arr = [
            Number(dspEq[0]) || 0,
            Number(dspEq[1]) || 0,
            Number(dspEq[2]) || 0,
            Number(dspEq[3]) || 0,
            Number(dspEq[4]) || 0
        ]
        arr[idx] = clamped
        compositor.dspEq = arr
        compositor.dspPreset = "custom"
        eqDebounceTimer.restart()
    }

    Timer {
        id: eqDebounceTimer
        interval: 35
        repeat: false
        onTriggered: compositor.patchDsp({ "eq": compositor.dspEq, "preset": "custom" })
    }

    Timer {
        id: spatialDebounceTimer
        interval: 35
        repeat: false
        onTriggered: compositor.patchDsp({ "spatialAmount": Math.round(compositor.dspSpatial * 100) / 100 })
    }

    function applySnapshot(snap) {
        if (!snap || !snap.ok) return
        if (snap.ver) compositor.lastUiVer = snap.ver
        var st = snap.state
        if (st && st.ok) {
            if (st.url) compositor.currentUrl = st.url
            if (st.activeTab) compositor.activeTab = st.activeTab
            if (st.raiseSeq && st.raiseSeq > compositor.lastRaiseSeq) {
                compositor.lastRaiseSeq = st.raiseSeq
                hostWin.visible = false
                raiseShowTimer.restart()
            }
        }
        var fc = snap.focus
        if (fc && fc.ok && !studioOpen) {
            compositor.activeFieldPlaceholder = fc.placeholder || ""
            compositor.activeFieldIsPassword = !!fc.isPassword
            if (fc.focused && !compositor.lastWebInputFocused) {
                compositor.webInputOpen = true
            } else if (!fc.focused && compositor.lastWebInputFocused) {
                compositor.webInputOpen = false
            }
            compositor.lastWebInputFocused = !!fc.focused
        }
        var otp = snap.otp
        if (otp && otp.ok && otp.hasOtp && otp.code) {
            compositor.pendingOtpCode = String(otp.code)
            compositor.pendingOtpSender = String(otp.sender || "SMS")
        } else if (otp && otp.ok && !otp.hasOtp) {
            compositor.pendingOtpCode = ""
            compositor.pendingOtpSender = ""
        }
        if (snap.dsp) {
            applyDspObj(snap.dsp)
        }
        var md = snap.media
        if (md && md.ok) {
            compositor.mediaPlaying = !!md.playing
            compositor.mediaTitle = String(md.title || "")
            compositor.mediaArtist = String(md.artist || "")
            compositor.dspAttached = !!md.dspAttached
        }
        var sl = snap.sleep
        if (sl) {
            compositor.sleepActive = !!sl.active
            compositor.sleepRemainingSec = Number(sl.remainingSec) || 0
            compositor.sleepTotalMin = Number(sl.totalMin) || 0
        }
    }

    function startUiEventLoop() {
        if (bridgePort <= 0) return
        var xhr = new XMLHttpRequest()
        xhr.open("GET", "http://127.0.0.1:" + bridgePort + "/ui/events?since=" + compositor.lastUiVer, true)
        xhr.onreadystatechange = function() {
            if (xhr.readyState === XMLHttpRequest.DONE) {
                if (xhr.status === 200) {
                    try { compositor.applySnapshot(JSON.parse(xhr.responseText || "{}")) } catch (e) {}
                    Qt.callLater(compositor.startUiEventLoop)
                } else {
                    uiEventRetryTimer.interval = 350
                    uiEventRetryTimer.restart()
                }
            }
        }
        xhr.send(null)
    }

    function consumePendingOtp() {
        if (pendingOtpCode.length < 4) return
        bridgeRequest("POST", "/otp/consume", {}, function() {
            compositor.pendingOtpCode = ""
            compositor.pendingOtpSender = ""
        })
    }

    function dismissPendingOtp() {
        bridgeRequest("POST", "/otp/dismiss", {}, function() {
            compositor.pendingOtpCode = ""
            compositor.pendingOtpSender = ""
        })
    }

    function closeAllOverlays() {
        var wasWebInput = webInputOpen
        studioOpen = false
        webInputOpen = false
        if (wasWebInput) {
            lastWebInputFocused = false
            bridgeRequest("POST", "/blur", {}, null)
        }
    }

    function submitWebInput() {
        studioOpen = false
        webInputOpen = false
        lastWebInputFocused = false
        // Atomic Enter + deferred blur inside content.js so /blur never races ahead of search submit
        bridgeRequest("POST", "/key", { "key": "Enter", "blurAfter": true }, null)
    }

    function syncToplevelSize() {
        if (!activeToplevel || !activeShellItem || !activeShellItem.surface) return
        var s = Math.max(1, compositor.uiScale)
        var r = Math.max(1, compositor.renderScale)
        var baseW = Math.max(320, Math.round(hostWin.width / s))
        var maxW = Math.max(baseW, Math.round(hostWin.width / r))
        // Chromium --kiosk enforces a 500 DIP minimum width on TYPE_NORMAL windows.
        // Request a strictly bounded width (500..maxW) and proportional height so rendered
        // pixels stay 1:1 square with zero feedback resize loops and zero Esc toast.
        var w = Math.min(maxW, Math.max(500, baseW))
        var h = Math.max(240, Math.round(hostWin.viewportHeight * (w / Math.max(1, hostWin.width))))
        try {
            activeToplevel.sendFullscreen(Qt.size(w, h))
        } catch (e) {}
    }

    Timer {
        id: uiEventRetryTimer
        interval: 40
        repeat: false
        onTriggered: compositor.startUiEventLoop()
    }

    Timer {
        id: raiseShowTimer
        interval: 80
        repeat: false
        onTriggered: {
            hostWin.visible = true
            hostWin.showFullScreen()
            hostWin.raise()
            hostWin.requestActivate()
            compositor.syncToplevelSize()
        }
    }

    Component.onCompleted: uiEventRetryTimer.restart()

    WaylandOutput {
        sizeFollowsWindow: true
        scaleFactor: Math.max(1, compositor.renderScale)
        window: Window {
            id: hostWin
            visible: true
            width: Screen.width > 0 ? Screen.width : 1080
            height: Screen.height > 0 ? Screen.height : 2340
            color: "#030303"
            title: "Tech-Music"
            flags: Qt.Window

            Component.onCompleted: showFullScreen()

            onClosing: {
                close.accepted = true
                if (compositor.activeToplevel) {
                    try { compositor.activeToplevel.sendClose() } catch (e) {}
                }
                Qt.quit()
            }

            readonly property int s: Math.max(1, compositor.uiScale)
            readonly property int tabBarHeight: Math.round(58 * s)
            readonly property int inputDockHeight: compositor.webInputOpen ? Math.round(44 * s) : 0
            readonly property int keyboardHeight: compositor.webInputOpen ? Math.round(236 * s) : 0
            readonly property int viewportHeight: Math.max(
                Math.round(240 * s),
                height - tabBarHeight - (compositor.webInputOpen ? (inputDockHeight + keyboardHeight) : 0)
            )

            readonly property real baseLogicalW: Math.min(
                Math.max(320, hostWin.width / Math.max(1, compositor.renderScale)),
                Math.max(500, hostWin.width / hostWin.s)
            )
            readonly property real baseLogicalH: Math.max(
                240,
                hostWin.viewportHeight * (baseLogicalW / Math.max(1, hostWin.width))
            )
            readonly property real activeSurfW: (compositor.activeShellItem && compositor.activeShellItem.surfW >= 320 && compositor.activeShellItem.surfW <= hostWin.width)
                ? compositor.activeShellItem.surfW : baseLogicalW
            readonly property real activeSurfH: (compositor.activeShellItem && compositor.activeShellItem.surfH >= 240 && compositor.activeShellItem.surfH <= hostWin.height)
                ? compositor.activeShellItem.surfH : baseLogicalH

            onViewportHeightChanged: resizeDebounce.restart()
            onWidthChanged: resizeDebounce.restart()

            Timer {
                id: resizeDebounce
                interval: 35
                repeat: false
                onTriggered: compositor.syncToplevelSize()
            }

            // 1. Full-bleed OLED Music Content Viewport with 1:1 touch-accurate Wayland scaling
            Item {
                id: viewportClip
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: hostWin.viewportHeight
                clip: true

                Item {
                    id: surfaceContainer
                    width: hostWin.activeSurfW
                    height: hostWin.activeSurfH
                    transform: Scale {
                        origin.x: 0
                        origin.y: 0
                        xScale: hostWin.width / Math.max(1, surfaceContainer.width)
                        yScale: hostWin.viewportHeight / Math.max(1, surfaceContainer.height)
                    }
                }

                Item {
                    id: popupContainer
                    visible: compositor.openPopupCount > 0
                    width: surfaceContainer.width
                    height: surfaceContainer.height
                    transform: Scale {
                        origin.x: 0
                        origin.y: 0
                        xScale: hostWin.width / Math.max(1, popupContainer.width)
                        yScale: hostWin.viewportHeight / Math.max(1, popupContainer.height)
                    }
                    z: 10
                }

                // Native Tech-Music Splash Screen
                Rectangle {
                    anchors.fill: parent
                    color: "#05070d"
                    visible: surfaceContainer.children.length === 0

                    Column {
                        anchors.centerIn: parent
                        spacing: 14 * hostWin.s

                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: 78 * hostWin.s
                            height: 78 * hostWin.s
                            radius: 22 * hostWin.s
                            color: "#101624"
                            border.color: "#ff2a55"
                            border.width: Math.max(2, hostWin.s)

                            Text {
                                anchors.centerIn: parent
                                text: "♫"
                                color: "#ff2a55"
                                font.pixelSize: 38 * hostWin.s
                                font.bold: true
                            }
                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "Tech-Music"
                            color: "#f2f6ff"
                            font.pixelSize: 22 * hostWin.s
                            font.bold: true
                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: compositor.t("Uruchamianie silnika Audiophile DSP...", "Starting Audiophile DSP engine...")
                            color: "#7f8da6"
                            font.pixelSize: 13 * hostWin.s
                        }
                    }
                }
            }

            // 2. Scrim when Audiophile DSP & Vibe Studio is open
            Rectangle {
                anchors.fill: parent
                z: 40
                color: "#aa020408"
                visible: compositor.studioOpen
                MouseArea {
                    anchors.fill: parent
                    onClicked: compositor.studioOpen = false
                }
            }

            // 3. Lazy-loaded Audiophile DSP & Vibe Shifter Studio Bottom Sheet (0 startup scene-graph nodes)
            Loader {
                id: dspStudioLoader
                z: 50
                active: compositor.studioLoaded
                visible: compositor.studioOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: musicTabBar.top
                height: item ? item.height : 0
                sourceComponent: dspStudioComponent
            }

            Component {
                id: dspStudioComponent
                Rectangle {
                    id: dspStudioSheet
                    width: dspStudioLoader.width
                    height: Math.min(hostWin.height - hostWin.tabBarHeight - 36 * hostWin.s, studioFlick.contentHeight + 24 * hostWin.s)
                    color: "#0b0e16"
                    radius: 20 * hostWin.s

                // Square off bottom corners seamlessly above tab bar
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 20 * hostWin.s
                    color: parent.color
                }

                // Neon top rim
                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: compositor.hasActiveEffect ? "#00e5ff" : "#242b3d"
                }

                Flickable {
                    id: studioFlick
                    anchors.fill: parent
                    anchors.margins: 12 * hostWin.s
                    contentWidth: width
                    contentHeight: studioCol.implicitHeight + 12 * hostWin.s
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Column {
                        id: studioCol
                        width: studioFlick.width
                        spacing: 11 * hostWin.s

                        // Drag handle
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: 42 * hostWin.s
                            height: 4 * hostWin.s
                            radius: 2 * hostWin.s
                            color: "#3a4359"
                        }

                        // Header: Live Track / Title + Master DSP Toggle
                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Column {
                                width: parent.width - 102 * hostWin.s
                                spacing: 2 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter

                                Text {
                                    width: parent.width
                                    text: compositor.mediaTitle.length > 0
                                          ? compositor.mediaTitle
                                          : compositor.t("Audiophile DSP Studio", "Audiophile DSP Studio")
                                    color: "#f2f6ff"
                                    font.pixelSize: 15 * hostWin.s
                                    font.bold: true
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: parent.width
                                    text: compositor.mediaArtist.length > 0
                                          ? (compositor.mediaArtist + (compositor.dspEnabled ? " • DSP" : " • Bypass"))
                                          : compositor.t("5-pasmowy EQ • Vibe Shifter • Sleep Fade", "5-Band EQ • Vibe Shifter • Sleep Fade")
                                    color: compositor.dspEnabled ? "#00e5ff" : "#7e8ba3"
                                    font.pixelSize: 11 * hostWin.s
                                    elide: Text.ElideRight
                                }
                            }

                            Rectangle {
                                width: 94 * hostWin.s
                                height: 34 * hostWin.s
                                radius: 17 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                color: compositor.dspEnabled ? "#082936" : "#181d2b"
                                border.color: compositor.dspEnabled ? "#00e5ff" : "#30384d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.dspEnabled ? "● DSP ON" : "○ BYPASS"
                                    color: compositor.dspEnabled ? "#00e5ff" : "#8996b0"
                                    font.pixelSize: 11 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.patchDsp({ "dspEnabled": !compositor.dspEnabled })
                                }
                            }
                        }

                        // Compact Quick Playback Transport Row
                        Row {
                            width: parent.width
                            spacing: 6 * hostWin.s

                            Repeater {
                                model: [
                                    { "cmd": "prev",   "lbl": "⏮" },
                                    { "cmd": "toggle", "lbl": compositor.mediaPlaying ? "⏸  " + compositor.t("Pauza", "Pause") : "▶  " + compositor.t("Odtwórz", "Play") },
                                    { "cmd": "next",   "lbl": "⏭" }
                                ]
                                delegate: Rectangle {
                                    width: index === 1 ? (studioCol.width - 124 * hostWin.s) : 56 * hostWin.s
                                    height: 36 * hostWin.s
                                    radius: 10 * hostWin.s
                                    color: index === 1 ? "#1b2235" : "#141927"
                                    border.color: index === 1 ? "#ff2a55" : "#232a3d"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.lbl
                                        color: "#f2f6ff"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.bridgeRequest("POST", "/media/action", { "action": modelData.cmd }, null)
                                    }
                                }
                            }
                        }

                        // Section: VIBE SHIFTER
                        Text {
                            text: compositor.t("VIBE SHIFTER", "VIBE SHIFTER")
                            color: "#7f8da6"
                            font.pixelSize: 10 * hostWin.s
                            font.bold: true
                            font.letterSpacing: 1.2
                        }

                        Flow {
                            width: parent.width
                            spacing: 6 * hostWin.s

                            Repeater {
                                model: [
                                    { "id": "normal",        "pl": "Normal",         "en": "Normal" },
                                    { "id": "slowed_reverb", "pl": "Slowed+Reverb",  "en": "Slowed+Reverb" },
                                    { "id": "nightcore",     "pl": "Nightcore",      "en": "Nightcore" },
                                    { "id": "spatial_3d",    "pl": "Spatial 3D",     "en": "Spatial 3D" },
                                    { "id": "lofi_tape",     "pl": "Lo-Fi Tape",     "en": "Lo-Fi Tape" }
                                ]
                                delegate: Rectangle {
                                    property bool active: compositor.dspVibe === modelData.id
                                    width: vibeLbl.implicitWidth + 20 * hostWin.s
                                    height: 32 * hostWin.s
                                    radius: 16 * hostWin.s
                                    color: active ? "#ff2a55" : "#151b2a"
                                    border.color: active ? "#ff5c7c" : "#252d42"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                    Text {
                                        id: vibeLbl
                                        anchors.centerIn: parent
                                        text: compositor.t(modelData.pl, modelData.en)
                                        color: active ? "#ffffff" : "#b8c4db"
                                        font.pixelSize: 12 * hostWin.s
                                        font.bold: active
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.patchDsp({ "vibeMode": modelData.id, "dspEnabled": true })
                                    }
                                }
                            }
                        }

                        // Section: 5-BAND EQUALIZER + PRESETS
                        Row {
                            width: parent.width
                            Text {
                                text: compositor.t("EQUALIZER 5-PASMOWY", "5-BAND EQUALIZER")
                                color: "#7f8da6"
                                font.pixelSize: 10 * hostWin.s
                                font.bold: true
                                font.letterSpacing: 1.2
                                width: parent.width - 70 * hostWin.s
                            }
                            Text {
                                text: compositor.t("Reset", "Reset")
                                color: "#00e5ff"
                                font.pixelSize: 11 * hostWin.s
                                font.bold: true
                                horizontalAlignment: Text.AlignRight
                                width: 70 * hostWin.s
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.patchDsp({ "preset": "flat", "spatialAmount": 0.0, "vibeMode": "normal" })
                                }
                            }
                        }

                        Flow {
                            width: parent.width
                            spacing: 5 * hostWin.s

                            Repeater {
                                model: [
                                    { "id": "flat",          "pl": "Flat",       "en": "Flat" },
                                    { "id": "deep_bass",     "pl": "Deep Bass",  "en": "Deep Bass" },
                                    { "id": "vocal_crystal", "pl": "Wokal",      "en": "Vocal" },
                                    { "id": "club",          "pl": "Club",       "en": "Club" },
                                    { "id": "acoustic",      "pl": "Akustyczny", "en": "Acoustic" },
                                    { "id": "late_night",    "pl": "Nocny",      "en": "Late Night" },
                                    { "id": "lofi_vinyl",    "pl": "Lo-Fi",      "en": "Lo-Fi" }
                                ]
                                delegate: Rectangle {
                                    property bool active: compositor.dspPreset === modelData.id
                                    width: preLbl.implicitWidth + 16 * hostWin.s
                                    height: 28 * hostWin.s
                                    radius: 14 * hostWin.s
                                    color: active ? "#0b2e3d" : "#141926"
                                    border.color: active ? "#00e5ff" : "#22293b"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                    Text {
                                        id: preLbl
                                        anchors.centerIn: parent
                                        text: compositor.t(modelData.pl, modelData.en)
                                        color: active ? "#00e5ff" : "#9aa8c4"
                                        font.pixelSize: 11 * hostWin.s
                                        font.bold: active
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.patchDsp({ "preset": modelData.id, "dspEnabled": true })
                                    }
                                }
                            }
                        }

                        // Interactive 5-Band Touch Vertical EQ Sliders
                        Rectangle {
                            width: parent.width
                            height: 132 * hostWin.s
                            radius: 14 * hostWin.s
                            color: "#070a10"
                            border.color: "#1b2233"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                            // Center 0 dB hairline
                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 12 * hostWin.s
                                anchors.rightMargin: 12 * hostWin.s
                                y: 22 * hostWin.s + (82 * hostWin.s) * 0.5
                                height: Math.max(1, Math.round(hostWin.s * 0.4))
                                color: "#252e45"
                            }

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: 8 * hostWin.s
                                anchors.rightMargin: 8 * hostWin.s

                                Repeater {
                                    model: ["60Hz", "230Hz", "910Hz", "3.6k", "14k"]
                                    delegate: Item {
                                        width: (studioCol.width - 16 * hostWin.s) / 5
                                        height: parent.height
                                        property real dbVal: (compositor.dspEq && compositor.dspEq.length > index) ? Number(compositor.dspEq[index]) : 0
                                        property real trackTop: 22 * hostWin.s
                                        property real trackH: 82 * hostWin.s
                                        property real norm: (12.0 - dbVal) / 24.0
                                        property real knobY: trackTop + norm * trackH

                                        Text {
                                            anchors.top: parent.top
                                            anchors.topMargin: 4 * hostWin.s
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: (dbVal > 0 ? "+" : "") + dbVal.toFixed(1)
                                            color: Math.abs(dbVal) > 0.1 ? "#00e5ff" : "#75829c"
                                            font.pixelSize: 10 * hostWin.s
                                            font.bold: Math.abs(dbVal) > 0.1
                                        }

                                        // Vertical groove
                                        Rectangle {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            y: parent.trackTop
                                            width: 4 * hostWin.s
                                            height: parent.trackH
                                            radius: 2 * hostWin.s
                                            color: "#1b2234"
                                        }

                                        // Active bar from 0 dB center to knob
                                        Rectangle {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            width: 4 * hostWin.s
                                            radius: 2 * hostWin.s
                                            color: dbVal >= 0 ? "#00e5ff" : "#ff2a55"
                                            y: Math.min(parent.trackTop + parent.trackH * 0.5, parent.knobY)
                                            height: Math.max(2 * hostWin.s, Math.abs(parent.knobY - (parent.trackTop + parent.trackH * 0.5)))
                                        }

                                        // Neon thumb
                                        Rectangle {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            y: parent.knobY - 8 * hostWin.s
                                            width: 16 * hostWin.s
                                            height: 16 * hostWin.s
                                            radius: 8 * hostWin.s
                                            color: "#f2f6ff"
                                            border.color: dbVal >= 0 ? "#00e5ff" : "#ff2a55"
                                            border.width: Math.max(2, Math.round(hostWin.s * 0.8))
                                        }

                                        Text {
                                            anchors.bottom: parent.bottom
                                            anchors.bottomMargin: 5 * hostWin.s
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: modelData
                                            color: "#9aa8c4"
                                            font.pixelSize: 10 * hostWin.s
                                            font.bold: true
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            preventStealing: true
                                            function updateFromY(my) {
                                                var ratio = (my - parent.trackTop) / Math.max(1, parent.trackH)
                                                ratio = Math.max(0, Math.min(1, ratio))
                                                var db = 12.0 - ratio * 24.0
                                                compositor.setEqBand(index, db)
                                            }
                                            onPressed: updateFromY(mouse.y)
                                            onPositionChanged: if (pressed) updateFromY(mouse.y)
                                        }
                                    }
                                }
                            }
                        }

                        // Spatial 3D / Reverb Depth Slider
                        Rectangle {
                            width: parent.width
                            height: 44 * hostWin.s
                            radius: 12 * hostWin.s
                            color: "#111623"

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: 12 * hostWin.s
                                anchors.rightMargin: 12 * hostWin.s
                                spacing: 10 * hostWin.s

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 82 * hostWin.s
                                    text: compositor.t("Spatial 3D", "Spatial 3D")
                                    color: "#cfd8ea"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }

                                Item {
                                    id: spTrack
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 134 * hostWin.s
                                    height: parent.height

                                    Rectangle {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width
                                        height: 5 * hostWin.s
                                        radius: 2.5 * hostWin.s
                                        color: "#222a3f"
                                    }

                                    Rectangle {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width * compositor.dspSpatial
                                        height: 5 * hostWin.s
                                        radius: 2.5 * hostWin.s
                                        color: "#00e5ff"
                                    }

                                    Rectangle {
                                        anchors.verticalCenter: parent.verticalCenter
                                        x: Math.max(0, Math.min(parent.width - width, parent.width * compositor.dspSpatial - width / 2))
                                        width: 16 * hostWin.s
                                        height: 16 * hostWin.s
                                        radius: 8 * hostWin.s
                                        color: "#ffffff"
                                        border.color: "#00e5ff"
                                        border.width: Math.max(2, Math.round(hostWin.s * 0.7))
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        preventStealing: true
                                        function setSp(mx) {
                                            var r = Math.max(0, Math.min(1, mx / Math.max(1, spTrack.width)))
                                            compositor.dspSpatial = Math.round(r * 20) / 20
                                            spatialDebounceTimer.restart()
                                        }
                                        onPressed: setSp(mouse.x)
                                        onPositionChanged: if (pressed) setSp(mouse.x)
                                    }
                                }

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 34 * hostWin.s
                                    horizontalAlignment: Text.AlignRight
                                    text: Math.round(compositor.dspSpatial * 100) + "%"
                                    color: compositor.dspSpatial > 0.01 ? "#00e5ff" : "#7e8ba3"
                                    font.pixelSize: 11 * hostWin.s
                                    font.bold: true
                                }
                            }
                        }

                        // Pro Toggles: Loudness Normalizer & Audio-Only Battery Saver
                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Rectangle {
                                width: (parent.width - 8 * hostWin.s) / 2
                                height: 42 * hostWin.s
                                radius: 12 * hostWin.s
                                color: compositor.dspNormalizer ? "#092b3a" : "#141926"
                                border.color: compositor.dspNormalizer ? "#00e5ff" : "#232a3d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                Text {
                                    anchors.centerIn: parent
                                    text: (compositor.dspNormalizer ? "● " : "○ ") + compositor.t("Normalizator", "Normalizer")
                                    color: compositor.dspNormalizer ? "#00e5ff" : "#b8c4db"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: compositor.dspNormalizer
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.patchDsp({ "normalizer": !compositor.dspNormalizer, "dspEnabled": true })
                                }
                            }

                            Rectangle {
                                width: (parent.width - 8 * hostWin.s) / 2
                                height: 42 * hostWin.s
                                radius: 12 * hostWin.s
                                color: compositor.dspAudioOnly ? "#2a1220" : "#141926"
                                border.color: compositor.dspAudioOnly ? "#ff2a55" : "#232a3d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                Text {
                                    anchors.centerIn: parent
                                    text: (compositor.dspAudioOnly ? "● " : "○ ") + compositor.t("Tylko Audio (ECO)", "Audio-Only (ECO)")
                                    color: compositor.dspAudioOnly ? "#ff5c7c" : "#b8c4db"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: compositor.dspAudioOnly
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.patchDsp({ "audioOnly": !compositor.dspAudioOnly })
                                }
                            }
                        }

                        // Sleep Timer with Smooth 10-Second Fade-Out
                        Row {
                            width: parent.width
                            Text {
                                text: compositor.t("SLEEP TIMER (PŁYNNE WYCISZENIE)", "SLEEP TIMER (SMOOTH FADE-OUT)")
                                color: "#7f8da6"
                                font.pixelSize: 10 * hostWin.s
                                font.bold: true
                                font.letterSpacing: 1.0
                                width: parent.width - 78 * hostWin.s
                            }
                            Text {
                                width: 78 * hostWin.s
                                horizontalAlignment: Text.AlignRight
                                text: compositor.sleepActive ? ("⏳ " + compositor.formatCountdown(compositor.sleepRemainingSec)) : compositor.t("Wył.", "Off")
                                color: compositor.sleepActive ? "#00e5ff" : "#75829c"
                                font.pixelSize: 11 * hostWin.s
                                font.bold: compositor.sleepActive
                            }
                        }

                        Row {
                            width: parent.width
                            spacing: 6 * hostWin.s

                            Repeater {
                                model: [0, 15, 30, 45, 60]
                                delegate: Rectangle {
                                    property bool isCur: (modelData === 0 && !compositor.sleepActive) || (compositor.sleepActive && compositor.sleepTotalMin === modelData)
                                    width: (studioCol.width - 24 * hostWin.s) / 5
                                    height: 34 * hostWin.s
                                    radius: 10 * hostWin.s
                                    color: isCur ? (modelData === 0 ? "#1f2638" : "#0a2d3d") : "#141926"
                                    border.color: isCur ? (modelData === 0 ? "#495675" : "#00e5ff") : "#22293b"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData === 0 ? compositor.t("Wył", "Off") : (modelData + "m")
                                        color: isCur ? "#ffffff" : "#9aa8c4"
                                        font.pixelSize: 12 * hostWin.s
                                        font.bold: isCur
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.bridgeRequest("POST", "/sleep/set", { "minutes": modelData }, null)
                                    }
                                }
                            }
                        }

                        // Quick Utilities Row
                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Rectangle {
                                width: (parent.width - 16 * hostWin.s) / 3
                                height: 40 * hostWin.s
                                radius: 11 * hostWin.s
                                color: "#171c2b"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("↻ Odśwież", "↻ Reload")
                                    color: "#e6f1ff"
                                    font.pixelSize: 12 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.studioOpen = false
                                        compositor.bridgeRequest("POST", "/reload", {}, null)
                                    }
                                }
                            }

                            Rectangle {
                                width: (parent.width - 16 * hostWin.s) / 3
                                height: 40 * hostWin.s
                                radius: 11 * hostWin.s
                                color: "#171c2b"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("⌨ Klawiatura", "⌨ Keyboard")
                                    color: "#00e5ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.studioOpen = false
                                        compositor.webInputOpen = true
                                    }
                                }
                            }

                            Rectangle {
                                width: (parent.width - 16 * hostWin.s) / 3
                                height: 40 * hostWin.s
                                radius: 11 * hostWin.s
                                color: "#2b141e"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("✕ Zamknij", "✕ Close")
                                    color: "#ff5c7c"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: Qt.quit()
                                }
                            }
                        }
                    }
                }
                }
            }

            // 4. Web Input Dock (Live Direct Typing into Search / Sign-In)
            Rectangle {
                id: webInputDock
                z: 65
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: touchKeyboardLoader.top
                height: hostWin.inputDockHeight
                visible: compositor.webInputOpen
                color: "#0c0f17"

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(1, Math.round(hostWin.s * 0.5))
                    color: "#262c3d"
                }

                Row {
                    anchors.fill: parent
                    anchors.margins: 6 * hostWin.s
                    spacing: 8 * hostWin.s

                    Rectangle {
                        width: 40 * hostWin.s
                        height: parent.height
                        radius: 10 * hostWin.s
                        color: "#191f2e"
                        Text {
                            anchors.centerIn: parent
                            text: "▾"
                            color: "#cfd8ea"
                            font.pixelSize: 18 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.closeAllOverlays()
                        }
                    }

                    Text {
                        width: parent.width - 104 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        text: compositor.activeFieldPlaceholder.length > 0
                              ? compositor.activeFieldPlaceholder
                              : compositor.t("Szukaj utworów, wykonawców...", "Search songs, artists...")
                        color: "#9aa8c4"
                        font.pixelSize: 13 * hostWin.s
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        width: 48 * hostWin.s
                        height: parent.height
                        radius: 10 * hostWin.s
                        color: "#ff2a55"
                        Text {
                            anchors.centerIn: parent
                            text: "↵"
                            color: "#ffffff"
                            font.pixelSize: 17 * hostWin.s
                            font.bold: true
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.submitWebInput()
                        }
                    }
                }
            }

            // 5. Hardened One-Tap FishMessage SMS OTP Autofill Pill
            Rectangle {
                id: otpBanner
                z: 75
                visible: compositor.pendingOtpCode.length >= 4 && !compositor.studioOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 10 * hostWin.s
                anchors.rightMargin: 10 * hostWin.s
                anchors.bottom: compositor.webInputOpen ? webInputDock.top : musicTabBar.top
                anchors.bottomMargin: 8 * hostWin.s
                height: 46 * hostWin.s
                radius: 23 * hostWin.s
                color: "#0e2034"
                border.color: "#00e5ff"
                border.width: Math.max(2, Math.round(hostWin.s * 0.7))

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 14 * hostWin.s
                    anchors.rightMargin: 6 * hostWin.s
                    spacing: 8 * hostWin.s

                    Text {
                        width: parent.width - 42 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        text: "🔐 " + compositor.t("Wklej kod ", "Paste code ") + compositor.pendingOtpCode
                              + (compositor.pendingOtpSender.length > 0 ? (" (" + compositor.pendingOtpSender + ")") : "")
                        color: "#00e5ff"
                        font.pixelSize: 14 * hostWin.s
                        font.bold: true
                        elide: Text.ElideRight
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.consumePendingOtp()
                        }
                    }

                    Rectangle {
                        width: 32 * hostWin.s
                        height: 32 * hostWin.s
                        radius: 16 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        color: "#1b3352"
                        Text {
                            anchors.centerIn: parent
                            text: "✕"
                            color: "#cfe4ff"
                            font.pixelSize: 13 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.dismissPendingOtp()
                        }
                    }
                }
            }

            // 6. Gesture Feedback Pill
            Rectangle {
                z: 80
                visible: compositor.gesturePreview.length > 0 && !compositor.webInputOpen
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: musicTabBar.top
                anchors.bottomMargin: 12 * hostWin.s
                width: gHudLbl.implicitWidth + 30 * hostWin.s
                height: 36 * hostWin.s
                radius: 18 * hostWin.s
                color: "#e610131c"
                border.color: "#ff2a55"
                border.width: Math.max(2, Math.round(hostWin.s * 0.6))

                Text {
                    id: gHudLbl
                    anchors.centerIn: parent
                    text: compositor.gesturePreview === "back"
                          ? compositor.t("‹  Wstecz", "‹  Back")
                          : (compositor.gesturePreview === "forward"
                             ? compositor.t("Dalej  ›", "Forward  ›")
                             : compositor.t("▲  Audiophile DSP Studio", "▲  Audiophile DSP Studio"))
                    color: "#f2f6ff"
                    font.pixelSize: 13 * hostWin.s
                    font.bold: true
                }
            }

            // 7. Native 5-Tab OLED Music Bottom Navigation Bar (Home • Explore • Library • Search • DSP)
            Rectangle {
                id: musicTabBar
                z: 30
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: hostWin.tabBarHeight
                visible: !compositor.webInputOpen
                color: "#08090e"

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(1, Math.round(hostWin.s * 0.5))
                    color: compositor.hasActiveEffect ? "#183747" : "#1d202b"
                }

                // Subtle top gesture handle cue
                Rectangle {
                    anchors.top: parent.top
                    anchors.topMargin: Math.max(2, Math.round(hostWin.s * 1.2))
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 26 * hostWin.s
                    height: Math.max(2, Math.round(hostWin.s * 0.9))
                    radius: height / 2
                    color: "#32384a"
                }

                Row {
                    anchors.fill: parent
                    anchors.topMargin: 3 * hostWin.s

                    Repeater {
                        model: [
                            { "id": "home",    "icon": "⌂", "pl": "Główna",     "en": "Home" },
                            { "id": "explore", "icon": "◈", "pl": "Odkrywaj",   "en": "Explore" },
                            { "id": "library", "icon": "♫", "pl": "Biblioteka", "en": "Library" },
                            { "id": "search",  "icon": "⌕", "pl": "Szukaj",     "en": "Search" },
                            { "id": "studio",  "icon": "≋", "pl": "DSP",        "en": "DSP" }
                        ]

                        delegate: Item {
                            width: musicTabBar.width / 5
                            height: musicTabBar.height - 3 * hostWin.s
                            property bool isStudio: modelData.id === "studio"
                            property bool isActive: isStudio ? compositor.studioOpen : (!compositor.studioOpen && compositor.activeTab === modelData.id)
                            property bool glowCyan: isStudio && (compositor.hasActiveEffect || compositor.sleepActive)

                            // Active neon accent underline
                            Rectangle {
                                visible: parent.isActive || parent.glowCyan
                                anchors.top: parent.top
                                anchors.horizontalCenter: parent.horizontalCenter
                                width: 28 * hostWin.s
                                height: Math.max(2, Math.round(hostWin.s * 1.1))
                                radius: height / 2
                                color: parent.isStudio ? "#00e5ff" : "#ff2a55"
                            }

                            Column {
                                anchors.centerIn: parent
                                spacing: 2 * hostWin.s

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: modelData.icon
                                    color: parent.parent.isStudio
                                           ? (parent.parent.isActive || parent.parent.glowCyan ? "#00e5ff" : "#7d879c")
                                           : (parent.parent.isActive ? "#ffffff" : "#7d879c")
                                    font.pixelSize: 20 * hostWin.s
                                    font.bold: parent.parent.isActive || parent.parent.glowCyan
                                }

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: (parent.parent.isStudio && compositor.dspBadgeText().length > 0)
                                          ? compositor.dspBadgeText()
                                          : compositor.t(modelData.pl, modelData.en)
                                    color: parent.parent.isStudio
                                           ? (parent.parent.isActive || parent.parent.glowCyan ? "#00e5ff" : "#7d879c")
                                           : (parent.parent.isActive ? "#ffffff" : "#7d879c")
                                    font.pixelSize: 10 * hostWin.s
                                    font.bold: parent.parent.isActive || parent.parent.glowCyan
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                property real sx: 0
                                property real sy: 0
                                property bool dragged: false

                                onPressed: {
                                    sx = mouse.x
                                    sy = mouse.y
                                    dragged = false
                                    compositor.gesturePreview = ""
                                }

                                onPositionChanged: {
                                    var dx = mouse.x - sx
                                    var dy = mouse.y - sy
                                    var th = 26 * hostWin.s
                                    if (Math.abs(dx) > 10 * hostWin.s || Math.abs(dy) > 10 * hostWin.s) dragged = true
                                    if (dy < -th && Math.abs(dy) > Math.abs(dx) * 1.15) {
                                        compositor.gesturePreview = "menu"
                                    } else if (dx > th && Math.abs(dx) > Math.abs(dy) * 1.15) {
                                        compositor.gesturePreview = "back"
                                    } else if (dx < -th && Math.abs(dx) > Math.abs(dy) * 1.15) {
                                        compositor.gesturePreview = "forward"
                                    } else {
                                        compositor.gesturePreview = ""
                                    }
                                }

                                onReleased: {
                                    var act = compositor.gesturePreview
                                    compositor.gesturePreview = ""
                                    if (act === "back") {
                                        compositor.studioOpen = false
                                        compositor.bridgeRequest("POST", "/back", {}, null)
                                    } else if (act === "forward") {
                                        compositor.studioOpen = false
                                        compositor.bridgeRequest("POST", "/forward", {}, null)
                                    } else if (act === "menu") {
                                        compositor.studioOpen = !compositor.studioOpen
                                    } else if (!dragged) {
                                        if (modelData.id === "studio") {
                                            compositor.studioOpen = !compositor.studioOpen
                                        } else {
                                            compositor.studioOpen = false
                                            compositor.activeTab = modelData.id
                                            compositor.bridgeRequest("POST", "/nav-tab", { "tab": modelData.id }, null)
                                            if (modelData.id === "search") {
                                                compositor.webInputOpen = true
                                            }
                                        }
                                    }
                                }

                                onCanceled: compositor.gesturePreview = ""
                            }
                        }
                    }
                }
            }

            // 8. Lazy-loaded Pure-QML Touch Keyboard with Polish Diacritics + Backspace Hold-Repeat
            Loader {
                id: touchKeyboardLoader
                z: 70
                active: compositor.webInputOpen
                visible: active
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: active ? hostWin.keyboardHeight : 0
                sourceComponent: touchKeyboardComponent
            }

            Component {
                id: touchKeyboardComponent
                Rectangle {
                    id: touchKeyboard
                    anchors.fill: parent
                    color: "#090c14"

                    property bool shiftOn: false
                    property bool symbolsOn: false
                    property var accentOptions: []
                    property real accentPopupCenterX: width / 2
                    property real accentPopupBottomY: 0

                    readonly property var accentMap: ({
                        "a": ["ą"], "c": ["ć"], "e": ["ę"], "l": ["ł"],
                        "n": ["ń"], "o": ["ó"], "s": ["ś"], "z": ["ż", "ź"]
                    })
                    readonly property var row1Letters: ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
                    readonly property var row2Letters: ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
                    readonly property var row3Letters: ["z", "x", "c", "v", "b", "n", "m"]
                    readonly property var row1Symbols: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
                    readonly property var row2Symbols: ["@", "#", "$", "_", "&", "-", "+", "(", ")", "/"]
                    readonly property var row3Symbols: ["*", "\"", "'", ":", ";", "!", "?"]

                    function emitChar(ch) {
                        var out = (!symbolsOn && shiftOn) ? ch.toUpperCase() : ch
                        compositor.bridgeRequest("POST", "/text", { "text": out, "enter": false }, null)
                        if (shiftOn && !symbolsOn) shiftOn = false
                    }

                    function doBackspace() {
                        compositor.bridgeRequest("POST", "/key", { "key": "Backspace" }, null)
                    }

                    function doSubmit() {
                        compositor.submitWebInput()
                    }

                    Rectangle {
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: Math.max(1, Math.round(hostWin.s * 0.5))
                        color: "#22293b"
                    }

                    Column {
                        anchors.fill: parent
                        anchors.margins: 6 * hostWin.s
                        spacing: 6 * hostWin.s

                        // Row 1
                        Row {
                            id: kbRow1
                            width: parent.width
                            height: 48 * hostWin.s
                            spacing: 4 * hostWin.s
                            Repeater {
                                model: touchKeyboard.symbolsOn ? touchKeyboard.row1Symbols : touchKeyboard.row1Letters
                                delegate: Rectangle {
                                    width: (kbRow1.width - 36 * hostWin.s) / 10
                                    height: kbRow1.height
                                    radius: 7 * hostWin.s
                                    color: k1Ma.pressed ? "#ff2a55" : "#171c29"
                                    property var alts: (!touchKeyboard.symbolsOn && touchKeyboard.accentMap[modelData]) ? touchKeyboard.accentMap[modelData] : []
                                    Text {
                                        anchors.centerIn: parent
                                        text: (!touchKeyboard.symbolsOn && touchKeyboard.shiftOn) ? modelData.toUpperCase() : modelData
                                        color: "#f2f6ff"
                                        font.pixelSize: 18 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        id: k1Ma
                                        anchors.fill: parent
                                        property bool holdFired: false
                                        Timer {
                                            id: k1Hold
                                            interval: 280
                                            onTriggered: {
                                                if (parent.parent.alts.length === 1) {
                                                    k1Ma.holdFired = true
                                                    touchKeyboard.emitChar(parent.parent.alts[0])
                                                } else if (parent.parent.alts.length > 1) {
                                                    k1Ma.holdFired = true
                                                    touchKeyboard.accentOptions = parent.parent.alts
                                                    touchKeyboard.accentPopupCenterX = parent.parent.x + parent.parent.width / 2
                                                    touchKeyboard.accentPopupBottomY = kbRow1.y
                                                }
                                            }
                                        }
                                        onPressed: { holdFired = false; touchKeyboard.accentOptions = []; if (parent.alts.length > 0) k1Hold.restart() }
                                        onReleased: { k1Hold.stop(); if (!holdFired) touchKeyboard.emitChar(modelData) }
                                        onCanceled: k1Hold.stop()
                                    }
                                }
                            }
                        }

                        // Row 2
                        Row {
                            id: kbRow2
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: parent.width - (touchKeyboard.symbolsOn ? 0 : 18 * hostWin.s)
                            height: 48 * hostWin.s
                            spacing: 4 * hostWin.s
                            Repeater {
                                model: touchKeyboard.symbolsOn ? touchKeyboard.row2Symbols : touchKeyboard.row2Letters
                                delegate: Rectangle {
                                    property int cols: touchKeyboard.symbolsOn ? 10 : 9
                                    width: (kbRow2.width - (cols - 1) * 4 * hostWin.s) / cols
                                    height: kbRow2.height
                                    radius: 7 * hostWin.s
                                    color: k2Ma.pressed ? "#ff2a55" : "#171c29"
                                    property var alts: (!touchKeyboard.symbolsOn && touchKeyboard.accentMap[modelData]) ? touchKeyboard.accentMap[modelData] : []
                                    Text {
                                        anchors.centerIn: parent
                                        text: (!touchKeyboard.symbolsOn && touchKeyboard.shiftOn) ? modelData.toUpperCase() : modelData
                                        color: "#f2f6ff"
                                        font.pixelSize: 18 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        id: k2Ma
                                        anchors.fill: parent
                                        property bool holdFired: false
                                        Timer {
                                            id: k2Hold
                                            interval: 280
                                            onTriggered: {
                                                if (parent.parent.alts.length === 1) {
                                                    k2Ma.holdFired = true
                                                    touchKeyboard.emitChar(parent.parent.alts[0])
                                                } else if (parent.parent.alts.length > 1) {
                                                    k2Ma.holdFired = true
                                                    touchKeyboard.accentOptions = parent.parent.alts
                                                    touchKeyboard.accentPopupCenterX = kbRow2.x + parent.parent.x + parent.parent.width / 2
                                                    touchKeyboard.accentPopupBottomY = kbRow2.y
                                                }
                                            }
                                        }
                                        onPressed: { holdFired = false; touchKeyboard.accentOptions = []; if (parent.alts.length > 0) k2Hold.restart() }
                                        onReleased: { k2Hold.stop(); if (!holdFired) touchKeyboard.emitChar(modelData) }
                                        onCanceled: k2Hold.stop()
                                    }
                                }
                            }
                        }

                        // Row 3 (Shift + letters + Backspace with hold-repeat)
                        Row {
                            id: kbRow3
                            width: parent.width
                            height: 48 * hostWin.s
                            spacing: 4 * hostWin.s

                            Rectangle {
                                width: 48 * hostWin.s
                                height: kbRow3.height
                                radius: 7 * hostWin.s
                                color: touchKeyboard.shiftOn ? "#ff2a55" : "#1e2436"
                                Text {
                                    anchors.centerIn: parent
                                    text: touchKeyboard.symbolsOn ? "ABC" : "⇧"
                                    color: "#ffffff"
                                    font.pixelSize: 15 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        if (touchKeyboard.symbolsOn) touchKeyboard.symbolsOn = false
                                        else touchKeyboard.shiftOn = !touchKeyboard.shiftOn
                                    }
                                }
                            }

                            Repeater {
                                model: touchKeyboard.symbolsOn ? touchKeyboard.row3Symbols : touchKeyboard.row3Letters
                                delegate: Rectangle {
                                    width: (kbRow3.width - 104 * hostWin.s - 28 * hostWin.s) / 7
                                    height: kbRow3.height
                                    radius: 7 * hostWin.s
                                    color: k3Ma.pressed ? "#ff2a55" : "#171c29"
                                    property var alts: (!touchKeyboard.symbolsOn && touchKeyboard.accentMap[modelData]) ? touchKeyboard.accentMap[modelData] : []
                                    Text {
                                        anchors.centerIn: parent
                                        text: (!touchKeyboard.symbolsOn && touchKeyboard.shiftOn) ? modelData.toUpperCase() : modelData
                                        color: "#f2f6ff"
                                        font.pixelSize: 18 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        id: k3Ma
                                        anchors.fill: parent
                                        property bool holdFired: false
                                        Timer {
                                            id: k3Hold
                                            interval: 280
                                            onTriggered: {
                                                if (parent.parent.alts.length === 1) {
                                                    k3Ma.holdFired = true
                                                    touchKeyboard.emitChar(parent.parent.alts[0])
                                                } else if (parent.parent.alts.length > 1) {
                                                    k3Ma.holdFired = true
                                                    touchKeyboard.accentOptions = parent.parent.alts
                                                    touchKeyboard.accentPopupCenterX = parent.parent.x + parent.parent.width / 2
                                                    touchKeyboard.accentPopupBottomY = kbRow3.y
                                                }
                                            }
                                        }
                                        onPressed: { holdFired = false; touchKeyboard.accentOptions = []; if (parent.alts.length > 0) k3Hold.restart() }
                                        onReleased: { k3Hold.stop(); if (!holdFired) touchKeyboard.emitChar(modelData) }
                                        onCanceled: k3Hold.stop()
                                    }
                                }
                            }

                            Rectangle {
                                width: 52 * hostWin.s
                                height: kbRow3.height
                                radius: 7 * hostWin.s
                                color: bkMa.pressed ? "#ff2a55" : "#1e2436"
                                Text {
                                    anchors.centerIn: parent
                                    text: "⌫"
                                    color: "#f2f6ff"
                                    font.pixelSize: 18 * hostWin.s
                                }
                                MouseArea {
                                    id: bkMa
                                    anchors.fill: parent
                                    Timer {
                                        id: bkDelay
                                        interval: 320
                                        repeat: false
                                        onTriggered: bkRepeat.start()
                                    }
                                    Timer {
                                        id: bkRepeat
                                        interval: 65
                                        repeat: true
                                        onTriggered: touchKeyboard.doBackspace()
                                    }
                                    onPressed: {
                                        touchKeyboard.doBackspace()
                                        bkDelay.restart()
                                    }
                                    onReleased: { bkDelay.stop(); bkRepeat.stop() }
                                    onCanceled: { bkDelay.stop(); bkRepeat.stop() }
                                }
                            }
                        }

                        // Row 4 (?123, @, Space, ., Enter)
                        Row {
                            id: kbRow4
                            width: parent.width
                            height: 46 * hostWin.s
                            spacing: 4 * hostWin.s

                            Rectangle {
                                width: 54 * hostWin.s
                                height: kbRow4.height
                                radius: 7 * hostWin.s
                                color: touchKeyboard.symbolsOn ? "#00c8e8" : "#1e2436"
                                Text {
                                    anchors.centerIn: parent
                                    text: touchKeyboard.symbolsOn ? "ABC" : "?123"
                                    color: touchKeyboard.symbolsOn ? "#06101c" : "#f2f6ff"
                                    font.pixelSize: 13 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: touchKeyboard.symbolsOn = !touchKeyboard.symbolsOn
                                }
                            }

                            Rectangle {
                                width: 38 * hostWin.s
                                height: kbRow4.height
                                radius: 7 * hostWin.s
                                color: atMa.pressed ? "#ff2a55" : "#171c29"
                                Text {
                                    anchors.centerIn: parent
                                    text: "@"
                                    color: "#f2f6ff"
                                    font.pixelSize: 16 * hostWin.s
                                }
                                MouseArea {
                                    id: atMa
                                    anchors.fill: parent
                                    onClicked: touchKeyboard.emitChar("@")
                                }
                            }

                            Rectangle {
                                width: kbRow4.width - 210 * hostWin.s
                                height: kbRow4.height
                                radius: 7 * hostWin.s
                                color: spMa.pressed ? "#2c344d" : "#171c29"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("spacja", "space")
                                    color: "#7e8ca6"
                                    font.pixelSize: 13 * hostWin.s
                                }
                                MouseArea {
                                    id: spMa
                                    anchors.fill: parent
                                    onClicked: touchKeyboard.emitChar(" ")
                                }
                            }

                            Rectangle {
                                width: 38 * hostWin.s
                                height: kbRow4.height
                                radius: 7 * hostWin.s
                                color: dotMa.pressed ? "#ff2a55" : "#171c29"
                                Text {
                                    anchors.centerIn: parent
                                    text: "."
                                    color: "#f2f6ff"
                                    font.pixelSize: 18 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    id: dotMa
                                    anchors.fill: parent
                                    onClicked: touchKeyboard.emitChar(".")
                                }
                            }

                            Rectangle {
                                width: 64 * hostWin.s
                                height: kbRow4.height
                                radius: 7 * hostWin.s
                                color: "#ff2a55"
                                Text {
                                    anchors.centerIn: parent
                                    text: "↵"
                                    color: "#ffffff"
                                    font.pixelSize: 19 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: touchKeyboard.doSubmit()
                                }
                            }
                        }
                    }

                    // Multi-choice Polish diacritic popup (e.g. z -> ż / ź)
                    Rectangle {
                        visible: touchKeyboard.accentOptions.length > 0
                        z: 99
                        height: 48 * hostWin.s
                        width: accRow.implicitWidth + 16 * hostWin.s
                        radius: 10 * hostWin.s
                        color: "#15233a"
                        border.color: "#00e5ff"
                        border.width: Math.max(2, hostWin.s)
                        x: Math.max(6 * hostWin.s, Math.min(touchKeyboard.width - width - 6 * hostWin.s, touchKeyboard.accentPopupCenterX - width / 2))
                        y: Math.max(0, touchKeyboard.accentPopupBottomY - height - 4 * hostWin.s)

                        Row {
                            id: accRow
                            anchors.centerIn: parent
                            spacing: 6 * hostWin.s
                            Repeater {
                                model: touchKeyboard.accentOptions
                                delegate: Rectangle {
                                    width: 42 * hostWin.s
                                    height: 38 * hostWin.s
                                    radius: 7 * hostWin.s
                                    color: "#243757"
                                    Text {
                                        anchors.centerIn: parent
                                        text: touchKeyboard.shiftOn ? modelData.toUpperCase() : modelData
                                        color: "#ffffff"
                                        font.pixelSize: 19 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            touchKeyboard.emitChar(modelData)
                                            touchKeyboard.accentOptions = []
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Main Chromium XdgToplevel surface (with fullscreen-exit Esc toast suppression & popup focus handoff)
    Component {
        id: toplevelComponent
        ShellSurfaceItem {
            id: sItem
            property var toplevelObj: null
            property bool hasBubbleSubsurface: false
            readonly property real surfW: (surface && surface.destinationSize && surface.destinationSize.width > 0)
                ? surface.destinationSize.width
                : ((surface && surface.bufferSize.width > 0)
                    ? (surface.bufferSize.width / Math.max(1, surface.bufferScale))
                    : 0)
            readonly property real surfH: (surface && surface.destinationSize && surface.destinationSize.height > 0)
                ? surface.destinationSize.height
                : ((surface && surface.bufferSize.height > 0)
                    ? (surface.bufferSize.height / Math.max(1, surface.bufferScale))
                    : 0)
            x: 0
            y: 0
            width: surfW >= 320 ? surfW : hostWin.baseLogicalW
            height: surfH >= 240 ? surfH : hostWin.baseLogicalH
            smooth: true
            autoCreatePopupItems: false
            touchEventsEnabled: compositor.openPopupCount === 0 && !hasBubbleSubsurface
            inputEventsEnabled: true
            focusOnClick: true
            sizeFollowsSurface: false

            function fixSubsurfaces() {
                if (!compositor || !surfaceContainer) return
                var inv = 1.0 / Math.max(1, compositor.renderScale)
                var bubbleFound = false
                for (var i = 0; i < children.length; i++) {
                    var c = children[i]
                    if (!c || c === sItem) continue
                    c.transformOrigin = Item.TopLeft
                    c.scale = inv
                    var scaledW = c.width * inv
                    var scaledH = c.height * inv
                    var hasContent = !c.surface || c.surface.hasContent
                    // Suppress Chromium's "Press Esc to exit full screen" toast subsurface completely
                    var isToast = scaledW >= 180 && scaledH > 0 && scaledH <= 96 && c.y <= 160
                    if (isToast) {
                        c.visible = false
                        c.opacity = 0
                        c.inputEventsEnabled = false
                        continue
                    }
                    var isFloatingBubble = c.visible && hasContent && !isToast
                        && scaledW >= 180 && scaledH >= 110
                        && (scaledW < surfaceContainer.width * 0.95 || scaledH < surfaceContainer.height * 0.95)
                    if (isFloatingBubble) {
                        if (c.x < 4) c.x = Math.max(4, Math.round((surfaceContainer.width - scaledW) / 2))
                        if (c.y < 8) c.y = 8
                    }
                    if (scaledW > 0 && c.x + scaledW > surfaceContainer.width) {
                        c.x = Math.max(0, surfaceContainer.width - scaledW)
                    }
                    if (scaledH > 0 && c.y + scaledH > surfaceContainer.height) {
                        c.y = Math.max(0, surfaceContainer.height - scaledH)
                    }
                    if (isFloatingBubble) {
                        bubbleFound = true
                        c.inputEventsEnabled = true
                        c.touchEventsEnabled = false
                        c.focusOnClick = true
                        c.z = 50
                        if (!c._tmBubbleFocused) {
                            c._tmBubbleFocused = true
                            if (typeof c.raise === "function") c.raise()
                            c.forceActiveFocus()
                            if (typeof c.takeFocus === "function") c.takeFocus()
                        }
                    } else {
                        c._tmBubbleFocused = false
                    }
                    if (!c._tmFixed) {
                        c._tmFixed = true
                        c.xChanged.connect(fixSubsurfaces)
                        c.widthChanged.connect(fixSubsurfaces)
                        c.yChanged.connect(fixSubsurfaces)
                        c.heightChanged.connect(fixSubsurfaces)
                        c.visibleChanged.connect(fixSubsurfaces)
                        if (c.surface && c.surface.hasContentChanged) {
                            c.surface.hasContentChanged.connect(fixSubsurfaces)
                        }
                        if (c.surfaceDestroyed) {
                            c.surfaceDestroyed.connect(function() { Qt.callLater(fixSubsurfaces) })
                        }
                    }
                }
                if (hasBubbleSubsurface !== bubbleFound) {
                    hasBubbleSubsurface = bubbleFound
                    if (!bubbleFound && compositor && compositor.activeShellItem) {
                        compositor.activeShellItem.forceActiveFocus()
                    }
                }
            }

            onChildrenChanged: fixSubsurfaces()
            onSurfaceDestroyed: {
                var surviving = null
                if (surfaceContainer) {
                    for (var i = surfaceContainer.children.length - 1; i >= 0; i--) {
                        var ch = surfaceContainer.children[i]
                        if (ch && ch !== sItem && ch.surface) {
                            surviving = ch
                            break
                        }
                    }
                }
                if (compositor.activeShellItem === sItem) {
                    compositor.activeShellItem = surviving
                    compositor.activeToplevel = surviving ? (surviving.toplevelObj || null) : null
                }
                destroy()
                if (surviving) {
                    surviving.forceActiveFocus()
                    Qt.callLater(compositor.syncToplevelSize)
                } else {
                    Qt.quit()
                }
            }
        }
    }

    // Chromium XdgPopup surface (clamped inside viewport, synthesized wl_pointer clicks)
    Component {
        id: popupComponent
        ShellSurfaceItem {
            id: popupItem
            property var xdgPopupObj: null
            property real logicalW: surface ? (surface.bufferSize.width / Math.max(1, surface.bufferScale)) : 0
            property real logicalH: surface ? (surface.bufferSize.height / Math.max(1, surface.bufferScale)) : 0
            width: logicalW
            height: logicalH
            x: {
                var rawX = xdgPopupObj ? xdgPopupObj.configuredGeometry.x : 0
                return Math.max(0, Math.min(Math.max(0, popupContainer.width - width), rawX))
            }
            y: {
                var rawY = xdgPopupObj ? xdgPopupObj.configuredGeometry.y : 0
                return Math.max(0, Math.min(Math.max(0, popupContainer.height - height), rawY))
            }
            sizeFollowsSurface: false
            inputEventsEnabled: true
            touchEventsEnabled: false
            focusOnClick: true
            autoCreatePopupItems: false

            Component.onCompleted: {
                if (compositor) compositor.openPopupCount = compositor.openPopupCount + 1
            }
            Component.onDestruction: {
                if (compositor) {
                    compositor.openPopupCount = Math.max(0, compositor.openPopupCount - 1)
                    if (compositor.openPopupCount === 0 && compositor.activeShellItem) {
                        compositor.activeShellItem.forceActiveFocus()
                    }
                }
            }
            onSurfaceDestroyed: destroy()
        }
    }

    XdgShell {
        onToplevelCreated: {
            compositor.activeToplevel = toplevel
            var item = toplevelComponent.createObject(surfaceContainer, {
                "shellSurface": xdgSurface,
                "toplevelObj": toplevel
            })
            compositor.activeShellItem = item
            if (item) {
                item.forceActiveFocus()
                item.takeFocus()
                var initialSized = false
                if (item.surface && item.surface.hasContentChanged) {
                    item.surface.hasContentChanged.connect(function() {
                        if (!initialSized && item.surface && item.surface.hasContent) {
                            initialSized = true
                            resizeDebounce.restart()
                        }
                    })
                }
            }
            Qt.callLater(compositor.syncToplevelSize)
        }
        onPopupCreated: {
            var pItem = popupComponent.createObject(popupContainer, {
                "shellSurface": xdgSurface,
                "xdgPopupObj": popup
            })
            if (pItem) {
                pItem.forceActiveFocus()
                pItem.takeFocus()
            }
        }
    }
}
