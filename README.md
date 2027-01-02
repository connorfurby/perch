# AgentsAbove

A Mac menu bar app that shows how much of your Claude, ChatGPT and Grok plans you have used,
what your coding agents are doing, and which ones are waiting for you. It handles several
accounts for each, and each account can have its own browser.

macOS 14 or newer. On macOS 26 it is drawn in Liquid Glass.

## Desktop Mission Control

Select the grid button in the menu bar panel to manage live sessions, inspect Git changes, review handoffs,
schedule tasks, race agents in worktrees and run multi-step workflows. The [desktop guide](MISSION.md)
covers local builds, setup, supported integrations and privacy controls.

## Install

**Upgrading from Perch?** Quit Perch and move the old app out of Applications before
installing AgentsAbove. Your settings, project history and agent connections use the
same storage. Existing `perch://` links still work. Use `agentsabove://mission` and
`agentsabove://launch` for new shortcuts.

1. Download `AgentsAbove.zip` from the [latest release](https://github.com/connorfurby/perch/releases/latest), open it, and drag AgentsAbove into Applications.
2. Run this in Terminal. AgentsAbove isn't signed with a paid Apple account, so macOS blocks a downloaded copy until you do:

   ```bash
   xattr -dr com.apple.quarantine /Applications/AgentsAbove.app
   ```

3. Open AgentsAbove and press Connect beside each tool.
4. Codex only: type `/hooks` in Codex and trust AgentsAbove.

With Xcode or its Command Line Tools you can build it instead: `bash build.sh install`.

**Mac widget:** right-click the desktop, choose Edit Widgets, search for AgentsAbove.

**iPhone widget:** install the free app Scriptable and open it once with iCloud Drive on. In
AgentsAbove's settings turn on "Send to my iPhone". Add a Scriptable widget to the Home or Lock
Screen, hold it, choose Edit Widget, and pick AgentsAbove. iOS usually redraws it every 5 to 15
minutes.

## What it does

- **Now.** Every chat on this Mac as it happens: what each agent is doing ("Editing
  index.html") and what waits for you.
- **Usage.** How much of each account's plan is used and when it resets. If you would run out
  before a limit resets, it says when.
- **Approve and Deny.** For Claude Code and Codex, a request shows everything the agent wants
  to run or change, with both buttons. You can still answer in the chat; the first answer wins.
  Codex hides its own prompt while AgentsAbove waits, so AgentsAbove steps aside when you are in that
  window. Short requests also have buttons in the notification. Plans, questions and very long
  requests are answered in the chat. Turn it off with "Approve from AgentsAbove" in settings.
- **Cloud chats.** Claude Code chats that run on claude.ai/code or were started on your phone
  show with a small cloud. Clicking one opens it in that account's browser. Answer those there.
- **Projects.** Chats grouped by project across all your accounts and tools. Copies and
  worktrees of one repository count as one project. Join puts any two together by hand. It
  warns you when two agents work in the same folder.
- **Today.** How long your agents worked, hour by hour, by tool and by project. Two agents
  working for an hour make two hours.
- **New chat (+).** Say what needs doing and pick a project. AgentsAbove uses the account with the
  most left unless you choose one.
- **Continue With.** Right-click a chat to carry on in another account or tool. AgentsAbove drafts an
  editable handoff for the same folder. Sending it shares the draft and any project instructions
  with the destination provider. A chat that hit its limit gets a button.
- **Floating card.** Shows working agents on top of everything. Drag it anywhere, right-click
  to turn it off.
- **Also:** Control + Option + P opens AgentsAbove, notifications when a limit is nearly used or an
  account is ready again, and Keep the Mac awake while agents work.

## Accounts and browsers

Every tool keeps its sign-in, settings and chats in one folder, and will use a different one
if told to. An account in AgentsAbove is one of those folders:

| Tool | Main folder | A second account | Setting |
| --- | --- | --- | --- |
| Claude Code | `~/.claude` | `~/.claude-2` | `CLAUDE_CONFIG_DIR` |
| Codex | `~/.codex` | `~/.codex-2` | `CODEX_HOME` |
| Grok Build | `~/.grok` | `~/.grok-2` | `GROK_HOME` |

- **Add one:** settings, Add account, name it, pick its browser, Sign In. A new account starts
  with its own empty settings.
- **Already have some?** Folders named like the ones above that hold a sign-in are found by
  themselves.
- **Use one:** press + in AgentsAbove. To start one yourself, put the setting first:
  `CLAUDE_CONFIG_DIR=~/.claude-2 claude`. A plain `claude` always uses the main account.
- **Browsers:** Chrome, Brave, Edge, Vivaldi and Chromium can be set to one profile. Safari,
  Firefox and others can only be chosen as a whole, because they don't let another app pick a
  profile. If one browser profile is signed in with an account's address, AgentsAbove picks it.
- **What the browser is for:** clicking an account's limits, signing in, and links opened from
  chats started or resumed in AgentsAbove. Codex may still sign in through the Mac's default
  browser; it prints the link so you can paste it into the right one.

## How it works

| Part | What it does |
| --- | --- |
| `Core/` | Shared logic: sessions, limits, accounts, hooks, and what the widget draws |
| `App/` | The app. `Model.swift` ties it together, `Panel.swift` is what you see, `Glass.swift` is the look |
| `Widget/` | The desktop widget. It only reads `~/.perch/status.json` |
| `Phone/AgentsAbove.js` | The Scriptable widget. The app copies it and `perch.json` to iCloud |
| `Tests/` | `main.swift` tests the logic, `smoke.sh` runs the built app, `pictures.sh` photographs it |

- **Chats.** Each tool can run a command when something happens (a hook). AgentsAbove's drops a note
  in `~/.perch/events`, which the app reads at once. Only a request for approval waits for a
  reply, in `~/.perch/answers`: it says "allow" or "deny" when you press the button and nothing
  otherwise, and then the agent asks you itself. It does nothing when AgentsAbove is closed.
  AgentsAbove also reads the chat files each
  tool writes (`Core/Live.swift` and `App/Watch.swift`), so chats show up without hooks. Hooks
  are still what makes approvals and questions reliable.
- **Cloud chats** come from `https://api.anthropic.com/v1/code/sessions`, the list
  `claude --teleport` shows, with each account's own sign-in. AgentsAbove only reads it, about once a
  minute. `Core/Cloud.swift` reads the answer. It isn't a published API, so if it changes,
  "Copy Report" in settings shows the new field names.
- **Projects and time** are kept in `~/.perch/book.json`, only on this Mac: 30 days of projects
  and 60 days of hours. `Core/Projects.swift` works out which project a folder is in by reading
  its `.git` folder, so macOS may ask to let AgentsAbove into Documents or the Desktop.
- **Limits.** AgentsAbove asks each company with the sign-in its tool keeps on this Mac: every 5
  minutes while a chat is working, every 15 otherwise. It never saves a
  sign-in. When one runs out it asks the tool to renew it, with a command that uses none of
  your plan.
  These addresses aren't published APIs and can change; `Core/Limits.swift` and
  `App/Fetch.swift` are the places to fix.
- **Settings files.** The first change leaves a copy ending in `.before-perch`. Turning off
  Live chats takes the hooks out.

## What it can't see

- Ordinary chats on the ChatGPT, Claude and Grok websites and phone apps, and ChatGPT's cloud
  tasks. Only Claude Code's cloud chats can be listed.
- Grok Build has no way for another app to approve something, so it gets no buttons. If a chat
  says "Needs approval" after you answered it, right-click it for "Already Handled".
