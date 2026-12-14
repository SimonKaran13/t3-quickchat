# T3 Quick Chat guide

Everything the [README](../README.md) leaves out.

## Using the bar

| Key | Action |
| --- | --- |
| ⌥Space | Show / hide the bar (change it with `t3qc hotkey`, or under **Shortcut** in the menu bar icon's menu) |
| Return | Send, or use T3 Code's default follow-up action while a run is active |
| ⌘Return | Use the opposite follow-up action while a run is active |
| ⌘N | New chat |
| ⌘O | Open the thread in T3 Code |
| Esc | Close a T3 menu |
| ⌥ + drag | Move the panel from anywhere on it, including over text and buttons |
| ⌘V | Paste into T3’s composer |

Quick Chat opens near your pointer and stays visible when you switch apps. Use your
shortcut again or choose **Toggle Quick Chat** in the menu bar to hide it.
Drag the empty editor, a gap between controls or blank space in the chat to move it.
Regular drags on text select it. In a new draft, the composer, chips and menus have a
3-point margin to make their edges easier to target. Beyond that margin, clicks,
drags and scrolling pass through transparent areas to the app underneath.

The panel loads the running local T3 Code web client. Click the chip above
the composer to change projects. Hover over the chip and click **×** to
start without a project. Checkout, branch and permission controls float
below the composer when available. Choose a model and reasoning level in T3’s
model picker. Use **+** for attachments and type `/`, `$` or `@` for commands,
skills or file suggestions. The exact options depend on your version of T3 Code,
provider and project.

T3 handles the messages, visualizations and follow-up actions. Sent threads stay
in T3 Code. Unsent drafts and the browser session are temporary. If T3 stops
responding, save your draft before choosing **Reconnect** in the menu bar.

## Configure

Change themes, models and projects in T3 Code. Quick Chat uses T3’s defaults.
Quick Chat reads only the three settings below and preserves other keys when saving.

Choose **Shortcut** from the menu bar or run `t3qc hotkey --ask`. For advanced
settings select **Edit Config…** and then **Reload Config**. The file lives at
`~/.config/t3-quickchat/config.json`. Changes to `t3Path` take effect on reconnect.

```json
{
  "hotkey": "option+space",
  "t3AppName": "T3 Code",
  "t3Path": "~/.t3/bin/t3"
}
```

## The `t3qc` command

| Command | What it does |
| --- | --- |
| `t3qc hotkey` | Show the shortcut that opens the bar |
| `t3qc hotkey ctrl+space` | Set it. Takes effect at once, no restart |
| `t3qc hotkey --ask` | Choose it from a list |
| `t3qc toggle` | Show or hide the bar (starts the app if it isn't running) |
| `t3qc login` | Show whether the app opens at login. `t3qc login on` / `off` changes it |
| `t3qc doctor` | Check that T3 Code is installed and recent enough |
| `t3qc update` | Run the installer and restart immediately |
| `t3qc update --check` | Check only (requires Quick Chat 0.3.0 or later) |
| `t3qc uninstall` | Remove the app and the command |
| `t3qc version` | Print the installed version |

A shortcut is any mix of `cmd`, `option`, `ctrl` and `shift` plus one key: a letter, a digit,
`space`, `return`, `tab`, `esc`, `f1`–`f12` or common punctuation.

## Installing

The installer:

1. Downloads the latest release.
2. Checks that T3 Code is installed and recent enough. If it isn't, it says what to fix and
   asks before installing anyway.
3. Installs the app into `~/Applications` and the `t3qc` command into a folder on your PATH.
4. On a first install, asks which shortcut should open the bar. It marks the ones it knows
   are taken (a macOS shortcut such as Spotlight's, or ⌥Space while Raycast or ChatGPT runs).
5. On a first install, asks whether the app should open at login, so the shortcut works
   after a restart. Change it later with `t3qc login on` / `off` or **Launch at Login** in
   the menu bar icon's menu.
6. Launches the app. A menu bar icon appears and the bar opens once so you can see it's
   running.

You need macOS 14 or later and [T3 Code](https://t3.codes) 0.1.13 or later, opened at least
once (it installs the `~/.t3/bin/t3` command the bar talks to). Apple Silicon and Intel both
work.

T3 Code doesn't have to be open. When its server isn't running, opening the bar starts
T3 Code in the background before loading the composer.

If the shortcut does nothing, another app already owns it and macOS doesn't report the
clash. Pick another with `t3qc hotkey --ask`, or from the menu bar icon → **Shortcut**.

For a scripted install, set `T3QC_HOTKEY=ctrl+space` to choose the shortcut and
`T3QC_LOGIN=1` (or `0`) to choose about login without being asked. The other options are listed at the top of [`install.sh`](../install.sh).

The app isn't signed with an Apple developer certificate. The install script avoids the
Gatekeeper warning because files fetched with `curl` aren't quarantined; if you download
the zip from the releases page in a browser instead, macOS will ask you to approve it in
System Settings → Privacy & Security.

### Updates

Older versions with automatic updates enabled install the latest release when idle.
If you turned automatic updates off, use **Check for Updates…** or `t3qc update` once.
Save your drafts first. Versions before 0.3.0 ignore flags on `t3qc update`, so even
`--check` would install the release on those versions.

Starting with 0.3.0, Quick Chat checks GitHub at launch and every six hours. You can also choose
**Check for Updates…** from the menu bar. When a newer release includes the archive
and checksum for your edition, a round download button appears beside the composer.
Hover over it to see the version.

Click the download button to download and verify the app. You can keep chatting while
the ring spins. Save any unsent drafts and attachments before clicking the restart
icon with the checkmark.
Confirm with **Restart and Update** to install, or choose **Later** to keep chatting.
Quitting without installing discards the download. The regular app can also be
updated directly with `t3qc update` or the install command.

### Uninstall

`t3qc uninstall`, or:

```sh
curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh -s -- --uninstall
```

## What it can do on your Mac

The bar signs in to your local T3 Code server with a temporary browser session that it requests
through the `t3` command. It keeps the session in memory and requests revocation on quit. The session may read
and start threads, save model favorites, and search the files of the selected project
(for `@` mentions). Update checks request release metadata from GitHub. Quick Chat
downloads the app archive and checksum only when you choose to update.

## Build from source

```sh
git clone https://github.com/SimonKaran13/t3-quickchat && cd t3-quickchat
./scripts/build-app.sh --install   # builds, copies to ~/Applications, launches
```

Needs the Xcode command line tools. For development, run `swift run`.

The tests use Swift Testing and run the panel’s page script in offscreen WebKit views.
Run them with Xcode’s toolchain in a logged-in macOS session. They work without a
running T3 Code server.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

## How it works

- `AppDelegate.swift` manages the menu, login item, global shortcut and CLI notifications.
- `WebChatDelegate.swift` puts a WKWebView in a floating non-activating NSPanel and
  handles drag tracking, placement, file selection and navigation.
- `T3App.swift` locates T3 Code and starts its local server when needed.
- `WebChatSession.swift` creates a short-lived pairing token for the local T3 server
  and exchanges it for an HttpOnly cookie in a nonpersistent store.
- `WebChatPage.swift` adapts T3’s layout and positions the update button and menus.
  Changes to T3’s markup may require selector updates here.
- `CLI.swift` runs in the app binary through a launcher installed as `t3qc`.
- `UpdateController.swift` handles release checks, the button and restart confirmation.
  `Updater.swift` checks the archive checksum, bundle identity, version and ad-hoc
  signature before swapping the app. Ad-hoc signing checks file integrity only.

## Releasing

Bump `VERSION`, commit, then push a matching tag:

```sh
git tag v$(cat VERSION) && git push origin main --tags
```

GitHub Actions builds the universal app and publishes `T3QuickChat.zip` with its checksum,
which is what `install.sh` downloads. `./scripts/package.sh` makes the same files locally.

For side-by-side testing, `./scripts/build-app.sh --web --install` creates **T3 Quick Chat Web**
with its own bundle identifier and fixed **⌥⇧Space** shortcut. The test build ignores
the regular app’s CLI notifications and has no login controls. It only sees updates
if you attach both files from `./scripts/package.sh --web` to a release. Regular
users get the floating client in the standard package.
