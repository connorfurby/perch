# Perch

A Mac menu bar app that shows how much of your Claude, ChatGPT and Grok plans you have used,
what your coding agents are doing, and which ones are waiting for you. It handles several
accounts for each, and each account can have its own browser.

macOS 14 or newer. On macOS 26 it is drawn in Liquid Glass.

## Install

1. Download `Perch.zip` from the [latest release](https://github.com/connorfurby/perch/releases/latest), open it, and drag Perch into Applications.
2. Run this in Terminal. Perch isn't signed with a paid Apple account, so macOS blocks a downloaded copy until you do:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Perch.app
   ```

3. Open Perch and press Connect beside each tool.
4. Codex only: type `/hooks` in Codex and trust Perch.

With Xcode or its Command Line Tools you can build it instead: `bash build.sh install`.

**Mac widget:** right-click the desktop, choose Edit Widgets, search for Perch.

**iPhone widget:** install the free app Scriptable and open it once with iCloud Drive on. In
Perch's settings turn on "Send to my iPhone". Add a Scriptable widget to the Home or Lock
Screen, hold it, choose Edit Widget, and pick Perch. iOS usually redraws it every 5 to 15
minutes.

## Accounts and browsers

Every tool keeps its sign-in, settings and chats in one folder, and will use a different one
if told to. An account in Perch is one of those folders:

| Tool | Main folder | A second account | Setting |
| --- | --- | --- | --- |
| Claude Code | `~/.claude` | `~/.claude-2` | `CLAUDE_CONFIG_DIR` |
| Codex | `~/.codex` | `~/.codex-2` | `CODEX_HOME` |
| Grok Build | `~/.grok` | `~/.grok-2` | `GROK_HOME` |

- **Add one:** settings, Add account, name it, pick its browser, Sign In. A new account starts
  with its own empty settings.
- **Already have some?** Folders named like the ones above that hold a sign-in are found by
  themselves.
- **Use one:** press + in Perch. To start one yourself, put the setting first:
  `CLAUDE_CONFIG_DIR=~/.claude-2 claude`. A plain `claude` always uses the main account.
- **Browsers:** Chrome, Brave, Edge, Vivaldi and Chromium can be set to one profile. Safari,
  Firefox and others can only be chosen as a whole, because they don't let another app pick a
  profile. If one browser profile is signed in with an account's address, Perch picks it.
- **What the browser is for:** clicking an account's limits, signing in, and links opened from
  chats started or resumed in Perch. Codex may still sign in through the Mac's default
  browser; it prints the link so you can paste it into the right one.

## How it works

| Part | What it does |
| --- | --- |
| `Core/` | Shared logic: sessions, limits, accounts, hooks, and what the widget draws |
| `App/` | The app. `Model.swift` ties it together, `Panel.swift` is what you see, `Glass.swift` is the look |
| `Widget/` | The desktop widget. It only reads `~/.perch/status.json` |
| `Phone/Perch.js` | The Scriptable widget. The app copies it and `perch.json` to iCloud |
| `Tests/` | `main.swift` tests the logic, `smoke.sh` runs the built app, `pictures.sh` photographs it |

- **Chats.** Each tool can run a command when something happens (a hook). Perch's drops a note
  in `~/.perch/events`, which the app reads at once. It prints nothing, so it can't approve or
  change anything, and does nothing when Perch is closed.
- **Limits.** Perch asks each company with the sign-in its tool keeps on this Mac: every 5
  minutes while a chat is working, every 15 otherwise. It never saves a
  sign-in. When one runs out it asks the tool to renew it, with a command that uses none of
  your plan.
  These addresses aren't published APIs and can change; `Core/Limits.swift` and
  `App/Fetch.swift` are the places to fix.
- **Settings files.** The first change leaves a copy ending in `.before-perch`. Turning off
  Live chats takes the hooks out.

## What it can't see

- Chats on the ChatGPT, Claude and Grok websites and phone apps, and cloud tasks. None of them
  tells other apps what is running.
- When you approve something that isn't a command, the chat says "Needs approval" until that
  step finishes. Right-click it for "Already Handled".
