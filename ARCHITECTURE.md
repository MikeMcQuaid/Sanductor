# Sanductor Architecture

How Sanductor works under the hood. [README.md](README.md) owns what it
does and why; this document owns the design: what exists, the rules that
keep it working and what is planned. It is written for whoever changes
the code next, human or agent, so each rule says what breaks without it.
Platform quirks (macOS beta, SwiftUI, SwiftFormat, the sandbox toolchain)
live in [AGENTS.md](AGENTS.md); this document does not repeat them.

## Overview

Sanductor is a native SwiftUI macOS workspace (macOS 26 or later,
Swift 6.4, AGPL-3.0) for running, steering and reviewing AI coding agents
in parallel git worktrees. It is built around Mike McQuaid's Homebrew
maintainer workflow: agents run as untrusted code under sandvault,
isolated from the host user's home, credentials and environment, while
the host app handles GitHub access and delivery. Its user supervises
rather than types, so the window is arranged around the agent loop.

Agents and builds run directly on macOS, without containers or virtual
machines. The host app coordinates independent local reviews, GitHub
bot feedback and all CI results with local fixes; commit signing,
restacking and pushes remain explicit user actions. App Intents and the
iPhone's direct SSH connection expose the local workflow without a
Sanductor account, subscription or hosted relay; the Mac's alerts reach
the iPhone through the user's own iCloud. Unpublished advisory
sessions use neutral branch names and ask agents to keep advisory
details out of public commit messages and pull requests.

The architectural thesis, referenced throughout: **Sanductor holds no
session-critical state**. Agents run as the sandvault sandbox user inside
a [herdr](https://herdr.dev) server that Sanductor introduces. The app
derives its entire view of the world from herdr, git, agent transcripts
and GitHub, and persists only its own metadata. Killing, crashing or
updating the app loses nothing.

## System context

```mermaid
flowchart LR
    ios["Sanductor iPhone companion"]
    subgraph mac["Mac"]
        subgraph host["Host user"]
            app["Sanductor.app<br/>gh credentials stay here"]
        end
        subgraph sandbox["Sandbox user (sandvault-&lt;user&gt;)"]
            herdr["herdr server"]
            agents["Agent sessions:<br/>Claude Code, Codex CLI"]
        end
        shared[("Shared workspace<br/>/Users/Shared/sv-&lt;user&gt;")]
    end
    github["GitHub"]

    app -->|"sudo, env -i, sandbox-exec, zsh:<br/>the only privilege crossing"| herdr
    herdr --- agents
    app -.->|"read-only observation:<br/>FSEvents, transcripts"| sandbox
    app <--> shared
    agents <--> shared
    app -->|"gh CLI"| github
    agents -.->|"no credentials"| github
    ios -->|"SSH as sandbox user,<br/>herdr snapshots and terminal control"| herdr
```

Boundary facts the design relies on:

- Every agent runs as the dedicated, non-admin `sandvault-<user>`
  account, under `sandbox-exec` with an environment rebuilt by `env -i`.
  macOS enforces this boundary even in YOLO mode, independently of the
  agent's own approval and sandbox settings.
- The sandbox may write only to the shared workspace, its own home,
  `/tmp`, `/var/folders` and `/dev`. The host user's home and keychains
  are unreadable from inside.
- The shared workspace is writable by both users through inheriting
  ACLs; it is the data plane for code, prompts and events.
- Sanductor passes a repository PAT only to an opted-in agent. Other
  sessions start without GitHub credentials. Agent settings deny
  `git push`, and the host handles pushes.
- Users can explicitly share individual named secrets in prompts. Other
  host credentials stay outside the sandbox. Agent sign-in happens in
  the sandbox user's own account.

All agents share that sandbox account and workspace, including any files
or agent credentials deliberately placed there.

## Guiding principles

1. **P1: Derive, don't own.** herdr, git, transcripts and GitHub are the
   sources of truth. The app reconciles from them on every launch.
2. **P2: Unprivileged glue.** The only privilege crossing is the sudoers
   path sandvault already configured. Sanductor never widens it.
3. **P3: Compiler-enforced boundaries.** Clean architecture mapped onto
   SPM targets; an illegal dependency is a build failure.
4. **P4: Approachable strict concurrency.** MainActor by default in UI
   targets, nonisolated core, `@concurrent` for heavy leaf work,
   structured tasks everywhere.
5. **P5: Agents are pluggable.** One `AgentRunner` seam; agent-specific
   logic lives only in adapters.
6. **P6: One client per external system.** git speaks through
   `GitClient`, GitHub through `gh` in `GitHubClient` and herdr through
   `HerdrClient` locally or `RemoteHerdr` over SSH; both use the shared
   herdr wire types.
7. **P7: Agent output is hostile input.** Every host-side touch of
   guest-writable data is hardened accordingly.
8. **P8: Reduce repeat clicks.** Simple operations people repeat should
   offer an explicit, reversible way to repeat them automatically.

## Process model

Two independent lifecycles: the app process is ephemeral and holds
nothing it cannot rebuild (P1); sessions are herdr workspaces owned by
the sandbox user's herdr server, surviving app restarts, updates and
host logout but not reboot. Reboot recovery is worktree plus transcript
plus resume.

### First-launch setup

Setup explains that agents use the sandbox account and shared workspace,
while the Shell pane uses the host account for dependency installation.
Agent sessions survive quitting through herdr; local shells do not.
Setup unlocks sandvault's dedicated keychain with its empty password
before checking agent sign-in, even if the old login keychain is gone.
If either keychain needs repair, setup skips the sign-in checks and
names the affected file in the sandbox account.

After initial setup succeeds, the saved completion marker opens the
dashboard, schedules and terminals immediately on later launches. Local
prerequisites are rechecked once in the background, with independent
checks running concurrently. A failure replaces the workspace with setup
guidance and blocks further actions until repaired.
AppKit’s launch notification starts preparation independently of the
suppressed workspace scene, so no restored window is needed.
On a first-ever launch, checks run before the workspace opens:
success opens the workspace and only a failure opens setup.
Checks taking more than half a second show generic opening progress
while they finish, never the checks screen.
Completed setups use their saved pass immediately, without waiting for
subprocesses or network access before opening the workspace.
New users see three native popovers anchored to the repository, agent and
tools panes, naming the host and sandbox accounts and explaining their
roles and the host/sandbox trust boundary.
Usernames and paths use monospaced interface text within ordinary prose.
Each step has one button: Next on the first two, Get started on the last.
Escape or clicking outside dismisses the tour.
A pending marker is saved only when first-time setup succeeds, so existing
users skip the tour and an interrupted tour resumes on relaunch. Dismissing
or finishing it clears the marker. `script/tutorial [app-path]` sets only
that marker for a stopped app and launches it; checks still run first.
Completed setups show no startup progress. After a failure, manual
rechecks show a spinner only after half a second. Agent availability
updates in the mounted dashboard when the background check completes.
Missing tools, sandbox access, Git identity, workspace permissions or an
authenticated agent fill the window with a five-step wizard: tools, Git
identity, GitHub, sandvault and agent sign-in. Only the first unfinished
step appears, with copy buttons for each command group, Exit and Recheck
to advance after repair. Homebrew is required; setup links to brew.sh
for its installation and provides Homebrew commands for the other tools.
Setup links always open in the default system browser; embedded browser
routing starts only when the completed setup gives way to the dashboard.
Standalone jq and optional phone or development tools are not required.
The app creates its own directories and installs its hooks in an existing
workspace, without creating accounts, changing sudoers or signing anyone
in.

GitHub authentication and API access are verified until setup first
succeeds, recorded in UserDefaults; later launches need no network for
setup. GitHub's login command selects HTTPS; accepting its default Git
authentication choice configures credentials without a separate command.
Setup selects Git as the workspace does before checking GitHub or the
sandbox. It probes hook support independently of the user's configuration
so a broken config file gets its own repair step. If no installed Git
can suppress hooks, the tools step offers `brew install git` and Recheck
retries selection. Only a successful selection is cached.
Git identity and signing checks include files referenced by the global
Git configuration. Only first-time setup probes the signer, when its
availability can change a default.
The first GitHub API request verifies authentication and connectivity
together rather than running redundant sign-in probes. Only first-time
setup without a saved signing preference can disable the signed-commit
requirement when no signer is available. Later launches preserve saved
choices and otherwise keep signing required. Setup never changes global Git configuration, blocks on signing or
attempts a signature. Agent quarantine is cleared through the existing launch
repair before sign-in probes, which run from the sandbox home with its
user's temporary directory and surface diagnostics on failure.
Checks never start herdr or an interactive
agent. Menu actions, Settings and App Intents cannot bypass the gate.
With no restored selection, the first repository reading opens the
repository finder when empty or the new-session form with an editable
repository picker.

### Launching into the sandbox

sandvault's sudoers rules let the host user run exactly `/bin/zsh`,
`/usr/bin/env` and `/usr/bin/true` as the sandbox user without a
password, so every sandbox interaction uses one launch shape, assembled
in exactly one place (`SandvaultLauncher`):

```bash
sudo --non-interactive --login --set-home --user="sandvault-${USER}" \
  /usr/bin/env -i \
  HOME="/Users/sandvault-${USER}" USER="sandvault-${USER}" SHELL=/bin/zsh \
  TERM=xterm-256color COLORTERM=truecolor \
  INITIAL_DIR="${WORKTREE}" SHARED_WORKSPACE="/Users/Shared/sv-${USER}" \
  SV_SESSION_ID="$(uuidgen)" SANDUCTOR_SESSION="${SESSION_NAME}" \
  LANG=en_US.UTF-8 \
  PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory \
  GIT_CONFIG_VALUE_0="/Users/Shared/sv-${USER}/*" \
  /usr/bin/sandbox-exec -f "/var/sandvault/sandbox-sandvault-${USER}.sb" \
  /bin/zsh -c "${PAYLOAD}"
```

This is byte-compatible with sandvault's own session launch; Sanductor
substitutes the payload and refuses interactive password prompts.
Payload variables use `${name}` so sudo's login shell leaves their
expansion to the sandbox shell; bare `$name` expands before the payload
runs.
Payloads separate commands with `;` rather than line breaks, which that
shell removes as escaped newlines.
`env -i` gives a clean environment, `GIT_CONFIG_*` injects `safe.directory`
(shared repositories are owned by the other user) and `sandbox-exec`
confines everything downstream, including the herdr server. Claude
launches select an existing native
install through sandvault's `SV_NATIVE_INSTALL` flag; setup probes the
same binaries directly, without invoking installing wrappers. Each
probe checks the first installed binary in sandvault's selection order;
a failed sign-in must not fall through to a different installation.
Before starting herdr, Sanductor loads sandvault's shell profile, which
adds native and staged agent paths and its launch wrappers.
Every launch passes through one function that refuses a path outside the
shared workspace: the sandbox user can often read a host directory and
must never be given a reason to write to one.

### herdr

herdr is a client-server terminal workspace manager: a background server
owns real terminal panes grouped into workspaces, detects the coding
agent running in each pane and exposes everything over a schema'd,
newline-delimited JSON socket API (`herdr api schema`) the `herdr` CLI
wraps. It is pre-1.0 and admitted as an explicit exception to the
dependency rule below: a runtime tool behind one adapter, never linked,
whose agent-state model replaces machinery the app would otherwise
build.

- There is no daemon or launchd unit. The server starts lazily inside
  the sandbox on first use, through zsh's `&!` with output redirected
  to `~/.config/herdr/sanductor-server.log`: this launch context has no
  controlling terminal, so `nohup` refuses to run ("can't detach from
  console"). A server that never answers has that log printed before
  the failure.
- `HERDR_SESSION` names the session, whose socket and state live under
  `~/.config/herdr/sessions/<name>/`, owner-only. The installed app
  uses `sanductor`; development builds and tests use `sanductor-dev`, and
  tests relocate herdr entirely with `XDG_CONFIG_HOME`, so no build or
  test can list or kill the installed app's sessions.
- Each conversation is one workspace whose single pane runs a login
  shell; the agent command is submitted to that shell (`pane run`)
  behind `export TMPDIR="$(mktemp -d)"`, because a server born through
  sudo resolves no usable temporary directory and Codex's execution host
  dies in its handshake without one. `SANDUCTOR_SESSION` and
  `INITIAL_DIR` are workspace environment. A finished agent leaves the
  shell at its prompt with the scrollback inspectable; whether an agent
  runs comes from herdr's detection confirmed by the pane's foreground
  process, never from exit codes. The confirming matters most across a
  reboot, which herdr's own records outlive: a workspace it still says
  holds an agent comes back as a pane sat at its login shell, and
  believing it left the app attaching to that shell instead of
  resuming. A claim this run has not confirmed is checked once against
  the pane's foreground; a pane this run launched is confirmed as it
  starts, so steady state pays nothing and a new agent is never caught
  in the instant before its process registers.
- Workspace labels follow `sanductor--<repo>--<branch-slug>--<agent>`
  (`SessionName`): slugs collapse `-` runs so `--` stays unambiguous,
  collisions append `-2`, `.` and `:` are replaced. Labels are a
  readable fallback for herdr's own UI over SSH; the metadata store is
  authoritative. Anything not matching the full shape is foreign and is
  shown only in the session manager, never in the sidebar: a row that
  cannot be entered and steered is noise.
- herdr's official agent integrations are not installed by the app: the
  Codex one flips Codex's hooks feature on, which broke command execution
  in fresh sessions. Hand-installed ones survive; the app neither adds
  nor removes them.
- The app keeps herdr's `[worktrees] directory` pointed at the layout
  below, written once per run only when the config has no such section,
  so `herdr worktree create` lands where the sidebar looks and a hand
  edit wins forever.
- herdr servers outlive the app, so a change to launch commands,
  workspace shapes or server behaviour needs the running session stopped
  (`herdr session stop <name>` as the sandbox user) to take effect.

- A pane listing that could not be read is not a listing of nothing
  (`LastPanes`). Taken as an empty one it emptied every session in the
  app at once: every row lost its agent, every pane read as exited and
  only relaunching brought them back, though herdr had lost nothing
  and the agents were still working. The last answer stands for two
  minutes of failures, after which an empty answer is believed, so a
  herdr that really has gone still shows as gone.

### Terminals

The centre pane's session row shows "running as" and the monospaced
sandbox username on the right beside Close, including when an agent
exits to its shell prompt. The session name truncates rather than
overlapping the account or controls as the pane narrows.
The identity comes from `SessionService`'s existing `SandvaultLauncher`,
without spawning a process or reading files during rendering.
Shell and host-directory tooltips name the local process's macOS user
through `NSUserName()`, matching the account their local PTYs inherit.
Tooltips keep AppKit's native plain-text presentation.

Agent panes attach to herdr as terminal controllers (`herdr terminal
session control <pane> --takeover`, newline-delimited JSON over pipes)
rather than drawing a remote screen over a PTY. herdr streams
`terminal.frame` records of base64 ANSI bytes, opening with a full
repaint, which the pane decodes (`HerdrTerminal` in Domain,
`HerdrTerminalChannel` in DataAccess) into a local SwiftTerm view.
Keystrokes go through a serial interactive writer queue, so a busy client
cannot block the main thread and command order is preserved. Pipe reads
split records once per chunk and batch adjacent frames without dropping
ANSI updates. Precise wheel deltas use the terminal's actual cell size,
retain momentum and reset fractional movement at a new gesture.
Only visible terminals under the pointer hit-test the window, so wheel
events over the Checks pane go straight to its list.
Each whole line is a separate `terminal.scroll` record, batched into one
write: herdr 0.9.5 ignores the `lines` count when forwarding wheel input to
mouse-aware agents or alternate-screen applications. Sending one record
per line preserves accelerated gestures and ordinary scrollback alike.
A Mac controller attaches with the measured columns and rows. An
unsized attach briefly switches the agent to 120 × 40, which can leave
a second copy of a redrawn reply in scrollback at a different width.
Hidden Mac agent panes retain their last viewport until they are shown.
Interactive Claude launches and resumes default `CLAUDE_CODE_NO_FLICKER`
to `1` in the shared agent environment. Claude scrolls its own
conversation on the alternate screen and receives the trackpad's
momentum through the same wheel reports. Its classic renderer can
append rows at each new width to herdr's history even while idle.
Keystrokes go back as `terminal.input`, resizes as `terminal.resize` and
the wheel as `terminal.scroll`. The channel reads its client through
the pipe's readability handler, never a blocking read: every mounted
pane keeps a client, most of them silent, and reads that wait on each
other left a fresh attach blank until some other pane's agent spoke.
Mac and phone terminals enable SwiftTerm's Metal renderer when attached
to a window, falling back to Core Graphics if Metal is unavailable.
On the Mac, its render loop prepares and draws frames off the main
thread. SwiftTerm owns frame scheduling and keeps per-row GPU buffers,
rebuilding only dirty rows.
Typing leaves the cursor's blink cadence running: SwiftTerm 1.99.1's
per-key blink reset takes the render lock, which can be held while Metal
waits for a drawable and stalls input across the window.
Screen changes mark fullscreen content for layout on AppKit's next
update, allowing repeated notifications to coalesce instead of forcing
nested SwiftUI layout during event handling.
Pointer hits on the Mac's Metal surface go to the terminal view, so
clicking gives the terminal keyboard focus rather than its drawing view.
Keystrokes go straight to the transport without a main-queue buffer;
herdr pastes already carry their complete bracketed payload in one send.
Rules that follow from that shape:

- **Visited agent panes stay mounted across sidebar selections.**
  Each keeps its terminal buffer, controller and full pane geometry,
  hiding its native view while inactive. Switching back needs no
  attach or resize round trip: a fresh controller first painted a
  half-height screen before the agent redrew at the window's size.
  Unvisited agents do not attach, and removing a session or worktree
  releases its pane. A real window resize still sizes hidden panes.
- **A resize reaches herdr once it settles.** The pane holds each new
  size briefly and sends only the last, so dragging the window or a
  divider makes the agent redraw once, not at every column crossed.
  Until then the pane shows herdr's frames at the old size. The attach
  still sends its size at once.
- **Frames carry the screen, never the modes.** Cursor moves, colours
  and synchronised updates arrive; the private modes an agent set
  (bracketed paste, kitty keyboard) never do. So the local terminal
  never learns bracketed paste is on, and a paste sent as keystrokes
  submits at every newline. A herdr-backed pane wraps a paste in the
  bracketed-paste markers itself (`HerdrTerminal.pasteBytes`, shared by
  Mac and phone) and removes embedded terminators and escape characters.
  Herdr 0.9.5 recognises that wrapper and sends the paste according to
  the pane's actual mode, including plain text when that mode is off.
  Local shell panes use SwiftTerm's native paste handling instead.
  A paste goes to herdr whole
  (`HerdrLargeInputIntegrationTests` pushes 180 KiB through one
  command); chunking it as separate commands only moved the loss. The
  remaining limit is herdr's: the PTY master accepts a write only while
  the slave's input queue is under `TTYHOG - 2` (1,022 bytes), and
  herdr 0.8.2 takes a short write as a whole one, so a reader that
  stalls while a large paste is in flight loses about a kibibyte from
  the middle (`HerdrSlowReaderIntegrationTests`, disabled until herdr
  waits or retries). Agents drain fast enough that this has not been
  seen in use; pacing the body inside one pair of markers would be the
  in-app mitigation if it is.
- **Option-arrows keep their modifiers in agent panes.** herdr's
  frames omit the keyboard modes too, so an empty local mode does
  not mean the agent wants shell key bindings. Agent panes send
  modified-arrow sequences explicitly, since SwiftTerm 1.99.1 applies
  shell bindings when the local keyboard mode is empty; only local
  shells use `TerminalKeys` for traditional word navigation.
- **Control-Return reaches the agent before AppKit.** Focused agent
  panes consume Control-Return and Control-keypad-Enter in their event
  monitor and send `ESC [ 13 ; 5 u`, preserving Claude's Send now binding
  instead of opening the macOS context menu. Local shells, other
  modifiers and unfocused panes keep their normal routing.
- **The numeric keypad types its numbers in shell panes.** zsh asks
  for application keypad mode at every prompt, and SwiftTerm answers
  it as a VT does, sending `ESC O u` for the 5, which a shell has
  nothing bound to. A Mac keyboard has no Num Lock to turn that mode
  off with, so a local shell pane sends the labelled character
  instead (`PaneTerminalView.routeKey`), clearing the selection as
  normal typing does. Enter, Clear, modified presses and any pane
  that turned the kitty keyboard protocol on keep SwiftTerm's encoding.
- **The local pane keeps no scrollback.** `changeScrollback(nil)`
  prevents SwiftTerm from saving the screen each repaint replaces.
  Wheel requests carry the pointer's terminal column and row.
  herdr forwards them to agents handling mouse input or pages its own
  history otherwise. Omitting the position sent every wheel event to
  the top-left cell, outside Codex's conversation. The scroll indicator
  is hidden. Lines the agent hard-wrapped in herdr's history keep
  their original breaks on resize.
- **Copy Last Reply takes the reply from the transcript.** The screen
  holds the agent's own rendering of its Markdown, which pastes as
  neither Markdown nor formatted text. The pane's menu and the session
  strip's read the newest reply from the live transcript instead (the
  last unbroken run of the agent's prose, since a reply's text blocks
  are separate entries, ended by a tool call as by a prompt, so what
  the agent said on its way to an answer stays out). Most copies need
  only the display window. When it omits the start of the reply, the
  full transcript supplies it. `MarkdownClipboard` offers HTML, RTF
  and the original Markdown. The rich formats keep table cells and
  name a monospaced font for code. Raw HTML outside recognised tables
  is escaped, including angle brackets in paths. RTF conversion blocks
  external resources. A newer copy keeps ownership of the clipboard.
- **`--takeover`** replaces a controller leaked by an earlier app run,
  which would otherwise own the pane's input forever. Full herdr
  clients over SSH attach independently and are never dropped.
  Closing the view releases the controller and never kills the session.
- **Terminals follow the system appearance**, including changes during
  an active session, on both Mac and iPhone. This is intentional after
  manual verification with the current herdr bridge. Older agent TUIs
  can cache startup colours and may need restarting after a switch.
  Only the shell pane on screen answers Cmd-K: hidden shells record
  the count without acting
  on it, so a clear cannot wipe the next shell or worktree shown.
- Copies from an agent pane reflow block by block for prose
  (`PasteableText`): paragraphs lose hard wraps, command-shaped runs
  keep every line. Clipboard cleanup replaces unwritten NUL cells with
  spaces, normalises line endings and removes C0/C1 controls (except
  tabs and line breaks), bidirectional formatting controls, zero-width
  spaces, byte-order marks and trailing row padding before reflow,
  even for single-line selections.
  Zero-width joiners and variation selectors remain intact for Unicode
  text and emoji. Rectangular selections use the same cleanup.
  Option-drag copies a rectangle on the character grid; the held block
  also supplies Cmd-C and the Copy menu, without prose reflow.
  Starting a native selection clears both the held block
  and its marquee, so scrolling cannot restore an older copy.
  Processing a herdr frame preserves the selection, including cursor-only
  updates: SwiftTerm preserves unchanged selected text during output
  processing. It still moves or clears the selection when the selected
  text scrolls.

The **host terminal** is a plain login shell on the pane's own PTY as
the host user: no sudo, no sandbox, full `gh` credentials, editor
variables pointing at the app's shim, no server. Shells die with the
app, a deliberate trade after server-backed shells kept wedging their
control clients. A worktree runs as many as the work needs, since a
dev server holds a shell for as long as it runs and the git commands
and API calls beside it need a prompt of their own. `ShellTabs`
(Domain) owns which are open where and which one each worktree is
showing. The plus in the Shell utility bubble, or Shift-Cmd-T, opens
another. Its following close button ends all shells in the selected
worktree. With one shell there is no extra row. With multiple shells,
a full-width bar below the utility tabs divides the width between
them, each tab closing its own shell, and scrolls when their labels
no longer fit. Rules the bar follows:

- **A shell keeps its number for life**, the lowest its worktree was
  not already using, so closing one never renumbers the tab under the
  pointer and a later shell fills the gap instead.
- **Closing the shown shell falls to the tab after it**, the one
  before only when it was the last, so closing along a strip never
  jumps back to its start.
- **Closing a tab explicitly terminates its local process** when
  SwiftUI dismantles the pane, even if the terminal view is still
  retained. It sends SIGHUP before releasing the PTY: interactive zsh
  ignores SwiftTerm's SIGTERM, and releasing the view alone only
  closes its I/O.
- **Only multiple shells reserve room for the tab bar.** Each
  worktree's terminals keep their own top inset, so switching to a
  worktree with a different shell count never resizes hidden shells.
  Adding the second shell or closing back to one resizes only that
  worktree's terminals.

Every running shell and browser page stays mounted whichever tab,
shell or worktree shows, even while the selection is empty.
`RetainedPane` collapses the utility pane without removing its views or
changing their width. Inactive native views are hidden, so they draw
nothing and a page's animation frames stop. The session manager lists
them with a Close, each agent session beside the CLI version it started
with, which after an upgrade is not the installed one until it restarts.

Remote access is SSH to the Mac as the sandbox user, landing on the same
herdr server; `script/attach` covers the host user and the sandbox. No
picker of ours: one `herdr` attach presents every workspace with herdr's
navigation. The login needs only `HERDR_SESSION`, exported by the sandbox
user's shell configuration (synced from the workspace's `user/`
template), since a login from outside inherits none of the sandbox's
environment. Remote Login is enabled for the hidden sandbox user with
`dseditgroup` on `com.apple.access_ssh`.

### Reconciliation

On every launch the app rebuilds state from `herdr api snapshot`
(tolerating "no server running"), `git worktree list` across tracked
repositories, transcript directory scans and finally its own metadata.

Deriving is not trusting one reading: a listing can fail, and
`git worktree list` reports a worktree as detached for the whole of a
rebase. The sidebar reads the branch Git records for the rebase, so a
refresh keeps the PR pane on that branch even when its directory has a
different name. A row the newest reading dropped is kept while its
directory exists; only removal from disk removes the row. The provisional
row a new session draws (a `.pending` path, never a directory) is the one
exception: it is kept until its repository gains a listed row, since
the creation names the branch itself and the two never share a name,
and keeping it any longer sat it beside its own worktree for the whole
of the agent's launch. A placeholder whose launch failed stays until
it is dismissed or retried. This is a display rule,
not a cache. It matters because a row holds its worktree's panes open,
and a pane holds a running shell. The same tolerance applies the other
way round: a mounted pane whose worktree vanished mid-read (a branch
renamed away, cleanup after a merge) reports nothing, since that is
the workspace changing rather than a failure, and the sidebar drops
the row on its own.
If the directory remains but its Git metadata is missing or unreadable,
Review shows that the repository is unavailable instead of repeating
git failures or claiming there are no changes. A failed review read
checks the repository before reporting; ordinary reads add no probe.
Restoring the metadata and refreshing brings the review back.

There is no windowless resident mode: the app quits with its last
window. Sessions keep running; the event spool is durable files, so a
quit app delays notifications rather than losing them. An `SMAppService`
login item is the documented later option.

## Package architecture

The root `Package.swift` defines every first-party library target.
The app shell in `App/` belongs to the native JSON project in
`Sanductor.xcodeproj/project.xcproj`, committed with its shared schemes.
Xcode synchronises `App/`, `iOSApp/` and `Tests/SanductorIntentTests/`
with their own targets, so adding, renaming or removing sources needs
no project edit. Shared assets and the executable `bin/` folder remain
explicit resources. `Info.plist` and signing entitlements stay out of
build phases; the version xcconfig lives outside the source folders.
Asset catalogues are opaque by file type; excluded ordinary directories
need explicit opaque-folder entries to prevent recursive discovery.
`SanductorAppSources` in the package carries the same sources so
`swift build` type-checks them in the
sandbox, where `xcodebuild` cannot run. The companion shell in `iOSApp/`
uses the same project and package, with `SanductoriOSAppSources` providing
the equivalent iOS type-check target. Analysis indexes both platforms
so Periphery sees callers behind `#if os(iOS)`.

```mermaid
flowchart TD
    App["SanductorApp<br/>(composition root)"]
    Dashboard["DashboardFeature"]
    Session["SessionFeature"]
    Review["ReviewFeature"]
    PR["PRFeature"]
    Terminal["TerminalUI"]
    Data["SanductorData<br/>(adapters)"]
    Domain["SanductorDomain<br/>(pure)"]
    Phone["Sanductor-iOS"]
    Mobile["MobileFeature"]
    Remote["SanductorRemote"]
    Interface["SanductorInterface"]
    Cloud["SanductorCloud"]

    App --> Dashboard & Session & Review & PR & Data
    Dashboard & Session & Review & PR --> Domain & Data & Terminal
    Dashboard & Mobile --> Cloud
    Phone --> Mobile
    Mobile --> Remote & Interface & Domain
    Remote & Interface --> Domain
    Terminal --> Domain & Data & Interface
    Data --> Domain
```

- **SanductorDomain**: entities (`Repository`, `Worktree`,
  `RepositoryGroup`, `AgentSession`, `AgentKind`, `PullRequestSummary`,
  `ReviewThread`, `BranchStack`, `TranscriptSession`, `DiffFile`) and
  pure logic (`DiffParser`, `PatchBuilder`, `SessionName`,
  `HerdrTerminal` frame decoding, `HerdrSnapshot`, the keyword tokenizer, `FuzzyMatcher`,
  `Wrapping`, `ShellTabs`). Foundation value types are allowed;
  process, file, network and database APIs are banned.
- **SanductorData**: the adapters, composed by `SessionService`:
  `GitClient`, `GitHubClient` (every question through the host's `gh`),
  `SandvaultLauncher`, `HerdrClient`, `HerdrTerminalChannel`,
  `TranscriptReader` and `CodexTranscriptIndex`, `EventSpool`,
  `MetadataStore` (one JSON file), `PullRequestStore`, `ProcessRunner`
  (Foundation `Process`), `WorkspaceWatcher` (FSEvents),
  `FoundationModelClient` (the on-device model behind one summarisation
  seam) and `AgentRunner` with `ClaudeCodeRunner` and `CodexRunner`.
  Commands without an explicit working directory run from `/` and
  `PWD` matches the chosen directory, avoiding inherited access to a
  protected launch directory.
- **Feature targets** (`DashboardFeature`, `SessionFeature`,
  `ReviewFeature`, `PRFeature`): SwiftUI views and `@Observable`
  MainActor models given the service by injection. `SessionFeature` owns
  the WKWebView browser, transcript log and session manager;
  `ReviewFeature` the diff and editor (SwiftUI text and an attributed
  `NSTextView`).
- **TerminalUI**: shared components, not a feature: the SwiftTerm
  AppKit wrapper, markdown rendering, tooltips and `LinkOpener`,
  `PaneIconButton` (matching icon slots for compact pane controls),
  `HighlightedResultsList` (the arrow-key result
  list every finder and searchable picker shows under its field),
  `SelectableTextView` (read-only document-style selection) and
  syntax highlighting (tree-sitter grammars, with
  the Domain's tokenizer as fallback for fragmentary text).
- **SanductorInterface**: shared typography, `BusyButton`, `Motion` and
  `LaunchProgress`; TerminalUI re-exports these for the Mac's features.
- **SanductorRemote**: SwiftNIO SSH command channels, device Keychain
  credentials, host verification and the remote herdr adapter.
- **SanductorCloud**: `PhoneNotifications`, the one CloudKit client,
  which the Mac sends alerts through and the phone subscribes with.
- **MobileFeature**: repository navigation, session creation and a UIKit
  SwiftTerm wrapper. It does not import the macOS data or feature targets.
- **SanductorApp**: builds adapters, injects the service, owns navigation,
  Settings and the App Intents. No logic.

Third-party imports are confined (P3): SwiftTerm, Textual, swift-markdown, SwiftSoup,
SwiftTreeSitter and grammars in TerminalUI; WebKit in SessionFeature;
FoundationModels in SanductorData and the SwiftNIO and SwiftNIO SSH
libraries in SanductorRemote. MobileFeature also uses SwiftTerm’s
UIKit renderer.

**One implementation per concern.** Terminals, editors, conversation
views, markdown rendering, git access, GitHub access and link opening
each have exactly one shared component or client. Every in-app link
takes `LinkOpener` (the window's `openURL`): web links to the Browser
tab, or the system browser with Cmd. Commit links in review comments
use the existing `sanductor-commit` scheme and open that commit read-only
in Review, scoped to the utility pane’s worktree. Abbreviated hashes
resolve locally without changing HEAD, and returning restores an edited
commit message and its baseline. A request counter allows repeated clicks
on the same commit. Other links without a web scheme and host are refused
with a message rather than handed to the system opener, whose failure is
an unhelpful "error -50". The Mac agent terminal opens a web link from
herdr’s OSC 8 frame in the Browser tab. Cmd-click uses the configured
external browser. Clicking an underlined label without a destination
looks up its Markdown link in the agent’s transcript. Only an
unambiguous destination opens. Local links in the terminal, Reader and
saved conversations open files inside the current worktree in the
Editor tab, at the linked line when supplied. Elsewhere in the shared
workspace, a plain click opens a private copy in Quick Look.
Cmd-click opens the original workspace file in its default Mac app.
The link request captures the modifier before any transcript or file
lookup. SwiftTerm receives a URL for the validated inode and checks
for runnable content before handing the document to Launch Services.
Images display in the editor without entering a text buffer. The editor
checks the worktree boundary again on read and save. All routes resolve
symlinks and accept regular files up to 64 MiB. Dragging selects text
and bare file paths remain selectable. SwiftTerm also detects plain-text
paths and `file://` URLs; by default those are left to selection, since
agents print them without a hyperlink and a guessed path can be wrong.
Settings → General can opt in: a detected path is resolved against the
worktree with every check above, then a plain click previews it in Quick
Look, even inside the worktree, and Cmd-click opens it in its default
app. The pane only notes the path while SwiftTerm handles the click;
an underlined label under it still asks the transcript first and falls
back to the path. A scheme-shaped prefix makes a detected link a URL
(`tel:123`, `mailto:a/b`), web or ignored, unless it is a file name
with an extension followed by a line and column (`main.swift:12`).
The iPhone opens web links in its browser.

### The AgentRunner seam

`AgentRunner` (P5) covers exactly: the launch and resume commands for a
prompt file, model, effort and extra arguments; where the agent's
transcripts live (per working directory for Claude Code; one flat date
tree for Codex, which `CodexTranscriptIndex` attributes by the directory
each rollout records, keyed by file name stem because subagent rollouts
share their parent's embedded id); the models and efforts it offers; its
version and model listing command; account quota requests and decoding.
Agent state (working, idle, done, blocked) comes from herdr, the same for
every agent, so no runner detects
anything. Foreign-session discovery is reconciliation in
`SanductorData`, outside the protocol.

All worktrees share a Codex transcript index for their sandbox. One
scan groups the rollouts by working directory, and concurrent callers
use its result. A resumed Codex rollout keeps its original directory
in the header. The same index resolves its recorded resume ID across
directories for Reader and the phone's sidebar. Each scan checks
modification times and only parses changed heads among the newest
2,000 files, stopping at the first prompt.
The one-second listing lifetime starts at completion.
The performance log records each scan as `codex-transcripts`.

Model names and per-model effort levels come from Claude Code's SDK
initialisation and Codex's app-server `model/list`, without sending a
prompt.
Sanductor checks each CLI version at launch and when that agent's
installation changes. Setup, discovery and version probes use the same
binary search order, including staged Codex installs. Staged and native
binaries report their version inside the sandbox. Session launches share
in-flight probes and retry failures. Quota reads use an already known
version and can proceed while a version probe is pending.
Model catalogues persist under the CLI version, schema and cache stamp.
Codex cache rewrites wait until the next installation check.
Failed checks retain the last good catalogue. A check that fails twice
for an installed agent reaches the Messages pane once. Later installation
checks retry quietly until it answers, even with the same installation.
Until an agent has a catalogue, its sessions and reviews start on the
CLI's own default model and effort, so a broken listing never stops an
agent starting. Models sort by capability family (Fable/Astra, Opus/Sol,
Sonnet/Terra, Haiku/Luna), then newest version first. Pickers and PR template disclosures share those names.
Pickers offer only discovered models and their reported effort levels;
models without effort controls omit that picker. Model changes reset invalid
efforts, and saved launches and reviews reject unsupported combinations.
The Mac publishes per-model choices for the phone and `sanductor new`;
both choose the model before its effort and validate before launching.

## Concurrency model

| Target | Default isolation | Notes |
|---|---|---|
| SanductorDomain | nonisolated | Sendable value types by construction |
| SanductorData | nonisolated | `@concurrent` on parsing and subprocess work |
| SanductorRemote | nonisolated | actors own the SSH connection and remote adapter |
| Features, TerminalUI, SanductorInterface | MainActor | `@Observable` MainActor view models |
| SanductorApp | MainActor | wiring only |

Under approachable concurrency `nonisolated async` runs on the caller's
actor, so quick awaited I/O stays plain; only CPU-bound or blocking leaf
work is `@concurrent`. Events flow as `AsyncStream`s consumed via
`.task`. Actors guard individual resources:
`HerdrTerminalChannel`, `StackCache` and `RepositoryFacts`. The phone adds
`SSHConnection` to serialise channel lifetime and `RemoteHerdr` to own the
connection for its destination. Another
needs a written justification here. `@unchecked Sendable` and
`nonisolated(unsafe)` are banned. Never loop awaiting a maybe-finished
task on an actor: keep one running and one queued follow-up. A reading
that asks for a reading (cleaning up after a merge does) gets the next
one rather than waiting: the one it is inside is waiting for it, and
each waited on the other until the app was restarted.

## Key data flows

### Start work

Open Repository accepts any GitHub user or organisation followed by
`/` and a repository name. Picking an owner fills in the prefix.
Alongside memberships, the finder asks GitHub for repositories the
user has starred, watches, recently contributed to or forked. It
includes each fork's upstream and checks recently pushed repositories
for write access. Each of these five lists holds up to 100 entries.
`gh` caches the query for an hour and the finder shows the last
successful suggestions while it refreshes. A protected fork parent
can make `gh` report an error alongside usable data. The finder reads
the GraphQL response directly and keeps the accessible repositories.
After the slash, `FuzzyMatcher` ranks familiar repositories ahead of
other matches from the owner's listing of up to 1,000 repositories.
Exact matches come first. An unlisted name has its own Open action.
When new results arrive, the keyboard highlight follows the chosen
name until the query changes or the name disappears.
Work hours filter typed names and suggestions alike.

The repository header’s New session from branch… context-menu action
opens the existing new-session form through
`DashboardModel.openNewSession(for:base:)`. It presets the selected
worktree’s branch when it belongs to that repository, otherwise using
the default branch. Placeholders and host directories supply no base.

Settings' Prompts pane manages one library of named, reusable text,
backed by the host metadata and the private settings file. Each prompt
can optionally run in a selected repository
on a daily, weekly or monthly schedule. Removing its schedule keeps
the prompt reusable; pausing keeps its repository and recurrence.
Existing saved prompts and scheduled jobs migrate into this library,
preserving their identities, next run and launch history.
Prompt titles show the repository owner's avatar when known and the
sidebar's folder fallback otherwise. Edit and Delete sit above a compact
schedule toggle and icon-only Start button on the right. Repository,
recurrence and last/next run share one line, with full details on
hover.
Repository names and pickers reuse the sidebar's owner avatars.
The session form's Saved prompts menu lists reusable text and the
selected repository's scheduled prompts alphabetically, including paused
schedules. Choosing one prepends its text and a blank line to the live
draft, preserving pasted text and unfinished edits,
then focuses the editor. It changes neither the selected source nor the
agent, model or effort, and never launches or advances a schedule.
Settings → Secrets manages named values in the host login Keychain.
GitHub personal access tokens have their own section. It lists repository
names and expiries from Keychain attributes. Older items use their stored
IDs until GitHub resolves their names. Replace opens an empty secure
field and verifies the new token before updating the existing item.
Delete removes the local credential. Revocation takes place on GitHub.
The Mac substitutes `$NAME` or `${NAME}` in user-entered prompt text
when delivering it to the agent, including saved and scheduled prompts
and review briefs. Unknown names stay literal. Values are inserted once.
GitHub content, diffs and agent output cannot trigger a Keychain lookup.
Branch naming, retry drafts and saved templates use the original text.
The sandbox user and the agent provider receive the expanded prompt
and their transcripts and backups can retain it.

1. Input: a prompt, an issue or pull request number, a repository or
   organisation discussion or a security advisory's GHSA id, plus
   repository, agent, model and effort. Every
   picker opens on something: the last
   pick where the chosen agent still offers it, and otherwise the first
   model that agent lists and the effort its own CLI would run at, so
   changing agent leaves a working choice rather than two empty pickers.
   Issues, pull requests, advisories and discussions share a source
   selector, loading and empty states and the same context editor.
   Missing GitHub remotes leave the usual empty picker, without a
   source-specific error banner or retry button.
   Their pickers open a search field over
   the repository's open ones (`ReferencedItemSearch` over any
   `ReferencedItem`): digits, with or without a `#`, match any part of
   a number, exact matches first; anything else matches a reference
   containing it (a GHSA id, case aside) and then ranks titles through
   `FuzzyMatcher`.
   Surrounding whitespace and line breaks are trimmed for pasted numbers.
   The issue, pull request and discussion pickers list only the newest
   `GitHubClient.pickerLimit` open ones, so a full list also asks
   GitHub once typing pauses, searching open titles and bodies.
   Issues and pull requests look up a number with no exact match
   directly, since GitHub's search does not match numbers. Results
   join below the local matches, without repeating them. A shorter
   list already holds every open one and asks nothing.
   A click or return picks one and closes, as everywhere else. In the
   new session form, issue and pull request rows offer checkboxes,
   Cmd-click or Cmd-Return to check several while the list stays open.
   A footer that never changes the popover's height counts them,
   clears them or checks every search result. A worktree's own form,
   which is one place, takes one. Several picks
   become one ordinary launch per pick, side by side, each with the
   same typed context, its own placeholder, progress and failure, and
   a retry of just that pick. Only the first takes the selection, so
   the sidebar does not jump from row to row as they appear. Nothing
   caps how many: the launches only queue where they would write the
   same repository's refs and config (step 3).
   Discussion picks list and search only open discussions, excluding
   closed results even when a search returns them.
   They automatically search the repository when discussions
   are enabled, otherwise its organisation, carrying their canonical URL
   into the prompt and retries. Their title and body
   are fetched on launch, with the user's context appended; they never
   add an issue-closing reference.
   A pull request row in the Pull requests tab offers Start Agent…,
   which opens this form on that pull request, and with Option held,
   Start Agent Without Prompt, which launches at once on its title and
   body with the agent, model and effort last chosen, as Shortcuts do.
   That launch never takes the selection: the list belongs to the
   selected row, and moving it lost the list the next pull request
   was to be started from.
   Advisories are the repository's own, read through REST
   (`repos/{owner}/{repo}/security-advisories`, one call per state,
   which is the only filter the endpoint takes) and only in the triage
   and draft states: a published one is public work an issue could
   carry and a closed one is over. They are listed only while the
   Advisory source is chosen and never cached in the metadata, since
   their titles describe unpublished vulnerabilities; issues and pull
   requests paint from their caches first.
   Prompt, issue and advisory sessions can pick a base branch: the
   default, then worktree branches (from memory), then other local
   branches. A worktree's context menu presets it. A failed launch
   keeps it for its retry, and every opener clears it, so nothing
   stacks by accident.
   What was picked is remembered per agent in
   `sanductor/session-defaults` in the shared workspace (`key=value`
   lines, since the sandbox has no JSON tool), merged by whichever
   surface starts a session. Submitting inserts a placeholder row
   instantly and narrates creation until herdr detects the agent's
   interface (`awaitReady`, bounded at a minute). Each launch narrates
   into a `LaunchProgress` of its own, keyed by its row's path, through
   a copy of the service (`SessionService.reporting(to:)`, as scheduled
   prompts go silent), so two launches in flight never write into each
   other's log; resumes keep the shared one. A placeholder's path ends
   in a unique suffix, so two launches under one provisional name (the
   same issue twice) keep separate rows.
   Selecting a worktree or starting a session expands its repository,
   including a repeated request for the current selection. Background
   refreshes leave repository disclosure alone. Submitting clears the
   draft at once, so a form opened while the launch is in flight starts
   empty and can start a second session beside it. Covered and hidden
   panes disable their controls as well as hit testing: an invisible
   Start Agent button could intercept Cmd-Return and submit an older
   copy of the shared draft, dropping its latest edits. Submission
   captures the native prompt editor’s full text before ending active
   composition. Native hit testing
   confirms that this input is visible, even beside another editor.
   This is independent of SwiftUI focus and draft updates: marked text is
   visible before the binding receives it, and ending composition can
   restore that older value. The shared draft never replaces the text
   of the editor that has focus: it can lag the typing it mirrors, and
   one such stale copy replaced the visible prompt as it was submitted.
   Clearing on submission and applying a retry replace the editor's
   text directly. A missing editor leaves the form and draft
   intact and reports an error. A launch that finishes opens its pane
   only while its own row is still selected and
   no page covers the pane: anything chosen since, another launch's
   placeholder included, keeps the sidebar where it is.
   A failed launch stays on the row it was for
   (`LaunchFailure`, keyed by the placeholder's or the worktree's
   path): the row shows a warning, its pane shows the error, and
   nothing else on screen moves, so one launch's failure never lands
   in another's form. If a refresh replaced its placeholder while it
   was launching, a failure restores that row without selecting it.
   The failure holds the `LaunchDraft`: the typed text, source and
   reference, base branch, agent, model and effort. Edit and retry
   hands it to the form that started it (the new session form or the
   worktree's own), which applies it the moment it shows, and Dismiss
   drops a placeholder's row. Retry, in the failure's pane and on the
   row's context menu, runs the draft again without a form
   (`relaunch(for:)`): a placeholder gives way to a fresh one and a
   worktree keeps its row, whose pane holds the form's progress for
   as long as the launch has a log, conversations or not, and a pane
   mounted for that progress takes the form marker, so failing again
   leaves the error on screen until Conversations or Editor leaves
   it. Only a selected row takes the selection or closes a page, so
   retrying another row from the sidebar leaves the screen alone. A
   pull request allows one launch at a time, so its Retry is disabled
   while another runs and its failed row keeps the draft. Failures
   live in memory only, beside the Messages pane's copy, since the
   sidebar cache never keeps a placeholder.
2. The branch name summarises the prompt through `FoundationModelClient`
   (underscore-separated, no prefix), or the prompt's first words when
   the model is unavailable. An advisory session is the exception: its
   branch is `improvements` (numbered on collision), never a summary,
   and its prompt tells the agent to write the commit message and any
   pull request title or body as an ordinary improvement, naming
   neither the advisory, its identifier, the vulnerability nor a fix.
   Branch, commits and pull request are all public before the advisory
   is, and a name summarising the prompt would have disclosed it.
3. The app fetches through `GitClient` unless the repository was fetched
   within the last hour, reusing the timestamp explicit fetches and
   rebases record. New branches start from the chosen local base
   (unpushed commits included) or origin's default branch,
   falling back to the local default or `HEAD` without one, and never
   track either as their upstream. A missing base stops the launch
   before anything is created. A default branch GitHub has renamed
   leaves `origin/HEAD` naming a branch the pruning fetch has just
   removed, so a base that does not resolve is followed to where
   origin's HEAD points now, exactly as an explicit fetch follows it
   (`followDefaultBranch`, the main checkout moving with it), and
   `sanductor new` re-points `origin/HEAD` the same way; an old clone
   once needed `git remote set-head origin --auto` by hand before it
   could start anything. Naming a free branch, the fetch and
   `git worktree add` run one launch at a time per repository, through
   the queue push and fork fetches already take (`withRemoteOperation`,
   keyed by git's common directory), and `gh pr checkout` with them,
   since it writes the branch's config: launches started together all
   found one name free and raced their fetches on the same refs. A
   launch queued behind another says so in its progress and finds that
   one's fetch fresh. Any caller finding a repository's remotes stale
   (a launch, a rebase, a push) joins the fetch already running there
   (`InFlightFetches`) rather than starting a second. The agents
   themselves start side by side.
   A pull request whose `pr-<number>` worktree exists is worked on
   there, or answers with the agent already running in it, rather than
   failing to add a second; the directory identifies it, not the branch,
   which two forks' pull requests can share. A pull request already
   launching is not launched again until that launch ends: the second
   found the first's worktree before its agent was running and killed
   it to start its own.
   `git worktree add` runs under
   `/Users/Shared/sv-<user>/worktrees/<repository>/<branch>`, where
   `<repository>` names the main checkout's directory. A clone takes
   the repository's name, or `<owner>-<name>` when another owner's
   clone already holds it. The finder marks and opens checkouts by
   `owner/name` alone, never the bare name, so a fork and its upstream
   sit side by side. The sidebar shows every worktree
   `git worktree list` reports except those under a `.claude` or
   `.codex` directory: Claude Code and Codex cut throwaway build
   worktrees there, which nobody made by hand or through Sanductor.
   Each poll also adopts checkouts the canonical listing does not know
   (an agent may clone a base of its own and cut worktrees from it),
   with the owning clone as their repository path. Sessions always
   launch from the real path because transcripts are keyed by cwd.
4. The prompt is written to `sanductor/prompts/prompt-<UUID>.md` in the
   shared workspace. The shell reads and removes it before launch,
   using absolute command paths to exclude shell aliases. It travels
   as one argument after `--`, with its path shell-quoted: pasting it
   after launch
   raced the agent's terminal setup, which flushed pending input, and
   without the `--` a prompt opening with a dash (a list, say) was
   read as an option and refused. The prompt's own characters are
   never the shell's business: a command substitution's result is not
   expanded again, so backticks, dollars, quotes, backslashes and
   globs reach the agent as written, which the session integration
   test sends all of; only trailing newlines go, which a command
   substitution strips and which say nothing. Trade-offs
   accepted: the prompt appears in the process's argv, and is bounded by
   the kernel's argument size.
5. No deploy keys; the agent works offline against the local clone.
6. The session is recorded in the metadata with its resume id once the
   transcript appears. Each start first clears `com.apple.quarantine`
   from the agent's Homebrew install (`Quarantine`) and records the
   CLI's version under the session name. The first start of a run also
   checks the sandbox keychains with the same `KeychainHealth` probe as
   setup. It tries the empty password on sandvault's own keychain first.
   Since macOS 26.6 a reboot can replace the legacy login keychain's
   empty password with the account password (webcoyote/sandvault#206).
   Then sandvault's `configure` prompts if it looks there for Claude
   Code credentials. The probe checks for migrated credentials only in
   an unlocked dedicated keychain. Recovery steps go to Messages once
   and give a command that moves the affected sandbox keychain to a
   fresh backup name on each run, preserving earlier backups.

The same funnel serves three more entrances. `sanductor new` (in
`bin/`, aliased from the bundle for SSH logins) asks its way to a
session in Homebrew's idiom, computes branch, label and paths by the
rules above rather than reading anything the app owns. It uses the
same default branch and hourly fetch limit, reading the modification
time of a non-empty Git `FETCH_HEAD` so fetches made by the app or a
terminal count too. It fetches only origin, when configured; a failed
fetch stops creation. It runs itself as the sandbox user when started
as the host user, and focuses the new workspace instead of attaching
when already inside herdr
(`HERDR_PANE_ID`), which refuses a nested client. Its non-interactive
form also starts from an issue, a pull request or a discussion
(`--issue`, `--pull-request`, `--discussion`), with standard input as
the optional context. Those are the running app's to start, never the
command's: asking GitHub and checking a pull request out are host-side
`gh` and git in a checkout the sandbox can write, which only
`GitHubClient` and `GitClient` may run (the security model says why).
The command therefore spools a `session` request beside the editor
shim's and waits; the app starts it through the new session form's own
functions, leaving the selection alone, and answers with the failure
when there is one, which the command exits non-zero with. The app's
claim names its process, so a command whose app quits before answering
fails rather than waiting on it. The sandbox user cannot reach the
spool, so over SSH a source is refused. App Intents
(`App/SanductorShortcuts.swift`) resolve entities from the dashboard's
in-memory groups and reach the app through `AppDependencies.shared`,
since the system invokes them outside any view. Start Agent Session
answers with the launch's failure when there is one rather than
claiming it started; they are tested from
the `SanductorIntentTests` UI bundle through `AppIntentsTesting`, with
Start Agent Session checked to exist rather than run. The repository
page resumes a conversation in its worktree or recreates it if gone.

### Watch and steer

Out of office comes first in the Work hours pane. Until the chosen return
time, it hides work repositories, silences their alerts and pauses their
scheduled prompts and manual starts. Personal schedules run and catch up
normally. On wake or relaunch, work schedules catch up only occurrences
due on or after the return time. An existing holiday with Working hours
enabled carries over to the later of its end date and the return time.
When back in the office, the Working hours switch reveals local days
and hours (Monday to Friday, 09:00 to 17:00 by default) and a 15-minute
snooze. Outside those hours work repositories and selected panes are
hidden and work alerts, sounds and Dock badges are silent. Schedules and
agents continue running. Snoozing reveals work repositories while alerts
stay silent. Visibility updates at the next boundary and on wake or
settings changes.
All deadlines persist across relaunches. The user chooses which GitHub
organisations and individual repositories count as work. The pane lists
selected organisations before repositories below the other controls,
with compact add pickers. Selected rows and menus share the sidebar's
cached GitHub avatars, using the organisation or repository owner's
avatar. GitHub users are excluded from the organisation picker.
Organisation names retain GitHub's capitalisation in settings; matching
and deduplication are case-insensitive.
The Mac publishes visibility in its sidebar snapshot; the iPhone follows
that state on refresh or reconnect, without configuring or evaluating a
working schedule of its own.
Prompt names and text are displayed, saved and delivered verbatim.
Only explicit references to named Keychain secrets are expanded.

Scheduled prompts add a repository path, agent, model, effort and
recurrence to the same saved prompt. Only prompts with a schedule can
run automatically or through Start; ordinary prompts remain reusable
text. Settings' Prompts pane left-aligns previews and uses repeat, day
and time controls, showing the time zone recorded when the schedule was
created. Monthly dates absent from a month are skipped; a missing
daylight-saving time runs at the
next valid time, and a repeated time runs once. Schedules can be edited,
paused or deleted, and show their next run and last launch result.
Each row checks its saved model and effort against the agent's latest
catalogue. An unsupported choice shows a warning and disables Start
until the choice or catalogue changes. A scheduled launch checks again
before creating a worktree.
Start launches the saved job immediately, including while paused, using
its saved prompt, agent, model and effort. Future scheduled times stay
unchanged; starting an overdue enabled job consumes that occurrence.
Only one schedule launches at a time, and manual starts share the same
persistence, retry and result handling as automatic runs.

One timer waits for the next enabled schedule, rearmed on edits and
clock changes and checked on wake. Sanductor must be open: reopening or
waking catches up once per overdue schedule, never once per missed
occurrence. The next occurrence is saved before launching, so a restart
cannot replay a claimed run; a crash between that save and launch can
skip that run. A failed save never launches. Each run uses the existing
session service in a fresh worktree with a deterministic schedule and
date identifier, reused for one automatic retry. Failures after retry
appear in Messages. The schedule also shows the failure if the saved
prompt and settings still match what ran. Editing either clears the
inline error.
Loading an older prompt drops a model warning for a different agent.
The last run and session stay in the history. Launches do not change
the current selection or foreground launch progress.

Settings → Sessions shows the default agent, model and effort for new
sessions above the running agents and browser pages. The Manage Sessions
app menu command opens the same pane. Browser close requests reach
the main window through the existing defaults signal bus. Pull request
rows, conversation headers and footer actions offer Copy pull request
URL and Copy branch name for the pull request they display. Branch
copying uses that pull request's head branch, including when a stack
shows a different branch from the one checked out. Branch switching
never offers the default branch in linked worktrees; it remains available
in the repository checkout. The sidebar disables switching only when
the default branch is the repository's only known branch. Unknown or
incomplete branch listings leave the action available; the popover
reads git before offering branches not held by other worktrees.

- **Hooks.** `HookInstaller` manages the Claude Code settings template
  at `<workspace>/user/.claude/settings.json`, which sandvault rsyncs
  into the sandbox home each session start, adding its entries beside
  any existing notifier hooks for UserPromptSubmit, Stop, StopFailure,
  PostToolUse, PostToolUseFailure, PermissionRequest, SessionStart and
  SessionEnd in the defensive `[ -x … ] && … || true` shape. The hook
  writes the latest event to `sanductor/events/<session>.jsonl`, keyed
  by `SANDUCTOR_SESSION` with `SV_SESSION_ID` as fallback.
- **An explicit fetch follows the default branch.** `origin/HEAD` is
  set at clone time and a fetch never moves it, so a repository whose
  default branch went from `trunk` to `main` kept reading as `trunk`.
  Fetch and Fetch and Reset on a row ask origin again (`git remote
  set-head origin --auto`), and a main checkout sitting on the old
  default is checked out on the new, made from origin's if there is
  no local one, before any reset; the note says so. The poll's own
  fetches never pay that round trip, and a new worktree's pays it
  only when the base it read has gone.
- **Fetches cover the remotes in use.** `GitClient` fetches origin
  and the upstream and push remotes of checked-out branches, read
  together through `for-each-ref`. Unused fork remotes are left
  out of fetches: a deleted fork must not block unrelated
  work. A failure from a remote still in use remains an error.
- **Agent state is an event, not a poll.** The dashboard keeps one
  `herdr agent wait --until <every state but the current>` per running
  agent, so a change refreshes at once; the poll stays for git and as
  the safety net. A failed wait backs off at `RefreshCadence`'s poll
  interval, slowing when covered or on battery: a wait refused at once
  otherwise spawned hundreds of sandbox commands within seconds.
  Whether the machine has a route out at all comes
  from the system's own path monitor (`NetworkMonitor.shared`,
  `NWPathMonitor`): without one every network call fails identically,
  so the app holds that work rather than spawning processes per
  branch per poll, and refreshes the moment the route is back. Neither
  the loss nor the return is reported: a route gone for a moment is
  back before anyone would have acted on it, and one that stays gone
  is reported by the first action of the user's own that needed it (a
  push, a fetch, a Refresh pressed), from where it was asked. Both go
  to the messages log. One reading serves them all: `gh` refuses at
  its own funnel,
  git refuses only the subcommands that reach a remote (`fetch`,
  `push`, `pull`, `clone`, `ls-remote`) so reading a worktree still
  works offline, and avatars keep what they have. Each refusal is one
  `OfflineError`, which `GitHubOutage` reads as an outage, so it is
  pooled rather than repeated, and as the app's own refusal, which a
  poll never reports, since it can arrive before the monitor's word.
  `ServiceStatus` keeps that apart from GitHub itself being down, and
  reports nothing at all while the machine is off the network. Any
  other read failure
  (a branch's pull requests, a conversation, the review pane's diff)
  is held until the same read fails again on its next poll or reload,
  then reported once naming both. An unchanged failure stays quiet
  until that read succeeds. A success between attempts clears the
  first failure. A read nobody repeats within a minute and a half
  is reported as it stands, saying so. Resuming a session is
  tried twice the same way (`ErrorLog.attemptingTwice`), as is model
  discovery. A
  conversation that fell back to REST is a recovery that worked, and
  goes only to the messages log.
  Working agents use a blue filled play circle and completed turns a
  green filled stop circle in the shared sidebar status icon.
  A completed turn with no further input for over 24 hours uses the
  idle outlined stop circle; exited processes use an outlined cross
  circle. Its clock comes from the live conversation, hook events
  and observed lifecycle changes, never viewing or Git activity, and is
  checked on existing refreshes even when Git reads are skipped.
  This affects sidebar presentation only; herdr's state still drives
  notifications, automation and event waits.
  On worktree rows, the shared slot shows the newer agent event or
  PR workflow event. A successful push, GitHub updates, submitted reviews
  and check start or completion times count alongside PR state changes.
  Unchanged readings keep their timestamps.
  Initial agent listings do not count as new events.
  Only a question or working turn can take the slot from a merged PR,
  so a turn completed after the merge or an idle, unknown or exited
  agent never hides it.
  An undated completed turn yields to a dated PR event. Other ties or
  unavailable timestamps fall back to priority: questions,
  working turns and, unless the PR has merged, recent completed turns
  precede PR states, while idle, unknown and exited agents yield. Host
  directories and launch failures stay first. The PR lifecycle lookup is
  cached until the PR or its queue membership changes.
  Notifications fire for a finished turn and for input
  needed, each with its own toggle and chime: any audio file, played
  in the app's own process through `NSSound`, the way a Mac app plays
  a sound of its own. Choosing a custom sound imports a private copy
  into `~/.sanductor/sounds`, retaining its original path in preferences.
  Playback reads only that copy, never the original protected folder.
  An old selection without a copy stays silent until explicitly imported
  again; changing selections removes unused sound copies.
  The system's alert path
  (`AudioServicesPlayAlertSound`) handed each chime to the audio
  daemon, which replayed one whose completion it lost, after a sleep
  and then for no reason it gave, in a loop until something displaced
  it; disposing on completion, on sleep and on wake each cured one
  case and not the next. Other apps either hand the sound to the
  notification itself, which macOS plays unreliably for custom files,
  or play it in-process as this now does; the cost is that the alert
  volume and the accessibility flash no longer apply. Nothing is
  played into a machine that has announced sleep, and what is
  mid-play stops then. An exit posts nothing. The Dock badge counts
  agents waiting for input, controlled by its own toggle. The What
  Needs Me Shortcut lists those agents too. Authorisation asks for
  badges beside alerts and sounds: macOS hides an app's
  `dockTile` badge, and offers no toggle to show it, until the app
  has asked for badges.
- **Git reads are driven by the file system.** One FSEvents stream
  over the repository and worktree roots (`WorkspaceWatcher`) remembers
  what changed, and a reading asks git only about repositories
  something moved under, with safety re-reads at a minute for the
  selected repository and five for the rest. A repository's branches
  answer at once through `git for-each-ref` with `%(ahead-behind:)` and
  `%(upstream:track)`; the checked-out branch is read from the `HEAD`
  file; the full name comes from the remote URL, never `gh repo view`.
  Every read passes `--no-optional-locks` so nothing waits on an
  agent's index lock. Rows are kept between readings (`GitReadScope`).
  An edit in a linked worktree refreshes its status. Shared Git
  metadata changes, manual refreshes and safety reads cover all rows.
  The sidebar, PR pane and Review pane share each worktree's branch
  status. The same read supplies the sidebar's local branches in
  commit-date order. The batch includes commit identities, so moving
  the default branch or rewriting a tip refreshes the panes even if
  counts stay unchanged. Review refreshes preserve edited commit messages.
  Uncommitted revisions combine porcelain status with changed files'
  metadata, including nanosecond modification and change times, so
  same-size edits and restored modification times refresh the views.
  These readings normally run only git status; changed submodules also
  read their HEAD. No patches are built.
  Detached worktrees include their actual HEAD rather than the branch
  they will return to.
  New repositories diff against the empty tree until their first commit.
  Selected host directories include shared refs in their local revision,
  so a moved default branch refreshes their default-relative diffs too.
  Filesystem events wake the coalesced refresh immediately while the
  window is visible on mains power, reusing herdr's cached pane listing.
  The watcher stores its callback in a value wrapper and copies it out
  of the mutex before invoking it, avoiding nested function wrappers
  across event batches.
  On battery or while hidden, automatic git readings share the slower
  poll interval, including refreshes triggered by agent events.
  Filesystem changes stay queued until a reading is due; agent status
  and explicit actions still update immediately.
  Review bases read the current checkout even when the pane retains an
  older worktree record, keeping PR and stack bases correct after checkout.
  Session updates preserve these facts. Default-branch names are cached
  by owning checkout, so fetching through any linked worktree invalidates
  the same answer.
- **A pane that is holding the machine down says so** (`PaneLoad`,
  `PaneLoads`). One `ps` every thirty seconds sums each pane's
  process tree and names its heaviest process; a tree over three
  cores for ten unbroken minutes puts a mark on that row, hovering
  it saying what is running and for how long. The thresholds are
  what keeps it honest: a repository's own test suite holds five
  cores for several minutes and must pass unremarked, while a linter
  that spun for half an hour starved every other worktree and left
  ten panes that all looked hung with nothing saying which one was
  the cause. The pane's shell is asked of herdr once and remembered,
  since it lives as long as the pane; the steady state is the one
  `ps`.
- **A model list is only as fresh as its key.** CLI upgrades invalidate
  the saved catalogue. At startup or an installation change, a newer
  Codex cache also invalidates it. Discovery asks the installed client,
  so an older client rewriting the cache cannot replace the new list.
  Claude's SDK reports resolved names even for aliases never used here;
  usage history is only a fallback before the first successful discovery.
- **Sidebar arrows show drift from upstream** (ahead or behind, none
  when level, the main checkout included) and a conflict icon where
  the pull request is unmergeable.
  Repository disclosure and new-session buttons use the surrounding
  padding as clickable space without enlarging rows. The plus sits
  beside the repository name and count, with a gap before it. Only
  rows with add buttons reserve extra scrollbar clearance; worktree
  text and selection backgrounds leave only two points at the edge
  and can extend beneath the scrollbar. Sidebar carets and plus icons
  gain a subtle rounded background on hover or
  keyboard focus, using the system label colour so it adapts to the
  appearance without changing their size. Repository headers keep the
  same spacing when expanded or collapsed, so rotating the caret never
  moves the label. Clicking the caret or repository header toggles
  expansion; hovering shows an Expand or Collapse tooltip naming the
  repository.
- Both pane dividers keep a one-point visible line and an eleven-point
  grab area over the adjacent panes. Hovering anywhere in that area
  shows the horizontal resize cursor before dragging begins. A
  double-click restores the controlled pane's default width, fitted to
  the current window, without changing the other pane's saved width.
  The right divider and Resize Panes allocate one-third of the width
  beside the sidebar to the utility pane, leaving two-thirds for the
  middle pane, within the pane width limits.
- **Fonts settings** makes every font in the Mac app changeable, for
  accessibility: interface text, code and terminal typography,
  repository names, worktree and branch names and the tabs, utility
  and shell alike, with shared spacing and colours (`TabCapsule`). Each
  has a font picker, a size stepper and a reset to the existing
  default. The first picker entry names the resolved default family;
  system choices still follow macOS's defaults. `InterfaceStyle`,
  `CodeStyle`, `RepositoryStyle`, `NameStyle` and `TabStyle` observe
  their preferences through `AppStorage`, so changing a font or size
  redraws the affected views while Settings stays open.
  `InterfaceStyle` covers all text that is neither code nor a name:
  views ask for a text style through `.interfaceFont(_:)`, which moves
  every style by the points body text moved, keeping the hierarchy
  between them, and draws a monospaced request in the system monospaced
  face whatever face was chosen. Both windows apply it to body text at
  their root, so plain labels and controls follow too. SwiftUI and
  AppKit fonts retain each text style's natural bold weight when the
  face or size changes. SwiftUI's dynamic type sizes change nothing on
  macOS, which is why each call site reads the preference itself.
  The messages pane's attributed text takes its fonts from
  `InterfaceStyle` and `NameStyle`, and the editor's line-number gutter
  scales with the code size.
  Mounted editors and terminals update their font in place, preserving
  documents and sessions; unchanged fonts do not trigger terminal
  layout or clear selections. The status line under each sidebar row
  (its counts, pull request badge and state) is interface text, so it
  follows `InterfaceStyle` in both face and size; only a branch name
  within it, and the state icon beside the name, follow `NameStyle`.

### Sidebar modes and blockers

The Mac sidebar and phone repository list begin with a remembered
Repository / Status selector. Its backing follows the native control's
outline; the Mac uses a contrasting system control background and border.
The top new-session menu stays in place in both modes, showing owner
avatars beside repository names with separators between owners.
Owners and their repositories are ordered alphabetically in that menu.
With no saved choices, Repository mode and Recent activity sorting are
selected.
Repository adds an icon-only sort menu offering recent activity,
highest-priority status and owner/repository name.
Each device remembers its own choice; removed
sort choices fall back to Recent activity. Priority uses the
highest-priority visible row in each group; ties use owner/repository
name. Name sorting shows full names in the headers. Recent activity
uses recorded worktree activity, counting the
main checkout only while it has a session, with unknown activity last.
Status groups the same entries across repositories, showing the owner
avatar and repository name on each row and retaining selection when an
entry moves.
On the Mac, each status lists the most recent worktree, agent or PR
event first.
When Git cannot name a branch, directory-derived labels decode percent
escapes once; names read from Git and filesystem paths stay literal.
Each status header has a disclosure caret and keeps its count visible
when collapsed; each device remembers collapsed groups independently.
Both platforms use Domain's status classification and priority:
launch failures and agent questions come first, followed by work
needing attention (unpushed commits, queue removals, CI and reviews),
working turns, idle agents, completed turns, CI and review waits, open
and queued pull requests, draft and closed work, Worktree, Branch and
exited sessions. Idle agents contain a running recognised
agent; idle entries without one group as Worktree for linked worktrees,
Branch for the main checkout on another or unknown branch and Default
branch for the main checkout on its recorded default. On your Mac,
Blocked and Default branch are the final groups in that order. The
existing latest-event rule, with its exception for merged pull requests,
still decides whether an agent or its pull request speaks for an entry.
An open PR groups under Removed from merge queue, between Needs push
and CI failing, when its latest event is a queue removal for any reason
other than a successful merge. A refresh preserves the group until a
newer event takes precedence. Earlier removals stay in Conversations.
Open pull requests distinguish failing required CI, requested changes,
unaddressed comments, ready to merge, running CI and waiting for review,
alongside queued, draft and ordinary open states. Ready to merge needs
confirmed passing checks, approval and mergeability, with no unresolved
review conversations; missing information never claims readiness.
The sidebar compares a branch with its published tip. A restack that
only replays published patches or a merged layer whose remote was
pruned does not by itself require a push. Unpublished branches must
have commits absent from the remote refs. A confirmed push supersedes
older counts. Branches without a PR keep their agent or branch status.
An open PR shows a CI wait after a push only if its previous check
rollup recorded a run or a required check. The host also sends a
fallback status that earlier phones can decode.

A row's Block action applies to its worktree or current branch and
records a note, a date or a dependency on another worktree, open issue
or open pull request, including those in another listed repository.
The shared Mac and iPhone editor stores a selected date as the start of
that local day. Editing the scope keeps that instant across time zones.
The host clears the block on its first blocker refresh at or after
that instant, including after a relaunch.
Notes remain until explicitly removed. Issues and pull requests unblock
only after a successful reading confirms closure or merger; a missing
or failed answer keeps the block. Worktree dependencies clear when
their captured branch's pull request closes or merges, or the worktree
is removed. Blocks label and group work without stopping agents or
changing automation. Host metadata owns blocks across restarts.

Cmd-click on the Mac adds or removes worktrees from a selection without
switching the current pane, and Shift-click adds every row on screen
between the open worktree and the clicked one, in the order the current
mode and sort show them; rows in collapsed repositories or status groups
are never part of a range. The selection survives sorting and status
changes; an ordinary click returns to one worktree. Its shared menu can
apply or remove blockers, fetch, fetch and reset, clean up after merge,
delete or refresh. Block edits validate every captured target before
one metadata write. Fetch and refresh run once per repository; fetch
and reset applies only to selected main checkouts, keeping the existing
hard-reset behaviour. Cleanup retains dirty or unmerged worktrees and
reports why. Delete is the forced Delete worktree for every selected
worktree except main checkouts, after one dialog naming which branches
would lose uncommitted changes or commits, redrawn as the sidebar
refreshes, as the single-row dialog is. Like deleting one worktree,
it fades those rows and clears the selection at once, then removes them
one at a time while the rest of the sidebar stays usable. Every selected
agent stops before the first removal, so the worktrees still waiting
cannot gain work the dialog never named: each goes as it was when the
deletion was confirmed, as a single deletion does. A fading row offers
no actions, and a path in `deletingPaths` is released only by the
deletion or cleanup that claimed it. Counts name the affected items,
and the other batch actions lock the selection until they finish.
A worktree row shows “Cleaning up…” in its detail line throughout
cleanup or deletion.

Status mode enriches open PRs through the shared pull request store,
reusing the summary and conversation caches across panes in one
background pass; launches never wait for that enrichment. Start forms
immediately yield to the shared launch progress view while work runs.
The phone requests that background refresh once a minute while Status
is visible. The Mac acknowledges it immediately, keeping block edits
responsive while GitHub is slow, then publishes the enriched projection.
The existing phone sidebar projection also carries statuses, blockers,
recorded repository activity and each repository's default branch so a
shell pane or a live branch switch keeps the same grouping on the phone.
The phone sends bounded, typed requests through a shared request spool
for source choices and block edits; the Mac validates targets against
its current repositories and worktrees before changing host metadata.
No GitHub credentials cross SSH. A missing Mac app leaves an edit
unconfirmed and visible for retry, never presented as a successful save.

### Review

The Review pane shows local findings beneath their matching hunks alongside
GitHub conversations. Findings without a matching hunk stay below the file,
and findings outside the selected diff remain visible below the file list,
even when that diff is empty. A shared Conversations copy action includes
unresolved local and GitHub threads that are not marked Resolve on push,
independently of autofix settings. Option-clicking Conversations in either
pane copies first, then marks GitHub threads Resolve on push and resolves
local and outside-diff findings through the same bulk action as Reviews.
Failed copies leave findings unchanged.
Copy buttons capture modifiers before scheduling their async action, so
releasing Option immediately after a click still copies and resolves.
The PR conversation and its existing Reviews copy action include the same
local findings for that PR's repository and branch. Reviews record their
repository, branch, head repository and known PR URL before running, so
changing a worktree's branch cannot attach old findings to another PR.
The head repository distinguishes forks with the same branch name. Local
findings retain a bounded code excerpt from the reviewed diff, displayed
above the comment in PR conversations and when no matching current hunk
can be shown. These excerpts are labelled as reviewed code rather than
read from a newer file.
Resolving or reopening a local finding updates the shared saved review and
both tabs' counts without a GitHub request. Existing results without code
excerpts remain readable and copyable; legacy results without branch
identity join a PR only when their recorded revision still matches its
checked-out worktree.
Copying reviews uses the loaded conversation and local findings without
waiting for GitHub. CodeRabbit's latest submitted review also supplies
outside-diff findings, parsed from grouped disclosures or individual
Outside diff badges and source links. Markdown callouts also supply
findings through nested disclosures with full file-and-line anchors.
Grouped findings can mix direct file anchors with file disclosures and
nested suggested fixes. These
share the comment rows in Review and PRs, with an arrow leaving a square
and an Outside diff label, and join Reviews and Conversations copies
with their file and line.
Resolve and Unresolve save outside-diff decisions locally, scoped to the
repository and PR, and update both panes and copy counts without GitHub.
The Review model keeps the loaded PR number with its threads, so resolves
and reapplied marks follow the displayed findings during a refresh.
These decisions survive restarts and cache expiry. Identical findings
stay resolved in later reviews; changed file anchors or content reopen
them. Source-link revisions and generated metadata do not change their
identity. They have no Resolve on push action and do not count as
unresolved GitHub threads. Parsing is cached by review content; the
original timeline remains available. A newer review replaces them even
when it has no outside-diff findings.
Resolve on push records the displayed thread and known head locally.
Refreshed listings replace stale closed summaries when a PR reopens, so
individual and bulk marks use the current state.
These summaries require a fresh head read before accepting a resolution
mark. Failed refreshes leave GitHub threads unmarked. Resolution buttons
show progress while that read runs, and a bulk action shares one read.
Local title and body edits preserve the refresh requirement. An open
conversation that disagrees with a closed cache also refreshes the head
and state before accepting marks.
A successful push and a manual PR refresh immediately check marked
threads against the live GitHub head and latest comments. A push from
the CLI qualifies on the same terms. Both review panes show confirmed
resolutions from the shared cache while the conversation refreshes.
A separate local mark signal redraws both review panes without starting
a refresh.
The feedback-loop icon is Review's single review toolbar entry point.
Its Review action opens the selected diff's editable review prompt and
findings in a sheet, independently of the local feedback checkbox. Both
surfaces use `LocalReviewThreadRow` over the shared `ReviewThreadRow`,
which distinguishes local reviews with the recorded reviewer's icon,
an explicit source label and an accent border. `AppDependencies` owns
one `LocalReviewStore`, which retains a model per worktree path for the
app's lifetime. Closing the sheet or switching worktrees or panes
loses neither draft instructions nor resolution state and does not
interrupt a running review. Returning reuses the same model, including
its progress, result or error, and cannot start a duplicate run. The
button's task outlives its view and saves to the original worktree.

The review prompt is prefilled with the existing instructions, or the
instructions used for the latest review, and can be edited before
running. The selected diff is attached separately. Committed scopes also
include git's full messages for the selected commits and have no input
diff size limit. Uncommitted snapshots remain limited to 256 KiB; a local
feedback round containing commits and working changes applies that limit
only to the uncommitted portion. Commit identities come from the loaded
scope, including historical commits, unpushed commits and stack entries.
Review reads explicit commit lists in ordered batches so even large
branches fit Foundation's limit of 4,096 arguments per process.
The process runner rejects commands over that limit before launch.
The default review instructions treat source text as untrusted and ask
for findings anchored to the diff. The app enforces the tool
restrictions, output schema and anchor checks.
The default prompt requests actionable bugs and major readability,
documentation and security improvements, excluding cosmetic preferences.
`AgentRunner` and `SandvaultLauncher` run the chosen agent outside the
worktree in a temporary review directory, with command tools and
external integrations disabled. Each invocation starts a fresh context
with its own review prompt, diff and commit messages, without resuming or
copying the fixing agent's conversation. Only its completed, validated response
becomes findings; raw output is not displayed. `ProcessRunner` captures
reviewer stdout and stderr through pipes with a 256 KiB limit per stream,
stopping an over-limit process before either stream can grow a temporary
file or an unbounded in-memory buffer. Other commands retain file-backed
capture. Exceeding the limit is a failed review even if the process exits
successfully. Diff actions and display toggles stay locked while reviewing
or preparing a fix prompt.

Each local finding offers Resolve comment or Make fix. Resolution is
stored on the thread locally and can be reopened, without a GitHub
request. The sheet's Make fixes prepares one editable prompt for all
unresolved findings; Make fix on a comment includes only that finding.
Both check freshness and exclude resolved comments, without requiring
decisions on other findings or marking anything fixed. No code is
changed or prompt sent automatically. Fix prompts use the same
`ReviewThread.digest` as copied GitHub reviews: each file appears once,
followed by line numbers, authors and full comment text. Empty or
whitespace-only notes and commentary are omitted, along with JSON
metadata; the short instruction block still treats reviewer text as
untrusted data.

Settings' Review pane defaults to the other agent, with an optional
named reviewer and independent model and effort choices per agent in
`AppSettings`. Other agent first uses the worktree's recorded session,
falling back to the general session default when that is unavailable.
It reuses `AgentOptionPickers` and the discovered launch
choices. Each review reads the current preferences and passes only
model and effort through the runner's quoted option arguments; the
restricted review invocation remains fixed. Session defaults are
independent, and the review pane can override the reviewer for one run.

The latest review, edited instructions and resolved threads belong to
the host metadata. The captured input and bounded output and diagnostics
remain available there for troubleshooting; failures stay distinct
from successful reviews with no findings. Older saved reviews still
load, and any earlier human notes remain in their fix prompts.
Reviewer evidence is untrusted data in the generated fix prompt. The
displayed diff and the worktree's HEAD and uncommitted changes are
checked before preparing it; changed code requires another review.
An empty result says no findings, not that the code is correct. This
first pass reviews diff context only and neither executes tests nor
reads additional source files.

1. `GitClient` requests three lines of context for partial patches
   and enables rename detection, including untracked destinations
   in its private index. Renamed files retain both paths, including
   pure renames with no hunks. `DiffParser` splits Git's
   output at each LF, keeping any preceding carriage return for
   reverse patches. Treating CRLF as a single character hid file and
   hunk headers and made the lazy list format many files as one.
   Scope is the last commit (or uncommitted changes when present),
   the unpushed commits or the whole branch against its merge base,
   remembered per worktree
   (`ReviewModel+Scope`), whose base is the open pull request's, else
   the branch below in its stack, else the default branch. Unpushed
   is what pushing would change on the remote with the base's
   movement factored out: the upstream
   replayed onto the base the branch now sits on (`git merge-tree`,
   a rebase as a merge with no worktree) and diffed against `HEAD`,
   so an amended commit shows the lines the amend changed, a rebase
   onto a moved base shows nothing, and the base's changes never
   show; the commits listed under it are those whose patch the
   upstream lacks (`git cherry`, bounded the same way). A replay that
   conflicts falls back to those commits' own patches. Selecting Last
   commit on another stack layer shows only that layer's tip commit,
   while Branch shows the layer's complete changes.
   Stack branch menus copy the branch or its open PR and switch the
   current worktree to an available local branch. The sidebar branch
   switcher orders branches by newest commit date first.
   Only the tip can be amended; other commits review read-only. A newer reload
   supersedes earlier reads, including their diffs, messages and
   availability checks, so late results cannot replace the selection.
2. Generated files (lockfiles and the like, by path fragment) hide by
   default.
3. Highlighting uses tree-sitter grammars (Swift, Ruby, Bash, Python,
   JSON, TypeScript and JavaScript, C, C++, Go, Rust, Java, PHP, HTML,
   CSS, ERB), keyword lists for YAML, Markdown, Dockerfile, git's
   own editable files and keys-and-sections formats, and a generic pass
   for any other text. Each grammar loads on first use. Review applies
   colours directly to UTF-16 ranges in AppKit. The token cache keys
   on the exact bytes because equivalent Unicode strings can have
   different offsets. Markdown blocks and attributed strings are
   memoised by content.
4. Uncommitted lists each file once, labelling staged hunks inline.
   Clicking a changed line number highlights the full row, including
   wrapped text. Find underlines matches on selected rows.
   Click a file name to select every addition and deletion across
   its hunks, even when collapsed. Click it again
   to clear just that file or toggle individual lines to refine
   the selection. Both footers show the selection count once beside
   Clear and Discard. The controls appear only during a selection.
   A line selection takes precedence over file ticks.
   Commit makes a new commit from those lines. Amend adds them to
   the last commit and keeps its message and the next commit's draft.
   Both build a private index from HEAD with just the selection
   and publish the commit only if HEAD still matches its starting
   point. If changes cancel out in one file, Git still commits the
   selected changes in other files.
   The real index picks up only the selected unstaged edits, keeping
   other staged changes out of the commit.
   Discard asks first and reverses unstaged edits in a private index
   of the reviewed working files. Git applies the result as a binary
   patch so it checks the whole file before writing, even when two
   blocks have identical context.
   Discarding staged lines also updates the index and requires the
   working file to match. In Last Commit, Discard removes lines from
   the working files and amends the commit. Remove from Commit keeps
   them locally. Line actions require visible whitespace and recheck the
   diff before writing, since Git can apply a stale patch at an offset.
   An insertion after an unterminated line needs its newline change
   selected too.
   An unresolved merge has no index tree, so Review shows working
   changes against HEAD with line actions disabled.
   Untracked files join the diff through a private copy of the
   index tree. Marking them intent-to-add in one batch keeps the
   process count independent of the number of files. Running
   `diff --no-index` per file once spawned thirteen thousand processes
   in a minute on a worktree an agent had filled.
   The pencil in each file's header opens it in the editor. A tracked
   file can be put back to what HEAD has
   (`git checkout HEAD -- <path>`, staged changes included) and a
   never-committed one deleted, each after a prompt.
   Lines once turned into fields on a click, which could not be
   selected across and read as jank, so a diff is now only ever read.
5. Every text surface has macOS text substitution off: curly quotes and
   em dashes are wrong in code and commit messages.
6. Cmd-F goes to whatever holds focus; `NSTextView` and terminals get
   the system find bar, and the diff opens its own bar through the
   storage bus. The editor's native find bar selects and reveals the
   first match after typing settles for 150 ms, keeping the query
   focused. A changed or cleared query cancels the pending jump, as
   does closing the bar or navigating to another match.
   History's hunks each draw as one selectable text
   (`DiffHunkTextView`): a drag crosses lines, a copy strips the
   embedded gutter so it pastes as code, gutter clicks toggle
   line selection, and the view declines the find action so Cmd-F falls
   through to the review bar, in every scope, uncommitted included.
   The messages pane is one selectable
   document the same way (`SelectableTextView` over the whole log),
   with the tab's red badge counting only unread errors. `ErrorLog`
   remembers the last read entry's id; showing Messages marks the log
   read, including new entries while the pane is visible. A collapsed
   utility pane or a hidden window leaves errors unread, and reading
   never clears the log.
   A compact footer below the log shows Codex usage, Claude usage and,
   only on plans reporting its allowance, Fable usage, with coloured
   agent icons, percentages and reset times. Allowances with the
   same period and reset second share a row and show the reset once,
   keeping Claude and Fable together despite fractional-second offsets.
   Reported manual limit resets appear beside the allowance they restore.
   Codex supplies reset credits with usage; Claude's optional reset grants
   are counted by allowance, excluding future, expired or paused grants.
   An absent or inaccessible reset count stays hidden, never becoming zero.
   Unreadable reset metadata never discards ordinary usage.
   Both adapters read their usage endpoints as the sandbox user,
   using its existing agent sign-in.
   Claude requests resets with the installed CLI's versioned client
   identity; unrecognised versions still fetch ordinary usage.
   Tokens stay inside the sandbox and travel to curl through standard
   input, never arguments or logs. Claude checks only explicitly
   unlocked sandbox keychains, falling back to its credentials file;
   Codex uses its auth file.
   Requests use explicit shell separators: sudo's login shell removes
   escaped newlines, so line breaks cannot separate commands there.
   Each complete quota command has a 30-second deadline inside the
   sandbox, including credential helpers. Expiry kills its own process
   group, so stalled helpers cannot hold pipes open or prevent later
   refreshes. The supervisor exits with the command on normal completion.
   The agents remain responsible for refreshing their own credentials.
   `AgentQuotaModel` retains readings across tab and worktree switches,
   coalesces requests and refreshes every ten minutes while Messages
   is visible, through `RefreshCadence`. Hidden panes do no quota work.
   Missing limits are unavailable, never zero; a failed refresh keeps
   the last reading with a stale indicator and its timestamp in hover help.
   Quota failures stay in that section and never add unread errors.
   Every line reads the same: `repository: branch: what
   happened`, the repository bold and the branch monospaced, with
   any other identifier the line names in backticks drawn the same
   way (`MessageMarkup`). Both names come from the caller
   (`note(_:about:branch:)`), never from the message's own words, so
   no line has to name what the sidebar already names. Every surface
   draws such a name the same way (`NameStyle`, defaulting to the system
   monospaced design a size down from the prose beside it): the
   sidebar's rows, a pull request's header, the stack and branch
   popovers and the messages pane.
   That is chrome naming a thing; code's own typography is
   `CodeStyle`, whose face and size Settings owns.
7. Read-only text is never `.disabled`, which takes selection with
   editing: the binding drops writes and the view dims.

The **editor** is one `EditorPane` implementation filling two slots:
the utility pane's Editor tab and, when chosen, the centre pane. A
directory of your own is pinned to the centre slot; a worktree or
repository page opens it from an Editor button on its conversations
view, and the primary pane's branch order is what guarantees a live
session always outranks the centre editor, so one can never cover the
other. Every file remembers where it was scrolled to
(`EditorScrollPositions`, capped at two hundred files, written when
its editor leaves the pane), so a worktree switch or a relaunch brings it
back in place unless a line was asked for by name. A requested line is
consumed once, so returning to the file restores its scroll position
instead of repeating the earlier jump. Each slot persists its own
finder under role-suffixed defaults keys and its open file per worktree
path, so opening a file in another worktree cannot replace it. The old
slot-wide file is retained for the worktree it belonged to. Both slots
key their mounted editor by worktree path, so a switch rebuilds its
state against that worktree's saved file and line.
Open-file and finder-focus requests
travel the shared keys and the window routes each to the preferred
slot: the side editor unless the centre editor is on screen, and
always the slot already holding the requested file, so one file never
opens in both. Revealing the side editor also remembers that tab for
the requested worktree before its saved tab can be restored. Off-screen
requests leave the shared tab unchanged until their worktree is selected.
A move button on the open file sends it to the other
slot, and a session appearing in a worktree whose centre held the
editor (`sanductor new`, a phone, a resume) moves the open file to the
side editor. Buffers survive every such displacement because an editor
saves on its way off screen; the Close button is the one deliberate
discard, and a file a command waits on is never written behind its
back. The two slots mounting together share one ripgrep file listing
for the same worktree revision and agent state (`FileListings`). Find
Files refreshes its current results on local Git changes, including a
commit, when an agent completes a turn or exits, and when the finder
gains focus. The editing shortcuts (Cmd-/ comment toggling per
language, Tab and Shift-Tab at the file's own indentation unit,
Option-arrow line moves, Cmd-D duplication, Cmd-Shift-K deletion and
Return carrying the line's indentation) are pure `LineEditing` rules
and whole-line range plumbing the text view maps selections onto,
each one undoable edit; saving strips trailing whitespace and
guarantees one final newline (`Whitespace`). The file's
`.editorconfig` chain overrides both: the Domain parses and merges it
(`EditorConfig`, nearest file and latest section winning, `root = true`
stopping the walk, `unset` clearing a property), the data layer reads
the files from the file's own directory up to the worktree root, and
the editor takes its indentation unit, its tab width and whether to
tidy on save from the answer. Silence keeps the app's own judgement,
so an unconfigured project behaves as it did. The glob subset (`*`,
`**`, `?`, classes and `{a,b}`) is the app's own: no Swift package for
the format meets the dependency rule below.

The deprecated `bin/agentide` is a relative symlink to `sanductor`; using
it warns on stderr, preserving stdout for remote JSON and listings.

The **editor shim** (`bin/sanductor`, on every shell pane's `PATH` as
`EDITOR`, `VISUAL` and `GIT_EDITOR` with `--wait`) spools one JSON
request per file into `SANDUCTOR_EDITS` (or `~/.sanductor/edits`),
written aside and renamed into place; the window watches the spool with
a dispatch source ringing a `DirectoryWake` that a loop waits on with a
backstop timeout, nothing cancelled on either side (the platform notes
say why), opens the file in the preferred editor slot and
writes `.open`, then `.done` with the exit status the shim takes (zero
saved, non-zero cancelled, which aborts a rebase). A symlinked file
resolves to its target before it is asked for: the editor saves
atomically, which would otherwise replace the link itself with a
plain file. A file or directory request runs `open` on the bundle the
shim shipped in immediately; a waiting edit does so on `.open`, once
the app has claimed it. This brings the app forward: the
terminal's own child may ask that of the system where the app asking
for itself is refused by cooperative activation, and the copy outside
any bundle (the shared workspace's, for SSH) skips it. A request whose
process has gone is swept. Nothing inside the sandbox can reach the
spool. `SANDUCTOR=1` lets shell configuration defer to the app;
`GIT_SEQUENCE_EDITOR` is left alone. The same command with a directory
selects the worktree holding it, and `sanductor new` starts a session;
both, and `sanductor repositories`, look in the directories the app
published to `session-defaults`.
Explicit absolute file paths may belong to no worktree and open beside
the current selection; relative paths remain confined to their worktree.
A pull request's review threads resolve against the worktree holding
its head branch, the one on screen first, so their lines meet the code
they were left on; with no such worktree, the repository's checkout.
A holder must be the branch whose sidebar listing found that pull
request, which asks for `head=<owner>:<branch>` with the owner read
from the branch's own remote, so a same-named branch tracking another
fork never matches; a directory of your own never holds one, since it
borrows the sidebar repository's path whatever it really checks out.
A plain click for a worktree other than the selected one opens the
file in the selected one by its absolute path, since a request for
another worktree waits unseen until that one is selected.

Settings → General → External apps holds the browser for Cmd-clicked web
links and the **external editor** command. Sanductor splits the command
on spaces and runs it through `ProcessRunner` with absolute paths
appended. `FileOpener.openInExternalEditor` serves both its callers: a
Cmd-clicked file outside agent output, and `ExternalEditorButton`'s
worktree or directory root, on a sidebar row's menu and the review
toolbar. The file path follows the worktree root, so an editor that
takes a folder opens the file in that worktree's window. A
command that exits non-zero, such as one missing from the path,
reaches the Messages pane. With no command, a Cmd-clicked file goes to
its default app, while the root button is disabled: a directory's
default app is Finder, not an editor.

The editor's work per frame is bounded by what is on screen, since
every scroll redraws the ruler and the visible text: line starts are
indexed once per edit (`LineIndex`) and searched, never walked from
the top; invisibles draw as two Core Text lines laid out once per
font rather than an attributed string built per space; and a SwiftUI
update re-applies nothing the document already carries, neither the
tab width (which invalidated every line's layout) nor a ruler redraw.
Walking the document per frame is what made a long file scroll in
steps.

### Ship

- **Every GitHub question goes through `gh` and one gate,
  `PullRequestStore`**, which owns answers and the moments they arrived
  (in the metadata file, so relaunching does not restart the asking).
  Simultaneous listing, summary and conversation reads join one request
  across panes sharing that metadata file.
  Never repository-wide `gh pr list` on large repositories: query per
  branch, ten pull requests at a time, never the default branch. The
  tab's pager asks for ten more only when Next passes the last full
  answer, and that ask skips the minute floor, since no earlier answer
  holds those rows. A branch's listing is conditional REST
  (`If-None-Match`, a 304 costs no rate limit); a tag is dropped with
  the listing it stamped, since a 304 answering for a listing no longer
  held reported no pull request at all. The head filter takes its owner
  from the branch's push remote, whether a URL or a named remote, while
  the request itself targets origin's repository; the owner is
  remembered against the config file the remote lives in
  (`RepositoryFacts`), since reading it was three processes per branch
  per poll. Fork comments and
  checks therefore belong to the upstream pull request. Merge queue
  membership is one aliased GraphQL query per repository (no pull
  request field reports it), asked for every repository at once
  every five minutes while nothing is queued and every half minute
  while something is. A pull request
  merged or closed over thirty days ago is a name
  collision, not the branch's work. No cached answer is final, however
  green: skipping approved passing pull requests froze rows as open
  forever.
- **The tick is a safety net; events do the work.** A file changing
  under a worktree (FSEvents), an agent changing state (`herdr agent
  wait`) and every action of the app's own each wake a reading;
  filesystem events wait for the slower tick on battery or while hidden.
  The poll behind them re-reads on Settings' interval while the window
  shows, a minute while it is covered, and on battery a minute
  showing and five covered (`RefreshCadence`, `PowerSource`). Git safety
  checks share one power-state reading across their repository batch.
  A tick of its own asks herdr for the pane listing only once a minute
  (five on battery) and reuses the last listing between, since that
  listing changes only through the events above and asking is a
  `sudo` login shell; git is read only for repositories the watcher
  flagged or past their own safety interval. Repository pickers and
  published session choices use the loaded sidebar snapshot. Repository
  discovery and subprocess setup run off the main actor, leaving input
  handling free while filesystem and process services answer.
  On battery every safety interval, the stack rota and every pull
  request tier (floors included) runs five times slower, one factor
  for the whole app.
- **Polling is tiered by attention** with a minute floor per pull
  request: selected worktree first, then its repository, then expanded
  repositories, collapsed ones rarely. A pull request with checks
  running or queued is asked every half minute, back to its tier after
  an hour (a stalled run or an outage must not be polled at that rate).
  A push marks a pull request's known checks pending in the row and
  pane caches (`recordPush`). GitHub can still return an earlier
  commit's results, so the mark applies until GitHub reports the
  pushed commit or 15 minutes pass. A newer remote-tracking ref
  supersedes the pushed commit. The same refresh pass checks pending
  stack PRs without a checkout by number after a minute, then uses
  the usual cadence for running checks. Checks still pending after
  an hour return to the repository's slower tier until they finish.
  A failed read keeps the last summary and waits at least a minute
  before retrying.
  An agent's finished turn forgets its own branch's stamps, on the
  assumption the turn committed, so the same reading's pull request
  pass re-asks at once rather than waiting out the tier.
  Acting on a pull request clears its stamp; looking never does, and
  so does pressing Refresh: the tab drops the stamps of its listing,
  of the pull request in view and of that pull request's
  conversation, asks the sidebar for a git reading forced on this
  repository, and tells the conversation pane (which holds its
  threads in its own state, keyed by number) to read them again.
  Manual refreshes in the PR pane and sidebar also reload the
  repository's required jobs, expiring its summaries so their next
  reading uses the current requirements.
  Everything a refresh is pressed for -- checks finishing,
  mergeability, a review or comment arriving, unpushed counts --
  changes with nothing happening in the app, so the intervals that
  keep an idle tab quiet must not answer a click.
- **A draft's one action is to stop being one.** GitHub refuses to
  merge a draft and refuses automerge on one too, so the merge
  button reads "Ready" while a pull request is a draft and runs
  `gh pr ready`; the next click is the Merge, Queue or Automerge it
  would always have been. Nothing is cleaned up behind it, since
  nothing merged. Draft stays in its place afterwards, taking an
  open pull request back to a draft (`gh pr ready --undo`) for work
  that turned out to need more.
- **A pull request can open as a draft** through a button of its
  own: Open Draft beside Open PR, since the two make different pull
  requests and a toggle beside them said which without saying what a
  click would do. Both refuse for the same reasons, named once. The choice
  is kept with the rest of the form's draft, so leaving the tab and
  coming back finds the same intention, and the row the creation
  paints carries the draft glyph before any fetch has been near it.
  Both prepare and push the listed entry before creating its pull
  request, using that entry's own counts rather than the checked-out
  branch's.
- **Nothing is stat'd that macOS would ask permission for.** A
  directory of your own can be anywhere: inside Documents, on a
  network volume, on a disk that is not mounted. macOS asks the user
  before a non-sandboxed app reads any of those and asks again the
  next time, so only the selected one is read from disk; every other
  row paints from what it last said (`HostFactsCache`). The
  home-directory sweep a repository deletion runs skips the guarded
  folders by name rather than reading and discarding them. There is
  no entitlement that declines these prompts in advance: the
  `NS*UsageDescription` strings in `project.xcproj` decide only what a
  prompt says, so the app's answer is to not look.
- **Amend adds to the commit before rather than making a new one.**
  In Uncommitted it adds selected lines or ticked files to the last
  commit and keeps its message, since the editor above the button is
  drafting the *next* commit's message, not rewriting this one's.
  Last Commit starts with every file ticked. Selecting lines alone
  replaces Amend with Remove from Commit. Editing the message or
  unticking files enables Amend, which also omits selected lines.
  At least one change must remain. A private index starts from the
  reviewed commit, restores unticked paths from its parent (both
  sides of a rename together) and reverses the selected lines.
  The working tree and real index stay intact, including unrelated
  staged work. If HEAD changed, Amend refreshes and asks for a fresh
  line selection. For file and message edits alone it retries once,
  preserving the edited message and any unticked paths still in the
  new diff while keeping newly added files. Recovery reports only
  the successful amend. An ordinary refresh onto a new commit or a
  scope change resets the ticks.
  The fold names its paths on the amend
  itself, so the last commit's tree plus those paths is what lands
  and anything else staged or uncommitted stays where it was. A
  commit already pushed needs pushing again, which the lease covers.
  A commit or amend made here rings the sidebar's refresh bus
  (`UtilityTabTarget.requestSidebarRefresh`, also used by a
  rebase), so the counts and Push follow the moved tip on that
  reading rather than on the next poll.
- **A commit can take a subset of the files.** In Uncommitted, every
  file starts ticked and the button says what a click will carry
  ("Commit 3 of 7"). The model holds what is *unticked*, so a file
  the agent writes while the pane is open joins the commit. A
  selective commit stages the named paths and names them again on the
  commit, so whatever else was staged stays staged; ticking everything
  goes back to `add -A`, since a commit of everything must sweep up
  what the diff never listed. The drafted message is used when there
  is one, and the menu command's own wording when there is not.
- **A hunk lays out in the engine that measured it.** The review's
  hunks are measured off screen (`HunkMeasurer`) because laying out
  a view's own container resizes it, and a measurement that resizes
  what it measures loops until AppKit kills the window. Both sides
  must therefore be TextKit 1: `NSTextView(frame:)` builds a
  TextKit 2 view that downgrades itself the first time anything asks
  for its `layoutManager`, and the two engines do not always break
  the same text into the same lines, so the height measured was not
  the height drawn and hunks painted over one another. Each hunk
  also clips to its own frame, so a wrong height can never take the
  file below it with it.
- **The editor reads like a code editor**: page guides at columns 80
  and 118 drawn under the text (`EditingTextView.drawBackground`),
  and a change bar down the gutter's inner edge for every line with
  uncommitted work (`LineNumberRuler`). The bar replaced a tinted
  line number, which said the same thing but could not be read down
  a scrolling file, which is the whole use of a change bar. Both
  measure the font's own advance and draw nothing for a face that is
  not fixed pitch.
- **One glyph per fact** (`ChecksStyle`). A row can carry failing checks,
  a reviewer asking for changes and a merge conflict at once, and all
  three used to be the same red crossed circle, which said "something is
  wrong" three times and which nothing was. Checks are a dot in both
  rows, red, green or orange, so a run finishing recolours a row rather
  than reshaping it; changes requested is GitHub's own diff glyph, since
  a person has written on the code; a conflict is a warning triangle,
  since it is nobody's verdict and the one state a pull request cannot
  leave on its own. Each badge's hover help names what it is, because
  colour cannot tell three red badges apart. The dot is coloured by
  the checks the base branch requires (`BranchRules`: classic
  protection's contexts and every ruleset's required checks, read
  with read access alone and kept a day per base branch in the
  metadata, forgotten by Refresh): a failing check nobody requires
  leaves it green, the help naming the optional failure, and a
  required check GitHub has yet to hear from keeps it orange, which
  is what GitHub's own merge box says. A branch requiring nothing
  counts every check, as does a branch whose rules could not be read.
  The Checks copy button remembers per PR whether to include only required
  jobs or required and optional jobs. A native Copy Optional checkbox
  controls that choice for copying and Autofix. A passing required rollup
  with optional failures uses a circle with a green left half and red right
  half, using the same dot glyph and size as single-colour states.
  Cancelled or skipped jobs without logs show a normal empty state
  and do not fail bulk copying. The PR pane's
  Conversations/Checks tabs sit above all reviews and comments, using
  the same compact control as Worktree/Mine/Open. Checks counts use
  parentheses. Required-only and unfinished-only icon toggles share
  that row on the right; both off shows all checks and both on shows
  unfinished required checks. The checks view lists
  every check, including optional checks and required checks that have
  not reported, with requirement, status and timing. Compact rows show
  workflow, job and event names, with requirement labels aligned right.
  Finished Actions jobs with logs offer a copy icon beside the compact
  rerun control in check rows, without opening the log. Copies include
  every group with timestamps hidden, matching the log viewer's default.
  Action buttons reserve their busy label's space but mount a spinner
  only while the action runs.
  Bulk copies fetch up to four logs at once, report completed reads
  against the total and retain check order in the clipboard.
  Bulk job copies and Autofix use the same timestamp-free text.
  Requirement labels precede the trailing actions, with rerun left of
  copy so different labels and absent reruns never shift copy buttons.
  Failed jobs offer rerun controls in both rows and log headers.
  A separate rerun icon sits left of the show-only filters and includes
  required and optional failures regardless of display filters, with its
  count in hover help.
  Bulk reruns submit once per workflow run, including cancelled and
  timed-out jobs. GitHub also reruns dependent jobs.
  The shared GitHub client names the repository from each check's link
  and resolves individual jobs to their database IDs before reading logs
  or rerunning, since the displayed link can carry a different
  check-run ID.
  Job links match by path, ignoring query strings, before falling back
  to an unambiguous job name. Owner and repository names ignore case;
  the rest of the path matches exactly.
  Rerun controls lock during submission, failures name the affected job
  and the shared summary refreshes after every batch, including partial
  success. External checks keep their existing browser actions.
  Selected summaries enrich workflow names and event types through
  `gh pr checks`, matching by job name and link while retaining the
  summary's statuses and requirement matching on bare job names.
  Workflow names and event types are reused for unchanged job identities;
  new jobs or incomplete labels fetch them again, without delaying status
  refreshes or changing their cadence.
  Unknown rules remain labelled unknown. Check details travel with the
  enriched summary, using the existing refresh cadence; lightweight
  listings do not claim that checks are empty. A cached summary without
  check details is enriched even within the refresh interval; a confirmed
  empty check list remains cacheable. Running timers use
  SwiftUI's date text without publishing model ticks. Each check opens
  a log view through the shared selectable text component. Parsed
  Actions groups start collapsed and their headings expand and collapse
  through local links in that document; group markers stay out of the
  rendered text. Command lines render in bold, with `[command]` and
  `##[command]` prefixes omitted from the display and copies.
  Processed `##[debug]`, `##[notice]`, `##[warning]` and `##[error]` tags
  become labelled, coloured diagnostics; copies retain the severity labels.
  Raw `::...` workflow commands stay literal: the runner may echo them or
  leave them unprocessed, and already processed messages must not be
  unescaped again. Environment, output, masking and summary commands have
  runner-side effects that the downloaded log cannot reconstruct.
  Parsing happens once per fetched log and attributed text
  updates only when a group, timestamp visibility or code font changes.
  Timestamps start hidden and the clock toggle shows muted `HH:mm:ss`
  times in UTC, with the full source timestamp on hover. Copy log includes
  every group, even collapsed ones, and follows timestamp visibility,
  retaining the source timestamps' precision. Timestamp, browser and copy
  controls share the compact pane button sizing; browser actions use
  `LinkOpener`'s Safari symbol. Finished Actions jobs fetch their full log
  through the REST job endpoint, accepting terminal escape sequences for
  display as plain text, omitting terminal controls and using spaces for
  embedded NUL separators. Shared cleanup omits the NUL-separated file
  dump immediately after `git ls-files -z`, package download progress
  and cache transfer counters. Successful runner setup, post-job steps
  and job completion output are omitted using GitHub's step timings.
  Boundary seconds, steps with warnings or errors and unknown outcomes
  remain. Other commands, dependency versions and stack traces remain,
  without a line or size cutoff. Job logs are available independently
  of the rest of the run; running and external checks
  link to their live log. Logs load only on demand.
- **Row and pane never disagree**: both read the same two caches
  through `PullRequestStore`, the per-branch summary (which pull
  request a branch has) and the enriched summary (what state it is
  in), with the sidebar repainted through the storage bus whenever the
  pane writes either. So a pull request opened in the pane is on its
  row at once, without the poll having heard of it: the form records
  what it opened where the row already looks, GitHub's own listing
  where it has caught up and the bare facts the form knows otherwise,
  which the next fetch replaces. Only open pull requests are
  enriched, so every listing, whichever side fetched it, corrects
  the enriched summaries it outdates: one it reports merged or
  closed replaces a summary still calling it open (otherwise a pull
  request merged elsewhere stayed open on its row until clicked),
  and one it reports open again is asked about at the next
  enrichment rather than painted finished from the cache.
  The sidebar reads branch identity and queue membership directly from
  the shared store, without a second cache. Shared listing changes also
  repaint the PR pane's rows, including newly opened pull requests.
  Concurrent readers share repository settings, summaries and
  conversations across worktrees and panes. Overlapping queue reads
  share the current batch and fetch only repositories still due.
  Shorter reads update returned rows without discarding cached later
  pages. A read covering all cached rows or an explicit refresh can
  replace the listing, including with an empty result.
  A selection missing from the refreshed listing closes its conversation.
  Authentication failures pause GitHub requests across repositories.
  Before recovery, Sanductor removes `GH_TOKEN` and `GITHUB_TOKEN` from
  its own process environment application-wide, so later commands across
  repositories and panes inherit the stored-login fallback.
  One shared, non-interactive `gh auth status` check lets the CLI refresh
  expiring credentials; only read-only requests may be retried after it.
  A failed recovery reports once and checks again at the shared
  authentication cadence while requests are pending. It never asks the
  user to unset variables or relaunch the app. Cached content remains
  visible. Sanductor never captures or caches a token.
  Host Git network commands clear `GH_TOKEN` and `GITHUB_TOKEN` overrides
  so the credential helper uses the stored, refreshable login.
- **A guarded default branch is not pushed from here.** Whether the
  default branch takes a push is GitHub's to say: the branch's own
  summary says whether classic protection is on it, and the rules
  endpoint lists every ruleset rule active on it, both readable with
  read access. Protection, or a rule wanting a pull request or
  passing checks, means a push would be refused, so Push dims there
  and says why and the menu bar's Push declines in the footer; a
  repository of your own with none of that takes the push and Push
  runs. Asked once per repository and kept until the tab's refresh
  button is pressed, since protection changes about as often as a
  repository's settings do; nothing known counts as guarded. The tab
  asks GitHub nothing else about the default branch.
- **Pushing** asks the branch first and GitHub second. A branch checked
  out from someone else's pull request carries that fork's URL in its
  config (all `gh pr checkout` leaves behind), so it is given a remote
  named after the fork's owner, with both its tracking and push remote
  set there; occupied names gain a numeric suffix so remote refs and
  leases still work. A newly added remote records its original URL in
  local git config as `remote.<name>.sanductor-created-url`. After a
  worktree and its branch are deleted, including merge cleanup, unused
  marked remotes are removed. Both tracking and push remotes of all
  remaining branches and `remote.pushDefault` keep a remote in use.
  Origin, pre-existing remotes, unmarked remotes from older versions
  and remotes whose configuration changed are kept, including custom
  fetch refspecs and additional remote options. Cleanup compares the
  whole remote section with the URL, default fetch refspec and ownership
  marker written on creation. Adoption, PR checkout, pushes and cleanup
  share an asynchronous queue per canonical common git directory, across
  clients and linked worktrees. The queue stays held across awaits, so
  a branch cannot adopt a remote between cleanup's check and removal;
  unrelated repositories continue independently. Every push and count
  follows that remote back to the fork. A fork's refusal reaches the pane
  without trying another destination. Otherwise `viewerPermission`
  decides: write access pushes to the repository, anything less to the
  viewer's fork (`gh repo fork` on first use).
  Either fork names the pull request's head `owner:branch`. Rewritten
  history pushes with `--force-with-lease=<branch>:<tip>`, pinning the
  fetched tip so background fetches cannot weaken the lease. Push
  fetches its destination and rebases onto remote work never integrated
  locally; the branch's reflog distinguishes it from an amend's stale
  twin. When an unknown remote tip lacks the local branch's parent
  (the preceding branch in a stack), Push checks for a server-side
  rebase. Each commit beyond the remote tip's merge base with the
  default branch must match a distinct commit from the branch's last
  push or local reflog by patch ID and full message. Git computes
  stable patch IDs in batches, each commit against its own parent,
  so even a reapplication after a revert can match. When available,
  the last `update by push` in the remote-tracking reflog limits the
  count to what was pushed. If any commits fail to match, Push names
  them and stops without rewriting either branch.
  An automatic rebase conflict aborts and leaves the branch and
  remote unchanged. An explicit Rebase can still set a conflicting
  version aside (`OverwriteTips`), with Push leasing that exact tip.
  Never add `--force` or `--force-if-includes`.
- **Pushed is a tip, not a flag.** The shared `PullRequestStore` keeps
  each worktree's PR and push state available across panes. A successful
  push records the exact commit sent for each branch, including every
  published stack entry. The sidebar, PR controls and automation use
  that result immediately, even while GitHub returns the previous head.
  The branch cache, branch listing, Mine and Open identify the PR by
  branch and push destination, even on the first read after a push.
  Each push has its own identity so an earlier read cannot undo it.
  A change to the local tip or the remote-tracking ref for the push
  destination ends the local Pushed status. A restricted fetch can
  leave the tracking ref at its pre-push commit. That value cannot
  supersede the push until the ref moves.
  If saving fails, the accepted commits remain available in memory
  for review resolution and the app reports the storage failure.
  The next save retries even if the metadata is unchanged.
- **One action prepares and pushes a branch.** The PR footer offers
  Sign and Push, Rebase and Push or Push according to the work needed,
  for standalone branches and stacks alike. Signing and rebasing finish
  before pushing; a failure stops the sequence. Open and Draft run
  this same preparation when the branch is not yet fully pushed,
  then create the pull request only after a confirmed push. The form
  stays locked throughout and retains its text on failure.
  Handled publication refusals keep their status on the creation form;
  only reported failures switch to Errors.
  Open and Draft append `↑<count>` when they will push, sharing the
  push button's commit count for a lone branch or branch count for a
  stack; the suffix disappears once the selected branch is pushed.
  The Worktree menu and Shift-Cmd-P use this same
  action. The rebase label includes the commits behind the default
  branch, and a newer base enables the action even when all local
  commits are already pushed. Sidebar changes to either remote count
  refresh the rebase facts. The button reads Pushed after success until
  the branch or its base moves again.
  An explicit reload takes precedence over a queued sidebar refresh.
  Refresh order is recorded before reading the stack, so a slow stack
  read cannot restart older branch facts after a newer reload finishes.
- **Signing.** Settings' Require signed commits (default on) makes
  rebases sign (`--force-rebase --gpg-sign` after a fetch); off, nothing
  signs or checks and nothing passes `--no-gpg-sign`. The combined action
  refreshes the signing and rebase facts before acting, so a commit
  amended since the last reading is signed in the same click. Push
  verifies the tip again before sending it. The signed rebase picks the
  branch's own remote ref, including a contributor's fork, when it is
  still an ancestor, the default branch is already integrated and every
  commit unique to the branch verifies, else origin/HEAD. The ancestor
  test keeps an amended branch out of that path (its pushed commit is a
  stale twin, not a parent). Signing checks both rebase attempts after
  allowing verification to settle. Each verification names the commit
  it checks. Push enables only if that commit is still the listed
  branch's tip. If a refresh starts during that final tip read, signing
  reads the tip again before continuing to push. A failed rebase retry
  invalidates its signature reading.
  A local rebase that hits unmerged entries leaves a conflict badge on
  the worktree after Git aborts, until its branch or base moves or a
  retry succeeds. A stack retry rebases onto a pinned commit and tracks
  the remote branch for badge expiry. A fetch inside the minute is
  reused (`gitFetchedAt`).
- **The same form edits an open pull request.** The pencil beside the
  browser button in the conversation's header puts the pull request's
  title and body into the creation form in the conversation's place, with the generate
  and reset buttons working as they do before opening and the labels
  left out, since those belong to the pull request itself. A body
  opened with the repository's template is taken apart again at the
  template's first line. When that line repeats, its occurrences in
  the template are counted back from the body's last match, so edited
  section text still matches and a closing separator cannot be
  mistaken for its start. Its boxes and sections are edited
  where they were filled in, and Save joins the two as opening did;
  a body without that opening is edited whole. Save sends
  `gh pr edit --title --body` and repaints
  the row and the pane from the caches, Cancel is the one discard.
  The form's draft is keyed by the pull request while it is edited,
  so a half-done edit survives a tab switch and never touches the
  draft of a pull request yet to open. What it is for is bringing a
  description up to date with what was actually pushed before the
  pull request merges. When the PR's local branch has one commit, a
  small borderless Reset button beside the title saves that commit's
  subject and body in one click, keeping the filled-in template. A
  checked opening box still identifies the template. If a repository
  template cannot be located in the PR body, Reset reports why and
  leaves the PR intact. It uses the same U-turn arrow as other reset
  controls. Hover highlights the arrow and adds a subtle circular fill
  within its existing bounds.
  A stack entry counts only its own commits.
- **The creation form** shows when the branch has no open pull request:
  title, body and template as fields, with drafts saved after typing
  has been quiet for 350 ms. Pending text is saved before leaving the
  form or quitting, and retains its original branch and pull request
  key. Cancelling an edit discards its pending save too.
  As soon as GitHub returns the URL, the form unlocks and selects
  the new pull request. Stack linking and closing-issue assignment
  continue in the background. If GitHub says the requested PR already
  exists, the form reads and selects that PR by number. Either result
  clears the submitted draft and preserves a newly selected branch's form.
  GitHub's closing issue references identify issues
  to assign to the authenticated user through `gh issue edit` with
  `--add-assignee @me`, preserving existing assignees. Issue URLs keep
  fork and cross-repository references pointed at their own repository.
  An initially empty reference list is read again after short delays,
  allowing GitHub to finish linking a newly created pull request.
  GitHub interprets closing keywords for PRs targeting the default
  branch. Assignment failures leave the new pull request open and
  report the failed follow-up without repeating creation.
  Untouched title and body defaults refresh from the latest commit
  messages when revisiting a branch, ignoring whitespace-only edits.
  The saved default distinguishes automatic text from meaningful
  edits, which preserve the whole description. Older drafts without
  that default are preserved until explicitly reset. Command-clicking
  Reset title and body pins future pushes without editing the PR.
  A cached selection resumes its pin refresh when the form template
  loads, even if the listing fails. Pinning reads the published head
  from GitHub and uses that revision's template independently of local
  edits. Later pushes from outside Sanductor count too.
  An in-app push supplies its own head until GitHub catches up.
  The stack parent or the PR's remote base determines the commit range.
  A single commit updates the PR only while its observed text still
  matches. The saved template identifies completed sections across
  pushes, even if the repository changes or removes their headings.
  If the pin had no template, the published commit can supply one.
  An uncertain match defers the reset.
  Command-click again to unpin. When a one-off reset is unavailable,
  the pin button toggles automatic updates directly.
  General settings can pin PR titles and bodies by default (off until
  enabled). Turning it off clears automatic pins across repositories
  and preserves individual pins and opt-outs. Settled automatic pins
  use the background summary interval to catch external pushes even
  on stack branches without a worktree. A push includes eligible PRs
  on other stack layers even if the user has never selected them.
  Pins without a known template recover the previous commit's template
  or the owner's inherited template before editing. An unavailable
  template lookup defers the edit.
  Labels come from `gh label list` once a day per repository through
  the store, forgotten by Refresh, since the form asked on every visit
  and a label-less repository on every reading; a pull request's own
  labels arrive with its summary rather than by a read of their own,
  which was a `gh pr view` per selection. An open conversation
  edits them with `gh pr edit --add-label`/`--remove-label`. The
  generate button drafts from the branch's commits through the
  on-device model and asks before replacing typed text. Fill template
  ticks the checklist and writes the AI disclosure from the session's
  model and effort. In the three-section template the body answers
  “What changed and why?” and defaults to the title for a commit
  without a body. Generate sends only the testing section of this
  template to the on-device model. Fill template uses “Local review
  and testing.” for an unanswered testing question. Both keep written
  answers and use the recorded session for the required disclosure.
  Without an agent or a written disclosure the box stays unticked.
  Editing and resetting keep those answers separate from the body.
  Agent panes record the agent and launch options in the
  worktree's local `.git` extended attributes on launch, checkout and
  commit. Git runs the post-checkout hook in the new worktree even when
  it belongs to another repository. The template can therefore disclose
  the creating agent after it exits and even if the child worktree has
  never run a session. The template is read from the working copy or,
  for sparse checkouts, from git. If neither has a template, the form
  uses the owner's public `.github` repository. The store shares that
  lookup across worktrees and remembers missing templates too.
  Committed files use
  `cat-file blob` so a missing literal path cannot become a pattern
  that returns unrelated content.
- **A stack rebases as one.** Rebasing any layer, the bottom included,
  restacks the whole stack and then prepares the selected entry and
  published branches bottom first. It fetches once and publishes the
  refs together, with a separate force-with-lease for each branch.
  A standalone push tries its known remote tip as the lease first. A
  stale lease takes the normal fetch and integration path.
  A push names each source as a commit and sets upstream tracking
  only for branches that need it, respecting `branch.autoSetupRebase`
  even in a single-branch clone. A successful send consumes its
  overwrite lease and records the commits once tracking setup
  finishes, including when setup fails.
  Waiting for Git leaves the main actor, local reads and operations in
  other repositories free. Conflicting writes in one repository queue.
  Queued pull requests are fixed: neither rebasing, signing nor
  pushing may change their branches. When a stack has queued members,
  those members and the branches beneath the last one stay untouched;
  only the branches above them can move. The first movable branch
  rebases onto the queued parent's remote tip, never origin's default
  branch. A lone queued branch waits until it leaves the queue.
  Readiness follows the shared queue cache even when no git ref moved,
  and actions refresh queue membership through the existing store.
  A queued pull request whose branch cannot be identified blocks
  rebasing, signing and pushing until its identity can be resolved.
  Publication includes updates to lower branches with open pull requests.
  Stack prefetch always reads branch-specific listings, including in Mine
  and Open, and notifies the model when publication eligibility changes.
  The single branch action restacks before pushing when a branch being
  published needs rebasing or signing. Unpublished work above it does
  not prevent a ready push. Lower branches without open pull requests
  must be pushed first; worktrees needed by the rebase must be available.
  Only one branch action runs at a time. Merge on any layer, the bottom
  included, is the stack's merge of that layer and
  everything below it, through the asynchronous merge API that also
  queues a lone pull request. Rebasing one
  layer on its own rewrote what the layers above fork from, and the
  stack derived afterwards no longer reached them. The combined branch
  action publishes the selected branch, those below it and higher
  branches with a remote branch. Higher branches without a remote
  branch stay local while earlier pull requests are opened and updated.
  Push counts, signature checks and restack blockers cover only
  those selected branches. Opening a pull request creates only the
  selected entry's pull request.
  Every local stack entry can be selected and drafted in PRs, even
  before lower branches are published. Sign and Push works from any
  published layer and updates the published stack, bottom first.
  Open and Draft wait until every lower branch has an open pull request,
  then prepare and push the selected branch.
- **Forks cannot publish stacks across repositories.** Local ancestry
  stays inspectable, with counts and twin selection using each
  branch's own remote. A stack containing a fork disables creation,
  restacking, stack pushes and stack merges, and the service refuses
  them before changing any branch. A lone fork branch keeps its usual
  signing, rebase and push actions. A branch tracking a local one
  (remote `.`, as `git branch --track` writes) belongs to origin: `.`
  means this repository, not a fork.
- **Stacks are derived, never recorded**: branches sharing a fork point
  beyond the default branch, ordered by where each forks; two branches
  at one commit are one entry and the name the remote knows wins.
  A stack is a line, so three branches parting at one commit (two
  sessions started on one branch) are a fork: a branch past it stays
  only on the checked-out branch's side. Two branches that have both
  moved on since they last met cannot say from ancestry which was cut
  from which, so the reflog's `Created from` entry decides: the
  checked-out branch's parent stays, and a branch cut from it or from
  another candidate drops out, so a parent never stacks on its child
  nor a child on its sibling. With no such entry (cut from `HEAD`,
  or expired), the other branch is read as the parent, and a fork
  whose shared branch has moved on stacks none of them rather than
  guess.
  Reading one needs no checkout (`git diff parent...branch`). The
  derivation is cached against one `for-each-ref` line (`StackCache`),
  remotes included, since a fetch that moves the default branch changes
  what a stack is. A tip already merged into the base shares no
  unmerged work with any branch, so its stack skips the ancestry scan.
  Concurrent panes share the derivation for the same worktree and ref
  snapshot. Within a derivation, branches with the same fork share its
  ancestry check against the default tip. Each distinct commit range
  is counted once. Linked worktrees share concurrent ref listings
  between fetches. The same snapshot identifies which published branch
  represents a checked-out branch at the same tip.
  Local status and diffs read the individual worktree and its index.
  The lists beside it, what a restack would move,
  what a push would send and what is unsigned, are read with it
  (`StackFacts`) and kept under the same line, in the metadata too,
  so the tab's questions cost one process while nothing has moved
  where they cost four readings and a process per branch each, and a
  relaunch derives nothing that has not moved where an empty cache
  re-derived every stack at every start; the sidebar's rota derives
  a worktree when the watcher saw something written under its
  repository's `.git` (where every ref lives, a linked worktree's
  included; an agent editing sources moves nothing), or the app moved
  it, and otherwise only at a long backstop, an hour for a lone
  branch. The Stack popover drops branches by name (remembered
  per worktree) and cuts new ones. Restacking derives the stack after
  fetching, so changed remote refs invalidate earlier readings, then
  records every tip and rebases bottom up with
  `--onto <parent> <recorded tip>`, signed. The bottom layer uses
  `origin/<default>` from the first attempt, falling back to the
  local default only when the remote ref is absent. The rebase button
  judges the stack against the same refs. Restacking skips a branch
  already in place and signed, from whichever entry asked. A stack
  push that integrates remote changes also replays each pushed child
  onto its moved parent, bounded by the parent's tip before the push.
  A stack can span worktrees: git will not check out a branch
  another worktree holds, so that branch is rebased (and rolled back),
  named, in its own worktree. Before anything moves, the restack
  refuses while its agent is not idle or done, and Rebase dims with the
  reason. Dirty worktrees are temporarily stashed, including untracked
  files, then restored with their staged state; integrating remote work
  before a push uses the same protection. A failed restack restores
  branches before applying those changes. Each push-time rebase reads
  the model's current busy worktrees after remote waits and fetches,
  before stashing or rebasing; a push needing no rebase remains available.
  This check does not lock out agent resumption, so activity can still
  change between the check and the rebase. Restore conflicts retain the
  stash with recovery instructions; existing user stashes stay untouched.
  Creating a branch at HEAD keeps changes in place without stashing.
  Push dims for those blockers
  only when branches being pushed need rebasing or signing and include
  the blocked worktree. Restacking stops when that worktree has switched
  branches by the time its turn comes. A failed bottom rebase retries
  once against a freshly fetched `origin/<default>` only when that
  ref has advanced from the recorded remote tip, the branch is unchanged
  and the aborted worktree is clean. Both replay bounds use the new remote
  tip, avoiding replay of upstream merge history from a stale base.
  Local default branches stay untouched, including unpushed commits.
  Upper layers keep their recorded parent tips. Recovery stays
  in the performance log; a failed retry reports both attempts and
  rolls the stack back. Each pull request opens against the branch
  below with both `--head` and `--base` named.
  After creation and on manual PR refresh, Sanductor derives the stack
  from current local ancestry. One branch-filtered GraphQL query checks
  open PR heads, bases and stack positions. If lower positions are
  missing, a stack read must confirm they merged. After a rebuild,
  one batched query checks the latest PR for each retained lower
  branch outside the registration. Links run in sequence per repository
  and retry a missing PR once. A matching stack costs no writes.
  The REST Stacks API appends new top layers together. An insertion,
  a different order or a wrong base inside the stack requires dissolving
  the registration, retargeting only incorrect bases and linking the
  same PRs bottom up.
  Ambiguous heads, conflicting stacks, missing members and queued PRs
  prevent destructive repairs. Background polling never relinks PRs.
  Stack merge uses the shared merge action after linking,
  offered only when every pull request below is mergeable, green and
  approved. Standing (`2/3`) measures the remote stack from GitHub's
  REST metadata when available, otherwise the cached pull request chain,
  and includes unpublished branches when the local stack is taller.
  The PR branch strip keeps local order when all layers are present
  and shows remote layers when a rebase separates their local histories.
  Selecting one opens its PR.
  The sidebar and PR pane exclude known forks and the repository's default
  branch from inferred PR chains. Matching head and base names identify
  a fork even when a cached PR has no head repository.
  Local rebase and push operations still use the worktree's derived stack.
- **One merge button shows whether merging is scheduled.**
  Standalone pull requests and stacks share the same button. It says
  "Automerge" or "Queued" from GitHub's reported state,
  with a tick and a click to cancel. Queue membership comes from the
  shared queue cache, separately from `autoMergeRequest`; enabling
  automerge does not mean queue admission. Otherwise `isReadyToMerge`
  (open, not a draft, mergeable, checks green, review approved or none
  required) selects Merge or Queue when ready and Automerge
  while waiting. Waiting standalone pull requests use `gh pr merge
  --auto`, omitting the merge method when a queue owns it. Requesting
  an asynchronous merge alone does not enable automerge.
  Stack automerge is rolling out without a documented API: a waiting
  stack says "Waiting" and explains why, while a ready stack
  still merges or queues through the shared merge action. Drafts say
  Ready, including in stacks. Cancellation remains available
  even when a stack is no longer ready. Labels stay one word,
  including while busy; hover help explains each action.
- **Merge completion comes from GitHub.** Direct merges
  submit `PUT /repos/{owner}/{repo}/pulls/{number}/merge` through
  `gh api`. The merge method there and on automerge is the first of a
  merge commit, rebase and squash that both the repository's settings
  and every ruleset on the base branch allow: one GraphQL read
  answers the settings and the base, and the branch's rules endpoint,
  which needs read access alone, answers the rulesets. A failed
  synchronous merge falls back once to the asynchronous `merge-async`
  endpoint, including stacks. Queue requests first use `gh pr merge`,
  falling back to `merge-async` only on failure. Neither queue attempt
  specifies a merge method: the queue owns it and the asynchronous
  API accepts `merge_method` only for direct merges. A successful CLI
  command is followed by a GitHub state check: a merged pull request or
  queue entry confirms completion, and enabled automerge confirms a
  pending request. An unconfirmed command falls back to the async API.
  The asynchronous API's default action honours the queue without
  bypassing rules. The fallback follows the returned UUID until GitHub
  confirms merging or queue admission, reports its failure reason or
  reaches a 30-second deadline. An existing pending request is followed
  the same way. Result checks slow while the window is hidden or on
  battery, with a final check after a sleep capped by the deadline.
  Failed result reads retain the last pending response and retry within
  that deadline, logging their diagnostics without resubmitting the
  merge. Confirmed failures stop immediately; a timeout says that the
  result is still unconfirmed.
  The usual poll reads requested or queued branches every minute
  and merge queues every half minute, slowing on battery or when the
  window is hidden. A requested merge keeps this cadence for up to an
  hour; queued pull requests keep it until they leave the queue. A
  stack request gives every branch through the selected layer this
  cadence.
  The poll fetches the remote refs on an observed merge. Worktree and
  session removal require an explicit cleanup or deletion action.
  Enabling and cancelling automerge use
  `gh pr merge`; leaving a queue uses `dequeuePullRequest`, since
  disabling automerge and removing a queued entry are separate actions.
  Conversations omits successful merges and lists all other queue
  removals below the PR description and above the reviews, newest first.
  Each entry credits `github-merge-queue` and shows its date, reason
  and copy button.
  The conversation reads GitHub's paginated removal history, so pushes,
  re-queuing and merging preserve earlier attempts. Copy queue feedback
  reads the check runs and statuses on each event's merge-group commit,
  even if the app missed the attempt. It copies failure names, links
  and available failed-step logs through the PR clipboard path. The
  Checks rollup continues to describe the PR head.
- **Last mile buttons** say what they copy: Reviews and Checks,
  each carrying the app's copy symbol inline and its count in the run
  the sidebar's arrows use (`Reviews ⎘3` as `Push ↑9`, the symbol the
  same `doc.on.doc` every copy button uses), and nothing to copy is
  the word alone, greyed out. Reviews copies unresolved conversations
  and findings from the latest review grouped per file, excluding threads
  already marked Resolve on push. Its count follows the same selection,
  and cancelling a pending mark includes the thread again. It is dimmed
  when neither is available (the count comes from the cached conversation,
  since no listing query carries it), with Cmd-click opening the pull
  request's files page,
  where a review comment is anchored and answered, and Shift-click
  opening it in the Browser tab. Option-click copies the loaded reviews
  before marking their open GitHub conversations Resolve on push and
  resolving their local and outside-diff findings immediately. The same
  copy and resolve action is available in the Reviews context menu.
  Failed copies leave findings unchanged. Local resolution sets the saved
  finding to resolved under the metadata lock, checking the review run
  still matches, so concurrent autofix cannot reopen a finding.
  Local persistence failures are reported by individual and bulk actions.
  Legacy reviews receive distinct run IDs when decoded and retain them
  when saved, so a replacement cannot match a previously copied review.
  Overlapping initial metadata loads return the winning cached copy,
  preserving one review identity for every caller.
  Pending marks and their indicators follow the PR URL across checkouts;
  existing marks and resolved findings stay unchanged. GitHub threads
  without a resolution ID stay open and report that conversations need
  refreshing before retrying. Each distinct failure is reported
  once per bulk action without preventing the remaining findings from
  being handled; closed PRs explain why their threads cannot be marked.
  Checks is one button for the
  finished failing Actions checks, counting the jobs it will copy,
  independently of unfinished jobs in the same run. Each job uses the
  same log reader as the checks view; cached summaries without check
  details fall back to `gh run view --log-failed`. The Checks button
  omits output confidently attributed to successful steps when a step
  failed. It keeps ambiguous boundary lines and diagnostic context.
  Individual jobs and Copy unfiltered feedback keep the full diagnostic
  log. Parsing and preparing large clipboard files run off the UI
  thread. Cmd opens the check in the browser and Shift in the Browser
  tab. Copying clears the clipboard before fetching logs. A newer
  copy takes precedence throughout fetching and preparation. In the
  fallback, a run still in progress has no whole-run log, so its
  already-failed jobs answer with their own
  (`--json jobs`, then `--job <id> --log-failed` each) rather than
  failing while the rest of the run decides; gh gates even a
  finished job's view behind the run, so a refused job falls back to
  the plain REST job log, named once in front since that log carries
  no job column, and a job with no log to give yet is skipped rather
  than fatal. A job counts as failed on its own conclusion or on any
  failed step, since a check goes red the moment a step does while
  the job runs on. A run that hands over nothing is skipped too, so
  what the other runs have is still copied, and only every run
  coming back empty is reported — in the app's own words, never gh's
  "still in progress", and never a claim that GitHub has no logs: it
  has them and streams them live on the web, so the message says
  that the API gives a job's log up only once the job has finished
  and links each failed job's page (the run's own address and the
  job's id, from `--json url,jobs`).
- **Cleanup after merge** runs when the user selects it. A merged
  worktree's context menu offers Move to Done to keep the checkout and
  its agent. Both sidebars show the green Done icon for that worktree.
  The choice survives relaunches, skips bulk cleanup and can
  be reversed from the same menu. It applies to that worktree, branch
  and pull request. A kept worktree with unfinished stack branches
  shows Partially merged even if its agent is idle or its merged PR
  has aged out of the sidebar. Working and blocked rows keep priority.
  The poll fetches on an observed open-to-merged transition so the local
  remote-tracking refs reflect the merge. Cleanup keeps dirty worktrees
  and branches with commits absent from the base. Before reporting
  unmerged commits in a linked worktree, cleanup fetches the remote
  default branch once and repeats its checks. A failed fetch leaves
  the worktree in place. When a PR merges
  before the rest of its stack, an orange stack icon marks the sidebar
  row. Its tooltip names the unfinished branches. Cleanup keeps the
  worktree and its session while another layer has outstanding commits
  or an open PR. On an observed merge the PR pane follows the next
  unfinished layer in stack order. The poll also switches the checkout
  when it still holds the merged tip, is clean and its agent is idle.
  Git refuses a switch to a branch already held by another worktree.
  The main checkout is
  brought level with origin (reset when it carries nothing local,
  signed rebase when it does). Each cleanup also sweeps merged local
  branches, excluding `main`, `master`, `trunk`, the base and branches
  checked out in any worktree. Cleanup branches, offered on repository
  headers and worktree rows, runs the same sweep against the default
  branch after refreshing stale remote refs, without switching branches
  or removing worktrees. Conditional `git update-ref -d` deletes
  only the verified tip, so concurrent commits survive and stale
  upstream refs cannot block deletion. Worktree ownership and ancestry
  against the current base are rechecked before deletion. Deletion and
  branch configuration removal share the repository's remote-operation
  queue with fork adoption and worktree creation. Changed tips and held
  branches are skipped silently; ref and config write failures are
  reported. External Git commands can still race the final checks.
  Host Git can unregister a clean worktree before it finishes deleting
  the files. The sandbox user then removes what it can. If the path
  survives both users' attempts, cleanup names it and reports that
  sudo is required. A refusal for a dirty or locked worktree leaves it
  in place.
  Optional branch and remote cleanup failures are reported separately
  and do not undo a successful worktree removal or its sidebar refresh.
  Delete worktree also deletes its branch, including unmerged work,
  after a dialog naming what is lost, listing a branch never compared
  with the default branch as unchecked rather than as nothing to lose.
  An already absent branch succeeds;
  other deletion failures are reported. Filesystem removal retries as the
  sandbox user only while the worktree directory still exists, preserving
  branch-deletion errors after it has gone. A repository is deleted
  from its header's context menu only when
  `RepositoryGroup.deletionBlocker` names nothing: no extra worktrees,
  running agent, uncommitted files or commits absent from origin's
  default branch. Being behind origin is safe. The service checks the
  rule again before removing the checkout from disk. If cleanup holds
  the main checkout when deletion is confirmed, Messages asks the user
  to retry after cleanup finishes. `RepositoryMenu` also copies
  `Repository.path` to the clipboard through Copy path.

### Sessions over time

- Closing a session closes the workspace (retrying when the polite
  close does not take) and records the deliberate close so automatic
  resumes leave the worktree alone. Reopening tries the recorded
  conversation, then the newest the worktree's transcripts name, then a
  fresh session, each attempt closing whatever holds the label first
  and never reusing a workspace: a resumed agent that exits at once
  looks like success, and a "fresh" start on an old workspace talks to
  a process whose files an upgrade deleted. herdr keeps sessions across
  app restarts, not across agent upgrades. Startup keeps checking when
  a snapshot temporarily omits the named pane; a liveness check only
  retries when the matching pane is reported finished. Sanductor
  remembers the conversation that actually started and clears the
  recorded ID when only a fresh session succeeds.
- While agents or shells run, `SleepInhibitor` defers idle sleep;
  sessions that died with sleep resume on wake.
- Every earlier conversation in a worktree is listed from its
  transcript directory and readable as a rendered log. When the
  worktree is gone, resume reuses its recorded path if it is a free
  direct child of the repository's worktree directory. Only then can
  `git worktree add --force` replace a stale registration, always
  with `-b` to preserve any surviving branch.
  The new branch starts from the usual default base.
  A different directory needs a copy of a per-directory transcript.
  Deleting a worktree keeps its conversations on the repository
  page: the recorded session names attribute orphaned transcript
  directories, and every directory under the repository's `worktrees`
  containers is scanned too.
- A live session can show its conversation in place of its terminal:
  the session strip's reader button swaps in the rendered log the
  conversations page uses. Reader follows the agent's newest transcript
  in the worktree. An explicit Codex resume takes precedence until a
  different conversation gets a later update in the worktree, as happens
  with `/new`. The list leaves the live transcript out. Reader keeps its
  rendered log and scroll position across terminal and worktree switches,
  then catches up with writes made while it was hidden.
  Both Mac views start with the newest 256 KiB of transcript. If that
  contains only bookkeeping or a partial record, they look back up to
  8 MiB for readable text. They lay out at most 24 recent entries
  totalling 16 KiB. The Mac measures these rows together so it can
  scroll directly to the end. The reply field keeps its place while
  the Reader is hidden. It is the default focus on macOS, so a drag in
  the newly visible transcript takes focus for selection and copying.
  The Mac app reserves one-time-code AutoFill for fields that request
  it. Focusing an ordinary reply otherwise made AppKit synchronously
  contact the AutoFill service before the conversation could paint.
  A longer final entry shows its ending. The log marks omitted
  history and Copy Last Reply retrieves the full answer.
  A saved selection loads once off the UI thread. For live sessions,
  `TranscriptTail` decodes only what was appended, woken by the file's
  own change events while the pane is on screen in a visible window,
  and a change in the agent's state looks for a newer transcript. A
  session with none yet is asked again on
  `RefreshCadence.transcriptDiscoverySeconds`: the agent creates the
  file, and a new worktree's directory with it, so nothing is there to
  watch. The iPhone reads the file size and latest 256 KiB over one
  SSH channel and follows appends from the same file position.
  A branch switch keeps the transcript for the same pane. A missing
  path prompts one sidebar read, then Reader opens automatically on
  publication. It shows up to three user turns, keeping at most
  256 KiB of text across 100 entries, even when an agent runs for a
  long time between prompts. The phone orders
  its live sessions by the Mac's status and latest event. Reader on
  either device accepts short single-line replies for the selected
  agent. Drafts live only in the native field, which clears when herdr
  confirms submission to that pane. The iPhone sidebar, terminal and
  Reader share a compact header. The transcript scrolls between the
  header and a separate reply row. The keyboard toggle and Send stay
  in place as focus changes. The field grows as text wraps and
  scrolls after four lines. It handles Return as a keyboard event.
  Pasted text goes through validation, so even a single pasted
  newline cannot send the draft. Hide Keyboard clears focus without
  sending or discarding the draft. Tapping the field or Show Keyboard
  resumes editing. Mac selections span prose and wrapped code blocks.
  Live readers wait for complete transcript records before displaying
  a reply and omit agent reasoning.
- Claude Code stores a typed prompt as plain text where every other
  message is a list of blocks; `TranscriptReader` reads both. Its
  command echoes, task notifications and compaction summaries are
  machinery, kept out of the log and the titles, told by their flags,
  a system source or the tags that wrap them; any other prompt that
  opens with a tag is the user's own.
- Transcripts live only in the disposable sandbox home, so each
  worktree's newest conversation is copied out (`ConversationBackup`)
  on close, on resume and hourly while running, to the host's private
  `~/.sanductor/conversations` directory, one file per worktree with an
  index beside it. Copies use streaming gzip at its fastest level,
  with atomic replacement and no changes to the agents' source files.
  Existing transcript and migration backups are compressed in the
  background after launch and daily thereafter.
  Failed compression keeps the original and cleans up temporary output;
  launch maintenance removes interrupted output older than a day.
  Transcripts and backups expire after 30 days without modification.
  Live sessions, files open by the sandbox user's processes and existing
  Git worktrees are protected; an existing main checkout alone does not
  prevent expiry. Unknown origins still expire by file age, rather than
  being kept forever.
  Agent adapters locate original Codex and Claude transcripts for the
  same maintenance; credentials, installed plugins and live databases
  are never pruned. Deletion rechecks each file's timestamp and size.
  A failed live-session or open-file listing postpones expiry.
  Migration archives get a 30-day grace period from first maintenance;
  protected conversations remain after the rest of the archive expires.
  Empty worktree backup directories expire after the same 30 days.
  Worktree deletion removes its ordinary backup immediately.
  Restore a compressed file with `gunzip -k <file.gz>`.
  Background backups never probe iCloud or Documents.
  Only the conversation is copied, never code.
- Host directories of your own list under a repository
  (`Worktree.isHostDirectory`), kept in the metadata as configuration,
  with the editor in the agent's pane and a menu of Copy path, Open in
  external editor, Forget, Fetch and fast-forward-only checkout.

## State and persistence

| Fact | Source of truth | The app's role |
|---|---|---|
| Session liveness, scrollback, agent state | herdr | observe via the launch shape |
| Code, branches, diffs, worktrees | git in the shared workspace | operate host-side, hardened |
| Conversation history | agent transcripts | read-only |
| Pull request, CI and review state | GitHub via `gh` | poll, cache with timestamps |
| Prompt history, per-repository settings, session names and resume ids, drafts, blockers, last sidebar snapshot | metadata store | sole owner |
| Window frame, display and fullscreen state | `UserDefaults` | sole owner |

The installed and development builds share a bundle identifier and
preferences. This keeps the two in sync, including edits made while
testing a development build.
The host keeps portable agent, review, font, sidebar and notification
preferences in an XML property list at `~/.sanductor/settings.plist`.
Move the file to a dotfiles checkout and symlink it back while the app
is closed. On launch the file supplies the preferences; changing one in
the app updates its entry. A private symlink can name a file directly in
the shared checkout. Notification sound paths and phone delivery choices
travel with it. Review imported host commands, signing, automatic PR
pinning and workspace paths in General settings before use.
Performance logging and pairing stay local.

Saved prompts, schedules, built-in prompt overrides and Work hours settings
live in `~/.sanductor/private/settings.plist`. The upgrade copies these entries
out of older dotfiles before removing them. Both signing modes use the same
local file, including existing symlinks. Entitled builds back up and
restore these settings through the user's private CloudKit database.
The Prompts pane shows the backup status.
Changes since the last successful backup merge by preference and prompt
ID. A new Mac keeps its unique prompts and restores the cloud copy of
matching entries. Development and Production have separate databases.
Imported schedules start paused. Review restored prompt overrides
in General. Launch claims and history stay local.

Daily maintenance retires GitHub and worktree display caches for entries
that have left the sidebar. Hook files keep just the latest event and
inactive event files expire after a week. Interrupted editor and iPhone
requests leave their spools after a day once nobody is waiting. Both
platforms keep up to 128 avatar images on disk for up to 30 days.

The window's own shape is stored independently.
`WindowConfigurator` keeps the frame, the display it was on and whether
it was fullscreen in `UserDefaults`. AppKit's frame autosave is not
used: SwiftUI names it when it makes the window and restores that entry
before the configurator runs, refuses the app a name of its own, and
since Monterey its restoration moves a window that was on a second
display to the main one, keeping where it sat within that screen, so the
window came back the right size in the wrong place however it was
stored. The configurator clears the name, so AppKit writes nothing more
under it, and sets the frame over whatever was restored: once as the
window is configured, so nothing shows at a default size, and again once
the window is really on a screen, since a frame set before then is
constrained to the main display. The window is invisible until that
second set, so it is never seen on the main display first, and a window
that never reports itself on a screen is shown where it is after a
couple of seconds rather than left invisible. Only then is the window
moved onto its display, brought onto a screen that exists if the one it
was left on has gone, and put into fullscreen, and only then are its
moves recorded, once each drag or resize pauses rather than per step.

Historical `agentide--` session labels remain recognisable for archived
conversations; new sessions always use `sanductor--`.
Git remote cleanup also recognises the old `agentide-created-url`
ownership marker; newly created remotes use `sanductor-created-url`.
On first launch, the Mac closes the old app gracefully, then copies
missing files from `~/.agentide` and the old Application Support
folder before constructing models or loading metadata. Existing
Sanductor files and preferences win. The old private directory is
retained as a backup and replaced with a compatibility symlink, so
old editor paths keep working. A completion marker is saved only after
a successful migration, and interrupted copies can be retried.
Startup shows progress and retries a failed migration before offering
Retry; it never continues with an empty replacement state.
Each retry closes AgentIDE again, even if private state was already
copied before sandbox preparation failed.

Sandbox preparation copies old shared files without overwriting new
ones and aliases the old herdr session directories under the new names,
so running agents survive the rename. These operations run as the
sandbox user through the existing launcher. The payload uses explicit
command separators and braced variables to survive sudo's login shell,
which removes escaped line breaks and expands bare variables early.
The system rsync copies missing files without changing existing files
or directory metadata, so retries do not fail on files already copied.
Old prompt paths remain intact. Managed legacy hooks forward to the
new notifier.

The metadata store is `~/Library/Application Support/Sanductor/state.json`,
outside the shared workspace so agents can neither read nor corrupt it.
Deleting it loses settings and the attribution of conversations to
deleted worktrees. Rules:

- A write first requires a successful decode of any existing metadata.
  Every change goes through the metadata store, which loads, changes
  and saves under one lock. Load-modify-save on a copy silently erased
  concurrent writes.
- One decoded copy stays in memory; loads after the first are
  dictionary reads. A save equal to memory writes nothing.
- Dated caches age out at a week beside their count caps.
- First paint reads only this file and the pull request store's caches:
  the sidebar, selection and every pane paint before anything is read,
  models paint from cache in their initialisers, and the review, editor
  and pull request surfaces stay mounted across tab switches. Only what
  herdr owns arrives late, and a row the cache says had an agent waits
  for herdr rather than claiming its session ended.

### Environment and the shared workspace

Two directories in the shared workspace are the app's own: `user/`, the
template sandvault syncs into the sandbox home, where the agent hooks
live and where your keys and shell configuration go, and `sanductor/`,
holding prompts, hook events and `session-defaults`, which remembers
what the new session form and `sanductor new` last chose. Every refresh
also publishes the Repositories and Worktrees directories there, as
Settings resolves them (`repositories-directory`,
`worktrees-directory`), since only the host user can read Settings; the
command falls back to the shared workspace's own directories when they
are missing or empty, and the app never reads them back. A location
outside the shared workspace is published empty: setup already reports
it and no agent launches there, so the command keeps to the defaults
rather than making worktrees nothing can run in. A path holding a
newline cannot be a line of either published file, so it is left out,
and a refresh that would write what is already there writes nothing. The
sandbox can write `sanductor/`, so the app reads and replaces
`session-defaults` and `host-directories` as a `SandboxFile`, as it
reads an autofix result: the directory and the file are opened without
following links, anything but a regular file with one name counts as
absent, and the new contents are renamed over the name. Read through a
planted link, the merge would have published a host-only file where the
sandbox reads. The app also keeps `[worktrees] directory` in herdr's own
configuration pointed at its layout, so `herdr worktree create` lands
where the sidebar looks.

The old `AGENTIDE` and `AGENTIDE_*` environment names remain accepted.
Canonical names take precedence, including explicitly empty values;
using a legacy fallback prints a deprecation warning to stderr without
printing its value. Shell panes also export the old editor flags so
existing shell configuration continues to work. Developer scripts and
performance logging use the same fallback rules.

The variables shell files and scripts can read or set:

| Variable | Set by | Meaning |
|---|---|---|
| `SANDUCTOR` | the app, in shell panes | `1`, so shell files know they are inside the app |
| `SHARED_WORKSPACE` | you, for remote logins | the shared workspace `sanductor` reads, when a login did not inherit it |
| `HERDR_SESSION` | your shell configuration | the herdr session name, `sanductor` for the installed app |
| `SANDUCTOR_SESSION` | the app, per pane | the session's label, which the agent hooks attribute events by |
| `SANDUCTOR_EDITS` | the app, in shell panes | where `sanductor --wait` spools the edit it is waiting on |
| `SANDUCTOR_COLOR` | you | forces colour in `sanductor`'s output where no terminal is detected |
| `SANDUCTOR_PERFORMANCE_LOG` | you | turns the performance log on, as `script/performance-log on` does |
| `SANDUCTOR_DEVELOPMENT_TEAM` | you, running `script/build`, `script/install` or `script/test` | the Apple team id: `script/build` signs the app for iCloud with it, which iPhone alerts need, and `script/test` signs the app and the App Intents runner alike, which the framework requires; unset, `script/build` uses the team `script/signing` finds, while `script/test` skips the bundle; set empty, builds stay ad hoc |
| `SANDUCTOR_DEVELOPER_ID_PROFILE` | CI and releases running `script/package` | the required base64 encoded Developer ID provisioning profile for Sanductor's iCloud container |
| `SANDUCTOR_SKIP_INTENT_TESTS` | you, running `script/test` | leaves the App Intents bundle out even with a team set |
| `SANDUCTOR_DRY_RUN` | you, running `sanductor new` | prints what it would make, or ask the app for, instead of doing it |

### From a phone

The `Sanductor-iOS` target is a thin SwiftUI shell in `iOSApp`, sharing
Domain, the herdr protocol and common UI controls with the Mac. Its SSH
adapter uses SwiftNIO SSH with a device-generated Ed25519 key held in
Keychain. The device identity is added without updating an existing key;
concurrent creators read the stored key after a duplicate-item response.
Host keys are confirmed on first use and pinned per host and
port; a changed key never reconnects automatically.
Channel closure fails pending authentication with public-key installation
guidance even when NIOSSH consumes the inactive event, so the authentication
timeout cannot leave the phone connecting indefinitely.
Successful authentication and earlier host-key errors keep their result.
The SSH client and its tests await SwiftNIO futures through a checked
continuation. Thread Sanitizer caught a race in the unsafe continuation
used by `EventLoopFuture.get()` during authentication teardown.
The iPhone icon uses the Mac's terminal artwork without the desktop
icon's outer padding, so iOS applies its own mask without an extra border.
The shared app icon catalogue uses the supported Mac size slots and an
iOS universal image; legacy Mac slots do not accept dark or tinted
appearances. Both platforms' catalogues compile without warnings in
the project regression tests.
Phone interface typography follows system text styles and Dynamic Type,
with monospaced branch names. The terminal uses the system monospaced
font at 13 points before Dynamic Type scaling, matching the Mac default;
Settings can change only its base size. Other saved font overrides are
ignored.
Connection settings save home and optional away addresses and ports,
sharing the sandbox username and herdr session. Automatic tries home
first with a one-second timeout, then away on a transport failure;
Home and Away can also be selected explicitly. It reevaluates on reconnect,
without reading Wi-Fi names or requesting location access. Existing
single-address settings become the home endpoint. Authentication and
host-key failures stop recovery rather than trying another address, and
pins remain separate for each host and port. Progress and trust prompts
name the endpoint being contacted. The `sandvault-` prefix stays fixed;
a menu selects `sanductor` for the installed Mac app or
`sanductor-dev` for development builds. Network errors name the destination
and give actionable guidance for permissions, DNS, refusal and timeouts.
Validation, connections, host-key pins and diagnostics share a host value
with surrounding whitespace removed.
After authentication the companion checks the installed command's
capabilities before requesting repositories or creating worktrees;
an older editor shim must never turn a command into an edit request.
The help probe reads output even when the command exits unsuccessfully,
so missing and older Mac builds receive the same installation guidance.

One SSH connection carries separate command channels for snapshots,
events, session creation and the selected pane's terminal stream. The
phone subscribes to herdr events and refreshes authoritative snapshots,
including after reconnecting. Activity subscriptions name each current
pane and are replaced when that list changes, followed by another
snapshot. A pane-list change during subscription opening discards that
channel and subscribes again with the latest panes before reading events.
Only existing repositories are offered. The repository list hides those
without sessions; the top new-session menu still offers every repository.
Repository and Status use the same compact row insets without separators.
PR links share the repository and agent detail line, with closely spaced
badges and the state expressed by its icon and accessibility label.
The sidebar and selected session show the Mac's stack icon and position,
including for unpublished branches. The snapshot carries the position
and height for stacked worktrees. A branch switch hides the old badge.
Merged and partially merged sessions carry the same purple merge and
orange stack icons as on the Mac.
The session and PR link remain separate touch targets.
The Mac publishes each Autofix phase change to the iPhone sidebar as it
happens, including for local-only loops. Both show the same static
watching, preparing and fixing symbols. Older Mac snapshots that only
report a running loop show the watching symbol.
Repository headers show owner/repository names, with the Mac's primary
title colour, secondary count and adjacent primary-coloured plus for
session creation.
The whole header is a touch target at least 44 points high, with a
44-by-44-point Liquid Glass circle around the body-sized plus and
20-point avatars that scale with the headline's Dynamic Type size.
Both platforms' plus icons use the same primary colour as the Mac's
disclosure caret. Settings presentation is separate from the session
list so opening it does not rebuild that list.
The Mac publishes repository owners and ordered worktree paths to
`sanductor/sidebar-sanductor.json` or `sidebar-sanductor-dev.json` in the
shared workspace, only when that projection changes. The phone reads it
on connection and manual refresh, orders known repositories and worktrees
accordingly and keeps new or unlisted sessions accessible. Without a
snapshot it retains the sessions-first listing. This optional snapshot
never grants access to repositories absent from the command's listing.
Worktree entries and paths include only visible worktrees with live herdr
panes; repository identity and visibility remain available for the
new-session picker.
Both platforms share `OwnerAvatar` and its per-owner memory and disk
cache with the new-session menu and the iPhone's new-session repository
row. The iPhone's agent picker uses text-sized marks with extra space
before the agent name, scaling with Dynamic Type.
The Mac's picker gives monochrome agent marks the primary foreground
colour so they stay visible on light and dark backgrounds.
Menus preload avatars before opening
and use native image labels. Avatars load from GitHub's public
`/<owner>.png?size=64` endpoint without credentials, falling back to a
folder when unavailable; no host GitHub access or additional sandbox
privileges are involved.
Transport failures leave an owner eligible for the next avatar load;
HTTP misses and undecodable images are cached for the process lifetime.
Rows share the Mac sidebar's `AgentIcon`, `SessionStatusIcon` and Git
change summaries. A batched request computes the branch name, local
upstream counts and dirty flag on the Mac for each distinct pane
directory. That Git response contains only those four fields, in request order;
filenames, file records and repeated directory paths stay off the wire.
Each response row stays the same size regardless of how many files
changed. Failed Git readings leave an empty row so other worktrees
remain available. `GitWorktreeStatus` shares the resulting values and
display summary with the desktop. Reads avoid
optional index locks and filesystem-monitor hooks, never fetch or call
GitHub and need no additional sandbox privileges. They refresh on
connection, manual refresh and changes to a pane's agent or activity;
unchanged panes reuse the last result. Detached heads use the worktree
directory name, as on the Mac. Session labels and herdr IDs remain
internal. Repository counts count worktrees with sessions. Status mode
reads the host-provided PR classification and blockers through the shared
sidebar snapshot; it never queries GitHub inside the sandbox. Host-only
feedback-loop and load state are not inferred.
The same projection includes a PR link, state, check rollup, review
decision and conflicts for public and private repositories alike, using
the Mac's existing authenticated readings and sidebar classification.
Read-only private metadata may cross SSH; GitHub credentials and authority
to perform GitHub writes may not. The shared snapshot is not an integrity
boundary:
agents can alter displayed status, which never authorises a GitHub action.
No GitHub token is copied into the sandbox or stored by the phone.
The SSH login authorises access to this metadata; viewing it requires no
separate GitHub sign-in on the phone.
Pull request descriptions, review conversations and CI logs stay on the
Mac.
Phone rows and the selected terminal first try opening the HTTPS PR link
as a Universal Link in its installed app, then fall back to the browser
if iOS cannot open it there. GitHub Mobile must have Universal Links
enabled; Sanductor honours that system preference.
GitHub uses its own phone or browser sign-in for private repositories;
that sign-in grants Sanductor no credentials or additional capabilities.
The projection remains the last Mac reading until refreshed, and a live
branch switch hides a PR belonging to the previous branch. Older snapshots
without PR details remain readable. Status icons are shared with the Mac.
Open PRs with known conflicts carry the conflict field and show the Mac's
conflict badge, with its rebase guidance available to accessibility.
Other mergeability values are omitted, and older snapshots without the
field remain readable. The phone follows atomic replacements of the
sidebar file over SSH, so a new PR event or transcript reaches the
visible view even when the agent is idle.
Repository listings omit symlinked aliases, matching the desktop and
creation's physical-path check. Creation accepts listed names, including
spaces and non-ASCII characters, but rejects path separators and traversal.
The command composes decomposed accents before filtering session labels.
Creation uses the installed
`sanductor new` command's non-interactive interface, retaining its
worktree, prompt and agent-launch rules, and decodes only the returned
root pane's ID. That ID confirms creation even if the following listing
fails or the phone disconnects; the creation sheet closes to avoid
inviting another launch.
Requests are not replayed after an ambiguous connection failure.

The selected terminal uses the same JSON frames and commands as the Mac
through SwiftTerm's UIKit view. Its palette follows the phone's system
appearance automatically, including changes during a session.
The phone's keyboard accessory keeps Escape, Tab, up/down and Return
beside the keypad toggle and Hide Keyboard. Codex also gets an Answer
question button in this main row, sending Shift-Left to open queued
questions without submitting the draft. Claude's questions open directly
and use the existing arrows and Return. Hiding the keyboard
leaves terminal control and the draft intact; tapping the terminal
shows it again. Its initial frame has the same non-zero height as its
fitted layout so UIKit reserves the accessory row before presenting it.
The expanded keypad replaces function and symbol rows with line and
word editing, history search, question selection and agent actions.
Queue sends Tab to Codex and Return to Claude; Send now sends Return
to Codex and Ctrl-X Ctrl-S to Claude, avoiding extended-key negotiation.
Clear line sends Ctrl-A then Ctrl-K and never interrupts or exits an
agent; Ctrl-U deletes to the line start and Ctrl-Y restores cut text.
These are the agents' default bindings; custom keymaps can change them.
Ctrl and Shift apply to the next key and combine for modified arrows.
It replaces SwiftTerm's accessory and symbol keyboard through their
public view properties; input still uses SwiftTerm's sender. Keys send once on
semantic activation, including assistive controls; physical touches send
immediately and only held arrows repeat. Mouse reporting has no
toggle because herdr's frames omit the remote mouse modes; swipes keep
scrolling through herdr. Swipes preserve fractional lines and flicks
continue at UIKit’s normal deceleration rate, paced by display frames.
Touching, typing, leaving the terminal or backgrounding stops momentum.
Attaching takes control; leaving the pane releases it without stopping
the agent. App switches retain an established SSH connection, its event
subscription and the selected terminal controller. Returning reuses them
without reattaching or changing the terminal's identity. An incomplete
connection attempt is still cancelled on backgrounding. iOS can suspend
the app or close its sockets; interrupted connections use the existing
automatic recovery. A displaced Mac
controller waits for a user to return rather than automatically fighting
the phone for control. Its terminal is dimmed behind a prominent blue
**Take control** button, which reattaches without
losing the eventual process-exit notification; either reattach action
clears the handoff state. The phone also keeps its last terminal screen
visible during handoff, dimmed behind a rounded card when a frame has
arrived. The message names another device, which may be a Mac or another
phone. Handoff dismisses the keyboard and stops input and scrolling until
control is reclaimed. The phone retries interrupted connections and
remembers a successful connection across foregrounding and app restarts.
Returning to an established connection refreshes repository names and
the Mac’s sidebar projection without reattaching the terminal.
Fetch and push rename notices trigger a non-recursive `ls-remote`
confirmation against the selected URL before repairing the GitHub remote.
Submodule redirects cannot rewrite the parent’s remote, and repairs keep
its transport and unrelated fork destinations. The updated remote feeds
the Mac and phone sidebar names on their next refresh.
The desktop's review, editor, full GitHub and historical-conversation
surfaces are outside this companion's scope. The main screen keeps
Settings and Connect or Disconnect at the top left in separate native
glass buttons, with a fixed toolbar spacer between them. The new-session
menu is alone at the top right in both sidebar modes.
Connect is blue on the disconnected page;
Disconnect keeps its neutral colour. The disconnected page shows only
its title and instruction, with the Connect icon inline. An explicit
disconnect clears the selection and the saved connection state, so
returning to the app stays disconnected
until the user chooses Connect. Host-key messages take precedence over
the generic disconnected page. A failed connection does not enable
automatic reconnection on the next visit.

#### Alerts on the iPhone

The phone keeps no connection while it is in the background, and the
project runs no server, so the Mac's alerts travel through CloudKit in
the user's own private database (`SanductorCloud`). The host app does
every write: the sandbox user has no iCloud account, so an agent can
neither send an alert nor read one. Settings → Notifications adds a
Send to iPhone toggle to each event, off by default. The Mac sends an
alert it would post anyway (a finished turn, input needed, autofix
finishing or needing attention), only outside silenced working hours
and only while its user is away: the screen locked, the display asleep
or no input for five minutes, read when the alert fires rather than
watched. Sending does not depend on the Mac's own banner toggle.
Beside each toggle, Send Test saves that kind's alert at once, away or
not, and reports the outcome in Settings. Its path is empty, naming no
worktree, so tapping it only opens the app. It arrives once the phone
has connected since the toggle went on, since only then does the phone
subscribe to that kind.

Each alert saves one `AgentNotification` record per worktree, event kind
and UTC day. New alerts cannot reuse a record selected for expiry.
Both apps sweep delivered notifications and private alert records older
than seven days, including records created by earlier releases. The
window lets another phone open the same alert. The settings archive and
subscriptions have separate lifetimes. The phone's subscriptions fire on
both creation and update. A record carries the alert's title and body,
worktree path and herdr session. CloudKit's modification time says when
it was sent. Saves overwrite without reading first and are tried twice
before the Messages pane hears of a failure. Alert text is what the Mac's own banner says, which is stored
in iCloud unencrypted, since CloudKit builds the alert from plain
fields; advisory sessions already use neutral branch names.

The phone learns what the Mac sends from `phone-notify-done` and
`phone-notify-blocked` in `session-defaults`, published with the other
session choices and true only when the Mac's toggle is on and the build
can reach iCloud. Its Settings show a receive toggle per event, on by
default and disabled while the connected Mac is known not to send it.
Whenever the wanted set changes, the phone asks for notification
permission, registers for remote notifications and saves one query
subscription per wanted kind (`agent-done`, `agent-blocked`), deleting
the other. Changes run one at a time and a superseded one is skipped,
since an earlier save landing after a later delete would leave iCloud
sending what was turned off. Subscriptions belong to the iCloud
account, so the choice covers every phone signed into it. Until the
Mac's choices have been read the phone changes nothing. Tapping an
alert reads its record from iCloud, since an alert's copy of a long
path may be cut short, under a spinner covering the app, retrying
twice while iCloud is briefly unreachable and saying so in Settings if
the read still fails. A later tap cancels an earlier read, so the
older alert cannot win by finishing last. If the alert came from the
herdr session chosen when the session list holds its worktree, it
selects that worktree's pane; otherwise the app opens without changing
the selection. A new tap also drops any worktree an earlier alert is
still waiting for. Alerts also show while the app is in front.

Both apps name the container `iCloud.<bundle identifier>`. Local
builds use its Development environment and releases its Production
one, since CloudKit pushes each environment's alerts only through the
matching push service and an iPhone app run from Xcode registers with
the development one: the Mac's `App/Sanductor-iCloud.entitlements`
says Development and `script/package` sets Production, while the
iPhone target follows its configuration, Debug Development and Release
(TestFlight) Production. A local build therefore relays only to a
local build and a release only to a release. The iPhone
target always carries its iCloud and push entitlements, so building it
needs a paid team. The Mac's ad hoc build has neither, and `CKContainer`
traps without its entitlement, so the Mac checks its own signature
(`SecTaskCopyValueForEntitlement`) before touching CloudKit, and its
Settings explain the missing signing instead of offering the toggles.
The team lives in no committed file. `script/signing` reads it from
the gitignored `Signing.xcconfig`, first writing that file when it is
missing from Xcode's provisioning profiles for
`com.mikemcquaid.Sanductor` (under `~/Library/Developer/Xcode/UserData`
or, before Xcode 16, `~/Library/MobileDevice`), but only when they name
exactly one team; several print each and leave the choice to the user.
It reads each profile's `TeamIdentifier`, not its App ID's prefix,
which a legacy App ID may keep from before teams had their own.
A profile proves the team may provision the identifier where a
certificate does not, so a contributor whose only certificate belongs
to another team keeps building ad hoc rather than failing to provision.
The version xcconfig includes the file optionally, so Xcode's
iPhone builds take the same team, and `script/bootstrap` and
`script/build` both run it, outside the sandbox only, which must not
touch keychains or the host's profiles. `script/build` signs for iCloud with
`App/Sanductor-iCloud.entitlements` whenever a team is found;
`SANDUCTOR_DEVELOPMENT_TEAM` names another, or keeps the build ad hoc
when set empty. A checkout without such a profile stays ad hoc.
`script/package` requires `SANDUCTOR_DEVELOPER_ID_PROFILE` to sign
the downloadable Mac app for the Production CloudKit environment.

Sessions are reachable over SSH as the sandbox user; the
[iPhone setup instructions](README.md#-iphone-companion) cover building,
installing the public key, naming the shared workspace and connecting.

Aliasing the command in the sandbox user's shell configuration also
names the session:

```bash
alias an='/Applications/Sanductor.app/Contents/Resources/bin/sanductor new'
export HERDR_SESSION=sanductor
```

Connecting as `sandvault-<you>` and running `herdr` presents every agent
workspace in one attach, so a session steered from the phone is the same
session.

Owner avatars cache per owner under `Application Support/Sanductor/Avatars`;
a failed fetch is silent. The performance log
(`<workspace>/tmp/sanductor/performance.log`, off by default, on with
`script/performance-log on`) records every process, `gh` call and cache
hit or miss; tests point it into the scratch directory. While it is on, every
message the Messages pane shows is also appended to `messages.log`
beside it: the pane does not survive a relaunch, and a fault worth
relaunching for is exactly what needs reading afterwards. A client that
exits before drawing (a stale pane target after a herdr restart, say)
shows its diagnostic in the terminal immediately; the Messages pane
withholds it until another attach fails. Reattach in
the pane's menu or the session strip discards the client and attaches
afresh by hand. Blank or quiet terminals have no deadline, automatic
reattach or warning: screen contents cannot establish a connection
failure. An explicit takeover event alone shows the device handoff
message and Take control action; reattaching clears that message.
A size herdr was already told is not sent again: the attach and the
terminal's own size callback both said the same size, and herdr 0.8.2
dropped the repaint after that transient pair (0.9.0 says it repaints
after transient resizes).

## Security model

1. **Host to sandbox**: the sudoers surface is exactly `/bin/zsh`,
   `/usr/bin/env` and `/usr/bin/true` as the sandbox user (plus root
   teardown the app never uses).
2. **Sandbox to network**: an opted-in middle-pane agent can read the
   repositories the user selected on GitHub. Agent settings deny
   `git push`.
3. **App to GitHub**: `gh`'s own credentials, read by `gh` alone, never
   in any launch environment.
4. **Host to guest-written data** (P7): every host git invocation goes
   through `GitClient`, which prepends `-c core.fsmonitor=false
   -c core.sshCommand=/usr/bin/ssh -c core.hooksPath=/dev/null
   -c core.pager=cat -c protocol.ext.allow=never`. Raw `git` outside it
   is banned. `core.sshCommand` names ssh rather than being blanked:
   an empty value is the empty command, which git forks. Before each
   operation the client checks the effective local and worktree
   configuration, including included files. Program settings such as
   filters, filesystem monitor hooks and signing helpers belong in
   the host user's global Git configuration, including an SSH signer
   such as 1Password. A repository may use a Git boolean for its
   filesystem monitor. Host commands still disable it. Host Git and
   the Git children of gh skip file hooks and disable configured hooks
   by event in command scope. This also covers hooks added after the
   configuration check. Automatic Git maintenance is disabled for these
   commands so garbage collection cannot start a recent-objects hook.
   The cask, `Brewfile` and CI jobs install Homebrew Git.
   Sanductor prefers Homebrew Git and uses the system Git when it can
   safely suppress hooks. A refused origin
   lookup preserves the original error and leaves the remote-name cache
   untouched. The sidebar and Review pane identify the setting and the
   file that defines it, including worktree and included files. Review
   can reveal the file in Finder so the user can edit it and refresh.
   The same check applies to `gh` in a worktree, which
   passes these settings to its Git children. Git reads the shared
   configuration again when the requested operation starts, so a
   concurrent writer can still replace it in between.
5. **Transcripts**: sandvault applies inheriting group-read ACLs; the
   app relies on read and never widens it.
6. **iCloud**: the host writes private settings and alerts into the user's
   private database; the sandbox user has no iCloud account. Alert
   text is the Mac banner's own and is not end-to-end encrypted.

The embedded browser uses the shared persistent data store so a GitHub
login survives restarts; it holds no app state and no token.

Never: modify sudoers or the profile; run credentialled commands inside
the sandbox with the host account’s credentials; store the Keychain or
app-critical state in the shared workspace; execute agent-suggested
commands as the host user without an explicit action; bypass
`GitClient`; widen transcript ACLs. A prompt that explicitly references
a named secret shares its value through the session’s prompt file.

## Dependencies and toolchain

Admission rule: more than 1,000 GitHub stars and a stable release in
2026, or a recorded exception for an official language or project
organisation.
The [dependency review](docs/dependencies.md) compares Markdown renderers,
package activity and measured release size and build costs.

| Package | Role | Note |
|---|---|---|
| SwiftTerm | terminal emulator views | We disable non-Apple graphics dependencies. Scripts pass `-skipPackagePluginValidation` for the build plugin. |
| swift-nio, swift-nio-ssh | SSH transport | Apple-maintained packages. App and test code use CryptoKit directly. NIOSSH brings in Swift Crypto. |
| swift-markdown | markdown parsing | swiftlang exception |
| Textual | native Markdown rendering and GitHub style | approved exception to the star threshold. The `sanductor` branch of [our fork](https://github.com/MikeMcQuaid/textual) includes rich copying. Both apps disable maths. |
| SwiftSoup | HTML fragments in Markdown | native parsing of nested review disclosures and formatting |
| swift-tree-sitter | highlighting runtime | official-organisation exception, pinned to a published release |
| tree-sitter-* grammars | highlighting | Prefer release tags, including alex-pinkus's generated Swift parser. Ruby tracks `master` for the heredoc scanner fix, locked in `Package.resolved`. Python 0.23.6 and CSS 0.23.2 stay on working revisions because 0.25.0 omits their scanners. PHP pins the 0.26.0 commit because Xcode can have the commit without its tag. |

System frameworks (WebKit, UserNotifications, FSEvents, Network and
FoundationModels, weak-linked because CI's runner OS lacks it) and
runtime tools (herdr via Homebrew, never linked) sit outside the table.
No updater of its own: releases ship as the `sanductor` Homebrew cask,
and `brew upgrade` is the updater.

Toolchain: Xcode 27.2 or later, Swift 6.4, SwiftLint and SwiftFormat
with every rule enabled (per-line disables with a reason). Scripts:
`bootstrap`, `package-pins`, `build`, `install`, `zip`, `package`,
`test`, `analyze`, `style [--fix]`, `performance-log` and `attach
[workspace]`;
see AGENTS.md. Sandboxed builds gate on `SV_SESSION_ID` and disable
SwiftPM's sandbox. SwiftTerm embeds its Metal shaders in Swift and
compiles them at runtime, so Mac and iPhone builds need no separate
Metal toolchain.
Scripted SwiftPM builds also omit the
debugger-attach entitlement:
Swift 6.4 otherwise tries to sign SwiftTerm's resource-only bundle as
an executable and warns about a missing build-graph node. Interactive
Xcode builds retain their debugging entitlements.
`bootstrap`, builds, tests and analysis prepare Xcode's workspace
from the committed `Package.resolved`, including in the sandbox.
SwiftPM hashes the root manifest for `originHash`. Xcode's only
direct dependency is the local package at `.`, so it hashes the
checkout's absolute path. `script/package-pins` sets that hash in
the workspace copy so opening the project uses the pinned commits
without resolving release tags again. The copy stays readable by
the host after a sandbox build. Unchanged pins keep their timestamp.
On the host, `script/build` resolves the iPhone scheme in Xcode's
default package directory before building the Mac app with the
separate checkouts in `.build`.
User-specific Xcode state stays ignored.
Builds, tests and analysis require those pinned versions,
so pull requests and main use the same dependencies with warm or cold
caches.
Scripted Xcode builds pass `ARCHS=arm64` for the whole build graph:
the app project's setting alone leaves package dependencies building
unused Intel slices in Release.
The Xcode project enables dead-code stripping, user-script sandboxing
and generates Swift asset extensions and string catalogue symbols in
both configurations.
It has no shell build phases needing input or output declarations;
version generation runs before Xcode, and SwiftTerm's package plugin
keeps the sandbox workaround described in AGENTS.md.

Every first-party Swift target, including tests, treats warnings as
errors and enables strict memory safety alongside Swift 6's complete
concurrency checking. Unsafe interoperation is acknowledged at its
smallest boundary: AppKit's unowned references stay on the main actor,
C pointers stay within their owners' lifetimes and format arguments
match their fixed format strings. Xcode enables compiler, linker and
supported Clang analyser diagnostics, runs the analyser during builds
and fails on its findings. Dependencies keep their own compiler settings.
Style checks fail when any step fails, including a missing tool.
`script/style` limits README's Features section to ten bullets and its
whole Markdown source to 180 lines after `fold -s -w 72`, including blank
lines, locally and in CI. The file keeps one sentence per line; wrapping
is only for counting. Implementation details belong here.
After applying fixes, both Swift linters check the resulting files.
Workflow linting uses zizmor's strict collection, so an unreadable or
invalid workflow cannot silently escape the checks.

`script/analyze` builds the Mac and iPhone simulator schemes on the
host, keeping their compiler logs separate and sharing both schemes'
indexes with Periphery through its supported generic configuration,
including the generated product plists and test target names. Analysis
converts copies of the product plists to XML for Periphery's XML-only
parser, preserving the built bundles and every plist reference. This
avoids Periphery's legacy project parser without keeping a second
project. SwiftLint uses each platform's own build log
and `.xcfilelist`, the extension its file-list reader requires, and
excludes the other platform's font and tooltip implementations:
SourceKit's cursor lookup otherwise enters inactive branches with an
unavailable SDK. The shared `hoverHelp` modifier calls an AppKit tooltip
surface kept under `macOS`, outside the iPhone import scan.
Platform-neutral Domain files need only the Mac import check; Domain
files with conditional compilation are still checked on both platforms.
File lists use absolute paths so SwiftLint can match them to compiler
arguments; a full pass analysing zero files fails rather than reporting success.
CI sets `SANDUCTOR_ANALYZE_BASE` to the PR's base commit or the commit before
a push to main, checking imports only in Swift files changed since that
commit. Both events use the same scope, with no full scan after merging.
Unchanged and deleted files are omitted; a platform with no matching
compiled files needs no import check. Local analysis remains a full scan
unless the same variable is set. Periphery always scans both complete indexes.
Phone font styles use distinct concrete types behind the shared names
so the combined index keeps both platforms' declarations.
The iPhone app's Swift module is `SanductoriOS`, distinct from the Mac's
`Sanductor`, while both products remain named Sanductor. SwiftTerm's
generated plugin sources are excluded from indexing, not just reporting,
so platform-specific copies cannot collide in the combined index.
The clean builds give SwiftLint current compiler arguments on every run.
Host analysis defaults to Debug; CI sets `XCODE_CONFIGURATION=Release`
so those same builds verify both distributable apps. `script/build`
then finishes the Mac app's signing incrementally before packaging,
reusing the build products without transferring them between runners.
In the sandbox it builds app and test targets into a fresh
`.build/analyze` index and exports the package description unsandboxed
from that same directory so a test run cannot block it on SwiftPM's
main build lock. Periphery uses both without another build.
SwiftPM's deprecated native build engine still supplies the index with
this toolchain. SwiftLint analysis needs the host's Xcode build log.
Periphery excludes test targets in the sandbox to match the host's
production API visibility checks.
Build or analyser failures fail the script; no findings are baselined.

Tests are two tiers. Unit tests cover Domain's pure functions, Data
decoders over fixtures and the feature models, whose fetch and
file-system calls are stored closures tests replace with fakes (fakes
must reuse production path-encoding helpers, never hand-roll them).
Integration tests run the real adapters against real git repositories
and a real herdr server on a private config home, because the bugs that
reach manual testing live in the seams; test runners strip `HERDR_*`
from the environment so a teardown can never reach the production
server. Fixture git commands disable automatic maintenance so a
background maintenance lock cannot disappear during a local clone.
The autofix submission fixture waits for its named foreground receiver;
the shell creates redirected output files before executing the receiver.
The editor-spool event test delays safety sweeps beyond its
deadline, so scheduling delays do not count as missed directory events.
The fork-remote concurrency test awaits unrelated work while cleanup
holds the repository lock, including deliberately delayed commands;
a whole-test timeout releases the paused cleanup if work deadlocks.
Message-log tests own isolated logs so clearing or trimming entries
cannot erase a service-status report another test is awaiting.
Pull request model fixtures use distinct worktree paths so parallel
tests cannot change each other's remembered stack selection.
Model catalogue fixtures recognise direct CLI arguments and sandboxed
shell payloads, so version probes never count as model listings, even
on hosts without agent binaries.
CI (`.github/workflows/tests.yml`) runs style on every push and pull
request, and build-and-test and analyze in parallel on the `xcode-27`
image, each requiring Xcode 27.2 or later. Analysis shares its
clean Release builds with packaging; independent matrix jobs run each
sanitizer, whose differently instrumented outputs cannot be shared.
The combined analysis and packaging job allows 60 minutes, leaving room
for builds before the three ten-minute notarisation waits.
The stable `tests` check waits for analysis and every matrix job and
fails if any failed, was cancelled or was skipped, preserving branch
protection.
The full suite runs once with `script/test --sanitize thread`, alongside
`script/test --sanitize address --test-product TerminalUITests` for
terminal lifecycle, rendering and native parser coverage. Selecting the
test product also avoids compiling unrelated tests and feature targets;
`--filter` alone would still build them. This replaces three full test
builds with two, without dropping any test from the full suite or adding
compiled-output caches. `script/test` still runs unsanitised tests locally.
Swift Testing runs at most six test cases concurrently, keeping real
process launches and main-actor UI work from overwhelming CI under TSan.
Concurrency within each test is unchanged, as are its assertions and
deadlines. The limit uses Swift 6.4's experimental parallelisation option;
`--jobs` only limits compilation and does not limit running tests.
Memory errors and data races fail CI. Each uses its own build directory
under `.build` and stops on its first finding. Extra `swift test`
options such as `--scratch-path` affect only package tests.
Thread Sanitizer preserves its preload environment for Swift Testing's
exit-test subprocesses, which otherwise abort before their tests run.
The shared process environment removes that runtime from external tool
launches, including test teardown, so uninstrumented shells do not run
under the test runner's sanitizer; other preloaded libraries are kept.
Both sanitizers instrument package tests and, when signing is configured,
the App Intents tests. These require macOS 27 for
AppIntentsTesting; `script/test` skips it on older systems.
Thread Sanitizer caught SwiftTerm 1.19's PTY reader racing
process termination in `ShellLifetimeTests`. SwiftTerm 1.99 includes the
[upstream lifecycle fix](https://github.com/migueldeicaza/SwiftTerm/commit/a7260892a5cfcd510f635e30ed0993d9397e3d16)
and is pinned for both SwiftPM and Xcode, including direct IDE builds.
Terminal integration uses copied state and the view's public input APIs,
never an escaped mutable terminal or selection. `PaneTerminalView` uses
`TerminalView` for both transports; only shell panes own a `LocalProcess`,
whose callbacks arrive on the coordinator's main queue. This keeps herdr
input on its delegate. The shell lifetime test remains enabled under
both sanitizers; findings fail CI.

`script/test` also checks build configuration, installation failure
handling and missing packaging credentials with stub tools, without
touching the installed app or the keychain.
CI installs only each job's tools; `script/bootstrap [formula ...]`
installs a named subset before generating the project, while no arguments
keep the full Brewfile setup. Style needs no generated project or Git
history beyond the checked-out commit.
Normal CI builds and uploads a Release zip. The certificate secret alone
decides whether to sign and notarise: unavailable secrets leave an
ad hoc build, while a certificate with missing companion credentials
fails in `script/package`. Every job that versions a build fetches full
Git history.
Tests, analysis and releases cache SwiftPM's shared repository downloads
once, rather than also archiving each build directory's copies and
checkouts. Every build still resolves pinned versions and compiles its
own outputs; static analysis retains clean builds and complete indexes.
Zipped app artefacts upload without another compression pass.
Dependabot groups Actions and Swift updates weekly on Friday at
08:00 UTC, with a seven-day cooldown.
Dependabot handles version requirements including the Swift grammar’s
[`-with-generated-files` tags](https://github.com/alex-pinkus/tree-sitter-swift#releasing).
Its [Swift parser](https://github.com/dependabot/dependabot-core/blob/v0.409.0/swift/lib/dependabot/swift/file_parser/dependency_parser.rb#L94-L108)
skips branch and revision pins. At 08:20 UTC on Friday a separate
[workflow](.github/workflows/package-pins.yml) checks these exceptions.
It can also run manually on `main`. It proposes new Textual `sanductor`
and Ruby `master` commits and eligible Ruby, Python, CSS or PHP releases.
Ordinary releases return to Dependabot once the revision or branch pin
is replaced. A new upstream Textual release gets a separate draft PR to
check whether we can drop the fork without losing fixes or adding maths.

SwiftPM resolves each proposal without write access. Separate jobs
publish only the manifest and lockfile. A closed proposal stays closed
for that version. The workflow never merges PRs.
Enable [Actions PR creation](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository#preventing-github-actions-from-creating-or-approving-pull-requests)
in the repository settings. With GitHub's built-in token, a writer must
[approve CI runs](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow)
on the generated PRs. These branches skip release signing.

SwiftPM records each branch’s exact commit in `Package.resolved`. Push
the Textual branch before updating Sanductor. To refresh locally use
`swift package update textual` or `swift package update tree-sitter-ruby`.
For a release, edit `Package.swift` and run `swift package resolve`.
Review the lockfile, run `script/test` and commit both files together.
Tests refresh Xcode's copy.

### Releases

Three scripts turn a checkout into the artefact a release ships, split
so that only the last needs credentials:

- `script/version` decides the version and the build number, and is the
  only thing that does. It prints them for `script/build` and writes
  them as `.build/version.xcconfig`, which the generated project takes
  as its base configuration, so a build started in Xcode is versioned
  exactly as a scripted one, and which includes `Signing.xcconfig`
  when it exists; `script/bootstrap` writes it before
  generating the project, and `script/build` and `script/analyze`
  refresh it before building. The file is rewritten only when its
  contents change, so Xcode does not rebuild the world for it.
- `script/build` takes the most recent tag behind the current commit
  (`git describe --tags --abbrev=0`), validates it as three
  period-separated integers with no leading zeroes and passes it as
  `MARKETING_VERSION`. A release tags its commit before building, so
  it names itself; every build after that names the release it
  continues rather than claiming `0.0.0`, which is left for a
  repository with no tags at all. `CURRENT_PROJECT_VERSION` remains
  the build number and counts the default branch's commits, which is
  what tells two builds of one version apart. Builds default to Release,
  including the sandbox's SwiftPM build; `XCODE_CONFIGURATION=Debug`
  selects Debug explicitly. A successful host build verifies the app,
  updates the repository-root symlink and prints the app's path.
  Installation streams build output and preserves a failed build’s exit
  status. After success, it asks the current user’s running app to quit,
  waits for its exit and kills it if necessary before replacing the
  bundle in /Applications and launching the new app. If the old process
  cannot be stopped, installation fails without replacing its bundle.
  It ignores SIGHUP so closing an Sanductor shell pane cannot interrupt
  installation.
  When `script/signing` finds a team, or `SANDUCTOR_DEVELOPMENT_TEAM`
  names one, the host build signs automatically with that team's
  identity and the iCloud entitlements, allowing provisioning updates
  and registering this Mac as a device, which a command-line build
  otherwise refuses; Xcode must be signed into that team's account. The build says which
  it chose. Zipping and distribution signing always use Release. Sandboxed builds only compile, so they cannot
  install an app bundle.
- `script/zip` verifies the built app's signature, then zips it with
  `ditto` as `.build/Sanductor-<version>.zip`, the version read from the
  built `Info.plist`, with `Sanductor.app` as the only top-level entry.
- `script/package` needs every credential in its environment and fails
  without them. `DEVELOPER_ID_APPLICATION_CERTIFICATE`, a base64
  encoded `.p12` export of the Developer ID Application certificate and
  its private key, with
  `DEVELOPER_ID_APPLICATION_CERTIFICATE_PASSWORD`, is imported into a
  temporary keychain. The script selects its one valid Developer ID
  Application identity and embeds `SANDUCTOR_DEVELOPER_ID_PROFILE`.
  It signs from `App/Sanductor-iCloud.entitlements` with the profile's
  application and team identifiers, a hardened runtime and a secure
  timestamp. Before notarisation it checks the profile includes the
  signing certificate and grants CloudKit access to
  `iCloud.com.mikemcquaid.Sanductor` in Production. It verifies those
  entitlements in the signed app and restores the user's keychain list
  on exit.
  `NOTARIZATION_KEY`, the contents of an App Store Connect API key's
  `.p8` file, `NOTARIZATION_KEY_ID` and `NOTARIZATION_ISSUER_ID` send
  the zip to `notarytool`. The script saves the submission ID before
  waiting for Apple's verdict, with up to three wait attempts against
  that same submission, without uploading again.
  Each wait allows ten minutes. A rejected submission prints its log
  and fails without retrying. Acceptance staples the ticket, asks
  Gatekeeper to assess the app and remakes the zip around the stapled
  app.

The Release workflow (`.github/workflows/release.yml`) requires a bare
`MAJOR.MINOR.PATCH` version such as `0.1.0` on `workflow_dispatch` and
must be run on `main`. It rejects leading zeroes, `v`, prerelease
suffixes and build metadata, the development and dry-run versions, an
existing requested tag and a commit already carrying any tag. It
creates the local tag before building so `script/build` stamps it into
the app, then zips, signs and notarises. The workflow uploads the
packaged zip as an artefact, then launches the app in a matrix on the
ARM64 `macos-26` and `xcode-27` images. Each job checks the actual OS and
architecture and fails if the app exits within ten seconds. This
catches startup crashes and linking failures without needing Xcode 27
on Tahoe; it does not exercise sessions or UI interactions. Only after
both checks pass and TestFlight processing and distribution succeed
does a publishing job recreate the tag at the original commit,
push it and create a release with generated notes and that exact zip
attached.

A push that touches release or signing inputs uses `9999.0.0` as a
reserved local-only version and repeats the build,
signing, notarisation and startup checks as a dry run, uploading the
test artefact but pushing no tag or release. Dependabot cannot read
Actions secrets, so its dry runs skip signing, notarisation and
TestFlight validation.
Nothing here bumps the cask: the `sanductor` cask in
Homebrew/homebrew-cask is open source and Homebrew's own autobump reads
each release through `brew livecheck` and opens the pull request
itself, so the release needs no GitHub token of its own.

For the rename, first rename the GitHub repository to
`MikeMcQuaid/Sanductor` and update the public project page to
`https://mikemcquaid.com/sanductor/`. Publish the first signed
`Sanductor-<version>.zip` before submitting the cask rename. Fill its
version and SHA-256 from that release, rename the token and file to
`sanductor` and `Casks/s/sanductor.rb`, add `agentide: sanductor` to
`cask_renames.json` and expose both bundled CLI names. Verify the online
audit, installation, migration from `agentide` and uninstallation against
the actual release; a source rename cannot supply its final checksum.

#### iPhone TestFlight

See [TestFlight submission copy](TESTFLIGHT.md) for beta descriptions,
reviewer-owned Mac setup, beta terms and metadata suggestions. The
[privacy policy](PRIVACY.md) covers device storage, SSH, GitHub, coding
agents and TestFlight diagnostics.

Both apps now use `com.mikemcquaid.Sanductor`; the iPhone Swift module
is `SanductoriOS` and the Mac module is `Sanductor`. Apple treats the
new bundle ID as a separate app, including its preferences, permissions
and iPhone Keychain access.

Set up the new identity before running the Release workflow:

1. In Apple Developer's **Certificates, Identifiers & Profiles**, open
   **Identifiers**, choose **+**, then **App IDs** and register the
   explicit bundle ID `com.mikemcquaid.Sanductor`, named Sanductor.
   Keep the existing team and enable only capabilities the app uses.
   One App ID can cover both platforms.
2. In App Store Connect, choose **Apps > + > New App**, select iOS,
   name it Sanductor, select the new bundle ID and give it a unique SKU
   such as `sanductor-ios`. Once a build has been uploaded, Apple does
   not allow changing that record's bundle ID: leave the AgentIDE
   record in place and create this new one.
3. In the Developer portal's **Profiles**, create an **App Store
   Connect** distribution profile for the new App ID and the existing
   Apple Distribution certificate. Download it and base64-encode it:
   `base64 -i Sanductor.mobileprovision | pbcopy`.
   Save the result as the repository Actions secret
   `SANDUCTOR_APP_STORE_IOS_PROFILE`: open the repository's
   **Settings > Secrets and variables > Actions**, choose
   **New repository secret**, enter that name and paste the base64.
   Create or update its value with the newly downloaded profile;
   renaming `AGENTIDE_APP_STORE_IOS_PROFILE` without replacing its
   contents cannot sign the new bundle ID. Remove the old secret after
   the new one passes validation. The legacy name is a deprecated
   fallback and still requires a profile for Sanductor.
   Reuse `APP_STORE_CERTIFICATES`, its password and `NOTARIZATION_*`
   when they belong to that team and certificate.
4. In **Sanductor > TestFlight > Internal Testing**, create a personal
   group with **Enable automatic distribution** selected and add your
   App Store Connect account. Accept its invitation in TestFlight on
   your iPhone. Reuse a group if automatic distribution is enabled;
   otherwise create one with that option selected. An internal group
   must exist before you create the external group in Step 6.
   Old invitations and installed builds belong to AgentIDE; the new
   record needs its own testers and invitation.
5. In **TestFlight > Additional > Test Information**, enter the beta
   description, feedback email and review contact details. Explain how
   to connect to the Mac over SSH and provide usable reviewer access
   and instructions. Complete these before the first public release.
6. Beside **External Testing**, choose **+**, name the group exactly
   **Public Beta** and create it. A different name requires a repository
   Actions variable `TESTFLIGHT_PUBLIC_GROUP` with that exact name.
7. Check the **Release** dry run, which archives and validates without
   uploading. A Swift or package change on `main` exercises the private
   upload after CI passes. To publish an official release, choose GitHub
   **Actions > Release > Run workflow**, select `main` and enter a fresh
   bare version. The workflow uploads, adds testing notes and submits
   beta review before adding the build to the configured external group.
   GitHub publication waits for these operations, but not Apple's
   asynchronous beta-review decision.
8. After approval, open the configured external group (**Public Beta**
   by default), then **Testers > Create Public Link**,
   select **Open to Anyone**, set the tester limit to **10,000** and
   confirm. Share the link; testers need neither App Store Connect
   membership nor individual invitations. Later releases are added and
   testers notified automatically after any required approval.

Only the Release dispatch repeats for official releases. Private builds
follow qualifying `main` pushes automatically. For failures that can be
resolved without changing the release commit, address the cause and
choose **Re-run failed jobs** within 30 days of the initial run.
[GitHub reruns jobs at the original commit and only within that
window][github-actions-reruns]. Manual release ZIPs are retained for
30 days so quota waits and distribution retries can reuse them.
Push dry-run ZIPs expire after one day.

After 30 days, start a new Release run from `main`. If recovery requires
source or workflow changes, merge them and start a new run from the
updated branch. In either case, use a fresh version if the original
version already has a GitHub tag or Apple has accepted or rejected its
public TestFlight upload. The new release must start from an untagged
commit; the build rejects a commit already carrying any tag.

If the tag was pushed but GitHub publication failed, rerun the failed
publication job in the original run within 30 days. After that window,
finish publication for the existing tag using the original validated
ZIP: open **Releases → Draft a new release**, select the existing tag,
attach that ZIP, generate release notes and publish. Do not dispatch a
different version at the tagged commit or upload to Apple again. If the
original ZIP is unavailable, prepare an untagged commit and release a
fresh version.

After Apple accepts a public upload, retries reuse that build and
consume no new upload slot. At the limit, wait for a build or reservation
to leave its quota window. Processing can time out even if Apple later
finishes. Inspect that build before retrying.
See Apple's [external testing instructions][apple-external-testing].

The new iPhone app needs its Mac connection configured again, its new
public key installed using the README steps and the Mac's host key
verified again. Once the new connection works, remove the old phone key
from sandvault's authorised keys and run `sv build` on the host. The Mac
may ask again for notification and protected-folder permissions, and
Shortcuts referring to the old app need updating.

Apple documents [registering an App ID](https://developer.apple.com/help/account/identifiers/register-an-app-id/),
[adding an app record](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/)
and [changing a bundle ID](https://developer.apple.com/documentation/xcode/changing-the-bundle-identifier).

Before pushing the GitHub tag or publishing release binaries, the
workflow archives the `Sanductor-iOS` scheme in Release and uploads it
to App Store Connect, waits up to 60 minutes for processing and submits
it for external beta review with testing notes and tester notification.
It adds the build to the configured external group: **Public Beta** by
default, or the group named by `TESTFLIGHT_PUBLIC_GROUP`. A failure in
any of these operations prevents GitHub publication. Apple's later beta
approval remains asynchronous and can still reject a submitted build.
Human push dry runs run the same archive with distribution signing,
export a signed IPA and call `altool --validate-app` using the same API
key. They do not upload a TestFlight build. The job runs despite the
publishing job being skipped on pushes, and missing credentials or
failed validation fail the workflow. Dependabot skips it.

`script/testflight [--dry-run|--internal]` prepares version settings and
package pins before archiving, without Homebrew build tools. It imports
`APP_STORE_CERTIFICATES`, the base64 of an `Apple-Distribution.p12`
export including its private key, using `APP_STORE_CERTIFICATES_PASSWORD`.
Both can be shared with other apps on the same team. GitHub's
`SANDUCTOR_APP_STORE_IOS_PROFILE`
supplies the base64 App Store Connect distribution profile as
`APP_STORE_IOS_PROFILE`. It must match `com.mikemcquaid.Sanductor` and
the exported certificate; there is no Watch app or Watch profile. The
script reads the Team ID from the profile and uses a temporary keychain.
Immediately before adding it for Xcode, the script reads the live
keychain search list and stops if that read fails. Cleanup deletes only
its temporary keychain, which also removes its search-list entry, even
if creation failed. It never restores a snapshot over another process's
keychain changes. Temporary credentials and newly installed profiles
are always removed. Profile validation leaves the search list untouched.
Credentials and signed iPhone products are never cached.
Before importing certificates or invoking Xcode, it checks the profile's
application identifier against `com.mikemcquaid.Sanductor` and reports
which Actions secret needs the replacement profile.

Upload and validation reuse the existing `NOTARIZATION_KEY`,
`NOTARIZATION_KEY_ID` and `NOTARIZATION_ISSUER_ID` secrets, passed as
`APP_STORE_KEY`, `APP_STORE_KEY_ID` and `APP_STORE_ISSUER_ID`. The team
API key needs App Manager or Admin access to manage external testing.
The app needs an iOS record in App Store Connect. New uploads
allocate a build number immediately before archiving, exceeding every
iOS build and upload number Apple reports, including legacy dotted
numbers and uploads still processing. Rerunning an older workflow
therefore cannot reuse its old run number. Failed public uploads prevent
the GitHub tag and release from being published.

On a push to `main`, **GitHub Actions CI** compares the previous and new
tips. A private build requires successful CI from this repository and a
change to `Package.swift`, `Package.resolved` or Swift sources in
`App/`, `Sources/` or `iOSApp/`.
Each push cancels the private job for the tip it replaced, including
when the new push changes only workflows or documentation.
The release checks the live `main` tip before building and again after
archiving, immediately before sending the binary to Apple.
Public releases and private uploads allocate build numbers in one serial
queue. Push dry runs use separate per-ref queues.
Private builds use the nearest release tag as their marketing version
and export with `testFlightInternalTestingOnly` enabled. They cannot be
distributed externally. The internal group's automatic distribution
delivers them without repeating invitations.

After each private upload processes, `.github/testflight.rb` expires all
but the newest 20 unexpired internal-only iOS builds across versions.
Public and unknown build audiences are never expired. Official releases
also remain available internally. Each TestFlight build expires after 90
days. The helper uses Ruby's standard libraries and the team API key,
reads every API page and fails closed on API errors.

Before uploading publicly, the workflow saves the allocated build
number, version, commit and run ID in a GitHub artefact retained for 90
days. Saving this intent must succeed before an upload can start.
Retries validate the identity and query both Apple's builds and upload
history. An accepted upload resumes processing and distribution without
another upload, even if the original upload command failed. Distribution
submits the build for beta review when it is ready and has no existing
submission. Retries reuse an existing submission or testing build. Only
an identity absent from both Apple endpoints can be uploaded again. The
plan refuses another build number for a version already accepted
publicly; resuming this run's accepted build remains allowed. A later
accepted upload with the same identity supersedes earlier failed or
awaiting attempts. An `AWAITING_UPLOAD` record has not received its
binary. Without an accepted transfer, a rejected or awaiting public
upload requires a new Release run with a fresh version. For a private
upload, correct the problem and retry the workflow; it keeps the
marketing version and allocates a fresh build number above Apple's
history and all saved public intents.

Apple build relationships identify upload audiences. Builds included in
the upload response take precedence over the earlier builds query, so a
manual upload completed between the two reads still counts. Apple does
not expose an upload's audience before its build is available. A recent
upload without a known audience or public intent blocks public uploads
until its audience is known or its timestamps leave the 24-hour window.
This includes manual uploads and does not classify private uploads as
public. Once classified, public uploads count from their creation time
and private uploads remain excluded. Public intent artefacts identify
otherwise unclassified uploads by both marketing version and build
number. A new dispatch refuses a version with an accepted public upload,
even before its build appears. Polling reports rejected uploads
immediately; public recovery requires a new release version. Each actual
upload command also needs a durable reservation before starting. The
quota counts these reservations, public builds and matching Apple
uploads, including failed or processing ones, without counting the same
attempt twice. An upload confirms only the reservation active when that
attempt started. Unconfirmed reservations last 25 hours to cover the
hour allowed for reservation and upload plus the rolling 24-hour
window. Step timeouts keep the upload within that hour. An archive
failure can consume a slot without reaching Apple. Apple's later upload
timestamps also count. Private uploads and dry runs create no public
reservations. Missing API access fails closed.

If the builds list lags, the helper checks the build linked to the
matching iOS upload. It logs the upload, build or beta state as it
waits. Public releases allow 60 minutes for processing within a
two-hour TestFlight job. Private builds allow 20 minutes within a
one-hour job. Sleeps and paginated requests share the remaining time
up to the processing deadline, including connection and response time.
Late responses cannot start another page, poll or distribution. A build
ready before the deadline can still be distributed.

The workflow refuses a fourth GitHub release in a rolling 24 hours,
checking published timestamps before building and before pushing the
tag. Before uploading publicly, it also refuses a fourth iOS upload
eligible for the App Store in 24 hours, including failed attempts
received by Apple. Private uploads and dry runs do not consume these
slots. The shared serial queue prevents concurrent runs bypassing either
check. Manual uploads and releases must respect the same limits.

The phone app uses SwiftNIO SSH with Swift Crypto's `Crypto` product,
which [delegates to Apple's CryptoKit on iOS][swift-crypto]; it does not
use `CryptoExtras`. Its generated Info.plist declares
`ITSAppUsesNonExemptEncryption` as false, avoiding a manual compliance
answer for every upload. For an older build's encryption algorithm
question, select **None of the algorithms mentioned above**: the app
uses only Apple's operating-system cryptography. Apple's
[encryption documentation][apple-encryption] explains this exemption.
Reassess that declaration if cryptographic dependencies change. The
workflow does not publish a public App Store release; that can use the
same bundle ID and signing setup later.

[apple-external-testing]: https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/
[apple-encryption]: https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/
[github-actions-reruns]: https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs
[swift-crypto]: https://github.com/apple/swift-crypto#implementation

The release contract is also the cask contract: the tag is the bare
version, the zip is `Sanductor-<version>.zip` and the app's
`CFBundleShortVersionString` is the same value, so the cask can use the
stable URL
`https://github.com/MikeMcQuaid/Sanductor/releases/download/#{version}/Sanductor-#{version}.zip`.
Releases are ARM64-only; the cask must require Apple silicon and macOS
26 or later.
Every release is Developer ID signed with the hardened runtime,
notarised and stapled so Homebrew's signing audit and Gatekeeper accept
it. Releases are full releases, never drafts or prereleases, which lets
`brew livecheck` discover the next version without a custom strategy.

#### iCloud for private settings and iPhone alerts

Once per team, before the first build that carries the entitlements:

1. In **Certificates, Identifiers & Profiles**, open the
   `com.mikemcquaid.Sanductor` App ID, enable **iCloud** with CloudKit
   and **Push Notifications**, and assign it a new iCloud container,
   `iCloud.com.mikemcquaid.Sanductor`.
2. In the CloudKit Console, under **Settings → Tokens**, create a
   management token and save it on the host with
   `xcrun cktool save-token --type management`, then run
   `script/cloudkit-schema`. It imports `CloudKit/Schema.ckdb` into
   the container's Development environment (`kind` is queryable for
   the phone's subscriptions, `recordName` for browsing records; the
   built-in `Users` type is listed because an import replaces the
   whole schema). In the Console, choose **Deploy Schema Changes** to
   copy it to Production, which releases use and which never creates a
   type or field on first use, so any later field goes into the file,
   is imported and deployed before a release saves it.
3. Regenerate the App Store Connect profile so it includes both
   capabilities and replace `SANDUCTOR_APP_STORE_IOS_PROFILE` with it.
4. Create a **Developer ID** provisioning profile for macOS on the same
   App ID with the Developer ID Application certificate, base64 encode
   it and save it as the `SANDUCTOR_DEVELOPER_ID_PROFILE` Actions
   secret. If packaging reports a certificate mismatch, regenerate the
   profile with the certificate in `DEVELOPER_ID_APPLICATION_CERTIFICATE`
   and replace `SANDUCTOR_DEVELOPER_ID_PROFILE`.

Local builds need Xcode signed into the team (**Settings → Accounts**)
so `-allowProvisioningUpdates` and
`-allowProvisioningDeviceRegistration` can register the Mac and make
its development profile; the iPhone target signs automatically as before,
and building it once creates the profile `script/signing` reads.

## Pull request automation

Markdown previews, transcript entries, PR descriptions, timeline comments
and review threads all use `MarkdownText` over Textual's `StructuredText`
and GitHub style. Its Foundation Markdown parser keeps heading levels,
inline formatting, list start numbers, hanging indents, nested blocks,
table alignment and hard versus soft breaks. A shared parser caches
attributed content by source and adapts GitHub alert labels and task
states without flattening the document. Interface and code fonts follow
Settings, Textual highlights code with the shared token colours and
links use the existing opener. Its bundled Prism loads Turtle before
SPARQL so registration can reach the diff and git grammars.
Its attachment loader handles local and remote images, resolving
relative images beside the previewed file.
The editor resolves file links beside the Markdown document and opens
them through the same file opener as the finder. A worktree document
can link within its worktree, and a document opened from outside it
can link within its own directory.
PR conversations supply their repository URL so bare issue and pull
request references such as `#1234` become links in prose, including
comments and disclosures, while code and existing links stay intact.
The attributed-content cache includes that repository context.
The view identity follows source, repository and image directory so
retained attachments cannot outlive their document. Paragraphs and
headings fill the available width inside Textual's selection overlay, so
a drag can start beside short text as well as directly over it.
Only one Markdown region holds a selection at a time. Conversation rows
put author headers above full-width comment bodies and retain their
compact rails; author names use the shared selectable renderer. Headers
include the available date and time without a polling timer. Headers and
timeline boundaries add no Markdown paragraph or thematic break margins.
Review authors sit beside a separate collapse button, so selecting a
name never competes with opening the thread.
CodeRabbit and Copilot share their product names and brand marks in
conversation headers. Other GitHub commenters reuse `OwnerAvatar` and
its memory and disk cache, with a person placeholder while unavailable;
local agent findings keep their existing agent marks. The timeline keeps
the description above the reviews and orders dated entries newest first
or oldest first according to Settings → General. It shows the latest
entry from each bot, adding "Latest of N comments" beside its name when
more than one exists. Inline findings remain separate. Bot bodies hide command help, the
change-stack link and the Autofix checkbox. CodeRabbit’s billing notices
and usage receipts stay inside collapsed disclosures. Skipped and
rate-limited reviews collapse under their importance and status, keeping
their explanation and nested details without a separate alert heading.
Retry checkboxes, configuration hints, thank-you promotions, Share
sections and Verify invitations are hidden. Matching is case-insensitive;
only notice titles, promotional wording and marked retry checkboxes
qualify, leaving substantive findings and literal code visible.
CodeRabbit headings stay compact and alert headings become disclosure
labels, so wording changes still leave a readable layout. Unrelated
Markdown source stays intact. With pretty printing disabled, SwiftSoup
2.14.2 reuses original element source without
normalising entity spellings; notice removal uses these original spans.
Bot commit references remain as written. Code examples and existing
links remain unchanged. This is cached presentation filtering; original
events remain available for review completion detection.
Copied CodeRabbit feedback omits severity decorations, generated HTML
and investigation disclosures, preserving the finding, suggested patch
and follow-up instructions. The shared Markdown/HTML parser protects
literal code and links. Human comments and stored source remain intact.
The same cleaned feedback feeds manual copies and automated fix prompts.
Within each Markdown region a selection includes wrapped code and tables.
The pasteboard carries table rows and cells as HTML. Native disclosures,
timeline entries and separate review threads keep their own selections.
HTML tables map their rows and cells into the shared Markdown parser.
The [Textual fork](https://github.com/MikeMcQuaid/textual)
preserves inline formatting in selections across paragraphs and cells.
A selection retained across a layout reset must remain safe to query.
Replacing a message invalidates its image attachments. Long code
blocks must render without exhausting the iPhone stack. Switch back
when a release passes the regression tests and lets us omit maths.
SwiftSoup maps common HTML formatting into Markdown and keeps nested
details as native disclosures with eight-point gaps. Disclosure labels
drop redundant bold markers because the label already supplies its
weight, preserving code spans; thematic breaks use the same 16-point
margins as paragraphs.
Heading and definition-list wrappers retain nested disclosures, keeping
Recent review info collapsed until opened. Findings use a smaller heading
and bulleted severity rows with a separator before their links.
Markdown emphasis around HTML icons stays formatted when an icon without
alternative text is omitted.
HTML bold, italic and strikethrough keep surrounding whitespace outside
their Markdown delimiters so expanded review headings render as styled
text, including when an icon without alternative text is omitted.
GitHub alerts remain labelled callouts, and YAML front matter remains a
table. Unknown alert markers and code stay literal. HTML comments and
executable content are omitted without leaving empty layout blocks around
disclosures. No web view executes review HTML. Both apps display fenced
`math` and Mermaid blocks as selectable code. Neither app ships a maths
engine or maths fonts.
Code protection maps parser locations against UTF-8 lines, recognising
LF, CRLF and CR line endings. Locations are checked before slicing;
unusable ranges leave the original text readable instead of crashing
the PR pane.

The shared Autofix controls select local AI reviews, GitHub checks,
bot reviews and human reviews from verified repository writers.
The PR popover combines these sources; Review's narrower popover owns
an independent worktree loop, even when a PR exists. Sources, reviewer
choices, findings, actions and activity remain visible while disabled.
The controls use native group boxes, menu pickers and content-based
popover sizing. Closing the popover leaves work running; Escape closes
it. Static status glyphs distinguish watching, preparing feedback and
working on a delivered prompt. Blue activity indicators use a lighter
system colour in dark mode and selected Mac rows use the system
selection foreground for contrast. An expandable activity log retains the
latest 100 transitions without adding entries for unchanged refreshes.

New CI failures and eligible reviews are delivered as soon as they arrive,
without waiting for other jobs or reviewers. Further remote feedback joins
the existing agent while it works, with durable claims preventing repeats.
Local review findings are deduplicated by revision, location and text.
Local review and conflict recovery still wait for an idle agent.
All fixes remain local. Autofix never signs or pushes, requests a remote
review or waits for a push. It keeps watching the published PR for new
CI jobs and eligible comments until stopped, including after local
commits have moved ahead. Remote feedback must belong to an ancestor of
the checked-out tip or a locally verified autofix rebase of that head;
a changed or otherwise diverged remote head waits for the user to
integrate it. Captured heads, branch, session, permissions and feedback
are checked again immediately before delivery. Agents receive both the
published feedback and the current local scope and preserve unrelated
changes. No automation starts a session or switches branches.

A PR loop also handles upstream merge conflicts before gathering CI and
reviews, since conflicts can prevent those checks from running. When
GitHub reports conflicts, the app fetches through the shared fetch path
in the worktree and checks whether the local history already contains
`origin/<target branch>`. GitHub supplies conflict detection; the local
ancestry check never runs repository-configured merge drivers.
The existing idle agent receives a prompt to rebase on that ref and
resolve the conflicts, leaving the completed rebase local. Dirty
worktrees wait. The captured target branch, target commit and local head
are rechecked before delivery, and each rebase is claimed once.
Completion verifies that the target commit is in the resulting history.
The app records the rebased commit for the published head so feedback
watching continues; a different published head still needs integration.
Existing automatic Resolve on push marks follow the rebased fix commit.
Stale GitHub conflicts cannot request another rebase once the fetched
target is integrated locally, and conflict recovery consumes no local
review cycle.

Only local reviews have cycles: one by default, up to three. Existing
local findings can be reused when code and reviewer match. Local review
and fix cycles finish when clear or at their limit; GitHub observation
continues without a round count or limit. New remote fixes do not reset
the local cycle budget. A worktree-only loop finishes locally. Restarting
explicitly resets the local cycle count but retains delivery claims.
App launch resumes active loops, retaining attempts, local cycle counts,
activity, delivery claims, review requests and resolution marks.
Interrupted local collections retry for active loops; stopped loops and
completed collections stay unchanged. An outstanding fix accepts new
remote feedback in its original session without resending earlier
findings; its latest result covers the combined thread identifiers.
Legacy remote rounds, automatic-push preferences and retries are ignored.

CI automation handles completed failures while other jobs are pending.
Autofix labels its sources Required Checks, Optional Checks, Bot Reviews
and Human Reviews. Optional Checks shares the per-PR preference from
the Checks pane. When GitHub removes a PR for failed checks, these
sources also cover its merge-group jobs, even when PR checks passed.
The removal must still be current and its commit or second parent must
match the published PR head. Each queue attempt has its own job claims.
Required jobs are included by default; unreadable or empty branch rules
include all reported jobs. Every selected failed job can trigger a fix;
job identifiers distinguish reruns and prevent duplicate delivery.
External checks use their timestamps and links, scoped to the published
head when no run identifier exists.
Autofix and its Copy all action include complete failed-job logs from the
shared REST job-log reader, without condensing diagnostics or progress.
Unavailable job logs are noted without delaying other feedback. External
checks retain their name and conclusion without an Actions log endpoint.
Generated job links are included only after repository visibility is
verified public.
Clipboard copies of review conversations and check logs identify the
branch and its stack using the local branch chain, GitHub's reported
stack number and position or the open PRs that build on one another.
Listings retain a pull request's known head repository across closure
and reopening so upstream branches stay distinct from forks.
Individual and bulk copies include this context before the clipboard
size limit is applied.
Review and check copy actions take a pasteboard from the caller. The
Mac UI uses the general pasteboard and tests use private pasteboards.
The Checks pane retains its display rollup. The paste budget applies
to the combined selection after step filtering.

Outstanding Copilot, CodeRabbit or human review requests do not block
feedback already available from other jobs or reviewers.
Autofix observes requests; explicit review buttons remain responsible for
creating them. Human feedback is eligible in public and private
repositories only after GitHub confirms write access, rechecked before
delivery. Known review bots require exact logins and Bot account types;
lookalike accounts never qualify. Unresolved inline threads and actionable
current-head review summaries join the same prompt as CI and local
findings. CodeRabbit summaries retain extracted nitpicks and findings
outside the diff, excluding praise and review information. Copy and
autofix share the existing CodeRabbit body cleanup. Autofix combines
callouts and HTML findings sections without repeating findings already
included in the section. Threads containing
unverified participants require manual attention. Previously handled
replies remain context; durable comment and review identifiers prevent
repeated fixes across refreshes, pushes and restarts.

Review runs the chosen local reviewer explicitly. Copy all copies ready
selected feedback without requesting reviews or sending a fix, excluding
unfinished CI and unverified reviewers. Repository defaults remember
reviewer choices independently of source opt-ins and local cycle limits.
The fixing agent and local reviewer remain separate roles. Local review
collections run beside dashboard refreshes, retain CLI diagnostics on
failure and use the existing captured-diff and revision validation.
The fixing agent runs relevant local checks; the app has no CI runner.

Settings → Prompts lists saved and built-in prompts with their intended
use. Previews omit blank lines and preserve indentation. Built-in
defaults display in full and carry a `(default)` suffix. Saved and
customised previews show up to the longest built-in's nonblank line
count. Edit opens the complete original text, including blank lines.
Built-ins usable with either agent show both the OpenAI and Claude
icons, regardless of launch and reviewer preferences. On-device drafting
shows Apple and the CodeRabbit request shows CodeRabbit. Hover and
VoiceOver explain how each prompt reaches its recipient.
Only saved prompts with a schedule show a provider and model name.
Template fields and references to configured secrets use the code font
in previews and editors. Only secret names are needed for formatting.
Built-in templates can be filtered by category. Both lists open an editor
with Save and Cancel. Resetting a built-in template takes effect on Save.
Settings → Review offers the same editor for the local review brief,
review inputs and CodeRabbit
request. Pull request sessions ask the agent to continue on the same branch.
Templates insert captured values once, preserving literal placeholders
in feedback, diffs and GitHub text. Prompt overrides are private
preferences. Feedback invites disagreement, taking no action, addressing
a finding with a comment or asking for guidance. Autofix asks the agent
to follow the session’s existing commit practice.
Fix prompts travel through `herdr agent prompt` to the existing visible
terminal. Autofix and the UI feedback copy buttons share a 32 KiB UTF-8
paste budget: ordinary text stays inline, while oversized text is stored
in a unique file and the paste references it. Files retain the complete
payload, so concurrent prompts cannot overwrite or truncate one another.
A durable ledger keeps autofix inputs and results while their attempt or
agent is active, then removes them once idle, with a minute's grace.
The new-session prompt and context fields accept dropped files and
images at the insertion point. Prompt and terminal drops copy files
and directories off the UI thread into shared storage. Dropping a
symlink stages its target under the dropped name. The prompt holds its
selection until the attachments are ready. The terminal stages and pastes
each path on its input queue so that a subsequent Return follows it.
Both surfaces keep the paths staged before the first error, report it
and skip the rest of that drop.
Clipboard files and attachments staged as `tmp/drop-<UUID>-<name>`
expire after 24 hours. Dashboard refreshes check tracked files at most
once a minute while the app is open, after fresh checks for live sessions
and files open by the sandbox user's processes. Open files, live working
directories and tracked directories containing either are preserved;
failed checks defer cleanup. A backwards clock correction allows the
next check immediately. Fresh tracked files require no live-state
lookup. Dropped directory contents expire individually after 24 hours,
including directories adopted during setup; newer contents are preserved.
Other shared temporary files and untracked prompt files expire
after seven days without modification. The daily background maintenance
also runs after launch, preserving files open by the sandbox user's
processes, live session directories, tracked feedback and the current
performance logging enablement marker. Files open only by the host user's
processes are not protected from expiry.
Cleanup visits recent directories too, removing expired children
individually and directories only if expired and empty. Directory
descriptors anchor listing, metadata reads and deletion, so replacing a
directory with a symlink cannot redirect cleanup outside its tree.
Cleanup roots reject symlinks in any path component. Diagnostic files
inside `tmp/sanductor` expire individually, and a failed live-state check
defers the sweep.
Initial launch files are removed by the shell after reading; unused files
expire with clipboard files. Setup adopts older prompt files and staged
attachments for cleanup, skipping directories it cannot read.
Blocked agents, unknown activity and the default branch never receive a
prompt. Delivery is claimed durably before sending;
an ambiguous failure is reported and never repeated automatically.

The agent writes a bounded result naming the resulting commit and only
the findings it addressed. Completion requires the same session, a clean
worktree and the reported tip. A signing-only rewrite with the same tree
can match the result. One durably claimed commit-only follow-up handles
uncommitted fixes after the app observes the fixing turn or its result,
including partially committed work. Completion is tied to the claimed
attempt, so late results cannot finish a stopped or restarted loop.
Only finding IDs supplied for that attempt count, even if the agent
also reports findings from an earlier fix.
When GitHub returns partial thread status, Autofix saves the fixes it can
verify and retries outstanding marks on the next refresh. Cancelling a
missing mark lets the attempt finish.
Existing dirty work can be reconciled on explicit restart without
repeating claimed feedback. Local findings are resolved only when their
saved review run still matches, independently of remote read failures;
the saved collection reflects those resolutions too. The result names
all supplied findings verified fixed locally, including existing fixes
on an unchanged local commit. Delivered remote threads are marked
Resolve on push and remain unresolved until the user pushes and GitHub
confirms a head containing the fix. Signing can leave the same tree.
When ancestry and tree equality cannot confirm the fix after an amend
or rebase, `git merge-tree` merges it into the published head using
the marked head as the base. The merge must be clean and leave the
published tree intact, including file modes and submodule revisions.
This check leaves the worktree and index untouched.
Summary findings have no thread resolution action.

The dashboard's coalesced refresh drives observation through
`PullRequestStore`, `GitHubClient` and `SessionService` beside ordinary
session refreshes. Waiting for CI, reviews or an active agent stays quiet;
failures and waits requiring intervention use existing notification
preferences. Stop leaves the agent's current turn running. Unknown or
malformed legacy metadata cannot authorise a push or discard other claims.

Resolve on next push works independently of autofix. Each mark records
the PR, thread, GitHub head and latest comment identifier. A fresh GitHub
head different from the marked head confirms a push, wherever it was
made; a local commit or a failed push confirms nothing. Fresh thread
state must still be unresolved with the same latest comment before a
single resolution request is claimed. Further comments cancel the mark.
Autofix shows the threads it is preparing before reading CI logs or
sending the prompt. New replies contribute only their unseen comments.
New remote threads found while combining feedback join that preview.
The delivery claim turns the preview into a Resolve on push mark.
Completion adds the verified fix commit to addressed marks, so an
unrelated push leaves them open. Threads sharing a marked head and fix
share one Git containment check against the published head per refresh.
Automatic marks for findings left unfixed are removed. Manual marks and
user cancellations are preserved. The PR pane shows both pending
activity and the last result, and individual threads show a cancellable
pending mark. All these ledgers survive
restarts and are not aged out with display caches.
Resolve on push records clicks, published heads and resolution outcomes
in `messages.log`, even with performance logging off. When an external
push drops a branch's unpushed count to zero, Sanductor refreshes the
PR head. An in-app push already knows the commit it sent. It waits for
GitHub to observe that commit and finish the applicable resolutions,
even after the user leaves the pushing tab.
The resolver checks the owning PR, resolution state and latest comment
ID for the marked threads in batches, then updates both panes from the
cache with one notification when either marks or cached threads change.
The conversation pane lays out review rows as they scroll into view.
If a push overtakes Autofix completion, the resolver can verify the
reported fix against the published tree even after the session closes.
A fix already verified on the published head needs no further push.
Pending rows distinguish Autofix, marked conversations and unconfirmed
GitHub requests. Unconfirmed resolutions stay visible for retry.
A pending row offers Resolve in its header for an immediate retry.
After GitHub confirms the change, both panes refresh the conversation
even if clearing the local mark fails. The Messages pane reports the
local failure separately.
Marking a thread collapses it like a resolved thread, with a clock instead
of the resolved checkmark. Cancelling the mark expands it again. Both
states keep a clickable disclosure header, and copying remains available
while collapsed. Expanding a pending thread exposes its contents and
Cancel action. A resolved thread offers Unresolve. Resolution
never disables browsing a thread.

## Potential future plans

Not scheduled, recorded so the pieces already built line up with them:

- Conversation search: put its entry point at the bottom of the left
  sidebar, with repository-scoped access from the context menu. Search
  across repositories and agents, including retained conversations from
  deleted worktrees, and open the existing transcript viewer at the
  matching message. Start with ripgrep over rebuildable decoded text,
  without a database; measure before adding a full-text index.
- An Answer Agent intent so a blocked question can be answered from a
  notification or a phone.
- A login-item helper if delayed notifications prove annoying.
- Seeding the local buffer from `pane read --format ansi` on attach so
  scrollback reflows on resize, keeping the wheel local off the
  alternate screen.

### Assessing a move to sandvault 2

Homebrew's sandvault 1.44.0 ships the pre-release `sv2` alongside `sv`
on Apple silicon. An opt-in Mac trial with a fresh profile would let us
test the account boundary and session lifecycle before moving an
existing workspace. [Upstream proposal][sv2-pr].

For a host-side trial, run [`script/sv2-trial`](script/sv2-trial) in a
normal Mac terminal after `sv2 install`. It creates a fresh profile,
prints its identity and paths, checks SSH policy with `sv2 doctor` and
looks up a detached herdr workspace from a second launch. It prints
the profile name for further testing and eventual removal.
A host run with sv2 0.3.0 on 3 December 2026 confirmed the mode-0700
home, SSH login refusal, shell pipe round trip and detached workspace.
The trial exercised a shell pane. Live agent input, resize, transcript
resume and iPhone control remain separate integration tests.

- **Launching and steering.** After an administrator runs `sv2 install`,
  the public CLI handles the account switch, clean environment and
  default-deny policy in the profile account's own login context.
  `SandvaultLauncher`, `sanductor new` and `script/attach` could use
  `sv2 -p PROFILE shell COMMAND` in place of assembling sudo commands.
  Setup and herdr startup also expect v1's `~/configure`. Other callers
  detect `SV_SESSION_ID` or derive paths from the username. Use
  `SV2_PROFILE` and `SV2_WORKSPACE` and pass the app's session label
  explicitly. Detached children can survive the launcher. Test the
  app's actual herdr JSON pipes, input, resize and reattach after quit
  with both agents. Measure cold attach and idle process launches.
- **Conversation history.** The Mac reads and watches Claude and Codex
  transcripts in the v1 sandbox home for Reader, resume, backups and
  retention. The sv2 home is mode 0700. Move discovery and tailing
  into the profile account and stream the records to the existing
  readers. Verify an older conversation from a deleted worktree too.
  The host's private backup holds only the newest conversation per
  worktree. Install the hooks from trusted source and resolve the event
  directory in the guest. The sv2 home template feeds every profile.
- **Remote access.** sv2 explicitly refuses SSH logins to its accounts.
  Its sshd configuration denies the `sv2-sandboxes` group, including
  public-key authentication, because an SSH login would start outside
  the profile. Sanductor's v1 key and `SetEnv` cannot grant that access.
  The iPhone uses that login for its sidebar, Reader, terminal and
  session creation. It can steer an agent after the Mac app quits.
  One way to keep that would be an authenticated Mac-side service that
  exposes only those operations and runs independently of the app.
  Keep v1 available to phone users while that design is evaluated.
- **Host trust.** The helper reduces privileged work on guest-controlled
  files. Sanductor still runs Git and GitHub operations in shared
  checkouts. Its Git checks and explicit host signing and pushing remain
  necessary. Leave sv2's optional guest GitHub token and write-enabled
  deploy keys out of setup. Upstream also documents a remaining limit
  to the sandbox policy in its [security model][sv2-guide].

An agent may need to read private issues, reviews or CI logs itself.
Both v1's `sv-gh-token` and `sv2 gh-token` guide the user through creating a
fine-grained personal access token. Both prefill read access to issues,
pull requests, contents, Actions and commit statuses. `--owner` selects
one user or organisation. On GitHub the user can choose one repository,
several or all repositories of that owner, subject to their access and
organisation policy. The five permissions concern repositories. Any
organisation-level API permissions would need a separate grant.
sv2 can suggest the current repository. Neither
helper verifies the permissions or repository selection of the pasted
token. Every agent sharing the profile can read its gh credential.
[v1 helper][sv1-token] · [sv2 helper][sv2-token] · [GitHub PATs][pat].

The Mac session form resolves the selected worktree (or the checkout
for a new worktree) on the host and looks up its GitHub repository ID.
Checking Read-only GitHub access looks for a saved token. The user
opens the GitHub creation form with a button. Sanductor asks sandvault
1.45 or later for the URL with
`sv-gh-token --days 30 url OWNER/REPO`. The host CLI equivalent is
[`script/github-token-url OWNER/REPO`](script/github-token-url).
Sanductor names the token `Sanductor OWNER/REPO`, shortening long names
to GitHub’s 40-character limit. It prefills the primary repository’s
owner, the five read permissions above and a 30-day expiry. When the
helper also requests read access to Dependabot alerts, Sanductor
removes `vulnerability_alerts=read` before opening the form.
GitHub leaves repository selection to the user.
Choose **Only select repositories**, include the
primary repository and any others it needs from the same owner, then
click **Generate token**. GitHub may require organisation approval.
[Merged helper][sv1-token] and [GitHub’s creation flow][pat].

Paste the PAT into Sanductor’s secure field and choose Save. The host
checks that the token authenticates as the active GitHub account,
reads the primary repository and expires within 30 days. Repository
selection and permissions are set on GitHub.
The host saves the PAT and its verified expiry together in Keychain,
keyed by account and primary repository ID. The form shows the expiry.
Daily maintenance and the next use remove expired credentials, and the
form offers a new token. Older entries acquire an expiry on validation.
Each opted-in launch rechecks the saved token with GitHub. A rejected
token can be replaced in the same form.
Agents share the v1 sandbox account. Only the selected agent process
and its children inherit the variables.

The form carries only the approved account and repository IDs. Sanductor checks the
selected worktree’s GitHub ID again before passing the token.
Expired or revoked tokens need a new GitHub authorisation. Starting an
agent or choosing Resume last session on the worktree form uses its
current Read-only GitHub access selection. The host verifies the grant
for the worktree before each launch attempt, including resume fallbacks.
The agent and its children receive the same saved
PAT in `GH_TOKEN` and `GITHUB_TOKEN`. The host hands it to the agent's
launch subshell over a single-use Unix socket, checking the receiving
account and the peer PID against the new pane’s foreground processes.
The pane command contains only the socket path and a digest.
The workspace, login shell, prompt, shell history and session metadata
receive no PAT from Sanductor. An unchecked launch clears both
variables in its subshell. Reattaching keeps the running process.
Automatic resumes and resumes from conversation history start without
a token.

GitHub’s organisation grant inspection endpoints require a separately
authorised GitHub App and an exact match to the presented PAT.
Ordinary user credentials cannot inspect the full grant on a
personally owned repository.
[Organisation PAT APIs][org-pats].

For automatic issuance, a user-owned GitHub App could register with
read-only permissions and be installed across an organisation. For each
authorised session the host could mint a one-hour token for just its
repository, keeping the App private key on the host. GitHub enforces
both limits. The helpers accept fine-grained PATs only, so installation
tokens would need a different issuance and renewal path.
[GitHub App tokens][app-token].

For existing users, rehearse the move with a disposable v1 workspace.
`sv2 migrate --dry-run` previews the same-volume move from
`/Users/Shared/sv-USER` to `/Users/sandvault/USER/default`. Stop the
sessions, export retained transcripts and save Sanductor's host metadata
before moving. The migration repairs linked worktrees and skips
colliding entries. The old home at `/Users/sandvault-USER` stays behind.
The new account starts with its own home at `/Users/sv2-USER-default`.
Sign in there and replace any deploy keys the repository needs. Remap custom
roots, worktree metadata, Claude project directories and Codex recorded
working directories. Check resume, backup attribution and pending
Autofix state before enabling schedules or cleanup. Rehearse the manual
move back and Git worktree repair, preserving conversations created
during the trial before removing the profile. [Migration guide][sv2-migrate].

The most useful new feature would be assigning repositories to named
profiles, for example keeping unpublished advisory work in an account
separate from routine PRs. v1 already offers profiles. sv2 adds
composable policies and `doctor` can report configuration drift.
Each profile needs its own agent sign-in. The limit is 16 per host
user in 1.44.0. A running herdr server keeps its original policy
until restarted. [Policy guide][sv2-policies].
Agent definitions could extend the launcher picker, though full support
still needs an `AgentRunner` for models, transcripts and resume.
A separate, finite browser or simulator job could return screenshots
to Review. The [herdr wrapper][sv2-herdr] refuses both extras because
they expire while its panes live on. Simulator apps run as the sandbox
account outside its process policy, so this would be an explicit opt-in.

#### Bundling only the v1 files Sanductor uses

The current Homebrew cask already installs `herdr`, `ripgrep`, `gh`
and `sandvault`. The signed zip relies on the setup checker to find
them. Bundling v1 would remove one external dependency and let setup
offer its own copy of `sv build`. Both routes would still need
Homebrew, usable Git, a host Git identity and GitHub login, authorised
sandbox setup and a sandbox login for at least one of Codex or Claude.
Full Xcode and the development linters are for building from source.
[Cask][sanductor-cask] · [Setup checks](Sources/SanductorData/SetupChecker.swift).

The 1.44.0 formula's v1 runtime contains 35 entries, including one
symlink, totalling about 318 KiB before compression. A release build
could fetch a checksum-pinned upstream archive and copy an explicit
file list into the signed app. Sanductor's repository would carry the
pin and list. Keep the upstream licence and notices with the bundle.

| Candidate resources, relative to upstream | Entries |
|---|---:|
| `sv`, `helpers/{sv-logging,sv-identity,sv-ownable}.sh`, `helpers/workspace-readme.md` | 5 |
| `guest/home/{configure,.zshenv,.zprofile,.zshrc}` | 4 |
| `guest/home/bin/{claude,codex,herdr,sv-tool-prompts.sh}` | 4 |
| Guest clipboard support via `guest/home/bin/pbcopy` and the `pbpaste` symlink | +2 |
| Guided personal access token setup via `sv-gh-token` | +1 |

The 13 core files occupy 136,628 bytes. All 16 entries occupy 148,850
bytes of regular-file content, before the licence. A staged copy passed
shell syntax, version and help checks. This is a candidate for
Sanductor's features. Full v1 CLI compatibility includes more agents,
browser and simulator helpers, the clone command and other integrations.
Upstream tests can run in packaging CI without shipping in the app.
If the aim is a single download, bundling all 35 entries would keep
upstream behaviour for about 172 KiB more than the 16-entry selection.
[v1 launcher][sv1-launcher] · [Formula][sandvault-formula].

Two integration details determine whether the smaller bundle works.
First, `sv` links a host Claude skill whenever `~/.claude` exists. Its
target also expects `sv-clone`. Suppress installation of that optional
skill or ship the skill and its dependencies. Second, the generated
build-home helper embeds the absolute path to `guest/home`. Use the
installed app's stable path, point setup at its bundled executable and
regenerate the helper when adopting a Homebrew installation. Preserve
the account, workspace, transcript access and authorised phone keys.
Agree which installation manages repairs and uninstall if both exist.
Verify fresh setup, adoption, repair, app upgrade and iPhone attach on
a Mac before dropping the cask dependency. A private bundle also puts
security updates on Sanductor's release schedule. [Upstream fix after
1.44.0][sv1-fix].

[sv1-launcher]: https://github.com/webcoyote/sandvault/blob/v1.44.0/sv
[sv1-fix]: https://github.com/webcoyote/sandvault/pull/436
[sv1-token]: https://github.com/webcoyote/sandvault/blob/v1.45.0/sv-gh-token
[sanductor-cask]: https://github.com/Homebrew/homebrew-cask/blob/2294f7974bbc8521b12533719f1c7894b58c2fec/Casks/s/sanductor.rb
[sandvault-formula]: https://formulae.brew.sh/formula/sandvault
[pat]: https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens
[org-pats]: https://docs.github.com/en/rest/orgs/personal-access-tokens
[sv2-pr]: https://github.com/webcoyote/sandvault/pull/401
[sv2-guide]: https://github.com/webcoyote/sandvault/blob/v1.44.0/README-SV2.md#what-a-sandbox-can-and-cannot-do
[sv2-policies]: https://github.com/webcoyote/sandvault/blob/v1.44.0/README-SV2.md#policies-what-a-profiles-sandbox-allows
[sv2-migrate]: https://github.com/webcoyote/sandvault/blob/v1.44.0/README-SV2.md#moving-from-sv
[sv2-herdr]: https://github.com/webcoyote/sandvault/blob/v1.44.0/sv2/agents/herdr/run.sh
[sv2-token]: https://github.com/webcoyote/sandvault/blob/v1.44.0/sv2/crates/cli/src/credentials.rs
[app-token]: https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-an-installation-access-token-for-a-github-app

## Risks

| # | Risk | Mitigation |
|---|---|---|
| R1 | herdr is pre-1.0; releases may change behaviour | schema'd protocol; integration tests run against the real server so drift fails loudly; app-owned PTYs are not acceptable because they forfeit resilience |
| R2 | the `xcode-27` runner image may change or lag betas | jobs require Xcode 27.2 and fail loudly; self-hosted is the fallback |
| R3 | agent transcript formats drift | tolerant decoders, per-release fixtures |
| R4 | sandvault updates could change paths, profile or sudoers | `SandvaultLauncher` is the single construction point |
| R5 | resume ids depend on transcript internals | record defensively; fall back to a fresh session in the same worktree |
