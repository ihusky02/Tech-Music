// SPDX-License-Identifier: GPL-3.0-or-later
// TechMusicSettingsPage.qml - Drop-in Tech-Music settings page for Sailfish OS Settings > TechApps
import QtQuick 2.0
import Sailfish.Silica 1.0
import io.thp.pyotherside 1.5

Page {
    id: page

    allowedOrientations: Orientation.All
    property string uiLang: Qt.locale().name.slice(0, 2).toLowerCase()
    property bool loaded: false
    property var cfg: ({
        "dspEnabled": true,
        "preset": "flat",
        "eq": [0.0, 0.0, 0.0, 0.0, 0.0],
        "vibeMode": "normal",
        "spatialAmount": 0.0,
        "normalizer": false,
        "audioOnly": false,
        "antiInterrupt": true,
        "adSkip": true,
        "gpuMode": "auto",
        "sleepTimerDefaultMin": 30,
        "updateChannel": "stable",
        "version": "0.2.0",
        "running": false
    })

    readonly property var vibeList: [
        { "id": "normal",        "pl": "Normalny (1.0x)",         "en": "Normal (1.0x)" },
        { "id": "slowed_reverb", "pl": "Slowed + Reverb (0.85x)", "en": "Slowed + Reverb (0.85x)" },
        { "id": "nightcore",     "pl": "Nightcore (1.20x)",       "en": "Nightcore (1.20x)" },
        { "id": "spatial_3d",    "pl": "Spatial 3D Hall",         "en": "Spatial 3D Hall" },
        { "id": "lofi_tape",     "pl": "Lo-Fi Tape (0.94x)",      "en": "Lo-Fi Tape (0.94x)" }
    ]

    readonly property var presetList: [
        { "id": "flat",          "pl": "Flat (Neutralny)",   "en": "Flat (Neutral)" },
        { "id": "deep_bass",     "pl": "Deep Bass",          "en": "Deep Bass" },
        { "id": "vocal_crystal", "pl": "Krystaliczny Wokal", "en": "Vocal Crystal" },
        { "id": "club",          "pl": "Club / Techno",      "en": "Club / Techno" },
        { "id": "acoustic",      "pl": "Akustyczny",         "en": "Acoustic" },
        { "id": "late_night",    "pl": "Nocny (Ciepły)",     "en": "Late Night (Warm)" },
        { "id": "lofi_vinyl",    "pl": "Lo-Fi Vinyl",        "en": "Lo-Fi Vinyl" },
        { "id": "custom",        "pl": "Własny",             "en": "Custom" }
    ]

    readonly property var gpuList: [
        { "id": "auto",        "pl": "Automatyczny (profil Tech-Web)", "en": "Automatic (Tech-Web profile)" },
        { "id": "accelerated", "pl": "Akcelerowany EGL",               "en": "Accelerated EGL" },
        { "id": "safe_gles",   "pl": "Bezpieczny ANGLE GLES",          "en": "Safe ANGLE GLES" },
        { "id": "software",    "pl": "Programowy (CPU)",               "en": "Software (CPU)" }
    ]

    function t(plStr, enStr) {
        return uiLang === "pl" ? plStr : enStr
    }

    function indexOfId(arr, idVal) {
        for (var i = 0; i < arr.length; i++) {
            if (arr[i].id === idVal) return i
        }
        return 0
    }

    function syncControls() {
        vibeCombo.currentIndex = indexOfId(vibeList, cfg.vibeMode)
        presetCombo.currentIndex = indexOfId(presetList, cfg.preset)
        gpuCombo.currentIndex = indexOfId(gpuList, cfg.gpuMode)
        chCombo.currentIndex = cfg.updateChannel === "alpha" ? 1 : 0
    }

    function savePatch(patch) {
        py.call("techmusic_settings_helper.save_settings", [patch], function(res) {
            if (res) {
                page.cfg = res
                page.syncControls()
            }
        })
    }

    function updateBand(idx, val) {
        var arr = [
            Number(cfg.eq[0]) || 0,
            Number(cfg.eq[1]) || 0,
            Number(cfg.eq[2]) || 0,
            Number(cfg.eq[3]) || 0,
            Number(cfg.eq[4]) || 0
        ]
        arr[idx] = Math.round(val * 2) / 2
        savePatch({ "eq": arr, "preset": "custom", "dspEnabled": true })
    }

    Python {
        id: py
        Component.onCompleted: {
            addImportPath("/usr/share/techapps-settings/apps.d")
            importModule("techmusic_settings_helper", function() {
                py.call("techmusic_settings_helper.get_settings", [], function(res) {
                    if (res) {
                        page.cfg = res
                        page.loaded = true
                        page.syncControls()
                    }
                })
            })
        }
    }

    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingSmall

            PageHeader {
                title: "Tech-Music"
                description: cfg.running
                             ? page.t("Aktywny — zmiany działają na żywo • v", "Running — live sync active • v") + cfg.version
                             : ("v" + cfg.version + " • " + page.t("Audiophile DSP & Vibe Shifter", "Audiophile DSP & Vibe Shifter"))
            }

            SectionHeader {
                text: page.t("Silnik dźwięku Audiophile DSP", "Audiophile DSP Audio Engine")
            }

            TextSwitch {
                text: page.t("Włącz procesor dźwięku DSP", "Enable DSP Audio Processor")
                description: page.t(
                    "Aktywuje 5-pasmowy korektor, Vibe Shifter, efekty przestrzenne 3D i normalizator.",
                    "Enables 5-band equalizer, Vibe Shifter, 3D spatializer, and loudness normalizer."
                )
                checked: !!cfg.dspEnabled
                onClicked: page.savePatch({ "dspEnabled": checked })
            }

            ComboBox {
                id: vibeCombo
                label: "Vibe Shifter"
                menu: ContextMenu {
                    Repeater {
                        model: page.vibeList
                        delegate: MenuItem {
                            text: page.t(modelData.pl, modelData.en)
                            onClicked: page.savePatch({ "vibeMode": modelData.id, "dspEnabled": true })
                        }
                    }
                }
            }

            ComboBox {
                id: presetCombo
                label: page.t("Preset korektora EQ", "EQ Preset")
                menu: ContextMenu {
                    Repeater {
                        model: page.presetList
                        delegate: MenuItem {
                            text: page.t(modelData.pl, modelData.en)
                            onClicked: {
                                if (modelData.id !== "custom") {
                                    page.savePatch({ "preset": modelData.id, "dspEnabled": true })
                                }
                            }
                        }
                    }
                }
            }

            Slider {
                width: parent.width
                label: page.t("Głębia Spatial 3D / Pogłos", "Spatial 3D / Hall Reverb")
                minimumValue: 0
                maximumValue: 100
                stepSize: 5
                value: Math.round((Number(cfg.spatialAmount) || 0) * 100)
                valueText: Math.round(value) + "%"
                onReleased: page.savePatch({ "spatialAmount": Math.round(value) / 100.0, "dspEnabled": true })
            }

            TextSwitch {
                text: page.t("Normalizator głośności i limiter", "Loudness Normalizer & Limiter")
                description: page.t(
                    "Wyrównuje głośność między cichymi i głośnymi utworami bez przesterów.",
                    "Balances loudness between quiet and loud tracks without clipping."
                )
                checked: !!cfg.normalizer
                onClicked: page.savePatch({ "normalizer": checked, "dspEnabled": true })
            }

            SectionHeader {
                text: page.t("Korektor 5-pasmowy (dB)", "5-Band Equalizer (dB)")
            }

            Repeater {
                model: [
                    { "lbl": "60 Hz (Sub-Bass)",    "idx": 0 },
                    { "lbl": "230 Hz (Bass)",       "idx": 1 },
                    { "lbl": "910 Hz (Mid)",        "idx": 2 },
                    { "lbl": "3.6 kHz (Presence)",  "idx": 3 },
                    { "lbl": "14 kHz (Brilliance)", "idx": 4 }
                ]
                delegate: Slider {
                    width: parent.width
                    label: modelData.lbl
                    minimumValue: -12
                    maximumValue: 12
                    stepSize: 0.5
                    value: (cfg.eq && cfg.eq.length > modelData.idx) ? Number(cfg.eq[modelData.idx]) : 0
                    valueText: (value > 0 ? "+" : "") + value.toFixed(1) + " dB"
                    onReleased: page.updateBand(modelData.idx, value)
                }
            }

            SectionHeader {
                text: page.t("Odtwarzanie, Bateria i Wydajność", "Playback, Battery & Performance")
            }

            TextSwitch {
                text: page.t("Tryb Tylko Audio (oszczędzanie baterii)", "Audio-Only Mode (Battery Saver)")
                description: page.t(
                    "Wygasza ciężkie renderowanie wideo podczas odtwarzania, oszczędzając energię i ekran OLED.",
                    "Suppresses heavy video surface compositing to save battery and OLED power."
                )
                checked: !!cfg.audioOnly
                onClicked: page.savePatch({ "audioOnly": checked })
            }

            TextSwitch {
                text: page.t("Anty-pauza („Kontynuować oglądanie?”)", "Anti-Interrupt ('Continue watching?')")
                description: page.t(
                    "Automatycznie zamyka komunikaty bezczynności YouTube Music podczas długiego słuchania.",
                    "Automatically dismisses YouTube Music idle pause prompts during long sessions."
                )
                checked: !!cfg.antiInterrupt
                onClicked: page.savePatch({ "antiInterrupt": checked })
            }

            TextSwitch {
                text: page.t("Automatyczne pomijanie reklam", "Automatic Ad Skip")
                description: page.t(
                    "Wycisza i natychmiast pomija reklamy audio/wideo, jeśli pojawią się przed utworem.",
                    "Mutes and immediately skips audio/video ads if they appear before tracks."
                )
                checked: !!cfg.adSkip
                onClicked: page.savePatch({ "adSkip": checked })
            }

            ComboBox {
                id: gpuCombo
                label: page.t("Tryb grafiki GPU", "GPU Rendering Mode")
                description: page.t("Wymaga ponownego uruchomienia Tech-Music.", "Applies on next Tech-Music launch.")
                menu: ContextMenu {
                    Repeater {
                        model: page.gpuList
                        delegate: MenuItem {
                            text: page.t(modelData.pl, modelData.en)
                            onClicked: page.savePatch({ "gpuMode": modelData.id })
                        }
                    }
                }
            }

            SectionHeader {
                text: page.t("Aktualizacje", "Updates")
            }

            ComboBox {
                id: chCombo
                label: page.t("Kanał aktualizacji", "Update Channel")
                menu: ContextMenu {
                    MenuItem { text: "Stable"; onClicked: page.savePatch({ "updateChannel": "stable" }) }
                    MenuItem { text: "Alpha";  onClicked: page.savePatch({ "updateChannel": "alpha" }) }
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: page.t("Przywróć domyślny profil DSP", "Reset DSP Profile to Flat")
                onClicked: page.savePatch({
                    "dspEnabled": true,
                    "preset": "flat",
                    "vibeMode": "normal",
                    "spatialAmount": 0.0,
                    "normalizer": false
                })
            }
        }

        VerticalScrollDecorator {}
    }
}
