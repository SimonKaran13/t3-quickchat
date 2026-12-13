<p align="center">
  <img src="docs/header.svg" alt="T3 Quick Chat: a floating chat bar for T3 Code" width="100%">
</p>

<p align="center">
  Prompt quickly from anywhere on your PC, even over full-screen apps, and
  <a href="https://t3.codes">T3 Code</a> gets to work.
</p>

Inspired by the Codex app's old quick-chat prompt overlay that got removed.

It's a separate macOS app that doesn't patch T3 Code. Its threads are ordinary T3 Code
threads, and your projects, models, favorites, commands and skills all come live from T3 Code.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh
```

Needs macOS 14+ and [T3 Code](https://t3.codes) 0.1.13+, opened at least once. The installer
checks your setup, asks which shortcut to use, and starts the menu bar app. When a new
version is available, click the download icon beside the composer. Click the restart
icon and confirm when you're ready to install it.

Uninstall with `t3qc uninstall`.

## Use

| Key | Action |
| --- | --- |
| ⌥Space | Show / hide the bar |
| Return | Send (⇧Return for a new line) |
| ⌘N | New chat |
| ⌘O | Open the thread in T3 Code |
| ⌘V / drag / **+** | Attach files or images |
| `/` `$` `@` | Commands, skills, project files |
| Esc | Hide (the chat is kept until ⌘N) |

The chips around the bar pick the project, branch and worktree, and the model pill opens
T3 Code's model picker with your favorites and reasoning levels.

Shortcut taken by another app? Run `t3qc hotkey --ask` to pick a new one.

## More

The **[guide](docs/GUIDE.md)** covers the rest: attachments, the model picker, the `t3qc`
command, the config file, permissions, building from source and how it works.

## Licence

[MIT](LICENSE). Provider logos and names belong to their owners.
