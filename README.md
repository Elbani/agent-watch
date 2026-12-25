# Agent Watch

See every Claude Code session in the Mac's Dynamic Island, and answer permission requests from there.

![Agent Watch in the Dynamic Island: two agents at work, a third gets permission to run a command, then all three have finished and stay listed until cleared](docs/demo.gif)

*Illustration with example projects.*

## Features

- **All your agents at a glance.** Each session shows the app it runs in, what it's doing and for how long.
- **Answer without switching windows.** See the exact command an agent wants to run, then **Deny** or **Allow Once**.
- **Click a session** to bring forward the app it runs in. In Terminal and iTerm, that's the right tab too.
- **Tells you what finished while you were away.** A finished agent stays in the island, with the time and the chat's title,
  until you click it or choose **Clear Finished**. One that was stopped by an error is red and says why.
- **Makes room for others.** When macOS needs the space around the camera, the island moves beside it.
- **Stays open if you like.** Turn on **Keep Island Open** for a card below the menu bar that's always there. On a monitor,
  with the lid closed, the island still opens on hover instead.
- **Private.** Nothing about your sessions leaves your Mac. Once a day the app asks GitHub whether there's a new version,
  and tells you with a notification. Turn that off with **Check for Updates** in the ⋯ menu.

## Install

You need macOS 27.3 and [Claude Code](https://code.claude.com).

1. Download the `.dmg` from the [latest release](https://github.com/Elbani/agent-watch/releases/latest).
2. Open it and drag Agent Watch to **Applications**.
3. Open Agent Watch from Applications and click **Connect Claude Code**.
4. Start a new Claude Code session.

Connecting adds hooks to `~/.claude/settings.json` and saves a backup beside it. If you set `CLAUDE_CONFIG_DIR`, first
choose that folder with **Claude Settings Folder…** in the ⋯ menu.
The app is signed and notarized by Apple.

### Build it yourself

With Xcode 27.3 installed:

```sh
git clone https://github.com/Elbani/agent-watch.git
cd agent-watch
./build.sh install
```

## Use

- **Hover over the island** to open it. Click a session to go to its app. On a monitor with the lid closed, and
  on Macs with a notch, macOS puts the island beside the menu bar icons, and it opens as a card below.
- **Click the menu bar icon** for every open session. It turns into a raised hand when an agent needs you.
- **Open at Login** and **Keep Island Open** are in the ⋯ menu there. Clicking the empty space in the card that
  **Keep Island Open** shows turns it off again.
- **After an update**, the window may ask you to update the connection, so that Claude Code reports new kinds of events too.

## How approvals work

- Claude Code still shows its own prompt in the terminal. The first answer counts.
- **Allow Once** appears in the island only for a command or file read that fits there in full. Long or multi-line
  commands, file edits, MCP tools, unsandboxed commands and anything with hidden characters say **Review…**, which
  opens the window with the full details.
- Clicks are ignored for a second after a different request appears, so a double click can't approve the next one.
- Requests from scripts that run `claude -p` are left alone, because holding them up would stall the script.
- If Agent Watch is closed, crashes or gets no answer, nothing is approved and the terminal prompt carries on.
- Hooks talk to the app over a socket in a folder only your account can open.

## Good to know

- **Claude Code on this Mac only.** Other agents, and sessions in the cloud or on other computers, don't show up.
- **Finding the tab:** other terminals don't let Agent Watch switch tabs. Most name them after the chat, though, and that's the
  title a finished session shows. In tmux, a click only opens Agent Watch's window.
- **Finished, but not done:** if Claude waits for its own agents, it still counts as working. If it leaves a command
  running, such as a development server, it counts as finished and the island mentions the task.
- **Macs without a Dynamic Island** should show the Live Activity in the menu bar, and open it on hover. That has only been
  tested on a monitor, not on a Mac with a notch.
- **Menu bar hiders:** while one such as [Menu Drawer](https://github.com/Elbani/menu-drawer) is hiding icons, macOS
  doesn't draw any Live Activity. Agent Watch notices and draws its own island in the same place until the real one is
  back. It fades out when you use the menu bar. In apps with many menus, such as IntelliJ IDEA and Xcode, it's only a
  colored ring around the camera, which you can choose for other apps in the ⋯ menu while the hider is on.
  Agent Watch has to run from `/Applications` for its menu bar icon to stay visible.
- **It could break.** Noticing that relies on an undocumented system class (see
  [`MenuBarRestriction.m`](App/MenuBarRestriction.m)). If a macOS update removes it, the rest keeps working. If one
  changes it so that the app crashes twice in a row while opening, the app leaves it out from then on.
- **Answering in the terminal:** Claude Code reports this only once the command finishes, so a slow command keeps
  showing as waiting until then. Clicking Allow or Deny at that point does nothing.
- **Questions and plans** can only be answered in the terminal. The island shows that one is waiting.

## Uninstall

1. In the ⋯ menu, choose **Disconnect Claude Code**. This removes the hooks.
2. Quit Agent Watch and move it from `/Applications` to the Trash.
3. Delete `~/Library/Application Support/AgentWatch`.

## Develop

- `./test.sh` tests everything but what's drawn on screen. `./build.sh install` and `release` run it first. GitHub has
  no Mac with macOS 27.3 to run it on yet.
- `./test.sh serve hold` prints events from a real session whose hooks point at `build/test/hook.sh`.
- `NOTARY_PROFILE=name ./build.sh release` makes a signed and notarized `.dmg`.

## License

[MIT](LICENSE). Agent Watch is an independent project, not affiliated with Anthropic or Apple.
