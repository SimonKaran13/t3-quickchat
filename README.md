# T3 Quick Chat

A system-wide quick chat bar for [T3 Code](https://t3.codes), in the spirit of the
ChatGPT desktop app's Chat Bar. Press **⌥Space** anywhere, including over full-screen
apps, type a prompt, and the bar expands in place while a T3 Code agent works on it.
Continue the thread in the full app with **⌘O**.

It's a separate macOS app: it doesn't patch T3 Code. The threads it starts are ordinary
T3 Code threads that show up in the sidebar, and projects, models, their options, favorites,
commands and skills all come live from the T3 Code app running on your Mac.

This is an unofficial community project. It isn't made or endorsed by the T3 Code team.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh
```

That downloads the latest release into `~/Applications` and launches it. A menu bar icon
appears and the bar opens once so you can see it's running. Turn on **Launch at Login** from
the icon's menu.

You need macOS 14 or later and [T3 Code](https://t3.codes), opened at least once (it
installs the `~/.t3/bin/t3` command the bar talks to). Apple Silicon and Intel both work.

If **⌥Space** does nothing, another app already owns it (Raycast and ChatGPT both use it
by default) and macOS doesn't report the clash. Pick another from the menu bar icon →
**Shortcut**.

**Updates** install themselves. The bar looks for a new release at launch and every six
hours, and installs it once you aren't using the bar (it's hidden, with no draft and no reply
on the way), then restarts. Turn that off with **Update Automatically** in the menu bar
icon's menu; **Check for Updates…** or running the install command again updates by hand.

**Uninstall:**

```sh
curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh -s -- --uninstall
```

The app isn't signed with an Apple developer certificate. The install script avoids the
Gatekeeper warning because files fetched with `curl` aren't quarantined; if you download
the zip from the releases page in a browser instead, macOS will ask you to approve it in
System Settings → Privacy & Security.

### What it can do on your Mac

The bar signs in to your local T3 Code server with a one-hour session that it requests
through the `t3` command, kept in memory and revoked when you quit. The session may read
and start threads, save model favorites, and search the files of the selected project
(for `@` mentions). The only other network request is the update check, which asks GitHub
for the latest release number.

### Build from source

```sh
git clone https://github.com/SimonKaran13/t3-quickchat && cd t3-quickchat
./scripts/build-app.sh --install   # builds, copies to ~/Applications, launches
```

Needs the Xcode command line tools. For development, run `swift run`.

## Use

| Key | Action |
| --- | --- |
| ⌥Space | Show / hide the bar (change it under **Shortcut** in the menu bar icon's menu) |
| Return | Send (⌥Return for a new line) |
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

The model pill opens T3 Code's model picker, rebuilt natively and fed by the running server:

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

To toggle the bar from a script: `kill -USR1 $(pgrep -x T3QuickChat)`.

When an agent stops to ask a
question or request approval, the bar links you to T3 Code to answer.

## Configure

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
  The **Shortcut** menu writes this for you; edit it here for a combination the menu doesn't offer.

## How it works

- `GlobalHotKey.swift`: Carbon `RegisterEventHotKey`, so no Accessibility permission is needed.
- `QuickChatPanel.swift`: a borderless non-activating `NSPanel` at floating level that can join
  all Spaces and full-screen apps. It takes key focus without bringing other windows forward.
  The window is a fixed transparent canvas, so the bar's show, hide and grow animations are
  SwiftUI springs (`Motion` in `ChatStore.swift`) and the window never resizes.
- `QuickChatView.swift`: the bar, chips, transcript and model picker.
- `ProviderLogo.swift`: the provider logos.
- `T3Client.swift`: runs the `t3` CLI with prompts on stdin and parses its JSON output.
  Model options go along as `--option id=value`.
- `T3Server.swift`: reads the model catalog and favorites from the server over the WebSocket
  RPC the T3 Code app itself uses (`server.getConfig`), and saves stars with
  `server.updateSettings`. It signs in with a one-hour bearer session from
  `t3 auth session issue`, scoped to `orchestration:read`, `orchestration:operate` and
  `settings:write`, kept in memory and revoked on quit. The `t3` CLI can't attach files, so a
  message with attachments also goes over this RPC: each file is uploaded to T3 Code's
  attachment store (`attachments.createUploadUrl`), then `orchestration.launchThread` or a
  `message.dispatch` command references it. So does a follow-up that changes the model. Other messages still use the CLI. That RPC is not a documented API, so a T3 Code update can break it; the
  bar then falls back to the model manifest and settings T3 Code keeps in `~/.t3/userdata`,
  which list fewer models and can't save favorites, and attachments stop working.
- `Attachment.swift`: reads files, clipboard images and drops into attachments.
- `ComposerCommands.swift` / `CommandMenuView.swift`: trigger detection, T3 Code's search
  ranking, and the suggestion menu. File search is `projects.searchEntries`, which adds the
  `filesystem:read` scope to the session.
- `ComposerEditor.swift`: the message field, an `NSTextView` whose inline chips are text
  attachments, kept in step with the draft's reference markup.
- `ModelPickerView.swift`: the picker.
- `Updater.swift`: asks GitHub for the latest release and re-runs `install.sh` to update.
  The installer's output goes to `/tmp/t3-quickchat-update.log`.
- `ChatStore.swift`: starts or continues a thread, then polls `t3 thread show` every 0.8s
  until the run settles. Replies arrive a message at a time, not token by token.

## Releasing

Bump `VERSION`, commit, then push a matching tag:

```sh
git tag v$(cat VERSION) && git push origin main --tags
```

GitHub Actions builds the universal app and publishes `T3QuickChat.zip` with its checksum,
which is what `install.sh` downloads. `./scripts/package.sh` makes the same files locally.

## Licence

[MIT](LICENSE). Provider logos and names belong to their owners.
