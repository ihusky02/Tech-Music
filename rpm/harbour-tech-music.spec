%define debug_package %{nil}
%global __os_install_post %{nil}
%global _binaries_in_noarch_packages_terminate_build 0

Name:       harbour-tech-music
Summary:    Standalone OLED Sailfish OS Music Client with Audiophile DSP & Vibe Shifter
Version:    %{?_pkg_version:%{_pkg_version}}%{!?_pkg_version:0.2.2~alpha.1}
Release:    1
License:    GPL-3.0-or-later
URL:        https://github.com/ihusky02/Tech-Music
Source0:    %{name}-%{version}.tar.gz
ExclusiveArch: aarch64
AutoReqProv: no

Provides:   tech.music.com.pl
Requires:   sailfishsilica-qt5 >= 0.10.9

%description
Tech-Music is a standalone, frameless OLED music client for Sailfish OS powered
by Tech-Web's sandboxed Chromium Ozone-Wayland runtime, featuring a real-time
5-band parametric EQ, Audiophile DSP & Vibe Shifter (Slowed + Reverb, Nightcore,
Spatial 3D Hall, Lo-Fi Tape), sleep fade-out timer, Audio-Only OLED battery
saver, and unified Sailfish OS Settings -> System -> TechApps integration.

Requires Tech-Web (with its Chromium engine installed) and opt-qt5-qtwayland +
opt-qt5-qtdeclarative-tools from SailfishOS:Chum.

%prep
%setup -q -n %{name}-%{version}

%build
# QML + JavaScript + Shell runtime (no native compilation required)

%install
rm -rf %{buildroot}
mkdir -p \
    %{buildroot}%{_datadir}/%{name}/engine \
    %{buildroot}%{_datadir}/applications

cp -a engine/* %{buildroot}%{_datadir}/%{name}/engine/
chmod 0755 %{buildroot}%{_datadir}/%{name}/engine/*.sh
install -m 0644 VERSION %{buildroot}%{_datadir}/%{name}/VERSION
if [ -f uninstall.sh ]; then
    install -m 0755 uninstall.sh %{buildroot}%{_datadir}/%{name}/uninstall.sh
fi
if [ -d techapps-settings ]; then
    cp -a techapps-settings %{buildroot}%{_datadir}/%{name}/techapps-settings
    chmod 0755 %{buildroot}%{_datadir}/%{name}/techapps-settings/install-techapps-hub.sh
fi

install -m 0644 %{name}.desktop %{buildroot}%{_datadir}/applications/%{name}.desktop
install -m 0644 %{name}-view.desktop %{buildroot}%{_datadir}/applications/%{name}-view.desktop

for sz in 86 108 128 172; do
    if [ -f icons/%{name}-${sz}.png ]; then
        mkdir -p %{buildroot}%{_datadir}/icons/hicolor/${sz}x${sz}/apps
        install -m 0644 icons/%{name}-${sz}.png %{buildroot}%{_datadir}/icons/hicolor/${sz}x${sz}/apps/%{name}.png
    fi
done

%post
if [ -x /opt/qt5/bin/qmlscene ]; then
    ln -sf /opt/qt5/bin/qmlscene /usr/bin/%{name}-view
fi

if [ -f %{_datadir}/%{name}/techapps-settings/install-techapps-hub.sh ]; then
    sh %{_datadir}/%{name}/techapps-settings/install-techapps-hub.sh %{_datadir}/%{name}/techapps-settings >/dev/null 2>&1 || true
fi

update-desktop-database %{_datadir}/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f %{_datadir}/icons/hicolor >/dev/null 2>&1 || true

%postun
if [ "$1" -eq 0 ]; then
    rm -f /usr/bin/%{name}-view 2>/dev/null || true
    APPS_D="/usr/share/techapps-settings/apps.d"
    rm -f \
        "${APPS_D}/10-tech-music.json" \
        "${APPS_D}/TechMusicSettingsPage.qml" \
        "${APPS_D}/techmusic_settings_helper.py" \
        "${APPS_D}/__pycache__/techmusic_settings_helper"*.pyc 2>/dev/null || true
    if [ -d "${APPS_D}" ] && ! ls "${APPS_D}"/*.json >/dev/null 2>&1; then
        rm -rf /usr/share/techapps-settings /usr/share/jolla-settings/entries/techapps.json 2>/dev/null || true
    fi
fi
update-desktop-database %{_datadir}/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f %{_datadir}/icons/hicolor >/dev/null 2>&1 || true

%files
%defattr(-,root,root,-)
%{_datadir}/%{name}
%{_datadir}/applications/%{name}.desktop
%{_datadir}/applications/%{name}-view.desktop
%{_datadir}/icons/hicolor/*/apps/%{name}.png
