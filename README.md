# T3 Quick Chat

A system-wide quick chat bar for [T3 Code](https://t3.codes), in the spirit of the
ChatGPT desktop app's Chat Bar. Press **⌥Space** anywhere, including over full-screen
apps, type a prompt, and the bar expands in place while a T3 Code agent works on it.
Continue the thread in the full app with **⌘O**.

It's a separate macOS app: it doesn't patch T3 Code. It talks to your running T3 Code
server through the official `t3 thread` CLI (`start`, `send`, `show`), so threads it
creates are ordinary T3 Code threads that show up in the sidebar.

## Install

Requires macOS 14+, Xcode command line tools, and T3 Code (which installs `~/.t3/bin/t3`).

```sh
./scripts/build-app.sh --install   # builds, copies to ~/Applications, launches
```

A menu bar icon appears. Turn on **Launch at Login** from its menu.

For development, run `swift run`.

## Use

| Key | Action |
| --- | --- |
| ⌥Space | Show / hide the bar (configurable) |
| Return | Send (⌥Return for a new line) |
| ⌘N | New chat |
| ⌘O | Open the thread in T3 Code |
| Esc / click away | Hide (the conversation is kept until ⌘N) |
| Drag the bar | Move it (grab its edge, header, or the gap in the bottom row) |

The bar opens with its input under the mouse pointer and nudges itself to stay on screen,
including when it grows into a chat near the bottom edge.

Before sending, the floating chips choose where a new thread runs: the project (above the
bar), and for git projects the branch and **Current checkout** vs **New worktree** (below it,
where the branch becomes the worktree's base). The model pill opens a picker with your T3 Code
model catalog, favorites, and reasoning effort, read from `~/.t3/userdata`.

In the model picker, type to search every provider, **↑ / ↓** to move, **Tab** to switch
provider, **Return** to choose and **Esc** to close it.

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

- `projects[].path`: a folder inside a T3 Code project, or a project id. The first one is the default.
- `provider` / `model`: optional. Set both or neither; otherwise the project's default model is used.
- `hotkey`: modifiers `cmd`, `option`, `ctrl`, `shift` plus a key (`space`, letters, digits, `f1`…).
  If the shortcut does nothing, another app already owns it and macOS doesn't report the clash.
  Raycast takes ⌥Space by default, for example. Pick another, such as `ctrl+space`.

## How it works

- `GlobalHotKey.swift`: Carbon `RegisterEventHotKey`, so no Accessibility permission is needed.
- `QuickChatPanel.swift`: a borderless non-activating `NSPanel` at floating level that can join
  all Spaces and full-screen apps. It takes key focus without bringing other windows forward.
  The window is a fixed transparent canvas, so the bar's show, hide and grow animations are
  SwiftUI springs (`Motion` in `ChatStore.swift`) and the window never resizes.
- `QuickChatView.swift`: the bar, chips, transcript and model picker.
- `Catalog.swift` / `ProviderLogo.swift`: the model catalog read from `~/.t3/userdata`, and
  the provider logos.
- `T3Client.swift`: runs the `t3` CLI with prompts on stdin and parses its JSON output.
- `ChatStore.swift`: starts or continues a thread, then polls `t3 thread show` every 0.8s
  until the run settles. Replies arrive a message at a time, not token by token.
