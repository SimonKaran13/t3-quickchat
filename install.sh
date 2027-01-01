#!/bin/sh
# Installs T3 Quick Chat into ~/Applications, with its `t3qc` command, and launches it.
#
#   curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh
#
# It checks that T3 Code is installed and recent enough, and on a first install asks which
# shortcut should open the bar and whether to open it at login. Run it again to update. To remove the app:
#
#   curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh -s -- --uninstall
#
# Options (after `sh -s --`):
#   --hotkey          ask for the shortcut again, even when one is already set
#   --uninstall       remove the app and the t3qc command
#
# Environment:
#   T3QC_HOTKEY       set this shortcut without asking (for example ctrl+space)
#   T3QC_LOGIN        1 to open the app at login, 0 not to, without asking
#   T3QC_ANALYTICS    0 to turn off anonymous usage counts before the app first opens
#   T3QC_VERSION      install this release (for example 0.2.0) instead of the latest
#   T3QC_INSTALL_DIR  install the app here instead of ~/Applications
#   T3QC_BIN_DIR      put the t3qc command here instead of a folder on your PATH
#   T3QC_BASE_URL     download the zip and checksum from here (a mirror, or file:// for testing)
#   T3QC_UNATTENDED   set to 1 to skip interactive prompts
set -eu

REPO="SimonKaran13/t3-quickchat"
APP_NAME="T3 Quick Chat"
PROCESS="T3QuickChat"
ASSET="T3QuickChat.zip"
CONFIG="$HOME/.config/t3-quickchat/config.json"
# The first release whose binary understands `cli` arguments.
CLI_SINCE="0.2.0"

say() { printf '%s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

# True when dotted version $1 is at least $2.
version_ge() {
  [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -n 1)" = "$2" ]
}

# Asks a yes/no question at the terminal. $2 is the answer for an empty reply (y or n).
confirm() {
  printf '%s ' "$1" > /dev/tty
  read -r reply < /dev/tty || reply=""
  [ -n "$reply" ] || reply="$2"
  case "$reply" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# Launchers this script wrote carry this line, so uninstall only removes its own.
MARKER="# Written by the T3 Quick Chat installer."

remove_launchers() {
  for dir in "${T3QC_BIN_DIR:-}" "$HOME/.local/bin" /usr/local/bin; do
    [ -n "$dir" ] && [ -f "$dir/t3qc" ] && grep -qF "$MARKER" "$dir/t3qc" 2>/dev/null && rm -f "$dir/t3qc"
  done
  return 0
}

on_path() { case ":$PATH:" in *":$1:"*) return 0 ;; *) return 1 ;; esac; }

# Writes the t3qc command and says where. Sets PATH_HINT when its folder isn't on the PATH.
install_launcher() {
  if [ -n "${T3QC_BIN_DIR:-}" ]; then
    bin_dir="$T3QC_BIN_DIR"
  elif on_path "$HOME/.local/bin"; then
    bin_dir="$HOME/.local/bin"
  elif on_path /usr/local/bin && [ -d /usr/local/bin ] && [ -w /usr/local/bin ]; then
    bin_dir="/usr/local/bin"
  else
    bin_dir="$HOME/.local/bin"
  fi
  mkdir -p "$bin_dir" 2>/dev/null || return 0
  remove_launchers
  escaped="$(printf '%s' "$APP" | sed "s/'/'\\\\''/g")"
  cat > "$bin_dir/t3qc" <<LAUNCHER
#!/bin/sh
$MARKER It runs the app's command line.
app='$escaped'
if [ ! -x "\$app/Contents/MacOS/$PROCESS" ]; then
  echo "T3 Quick Chat has moved or been removed. Install it again:" >&2
  echo "  curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sh" >&2
  exit 127
fi
exec "\$app/Contents/MacOS/$PROCESS" cli "\$@"
LAUNCHER
  chmod +x "$bin_dir/t3qc"
  LAUNCHER_PATH="$bin_dir/t3qc"
  on_path "$bin_dir" || PATH_HINT="$bin_dir"
}

# Offers to put the t3qc folder on the PATH by adding a line to the shell's startup file.
offer_path() {
  [ -n "${PATH_HINT:-}" ] || return 0
  case "${SHELL:-}" in
    */zsh) profile="$HOME/.zshrc" ;;
    */bash) profile="$HOME/.bash_profile" ;;
    *) profile="" ;;
  esac
  if [ "$PATH_HINT" = "$HOME/.local/bin" ]; then
    line='export PATH="$HOME/.local/bin:$PATH"'
  else
    line="export PATH=\"$PATH_HINT:\$PATH\""
  fi
  say ""
  if [ "$INTERACTIVE" = 1 ] && [ -n "$profile" ]; then
    if grep -qF "$line" "$profile" 2>/dev/null; then
      say "The t3qc command is in $PATH_HINT. Open a new terminal window to use it."
    elif confirm "Add the t3qc command to your PATH? This adds one line to $profile. [Y/n]" y; then
      printf '\n# T3 Quick Chat: the t3qc command\n%s\n' "$line" >> "$profile"
      say "Done. Open a new terminal window to use t3qc."
    else
      say "Skipped. The command is at $LAUNCHER_PATH."
    fi
  else
    say "The t3qc command is at $LAUNCHER_PATH, which isn't on your PATH. To use it by name, add:"
    say "  $line"
  fi
}

# Everything runs from main, called on the last line, so a download that breaks off
# halfway can't run part of the script.
main() {
  DEST="${T3QC_INSTALL_DIR:-$HOME/Applications}"
  APP="$DEST/$APP_NAME.app"
  PATH_HINT=""
  LAUNCHER_PATH=""
  ask_hotkey=0
  uninstall=0
  for arg in "$@"; do
    case "$arg" in
      --uninstall) uninstall=1 ;;
      --hotkey) ask_hotkey=1 ;;
      *) fail "Unknown option: $arg" ;;
    esac
  done

  [ "$(uname -s)" = "Darwin" ] || fail "T3 Quick Chat is a macOS app."

  if [ "$uninstall" = 1 ]; then
    "$APP/Contents/MacOS/$PROCESS" cli login off >/dev/null 2>&1 || true
    pkill -x "$PROCESS" 2>/dev/null || true
    rm -rf "$APP"
    remove_launchers
    say "Removed $APP and the t3qc command."
    say "Settings remain in ~/.config/t3-quickchat and macOS preferences (including the analytics choice)."
    exit 0
  fi

  major="$(sw_vers -productVersion | cut -d. -f1)"
  [ "$major" -ge 14 ] || fail "T3 Quick Chat needs macOS 14 or later (this Mac runs $(sw_vers -productVersion))."

  # Questions need a person at a terminal. `curl | sh` leaves stdin on the pipe, so they
  # are read from /dev/tty when available.
  INTERACTIVE=0
  if [ -z "${T3QC_UNATTENDED:-}" ] && ( : < /dev/tty ) 2>/dev/null; then INTERACTIVE=1; fi
  first_install=1
  [ -f "$CONFIG" ] && first_install=0

  if [ -n "${T3QC_BASE_URL:-}" ]; then
    base="${T3QC_BASE_URL%/}"
  elif [ -n "${T3QC_VERSION:-}" ]; then
    base="https://github.com/$REPO/releases/download/v${T3QC_VERSION#v}"
  else
    # Ask the API which release is newest. GitHub's /releases/latest/download link can keep
    # pointing at the previous release for a while after a new one is published.
    tag="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null \
      | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1)" || tag=""
    if [ -n "$tag" ]; then
      base="https://github.com/$REPO/releases/download/$tag"
    else
      base="https://github.com/$REPO/releases/latest/download"
    fi
  fi

  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT

  say "Downloading T3 Quick Chat…"
  curl -fsSL "$base/$ASSET" -o "$tmp/$ASSET" || fail "Couldn't download $base/$ASSET"
  curl -fsSL "$base/$ASSET.sha256" -o "$tmp/$ASSET.sha256" || fail "Couldn't download the checksum."
  (cd "$tmp" && shasum -a 256 -c "$ASSET.sha256" >/dev/null) || fail "The download doesn't match its checksum."

  ditto -x -k "$tmp/$ASSET" "$tmp/unpacked"
  new_app="$tmp/unpacked/$APP_NAME.app"
  [ -d "$new_app" ] || fail "The download didn't contain $APP_NAME.app."
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$new_app/Contents/Info.plist" 2>/dev/null || echo 0)"
  has_cli=0
  version_ge "$version" "$CLI_SINCE" && has_cli=1

  # Check T3 Code before touching anything. An unattended update skips this: the bar was
  # already working, and an update shouldn't wait on it.
  if [ "$has_cli" = 1 ] && [ -z "${T3QC_UNATTENDED:-}" ]; then
    say ""
    say "Checking T3 Code…"
    if ! "$new_app/Contents/MacOS/$PROCESS" cli doctor; then
      say ""
      if [ "$INTERACTIVE" = 1 ]; then
        confirm "The bar won't work until that's fixed. Install it anyway? [y/N]" n || { say "Nothing was installed."; exit 1; }
      else
        say "Installing anyway. The bar won't work until that's fixed."
      fi
    fi
  elif [ "$has_cli" = 0 ] && [ ! -x "$HOME/.t3/bin/t3" ]; then
    say "T3 Code doesn't seem to be installed (no ~/.t3/bin/t3). Get it from https://t3.codes."
  fi

  # Persist the choice even when pinning a release that predates the CLI switch.
  case "${T3QC_ANALYTICS:-}" in
    0|off|no)
      domain=io.github.simonkaran13.t3quickchat
      defaults write "$domain" shareUsage -bool false || fail "Could not disable analytics."
      defaults write "$domain" usageMessages -int 0 || fail "Could not clear pending usage counts."
      ;;
  esac
  pkill -x "$PROCESS" 2>/dev/null || true
  mkdir -p "$DEST"
  rm -rf "$APP"
  mv "$new_app" "$APP"
  xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

  shortcut="Option+Space"
  if [ "$has_cli" = 1 ]; then
    cli="$APP/Contents/MacOS/$PROCESS"
    install_launcher
    if [ -n "${T3QC_HOTKEY:-}" ]; then
      "$cli" cli hotkey "$T3QC_HOTKEY" || say "Kept the current shortcut."
    elif [ "$INTERACTIVE" = 1 ] && { [ "$first_install" = 1 ] || [ "$ask_hotkey" = 1 ]; }; then
      "$cli" cli hotkey --ask < /dev/tty || true
    fi
    shortcut="$("$cli" cli hotkey --show 2>/dev/null || echo "$shortcut")"
    # Releases before `t3qc login` existed can't set this, so ask the binary first.
    if "$cli" cli help 2>/dev/null | grep -q '^  login '; then
      case "${T3QC_LOGIN:-}" in
        1|on|yes) "$cli" cli login on || true ;;
        0|off|no) "$cli" cli login off || true ;;
        *)
          if [ "$INTERACTIVE" = 1 ] && [ "$first_install" = 1 ]; then
            say ""
            if confirm "Open T3 Quick Chat when you log in, so the shortcut always works? [Y/n]" y; then
              "$cli" cli login on || true
            else
              say "Skipped. Turn it on later with: t3qc login on"
            fi
          fi
          ;;
      esac
    fi
    if "$cli" cli help 2>/dev/null | grep -q '^  analytics '; then
      analytics="$("$cli" cli analytics 2>/dev/null || true)"
      case "${T3QC_ANALYTICS:-}" in
        0|off|no) [ "$analytics" = "Anonymous usage counts: off" ] || fail "Could not verify analytics are off." ;;
      esac
    fi
  fi

  open "$APP"

  say ""
  case "$DEST" in "$HOME"/*) where="~${DEST#"$HOME"}" ;; *) where="$DEST" ;; esac
  say "Installed T3 Quick Chat $version in $where"
  say "  Press $shortcut to open the bar."
  if [ "$has_cli" = 1 ]; then
    say "  Change the shortcut any time with: t3qc hotkey"
    case "${analytics:-}" in *": on") say "  Anonymous usage counts are on. Turn them off with: t3qc analytics off" ;; esac
    offer_path
  else
    say "  If nothing happens, another app owns that shortcut: pick a different one"
    say "  from the menu bar icon, under Shortcut."
  fi
}

main "$@"
