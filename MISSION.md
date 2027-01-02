# AgentsAbove Mission Control

On a Mac with Xcode or Command Line Tools, run the following from the project folder.

~~~sh
bash build.sh test
bash build.sh
open build/AgentsAbove.app
~~~

Quit a previously installed copy first. AgentsAbove only runs one instance. The menu bar panel opens with Control–Option–P. Select the grid icon to open Mission Control. All tools open directly under the menu bar. Select More for worktrees, workflows, rules, integrations and appearance. Press Command–K to find a page, project, chat or account. Command–N opens Launch. Use the AgentsAbove back button to return to live chats.

## A first run

1. Choose a local repository from the folder menu. In **Project rules**, choose allowed accounts, optional instructions and a preferred account for each kind of work. Quick fixes can use capacity about to reset.
2. Under **Launch**, type a task, choose a route and review the account. Pick a new worktree to isolate edits or select an existing checkout. New worktrees start at the current commit. Uncommitted files, dependencies and ignored configuration stay behind.
3. Open **Overview** to see live work, questions and the last 12 hours of responses. **Diff** shows staged and unstaged changes across the checkout, including edits made before AgentsAbove started watching. Select a file for its patch. Untracked files are listed separately and excluded from the combined patch. The first observed commit is kept in memory. AgentsAbove records the starting commit of its own worktrees on disk.
4. Select **Relay** to edit the handoff, optionally add a tracked diff, choose a destination and send with Command–Return. The destination gets the draft and project instructions. Review for private data. Excerpts, test lines and error detection are heuristic. The receiving agent should verify them.
5. Under **Appearance**, enable Agent Island and choose a screen. Hover to expand, or click a session to open it. Rings around avatars show remaining plan capacity. Streamer mode hides details in AgentsAbove windows and new notifications. Hide widgets, other apps and previous notifications separately.

## Parallel work and workflows

**Worktrees & races** starts two or three accounts on one prompt, each in its own branch. Every participant uses its own allowance. Compare file and line counts, elapsed time and optional test results. The comparison uses Git snapshots at refresh time. A test command runs in each visible checkout. Only run commands and code you trust. The optional review draft numbers tracked patches in the order displayed. Check the text for identifying information before sending it.

Choosing a winner only marks a selection. Commit the desired changes in its checkout, then select Merge. AgentsAbove only fast-forwards a clean checkout still at the original commit. Archive hides a checkout while leaving its files and branch in place. Restore it from Archived worktrees. Git worktrees isolate files but share Git metadata and are not a security sandbox.

**Workflows** saves reusable plan, implementation, test and review recipes. Claude Code and Codex need to be installed, signed in and on the login shell path. Claude uses plan mode for planning and review. Codex uses read-only mode for those steps and workspace write for implementation. Each selected provider may receive the task, project instructions and prior output. A failed test triggers one repair attempt and retest. A second failure stops the workflow. Review the resulting diff yourself. Tests run locally with your shell permissions. Closing the window does not stop a running workflow.

**Queue** stores a task locally until its scheduled time, the account has available capacity and the account and folder appear idle. AgentsAbove must be running. The queue hands a task to Terminal and cannot verify whether the CLI subsequently signs in or accepts it.

**Automatic relay** is off by default. Selecting two distinct accounts in Project rules enables it for that workspace. A transition from working to a usage-limit error can send excerpts, test output and project instructions to the destination if it has recent available capacity. The automatic path excludes Git patches. Account restrictions apply to launches through AgentsAbove. They cannot constrain a tool you launch independently.

## Integrations and data

- GitHub Issues and Actions use the local authenticated GitHub CLI. Linear reads assigned issues using a personal API key supplied for a single request. Drafting a task lets you inspect the ticket before launch.
- Gemini CLI, Cursor, OpenCode, Copilot CLI and Ollama are external launchers. Install their command-line tools first. Only Claude Code, Codex and Grok Build have built-in session readers.
- Add the scripts in [Integrations/Raycast](Integrations/Raycast) as a Raycast Script Commands directory. After installing AgentsAbove, use Finder → Services → New AgentsAbove Task on a folder. Both entry points open the UI without submitting a task.
- Insights samples limits after successful refreshes. Project estimates divide positive changes between active projects for that account. They can include unrelated activity, and idle intervals are omitted. Weekly recaps share totals only when you invoke Share.
- AgentsAbove stores project instructions, templates, queue contents, preferences, worktree records, workflow recipes and up to 60 days of usage samples in the local file `~/.perch/mission.json`. Do not put credentials into prompts or recipes. The file is private to your user account and is not encrypted by AgentsAbove.

## Live Codex troubleshooting

Open a local Codex desktop or CLI thread and submit a prompt. AgentsAbove follows JSONL files under each discovered Codex home's sessions directory. It uses file events, periodic rescans and a read-only check of Codex’s local thread index and turn status databases when available. Settings → Copy Report includes the status of these sources. A fresh active log can show work without a matching process name or trusted hook. An abandoned log can appear busy for up to 15 minutes. Large single records beyond the bounded reader may delay updates. Connect and trust AgentsAbove in Codex with /hooks for reliable approvals. Ordinary ChatGPT web conversations and remote Codex cloud tasks do not expose these local files.

## Distribution

The default build is locally signed. For a Developer ID release, configure an Apple signing identity and a notarytool Keychain profile on the Mac, then run the following.

~~~sh
SIGN="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE="agentsabove" bash build.sh
~~~

This opts into hardened runtime signing, submission to Apple, stapling and verification. No credentials are stored in the repository. Pull requests run the Mac test and build workflow without updating the public release.
