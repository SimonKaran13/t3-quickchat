<p align="center">
  <img src="docs/header.svg" alt="T3 Quick Chat: a floating chat bar for T3 Code" width="100%">
</p>

<p align="center">
  Press <b>⌥Space</b> anywhere, even over full-screen apps, type a prompt, and a
  <a href="https://t3.codes">T3 Code</a> agent gets to work. <b>⌘O</b> continues the thread in the full app.
</p>

It's a separate macOS app that doesn't patch T3 Code. Its threads are ordinary T3 Code
threads, and your projects, models, favorites, commands and skills all come live from T3 Code.

> An unofficial community project, not made or endorsed by the T3 Code team.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh
```

Needs macOS 14+ and [T3 Code](https://t3.codes) 0.1.13+, opened at least once. The installer
checks that, asks which shortcut to use on a first install, and starts the app from the menu bar. Updates install
themselves while the bar is idle.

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
