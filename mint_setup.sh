#!/bin/bash
#
# Linux Mint (Cinnamon) desktop setup: the Mint counterpart of `mac_setup.sh`.
#
# Installs kitty, 1Password and its CLI, maps Caps Lock to Control on every
# keyboard, makes touchpad clicks depend on finger count, and lays out the
# bottom panel. Run it in a Cinnamon session after `install.sh`:
#
#     ./mint_setup.sh

set -euxo pipefail
shopt -s nullglob

# The panel's applets as "<panel>:<zone>:<order>:<uuid>:<instance id>", written
# exactly as `gsettings get` prints them so an unchanged panel is left alone.
# <order> counts from the left within each zone. The instance id names the
# applet's settings file, so `WINDOW_LIST_SETTINGS` depends on it.
PANEL_APPLETS="['panel1:left:0:menu@cinnamon.org:0', 'panel1:left:1:separator@cinnamon.org:1', 'panel1:left:2:grouped-window-list@cinnamon.org:2', 'panel1:right:0:systray@cinnamon.org:3', 'panel1:right:1:xapp-status@cinnamon.org:4', 'panel1:right:2:notifications@cinnamon.org:5', 'panel1:right:3:printers@cinnamon.org:6', 'panel1:right:4:removable-drives@cinnamon.org:7', 'panel1:right:5:keyboard@cinnamon.org:8', 'panel1:right:6:favorites@cinnamon.org:9', 'panel1:right:7:network@cinnamon.org:10', 'panel1:right:8:sound@cinnamon.org:11', 'panel1:right:9:power@cinnamon.org:12', 'panel1:right:10:calendar@cinnamon.org:13', 'panel1:right:11:cornerbar@cinnamon.org:14']"
WINDOW_LIST_SETTINGS="${HOME}/.config/cinnamon/spices/grouped-window-list@cinnamon.org/2.json"
PINNED_APPS='["nemo.desktop", "firefox.desktop", "kitty.desktop"]'

# kitty's upstream binary install plus the desktop-integration steps from its
# Linux install docs, kept verbatim so those docs stay the reference.
_install_kitty() {
    curl -L https://sw.kovidgoyal.net/kitty/installer.sh | sh /dev/stdin launch=n
    mkdir -p "${HOME}/.local/bin" "${HOME}/.local/share/applications"
    ln -sf "${HOME}/.local/kitty.app/bin/kitty" "${HOME}/.local/kitty.app/bin/kitten" "${HOME}/.local/bin/"
    cp "${HOME}/.local/kitty.app/share/applications/kitty.desktop" "${HOME}/.local/share/applications/"
    sed -i "s|Icon=kitty|Icon=$(readlink -f "${HOME}")/.local/kitty.app/share/icons/hicolor/256x256/apps/kitty.png|g" "${HOME}/.local/share/applications/kitty.desktop"
    sed -i "s|Exec=kitty|Exec=$(readlink -f "${HOME}")/.local/kitty.app/bin/kitty|g" "${HOME}/.local/share/applications/kitty.desktop"
    echo 'kitty.desktop' >"${HOME}/.config/xdg-terminals.list"
}

_install_1pass_cli() {
    command -v op >/dev/null && return 0

    curl -fsS https://downloads.1password.com/linux/keys/1password.asc |
        sudo gpg --batch --yes --dearmor --output /usr/share/keyrings/1password-archive-keyring.gpg &&
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/1password-archive-keyring.gpg] https://downloads.1password.com/linux/debian/$(dpkg --print-architecture) stable main" |
        sudo tee /etc/apt/sources.list.d/1password.list &&
        sudo mkdir -p /etc/debsig/policies/AC2D62742012EA22/ &&
        curl -fsS https://downloads.1password.com/linux/debian/debsig/1password.pol |
        sudo tee /etc/debsig/policies/AC2D62742012EA22/1password.pol &&
        sudo mkdir -p /usr/share/debsig/keyrings/AC2D62742012EA22 &&
        curl -fsS https://downloads.1password.com/linux/keys/1password.asc |
        sudo gpg --batch --yes --dearmor --output /usr/share/debsig/keyrings/AC2D62742012EA22/debsig.gpg &&
        sudo apt update && sudo apt install -y 1password-cli
}

_install_1pass_desktop() (
    [[ $(dpkg-query -W -f='${db:Status-Status}' 1password 2>/dev/null) == installed ]] && return 0

    local deb
    deb="$(mktemp --suffix=.deb)" || return 1
    trap 'rm -f -- "$deb"' EXIT
    curl -fsSL https://downloads.1password.com/linux/debian/amd64/stable/1password-latest.deb -o "$deb" &&
        chmod 644 "$deb" &&
        sudo apt install -y "$deb"
)

# Adds the `ctrl:nocaps` XKB option to the Cinnamon session, whose settings
# daemon applies it to every keyboard, including ones plugged in later.
# gsettings prints an empty list as `@as []`, hence the prefix strip.
_map_caps_lock_to_control() {
    local xkb_options
    xkb_options="$(gsettings get org.cinnamon.desktop.input-sources xkb-options)"
    [[ ${xkb_options} == *"'ctrl:nocaps'"* ]] && return 0
    gsettings set org.cinnamon.desktop.input-sources xkb-options \
        "$(python3 -c 'import ast, sys; print(ast.literal_eval(sys.argv[1]) + ["ctrl:nocaps"])' "${xkb_options#@as }")"
}

# Adds `ctrl:nocaps` to the system-wide XKBOPTIONS, which covers what the
# Cinnamon session does not: the login screen and the text consoles. Applies it
# as keyboard(5) prescribes: retriggers X input devices now, and saves the
# console keymap for next boot, since `setupcon` cannot load it from inside a
# graphical session. Chains with `&&` because `set -e` is inert in the
# `( ... ) ||` it runs under.
_map_caps_lock_to_control_system_wide() {
    grep -Eq '^XKBOPTIONS=.*ctrl:nocaps' /etc/default/keyboard && return 0
    sudo sed -i -E '/^XKBOPTIONS=/{s/^XKBOPTIONS="?([^"]*)"?$/XKBOPTIONS="\1,ctrl:nocaps"/;s/="?,/="/}' /etc/default/keyboard &&
        grep -Eq '^XKBOPTIONS=.*ctrl:nocaps' /etc/default/keyboard &&
        sudo udevadm trigger --subsystem-match=input --action=change &&
        sudo setupcon --save-only
}

# Makes a touchpad press mean left, right or middle click by how many fingers
# are down (one, two, three) rather than where it lands. The default splits
# the bottom edge into button zones, and the narrow middle-click zone at the
# bottom centre is easy to hit by accident.
_click_by_finger_count() {
    [[ "$(gsettings get org.cinnamon.desktop.peripherals.touchpad click-method)" == "'fingers'" ]] && return 0
    gsettings set org.cinnamon.desktop.peripherals.touchpad click-method 'fingers'
}

# Sets the panel's applets and the window list's pinned apps; returns 1 if the
# window list's settings file never appears or can't be updated. That file only
# exists once Cinnamon has loaded the applet, hence the wait. Cinnamon does not
# watch it: it rereads a key only when told over D-Bus, as cinnamon-settings
# does, and otherwise overwrites the file with its in-memory value on its next
# save.
_arrange_panel() {
    if [[ "$(gsettings get org.cinnamon enabled-applets)" != "${PANEL_APPLETS}" ]]; then
        gsettings set org.cinnamon enabled-applets "${PANEL_APPLETS}"
    fi
    local _
    for _ in {1..10}; do
        [[ -f "${WINDOW_LIST_SETTINGS}" ]] && break
        sleep 1
    done
    [[ -f "${WINDOW_LIST_SETTINGS}" ]] || return 1
    local pinned_apps_changed
    pinned_apps_changed="$(python3 - "${WINDOW_LIST_SETTINGS}" "${PINNED_APPS}" <<'EOF'
import json
import sys

path, pinned_apps = sys.argv[1], json.loads(sys.argv[2])
with open(path) as f:
    settings = json.load(f)
if settings["pinned-apps"]["value"] != pinned_apps:
    settings["pinned-apps"]["value"] = pinned_apps
    with open(path, "w") as f:
        json.dump(settings, f, indent=4)
    print("changed")
EOF
    )" || return 1
    [[ -n ${pinned_apps_changed} ]] || return 0
    gdbus call --session --dest org.Cinnamon --object-path /org/Cinnamon \
        --method org.Cinnamon.updateSetting \
        grouped-window-list@cinnamon.org 2 pinned-apps "${PINNED_APPS}" >/dev/null
}

if [[ ! -x "${HOME}/.local/kitty.app/bin/kitty" ]]; then
    _install_kitty ||
        echo "WARNING: kitty did not install. Retry: curl -L https://sw.kovidgoyal.net/kitty/installer.sh | sh /dev/stdin" >&2
fi
_install_1pass_cli ||
    echo "WARNING: 1Password CLI did not install. Retry by rerunning ./mint_setup.sh" >&2
_install_1pass_desktop ||
    echo "WARNING: 1Password desktop did not install. Retry by rerunning ./mint_setup.sh" >&2
_map_caps_lock_to_control
_click_by_finger_count
trap 'echo "Interrupted; skipping the rest of this step." >&2' INT
(_map_caps_lock_to_control_system_wide) ||
    echo "WARNING: /etc/default/keyboard was not updated. Retry by rerunning ./mint_setup.sh" >&2
trap - INT
_arrange_panel ||
    echo "WARNING: the panel's pinned apps were not set (is Cinnamon running?). Log in to Cinnamon and rerun ./mint_setup.sh" >&2
