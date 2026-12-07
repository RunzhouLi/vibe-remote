#!/bin/zsh
# Installs Vibe Remote and what it needs:
#   1. BlackHole 2ch, the loopback audio device that carries the remote's voice
#   2. Vibe Remote, the signed app from the latest GitHub Release, into /Applications
#      (Apple Silicon; Intel Macs build it from source instead)
#
#   curl -fsSL https://raw.githubusercontent.com/RunzhouLi/vibe-remote/main/scripts/install.sh | zsh
#
# Run it again to update: installed pieces are skipped and the app is replaced.
# BlackHole needs an administrator password; without a terminal to ask for it
# (an agent's shell), the app is still installed and the report says what is left.
#
# Environment:
#   VIBE_REMOTE_FROM_SOURCE=1    build from source instead (installs Xcode Command Line Tools)
#   VIBE_REMOTE_DIR              source checkout (default: this repo, else ~/.local/share/vibe-remote)
#   VIBE_REMOTE_APPS_DIR         install location (default: /Applications)
#   VIBE_REMOTE_SKIP_BLACKHOLE=1 leave the audio driver alone
#   VIBE_REMOTE_NO_OPEN=1        do not launch the app afterwards
set -euo pipefail

REPO="RunzhouLi/vibe-remote"
BUNDLE_ID="io.github.runzhouli.VibeRemote"
APP_NAME="Vibe Remote.app"
RELEASE_ASSET="VibeRemote-macOS.zip"
# Releases are signed with the maintainer's own certificate rather than notarized,
# so the certificate is pinned here. Keep in sync with scripts/package-release.sh.
SIGNING_CERT='H"69f6ba440b00f06c70025aad33ea4f5a85df31b1"'
APPS_DIR="${VIBE_REMOTE_APPS_DIR:-/Applications}"
BLACKHOLE_DRIVER="/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver"
BLACKHOLE_CASK_API="https://formulae.brew.sh/api/cask/blackhole-2ch.json"
# Read at top level: inside a function zsh sets $0 to the function's name.
SCRIPT_ROOT="${0:A:h:h}"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

step() { print -P "%F{cyan}==>%f $1" }
warn() { print -P "%F{yellow}warning:%f $1" >&2 }
fail() { print -P -u2 "%F{red}error:%f $1"; exit 1 }

main() {
  [[ "$(uname -s)" == "Darwin" ]] || fail "Vibe Remote only runs on macOS."
  [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || fail "macOS 14 or later is required."

  if [[ "${VIBE_REMOTE_SKIP_BLACKHOLE:-0}" != 1 && ! -d "$BLACKHOLE_DRIVER" ]]; then
    install_blackhole
  fi
  # Set as a global, not printed: a $(...) subshell would swallow fail's exit.
  # Releases are Apple Silicon only, so Intel Macs build from source.
  if [[ "${VIBE_REMOTE_FROM_SOURCE:-0}" == 1 || "$(uname -m)" != "arm64" ]]; then
    build_from_source
  else
    download_release
  fi
  install_app
  report
}

install_blackhole() {
  # sudo asks on the terminal; an agent's shell has none, so leave this to the person.
  if ! sudo -n true 2>/dev/null && ! (exec </dev/tty) 2>/dev/null; then
    warn "BlackHole 2ch needs an administrator password and this shell has no terminal; skipping it."
    return
  fi
  step "Installing BlackHole 2ch (asks for your Mac password)"
  sudo -v </dev/tty
  if command -v brew >/dev/null; then
    brew install --cask blackhole-2ch
  else
    # The package Homebrew would use, checked against its published hash and the
    # developer's installer signature.
    curl -fsSL -o "$WORK/blackhole.json" "$BLACKHOLE_CASK_API"
    curl -fsSL -o "$WORK/BlackHole2ch.pkg" "$(plutil -extract url raw -o - "$WORK/blackhole.json")"
    [[ "$(shasum -a 256 "$WORK/BlackHole2ch.pkg" | cut -d' ' -f1)" == "$(plutil -extract sha256 raw -o - "$WORK/blackhole.json")" ]] \
      || fail "BlackHole download failed its checksum."
    pkgutil --check-signature "$WORK/BlackHole2ch.pkg" | grep -q "Existential Audio" \
      || fail "BlackHole package is not signed by Existential Audio."
    sudo installer -pkg "$WORK/BlackHole2ch.pkg" -target /
  fi
  # Core Audio only picks up new drivers when it restarts; it relaunches on its own.
  sudo killall coreaudiod 2>/dev/null || true
  [[ -d "$BLACKHOLE_DRIVER" ]] || fail "BlackHole 2ch did not install."
}

# Sets APP_SRC to the downloaded app.
download_release() {
  local url="https://github.com/$REPO/releases/latest/download/$RELEASE_ASSET"
  step "Downloading the latest release"
  curl -fsSL -o "$WORK/$RELEASE_ASSET" "$url" \
    || fail "No release to download. Rerun with VIBE_REMOTE_FROM_SOURCE=1 to build from source."
  curl -fsSL -o "$WORK/$RELEASE_ASSET.sha256" "$url.sha256"
  (cd "$WORK" && shasum -a 256 -c "$RELEASE_ASSET.sha256" >/dev/null) || fail "Download failed its checksum."
  ditto -x -k "$WORK/$RELEASE_ASSET" "$WORK/release"
  APP_SRC="$WORK/release/$APP_NAME"
  codesign --verify --deep --strict "$APP_SRC" || fail "Downloaded app has a broken signature."
  codesign -d -r- "$APP_SRC" 2>&1 | grep -qF "certificate leaf = $SIGNING_CERT" \
    || fail "Downloaded app is not signed by the Vibe Remote maintainer."
}

# Sets APP_SRC to the built app.
build_from_source() {
  require_command_line_tools
  local src
  if [[ -z "${VIBE_REMOTE_DIR:-}" && -f "$SCRIPT_ROOT/Package.swift" && -f "$SCRIPT_ROOT/scripts/build-app.sh" ]]; then
    src="$SCRIPT_ROOT"
    step "Using checkout $src as is"
  else
    src="${VIBE_REMOTE_DIR:-$HOME/.local/share/vibe-remote}"
    if [[ -d "$src/.git" ]]; then
      step "Updating $src"
      git -C "$src" pull --ff-only --quiet
    else
      step "Cloning into $src"
      mkdir -p "${src:h}"
      git clone --depth 1 --quiet "https://github.com/$REPO.git" "$src"
    fi
  fi
  step "Building Vibe Remote (the first build takes a few minutes)"
  "$src/scripts/build-app.sh" >/dev/null 2>&1 || fail "Build failed. Run $src/scripts/build-app.sh to see why."
  APP_SRC="$src/dist/$APP_NAME"
}

# The installer dialog needs a click, so this waits for it instead of failing.
require_command_line_tools() {
  if ! xcode-select -p >/dev/null 2>&1; then
    step "Installing Xcode Command Line Tools: click Install in the dialog that opens"
    xcode-select --install >/dev/null 2>&1 || true
    for _ in {1..360}; do xcode-select -p >/dev/null 2>&1 && break; sleep 5; done
    xcode-select -p >/dev/null 2>&1 || fail "Command Line Tools are still missing. Finish the dialog, then rerun."
  fi
  local major="$(xcrun swift --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+).*/\1/p' | head -1)"
  [[ "${major:-0}" -ge 6 ]] \
    || fail "Swift 6 or later is required (found ${major:-none}). Update Command Line Tools in System Settings > General > Software Update."
}

install_app() {
  local target="$APPS_DIR/$APP_NAME"
  [[ -d "$APP_SRC" ]] || fail "missing $APP_SRC"
  if [[ -e "$target" ]]; then
    # Only ever replace our own app.
    local existing="$(plutil -extract CFBundleIdentifier raw -o - "$target/Contents/Info.plist" 2>/dev/null || true)"
    [[ "$existing" == "$BUNDLE_ID" ]] || fail "$target exists but is not Vibe Remote; move it away first."
  fi
  # Quit only the copy being replaced, not one running from elsewhere.
  local running="$target/Contents/MacOS/XiaomiRemoteBridgeMac"
  if pgrep -fq "^$running"; then
    step "Quitting the running copy"
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || pkill -f "^$running" || true
    for _ in {1..20}; do pgrep -fq "^$running" || break; sleep 0.25; done
    # The app turns SIGTERM into the same quit request, so it can refuse both. Replacing
    # the bundle under a live process would leave the old build running behind a report
    # that says the new one is installed.
    if pgrep -fq "^$running"; then
      fail "Vibe Remote did not quit; an open sheet or dialog in its window can block it. Close its windows, quit it from the menu bar, then rerun."
    fi
  fi

  step "Installing to $target"
  mkdir -p "$APPS_DIR"
  rm -rf -- "$target"
  ditto "$APP_SRC" "$target"
  codesign --verify --deep --strict "$target"
  [[ "${VIBE_REMOTE_NO_OPEN:-0}" == 1 ]] || open "$target"
}

report() {
  local target="$APPS_DIR/$APP_NAME"
  local version="$(plutil -extract CFBundleShortVersionString raw -o - "$target/Contents/Info.plist")"
  print "\nVibe Remote $version installed: $target"
  print "Log: ~/Library/Logs/VibeRemote/runtime.log\n"
  print "Left for you (macOS only lets a person do these):"
  [[ -d "$BLACKHOLE_DRIVER" ]] || print "  - Install BlackHole 2ch: rerun this script in Terminal, or: brew install --cask blackhole-2ch"
  print "  - Pair the remote: hold Home + Menu until it appears in System Settings > Bluetooth, then connect"
  print "  - In the Vibe Remote setup window, allow Bluetooth, Input Monitoring and Accessibility"
  print "  - Choose BlackHole 2ch as the voice output, then try a sentence"
}

main "$@"
