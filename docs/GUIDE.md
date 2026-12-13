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
| Esc / click away | Hide (the conversation is kept until ⌘N) |
| Drag the bar | Move it (grab its edge, header, or the gap in the bottom row) |
| ⌘V | Paste text, or attach files or an image from the clipboard |

The bar opens with its input under the mouse pointer and nudges itself to stay on screen,
including when it grows into a chat near the bottom edge.

Before sending, the floating chips choose where a new thread runs: the project (above the
bar), which lists every project in T3 Code, and for git projects the branch and **Current checkout** vs **New worktree** (below it,
where the branch becomes the worktree's base).

While a run is active, the send button uses your T3 Code follow-up setting. Hold **⌘** to switch
its icon and click to use the opposite action. Queued messages appear as dashed bubbles at the end
of the chat. When T3 Code sends one, its bubble shows **Sent from queue** or **Steered from queue**.
**Send now** steers the selected queued message or starts it if the thread is idle.
**⌘⇧Return** sends the first queued message when that key isn't sending the draft.
Click the pencil to edit a queued message in the composer, or press **⌥↑** for the last one.
Saving or cancelling restores your draft.
If T3 Code is offline, each failed message has its own **Resend** action.
Quick Chat follows T3 Code's send shortcut setting. When sending requires ⌘Return,
⌘⇧Return uses the opposite action. Use ⇧Return or ⌥Return to insert a new line.

### Attachments

Add files and images to a message three ways:

- **+** opens a file picker.
- **⌘V** attaches files copied in Finder, or an image on the clipboard such as a screenshot.
  Text still pastes as text.
- **Drag and drop** onto the bar. Starting a drag in another app would normally hide the
  bar, so it stays up while the mouse button is held and for a moment after a drag.

As in T3 Code, a file lands in the text itself: it becomes an inline chip where the cursor
is, or where you drop it, so you can write around it ("compare [a.csv] with [b.csv]").
Delete the chip to remove the file. An image shows as a thumbnail above the input, and also
gets a chip when it's added to text you've already written; hover the thumbnail to remove it.

The message is sent the way T3 Code sends it: the text carries a reference for each chip
(`[notes.txt](t3-context://v1/file/…)`), tied to the uploaded attachment. Images go to the
model as images (GIF, JPEG, PNG and WebP as they are, anything else converted to PNG, up to
10 MB each). Other files are stored by T3 Code and handed to the agent by path (up to 50 MB
each). A message can be attachments alone.

### Commands, skills and files

Type one of T3 Code's triggers and a suggestion menu opens under the bar. **↑ / ↓** move,
**Return** or **Tab** picks, **Esc** closes it.

- **`/`** lists `/model` (opens the model picker), the selected provider's commands such as
  `/compact`, and its skills as `/skill:name`. Inside a chat, `/clear` makes the next message
  start a fresh session. Provider commands and `/clear` only appear at the start of a message.
- **`$`** searches the provider's skills. A picked skill becomes a chip (`$name` in the text).
- **`@`** searches the project's files and folders. A picked one becomes a chip, sent as a
  link to its path the way T3 Code does.

Commands and skills come from the provider of the selected model, including the ones the
selected project adds; T3 Code scans the project's folder the first time you ask.

Not in the bar: `@` mentions of other threads, machines and models, `#` pull requests, and
the `/side` and `/btw` side chat.

### Model picker

The model pill opens the picker above the composer. In an existing chat it uses the
transcript area. Models and options come from the running T3 Code server:

- **Left rail:** Favorites, then each enabled provider.
- **List:** every model the server offers, with older ones under **Show more**. Hover a row
  and click the star to add or remove a favorite. That is saved in T3 Code itself, so the
  app and the bar always show the same favorites.
- **Right column:** the selected model's reasoning levels, plus any other options it has
  (an agent mode, a context window…).
- **Footer:** speed (Standard / Fast, or the provider's service tiers) and Ultracode.

Inside a chat you can still change the model or its options: the next message switches the
thread over, and the transcript marks the change ("Opus 5.5 High → Fable 5.2 Medium"). As in
T3 Code, a thread stays with its provider, so the other providers are dimmed until you start
a new chat.

Picking a model keeps the picker open so you can set its options. Esc or a click outside
closes it. What you pick is remembered per model; until you pick, the bar uses T3 Code's
default model with the options saved for it.

| Key | Action |
| --- | --- |
| Type | Search every provider |
| ↑ / ↓, Return | Move and pick |
| → or Tab | Move to the options column (← or Tab to come back) |
| ⌘1 – ⌘9 | Pick one of the first nine models |
| ⌘⇧↑ / ⌘⇧↓ | Previous / next provider |

To toggle the bar from a script: `t3qc toggle`.

When an agent stops to ask a
question or request approval, the bar links you to T3 Code to answer.

## Configure

The bar looks like T3 Code: it takes T3 Code's theme, light or dark appearance, contrast,
glass opacity, fonts and font sizes, and its lucide icons. Change them in T3 Code's settings
and the bar follows right away. A theme's CSS is followed for its fonts and icon stroke width.

Menu bar icon → **Edit Config…** opens `~/.config/t3-quickchat/config.json`, then
**Reload Config**:

```json
{
  "hotkey": "option+space",
  "projects": [
    { "name": "No project", "path": "~/.t3/scratch" },
    { "name": "my-app", "path": "~/Code/my-app" }
  ],
  "provider": "claudeAgent",
  "model": "claude-opus-5-5",
  "t3AppName": "T3 Code (Nightly)",
  "t3Path": "~/.t3/bin/t3"
}
```

- `projects`: listed first in the project picker, before T3 Code's own projects, and the first
  one is what the bar opens with. `path` is a folder inside a T3 Code project, or a project id.
- `provider` / `model`: optional starting model, used until you pick one in the bar. Set both or neither.
- `hotkey`: modifiers `cmd`, `option`, `ctrl`, `shift` plus a key (`space`, letters, digits, `f1`…).
  `t3qc hotkey` and the **Shortcut** menu write this for you.

## The `t3qc` command

| Command | What it does |
| --- | --- |
| `t3qc hotkey` | Show the shortcut that opens the bar |
| `t3qc hotkey ctrl+space` | Set it. Takes effect at once, no restart |
| `t3qc hotkey --ask` | Choose it from a list |
| `t3qc toggle` | Show or hide the bar (starts the app if it isn't running) |
| `t3qc login` | Show whether the app opens at login. `t3qc login on` / `off` changes it |
| `t3qc doctor` | Check that T3 Code is installed and recent enough |
| `t3qc update` | Install the latest release |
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
T3 Code in the background, and a message you send waits for it ("Starting T3 Code").

If the shortcut does nothing, another app already owns it and macOS doesn't report the
clash. Pick another with `t3qc hotkey --ask`, or from the menu bar icon → **Shortcut**.

For a scripted install, set `T3QC_HOTKEY=ctrl+space` to choose the shortcut and
`T3QC_LOGIN=1` (or `0`) to choose about login without being asked. The other options are listed at the top of [`install.sh`](../install.sh).

The app isn't signed with an Apple developer certificate. The install script avoids the
Gatekeeper warning because files fetched with `curl` aren't quarantined; if you download
the zip from the releases page in a browser instead, macOS will ask you to approve it in
System Settings → Privacy & Security.

### Updates

Quick Chat checks GitHub at launch and every six hours. You can also choose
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

The bar signs in to your local T3 Code server with a one-hour session that it requests
through the `t3` command, kept in memory and revoked when you quit. The session may read
and start threads, save model favorites, and search the files of the selected project
(for `@` mentions). Update checks request release metadata from GitHub. Quick Chat
downloads the app archive and checksum only when you choose to update.

## Build from source

```sh
git clone https://github.com/SimonKaran13/t3-quickchat && cd t3-quickchat
./scripts/build-app.sh --install   # builds, copies to ~/Applications, launches
```

Needs the Xcode command line tools. For development, run `swift run`.

The tests open windows and drive real scroll views, so run them in a logged-in session. They
use Swift Testing, which needs Xcode's toolchain:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

## How it works

- `GlobalHotKey.swift`: Carbon `RegisterEventHotKey`, so no Accessibility permission is needed.
- `QuickChatPanel.swift`: a borderless non-activating `NSPanel` at floating level that can join
  all Spaces and full-screen apps. It takes key focus without bringing other windows forward.
  The window is a fixed transparent canvas, so the bar's show, hide and grow animations are
  SwiftUI springs (`Motion` in `ChatStore.swift`) and the window never resizes.
- `QuickChatView.swift`: the bar, chips, transcript and model picker.
- `TranscriptFollowing.swift`: keeps the transcript at its last line while you follow it. It
  jumps instead of animating, because an AppKit scroll animation interrupted as it starts never
  stops and pins the transcript in place.
- `ProviderLogo.swift`: the provider logos.
- `T3Style.swift`: T3 Code's look. It reads the theme (`defaultTheme` in
  `~/.t3/userdata/settings.json`, then `themes/<id>.json` or a built-in theme), and contrast,
  glass opacity and fonts from `client-settings.json`, and reloads when they or the macOS
  appearance change. `Theme` names the colors and fonts the views use, mapped to T3 Code's theme
  roles the way its own composer uses them, with its contrast formula applied.
- `LucideIcon.swift`: draws lucide icons, T3 Code's icon set, from their SVG path data.
- `T3StyleData.swift`: T3 Code's built-in palettes and the icon paths, generated from the
  installed T3 Code by `node scripts/extract-t3-style.mjs`. Run it again after a T3 Code update
  changes them, or to add an icon to its list.
- `T3Client.swift`: runs the `t3` CLI with prompts on stdin and parses its JSON output. It
  reads threads (`t3 thread show`), and starts one only when the bar has no model list to pick from.
- `T3Server.swift`: reads the model catalog and favorites from the server over the WebSocket
  RPC the T3 Code app itself uses (`server.getConfig`), and saves stars with
  `server.updateSettings`. It signs in with a one-hour bearer session from
  `t3 auth session issue`, scoped to `orchestration:read`, `orchestration:operate` and
  `settings:write`, kept in memory and revoked on quit. Messages go over this RPC too
  (`orchestration.launchThread`, or a `message.dispatch` command for a follow-up), so T3 Code
  shows them as sent by you; the `t3 thread` CLI marks its messages as sent by an agent.
  Attachments are uploaded to T3 Code's attachment store (`attachments.createUploadUrl`) and
  referenced from the message. That RPC is not a documented API, so a T3 Code update can break it; the
  bar then falls back to the model manifest and settings T3 Code keeps in `~/.t3/userdata`,
  which list fewer models and can't save favorites, and sending may stop working.
- `Attachment.swift`: reads files, clipboard images and drops into attachments.
- `ComposerCommands.swift` / `CommandMenuView.swift`: trigger detection, T3 Code's search
  ranking, and the suggestion menu. File search is `projects.searchEntries`, which adds the
  `filesystem:read` scope to the session.
- `ComposerEditor.swift`: the message field, an `NSTextView` whose inline chips are text
  attachments, kept in step with the draft's reference markup.
- `ModelPickerView.swift`: the picker.
- `CLI.swift`: the `t3qc` command. It is the app's own binary started with `cli` as its first
  argument, through a small launcher script the installer writes, so it shares the app's
  config and shortcut parser. It reaches the running app with distributed notifications.
  New commands go in its `commands` list.
- `UpdateController.swift` handles release checks, the button and the restart confirmation.
  `Updater.swift` verifies the archive checksum, bundle identity and version before
  swapping in the downloaded app on confirmation.
- `ChatStore.swift`: starts or continues a thread, then polls `t3 thread show` every 0.8s
  until the run settles. Replies arrive a message at a time, not token by token.

## Releasing

Bump `VERSION`, commit, then push a matching tag:

```sh
git tag v$(cat VERSION) && git push origin main --tags
```

GitHub Actions builds the universal app and publishes `T3QuickChat.zip` with its checksum,
which is what `install.sh` downloads. `./scripts/package.sh` makes the same files locally.
To offer a web prototype update, run `./scripts/package.sh --web` at the tagged commit
and attach both `build/T3QuickChatWeb.zip` and `build/T3QuickChatWeb.zip.sha256`
to the same release. The web app ignores releases that lack either file.

## WebKit prototype

Run `./scripts/build-app.sh --web --install` to install **T3 Quick Chat Web**
in `~/Applications`. It runs alongside the regular app. **⌥⇧Space** toggles the
web panel. The shortcut in your regular Quick Chat config stays unchanged.

The panel loads the running local T3 Code web client. Click the chip above
the composer to change projects. Hover over the chip and click **×** to
start without a project. Checkout, branch and permission controls float
below the composer when available. T3 chooses the initial project and handles
messages, attachments, model selection, permissions and visualizations.
Drag the empty editor, a gap between controls or blank space in the chat
to move the panel. Hold **⌥** to drag from anywhere, including over text
and buttons. Regular drags on text still select it.

The web panel stays above other apps when you switch focus. Use **⌥⇧Space**
again to hide it, even while typing in another app. **Esc** stays available
for T3 menus. **⌘N** starts a new chat and **⌘O** opens the thread in T3 Code.

The filled speech bubbles in the menu bar offer **Reconnect** and **Quit Quick
Chat Web**. The browser session and unsent drafts are temporary. Sent threads
stay in T3 Code. The prototype uses the same manual update controls and has no login item.
A T3 nightly that changes the chat layout may require updating the selectors
in `WebChatPage.swift`.
