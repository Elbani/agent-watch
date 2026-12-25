# Agent Watch

See every Claude Code session in the Mac's Dynamic Island, and answer permission requests from there.

![Agent Watch in the Dynamic Island: two agents at work, a third gets permission to run a command, the island moves beside the microphone dot, then goes away when all are done](docs/demo.gif)

*Illustration with example projects.*

## Features

- **All your agents at a glance.** Each session shows the app it runs in, what it's doing and for how long.
- **Answer without switching windows.** See the exact command an agent wants to run, then **Deny** or **Allow Once**.
- **Click a session** to bring forward the app it runs in, such as your terminal or the Claude app.
- **Stays open if you like.** **Keep Island Open** is on by default. macOS moves menu bar icons aside to make room.
- **Out of the way when idle.** A finished agent leaves the island after 20 seconds, and the island goes away with the last one.
- **Makes room for the microphone dot.** While the mic or camera is on, the island moves beside it.
- **Stays out of your menus.** In apps with many menus, such as IntelliJ IDEA and Xcode, it shrinks to a colored ring
  around the camera. Choose this for any other app in the ⋯ menu. Elsewhere it fades out when you use the menu bar.
- **Private.** Nothing leaves your Mac.

## Install

You need macOS 27.3 and [Claude Code](https://code.claude.com).

1. Download the `.dmg` from the [latest release](https://github.com/Elbani/agent-watch/releases/latest).
2. Open it and drag Agent Watch to **Applications**.
3. Open Agent Watch from Applications and click **Connect Claude Code**.
4. Start a new Claude Code session.

Connecting adds hooks to `~/.claude/settings.json` and saves a backup beside it.
The app is signed and notarized by Apple.

### Build it yourself

With Xcode 27.3 installed:

```sh
git clone https://github.com/Elbani/agent-watch.git
cd agent-watch
./build.sh install
```

## Use

- **Hover over the island** to open it. Click a session to go to its app.
- **Click the menu bar icon** for every open session. It turns into a raised hand when an agent needs you.
- **Open at Login** and **Keep Island Open** are in the ⋯ menu there. Clicking the top row of the open card, or the empty space in a card
  that hangs below the island, turns **Keep Island Open** off.

## How approvals work

- Claude Code still shows its own prompt in the terminal. The first answer counts.
- **Allow Once** appears in the island only for a command or file read that fits there in full. Long or multi-line
  commands, file edits, MCP tools, unsandboxed commands and anything with hidden characters say **Review…**, which
  opens the window with the full details.
- Clicks are ignored for a second after a different request appears, so a double click can't approve the next one.
- If Agent Watch is closed, crashes or gets no answer, nothing is approved and the terminal prompt carries on.
- Hooks talk to the app over a socket in a folder only your account can open.

## Good to know

- **Macs without a Dynamic Island** should show the Live Activity in the menu bar. That hasn't been tested.
- **Menu bar hiders:** while one such as [Menu Drawer](https://github.com/Elbani/menu-drawer) is hiding icons, macOS
  doesn't draw any Live Activity. Agent Watch notices and draws its own island in the same place until the real one is
  back. It has to run from `/Applications` for its menu bar icon to stay visible.
- **It could break.** Noticing that relies on an undocumented system class (see
  [`MenuBarRestriction.m`](App/MenuBarRestriction.m)). If a macOS update removes it, the rest keeps working.
- **Answering in the terminal:** Claude Code reports this only once the command finishes, so a slow command keeps
  showing as waiting until then. Clicking Allow or Deny at that point does nothing.
- **Questions and plans** can only be answered in the terminal. The island shows that one is waiting.

## Uninstall

1. In the ⋯ menu, choose **Disconnect Claude Code**. This removes the hooks.
2. Quit Agent Watch and move it from `/Applications` to the Trash.
3. Delete `~/Library/Application Support/AgentWatch`.

## Develop

- `./test.sh` tests the server, hook script and installer.
- `./test.sh serve hold` prints events from a real session whose hooks point at `build/test/hook.sh`.
- `NOTARY_PROFILE=name ./build.sh release` makes a signed and notarized `.dmg`.

## License

[MIT](LICENSE). Agent Watch is an independent project, not affiliated with Anthropic or Apple.
