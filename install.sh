#!/bin/bash
#
# Bootstrap installation of requirements for my dotfiles.
#
# Everything from package-manager "always want"s to fonts to bespoke installers
# like `starship` and `uv` through things we want to always compile from source
# (e.g., `nvim`), through things that require multi-step setup (e.g. `tmux`
# plugins).
#
# Note to agents: various standards should always be followed here:
# - Use `${BUILD_DIR}` to create "SOURCE" and "BUILD" directories for any code
#   that needs compilation, then add it to `dotfiles/dot-set_path` using
#   `DOTFILES_BUILD_PATH` as appropriate.
# - For bespoke installers, always install them in "user" mode (not system-wide)
#   even if that requires quite some deep customization, so that this script
#   continues to work on remote machines where we don't have `sudo`.
# - Make _all steps_ idempotent so that we don't repeat install steps while
#   debugging on a new computer.
# - Instruct bespoke installers to output to `~/.local/bin` if possible, and
#   check for the existence of executables we own using their full expected path
#   instead of using `command -v` (no `which`) so that our idempotency checks
#   work even if we don't reach the actual "dotfiles" step.
# - Use "${HOME}" not `~`.

set -euxo pipefail
shopt -s nullglob

_apt_install_if_needed() {
    local package
    local -a missing_packages=()

    for package in "$@"; do
        if ! dpkg-query --show --showformat='${Status}\n' -- "${package}" 2>/dev/null | grep -qx 'install ok installed'; then
            missing_packages+=("${package}")
        fi
    done

    ((${#missing_packages[@]})) || return 0

    if ! sudo -v; then
        printf >&2 'Missing apt packages: %s\nAsk someone with sudo access to install them for you.\n' "${missing_packages[*]}"
        return 0
    fi

    sudo apt update &&
        sudo apt upgrade -y &&
        sudo apt install -y -- "${missing_packages[@]}"
}

# Usage: _warn_loudly <line>...
# Print each line as a very visible warning, then pause for
# `${LONG_ENOUGH_TO_READ}` seconds so it cannot scroll past unseen. Never fails,
# so it is safe as the right-hand side of `||` for steps that must not abort
# the rest of the install.
_warn_loudly() {
    local line
    {
        echo
        echo '!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!'
        for line in "$@"; do
            echo "!!! WARNING: ${line}"
        done
        echo '!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!'
        echo
    } >&2
    sleep "${LONG_ENOUGH_TO_READ}"
}

##
# Global constants.
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
BUILD_DIR="${SCRIPT_DIR}/build"
mkdir -p "${BUILD_DIR}"
# Seconds to pause after a loud warning so it actually sinks in.
LONG_ENOUGH_TO_READ=15

##
# Render the current build path into a file for use in `.set_path`.
echo "${BUILD_DIR}" >"${SCRIPT_DIR}/dotfiles/dot-dotfiles-build-path"

##
# Determine all configuration that is OS- or architecture-dependent.
SKIP_COMPILING_REASON= # empty if it's okay to compile stuff here
if [[ $OSTYPE == 'darwin'* ]]; then
    if [[ $(sysctl -n machdep.cpu.brand_string) == *"A18"* ]]; then
        SKIP_COMPILING_REASON="mac neo arch not typically supported"
    fi
    if [[ ! -f /opt/homebrew/bin/brew ]]; then
        /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    fi
    # Always put brew and GNU coreutils first on PATH, regardless of whether
    # brew was just installed or was already there: the stow loop below needs
    # GNU realpath (--relative-to), and the BSD one in /usr/bin has no such
    # flag. This must not be gated on "brew was missing", or a rerun on an
    # already-bootstrapped machine silently gets the BSD tools.
    export PATH="/opt/homebrew/bin:/opt/homebrew/opt/coreutils/libexec/gnubin:${PATH}"
    # Homebrew asks for a y/N confirmation before every install by default.
    export HOMEBREW_NO_ASK=1
    brew install bash coreutils wget jq gh git tmux htop rsync perl ripgrep
    # VPN clients. Both casks are the vendors' own standalone .pkg installers
    # (upstream discourages or no longer supports the App Store builds), so
    # brew will prompt for a password to run them. Gate on the .app each pkg
    # produces: brew does not know about a copy installed outside of brew and
    # would otherwise re-run the pkg (which fails as an "upgrade" over the
    # running app). Neither is essential, so a failure warns and carries on.
    if [[ ! -d /Applications/Tailscale.app ]]; then
        (brew install --cask tailscale-app) ||
            _warn_loudly "Tailscale failed to install; continuing without it." \
                "Retry by hand: brew install --cask tailscale-app"
    fi
    # # No more TwinGate for now...
    # if [[ ! -d /Applications/Twingate.app ]]; then
    #     (brew install --cask twingate) ||
    #         _warn_loudly "Twingate failed to install; continuing without it." \
    #             "Retry by hand: brew install --cask twingate"
    # fi
    fonts_install_dir="${HOME}/Library/Fonts"
    tree_sitter_platform="macos-arm64"
    mkdir -p "${HOME}/.local/bin"
    ln -sfn /opt/homebrew/bin/bash "${HOME}/.local/bin/bash"

    # Setup deps for neovim source build. Recent neovim builds need zig.
    brew install ninja cmake gettext curl zig
elif [[ -f "/etc/debian_version" ]]; then
    _apt_install_if_needed \
        git rsync tmux htop bash wget perl fontconfig \
        ninja-build gettext cmake unzip curl build-essential \
        vim gh jq ripgrep

    ##
    # VPN clients. Both need a root daemon, so there is no user-mode install;
    # use each vendor's own one-liner, which sets up its apt repo and needs
    # sudo. A failure here (no sudo, no network, vendor script moved) must not
    # take the rest of the install down with it: warn loudly and carry on.
    if [[ ! -f /usr/bin/tailscale ]]; then
        (curl -fsSL https://tailscale.com/install.sh | sh) ||
            _warn_loudly "Tailscale failed to install; continuing without it." \
                "Retry by hand: curl -fsSL https://tailscale.com/install.sh | sh"
    fi
    if [[ ! -f /usr/bin/twingate ]]; then
        (curl -s https://binaries.twingate.com/client/linux/install.sh | sudo bash) ||
            _warn_loudly "Twingate failed to install; continuing without it." \
                "Retry by hand: curl -s https://binaries.twingate.com/client/linux/install.sh | sudo bash"
    fi

    ##
    # we need a pretty recent zig to build neovim post-ghostty support, so...
    ZIG_VERSION="zig-x86_64-linux-0.17.1"
    ZIG_TARBALL="${BUILD_DIR}/${ZIG_VERSION}.tar.xz"
    ZIG_BIN="${BUILD_DIR}/${ZIG_VERSION}/zig"
    if [[ ! -f "${HOME}/.local/bin/zig" || "$(readlink "${HOME}/.local/bin/zig")" != "${ZIG_BIN}" ]]; then
        if [[ ! -f "${ZIG_TARBALL}" ]]; then
            wget -q "https://ziglang.org/download/0.17.1/${ZIG_VERSION}.tar.xz" -O "${ZIG_TARBALL}.part"
            mv "${ZIG_TARBALL}.part" "${ZIG_TARBALL}"
        fi
        tar -xf "${ZIG_TARBALL}" -C "${BUILD_DIR}/"
    fi

    fonts_install_dir="${HOME}/.local/share/fonts"
    tree_sitter_platform="linux-x64"
    mkdir -p "${HOME}/.local/bin"
    ln -sfn /bin/bash "${HOME}/.local/bin/bash"
    ln -sfn "${ZIG_BIN}" "${HOME}/.local/bin/zig"
fi

##
# Download the `tree-sitter` CLI from its releases page directly, since package
# managers notoriously have ancient versions of it.
TREE_SITTER_DIR="${BUILD_DIR}/tree-sitter-cli"
if [[ ! -f "${TREE_SITTER_DIR}/bin/tree-sitter" ]]; then
    TREE_SITTER_ZIP="${BUILD_DIR}/tree-sitter-cli.zip"
    wget -q "https://github.com/tree-sitter/tree-sitter/releases/latest/download/tree-sitter-cli-${tree_sitter_platform}.zip" -O "${TREE_SITTER_ZIP}"
    # `unzip -d` only creates a single directory level itself.
    mkdir -p "${TREE_SITTER_DIR}/bin"
    unzip "${TREE_SITTER_ZIP}" -d "${TREE_SITTER_DIR}/bin"
fi

##
# Python via `uv`
if [[ ! -f "${HOME}/.local/bin/uv" ]]; then
    curl -LsSf https://astral.sh/uv/install.sh | sh
fi

##
# Many distros come with ancient fzf, install from source.
FZF_DIR="${BUILD_DIR}/fzf"
if [[ ! -d "${FZF_DIR}" ]]; then
    git clone --depth 1 https://github.com/junegunn/fzf.git "${FZF_DIR}"
fi
# FZF comes with a very noisy install script that dumps stuff all over the
# place, but one thing we can always be sure of is that once it is run, it will
# download or build an FZF binary to this path.
if [[ ! -f "${FZF_DIR}/bin/fzf" ]]; then
    "${FZF_DIR}/install" --no-update-rc --key-bindings --completion --xdg
fi

##
# Install a nice shell prompt.
if [[ ! -f "${HOME}/.local/bin/starship" ]]; then
    curl -sS https://starship.rs/install.sh | sh -s -- --yes -b "${HOME}/.local/bin"
fi

##
# Vendor a pinned GNU Stow.
#
# Distro-packaged stow versions vary wildly, and any version < 2.4.0 has broken
# `--dotfiles` handling that bites depending on which machine you run on:
#
#   1. On a directory-level dotfile (e.g. `dot-config`) whose target already
#      exists, it crashes with
#      `stow: ERROR: stow_contents() called with non-directory path: .../.config`
#      because it applies the `dot-` -> `.` translation to the package-side path.
#   2. With `--adopt` over a pre-existing regular file, it dumps the adopted
#      file under the translated name (e.g. a stray, untracked `dotfiles/.bashrc`)
#      instead of overwriting the tracked `dot-bashrc`, which then trips the
#      "installation not complete" check below.
#
# 2.4.1 fixes both while letting us keep the readable `dot-` naming convention.
# Stow is pure Perl, so "building" is just substituting three `.in` templates --
# no autotools or Module::Build required.
STOW_VERSION=2.4.1
STOW_DIR="${BUILD_DIR}/stow-${STOW_VERSION}"
STOW="${STOW_DIR}/bin/stow"
if [[ ! -x "${STOW}" ]]; then
    STOW_TARBALL="${BUILD_DIR}/stow-${STOW_VERSION}.tar.gz"
    wget -q "https://github.com/aspiers/stow/archive/refs/tags/v${STOW_VERSION}.tar.gz" -O "${STOW_TARBALL}"
    rm -rf "${STOW_DIR}"
    mkdir -p "${STOW_DIR}"
    tar xzf "${STOW_TARBALL}" -C "${STOW_DIR}" --strip-components=1
    stow_perl="$(command -v perl)"
    stow_render() {
        sed -e "s|@PERL@|${stow_perl}|g" \
            -e "s|@VERSION@|${STOW_VERSION}|g" \
            -e "s|@USE_LIB_PMDIR@|use lib \"${STOW_DIR}/lib\";|g" \
            "$1" >"$2"
    }
    stow_render "${STOW_DIR}/bin/stow.in" "${STOW_DIR}/bin/stow"
    stow_render "${STOW_DIR}/lib/Stow.pm.in" "${STOW_DIR}/lib/Stow.pm"
    stow_render "${STOW_DIR}/lib/Stow/Util.pm.in" "${STOW_DIR}/lib/Stow/Util.pm"
    chmod +x "${STOW_DIR}/bin/stow"
fi

##
# Build NeoVim from source.
NEOVIM_SOURCE_DIR="${BUILD_DIR}/neovim-src"
NEOVIM_BUILD_DIR="${BUILD_DIR}/neovim-build"
if [[ ! -d "${NEOVIM_SOURCE_DIR}" ]]; then
    git clone https://github.com/neovim/neovim.git "${NEOVIM_SOURCE_DIR}"
fi
if [[ ! -f "${NEOVIM_BUILD_DIR}/bin/nvim" && -z "${SKIP_COMPILING_REASON}" ]]; then
    {
        cd "${NEOVIM_SOURCE_DIR}"
        mkdir -p "${NEOVIM_BUILD_DIR}"
        make CMAKE_BUILD_TYPE=Release CMAKE_INSTALL_PREFIX="${NEOVIM_BUILD_DIR}"
        make CMAKE_BUILD_TYPE=Release CMAKE_INSTALL_PREFIX="${NEOVIM_BUILD_DIR}" install
    }
fi

##
# Manually "adopt" all folder-level config.
#
# Otherwise we get an error like
# ```
# stow: ERROR: stow_contents() called with non-directory path: developer/bruno-dotfiles/dotfiles/.vim
# ```
#
# https://github.com/aspiers/stow/issues/19
for folder in dotfiles/*; do
    [[ -d "${folder}" ]] || continue
    real_folder_path="$(realpath --relative-to="${HOME}" "${folder}")"
    eventual_link_location="${HOME}/.${folder#dotfiles/dot-}"
    # Keep links that already resolve to this Stow package. Remove foreign or
    # broken links so they cannot trigger Stow's folder-level dotfile bug.
    if [[ -L "${eventual_link_location}" ]]; then
        expected_link_target="$(realpath "${folder}")"
        actual_link_target="$(realpath "${eventual_link_location}" 2>/dev/null || true)"
        if [[ "${actual_link_target}" != "${expected_link_target}" ]]; then
            rm "${eventual_link_location}"
        fi
        continue
    fi
    if [[ -d "${eventual_link_location}" ]]; then
        # Adopt a pre-existing real directory: move it aside, then pull into the
        # repo folder anything it had that the repo lacks. The repo folder is
        # the source of truth and is never deleted or overwritten here. On a
        # machine that was stowed before, the live dir is mostly symlinks back
        # into the repo; copying those over the real files (as this loop once
        # did) leaves only dangling self-references and a working tree full of
        # deletions.
        backup="${eventual_link_location}.bak.$(date +%Y%m%d%H%M%S)"
        abs_folder="$(realpath "${folder}")"
        mv "${eventual_link_location}" "${backup}"
        for entry in "${backup}"/* "${backup}"/.[!.]*; do
            name="$(basename "${entry}")"
            # Skip links that already point into this repo folder.
            if [[ -L "${entry}" ]] &&
                [[ "$(realpath "${entry}" 2>/dev/null || true)" == "${abs_folder}"/* ]]; then
                continue
            fi
            if [[ ! -e "${folder}/${name}" && ! -L "${folder}/${name}" ]]; then
                mv "${entry}" "${folder}/${name}"
            fi
        done
        echo "Adopted ${eventual_link_location} into ${folder}; the original is at ${backup}"
        ln -sfn "${real_folder_path}" "${eventual_link_location}"
    fi
done

##
# Actually install all "dotfiles".
"${STOW}" --dir "${SCRIPT_DIR}" --target="${HOME}" --adopt --dotfiles dotfiles

##
# Validate install was clean
#
# If our dotfiles adoption led to any diff, we print an error message. This
# must remain read-only: `stow --adopt` can change files in this repository,
# but the installer must not stage those changes for the user.
{
    cd "${SCRIPT_DIR}"
    # Compare the worktree directly to HEAD. Do not use `git add` or
    # `git update-index` here: validation must not mutate the index.
    if ! git diff --quiet HEAD -- || [[ -n "$(git ls-files --others --exclude-standard)" ]]; then
        echo "WARNING: -- Dotfiles installation not complete! --"
        echo "WARNING: "
        echo "WARNING: Some of your pre-existing files seem to have conflicted"
        echo "WARNING: with this repo. Please check if this was intended. If not,"
        echo "WARNING: restore the intended files manually before committing."
    fi
}

### Post-install

##
# Download TPM at install time to avoid having to maintain a Git submodule for
# it.
export TMUX_PLUGIN_MANAGER_PATH="${HOME}/.tmux/plugins/"
if [ ! -d "${TMUX_PLUGIN_MANAGER_PATH}/tpm" ]; then
    git clone https://github.com/tmux-plugins/tpm "${TMUX_PLUGIN_MANAGER_PATH}/tpm"
fi
# `install_plugins` reads the plugin path from tmux's *global environment*.
# Keep `start-server` and `set-environment` in one tmux command sequence: an
# empty server normally exits between separate invocations. This also updates
# an already-running server, while a fresh server inherits the shell export.
tmux start-server \; set-environment -g TMUX_PLUGIN_MANAGER_PATH "${TMUX_PLUGIN_MANAGER_PATH}"
# `tpm/tpm` only initializes bindings and sources already-installed plugins;
# this command actually downloads every `@plugin` listed in `.tmux.conf`.
"${TMUX_PLUGIN_MANAGER_PATH}/tpm/bin/install_plugins"

##
# Build and install our fonts directory.
FONTS_DIR="${BUILD_DIR}/fonts"
mkdir -p "${FONTS_DIR}"
mkdir -p "${fonts_install_dir}"
if [[ ! -f "${FONTS_DIR}/UbuntuMonoNerdFont-Regular.ttf" ]]; then
    wget https://github.com/ryanoasis/nerd-fonts/releases/download/v3.3.0/UbuntuMono.zip -O "${BUILD_DIR}/UbuntuMono.zip"
    unzip "${BUILD_DIR}/UbuntuMono.zip" -d "${FONTS_DIR}"
fi
"${STOW}" --target="${fonts_install_dir}" --dir "${BUILD_DIR}" fonts
# Validate the fonts are visible. `fc-list` is fontconfig, a Linux thing: macOS
# does not ship it and CoreText picks up ~/Library/Fonts on its own, so only
# check where fontconfig is actually installed (the Debian branch installs it).
if [[ -f /usr/bin/fc-list ]]; then
    if ! /usr/bin/fc-list | grep UbuntuMono >/dev/null 2>&1; then
        _warn_loudly "Fonts were stowed into ${fonts_install_dir} but fc-list does not see them." \
            "Retry by hand: fc-cache -fv && fc-list | grep UbuntuMono"
    fi
fi

##
# Dump a reasonable Python version out using `uv` so it's available by default.
${HOME}/.local/bin/uv python install --default 3.13
