# Running workflows

A run takes an issue through its workflow: one of your tracker's ([Issue trackers](trackers.md)), or a task you type.
Start runs from Emacs or from the shell. Runs on different issues go at once, as the pool allows. Emacs runs them all,
whichever way they were started, and keeps each one's journal.

## Starting runs

| Command | Does |
|---|---|
| `M-x agent-workflow-run-ticket` | Run workflows on one or more issues |
| `M-x agent-workflow-run-task` | Run a workflow on a task you type ([below](#on-a-task)) |
| `M-x agent-workflow-run` | Run a workflow that takes no ticket ([below](#without-a-ticket)) |
| `M-x agent-workflow-list` | The project's runs ([The runs' list](#the-runs-list)) |
| `M-x agent-workflow-toggle-sidebar` | Show or hide the runs under treemacs ([Under treemacs](#under-treemacs)) |
| `agent-workflow run ISSUE...` | Start runs from the shell, each issue with its own workflow (`--workflow NAME`: with that one) |
| `agent-workflow run --task TEXT` | Start a run on a task from the shell (`-`: its text from stdin) |
| `agent-workflow run --workflow NAME` | Start a workflow's own run from the shell, with no ticket (`--input NAME=VALUE`: its inputs) |

```sh
agent-workflow run demo-a1b demo-c3d           # each with its own workflow
agent-workflow run demo-epic --workflow quick  # an epic's open issues, with quick
agent-workflow run --task - < task.md          # a task: its first line its title, the rest its description
```

`M-x agent-workflow-run-ticket` asks for the issues, then each one's workflow:

- **The issues:** the project's open issues, as your tracker lists them, each with its labels after it
  (`agent-workflow-issue-affixes-function`). Pick several at once, separated by a comma, or by `;`, `|` or `&` when a
  title has a comma (the prompt says which). An epic stands for its open issues ([Epics](trackers.md#epics)).
- **Its workflow** is always asked. Every workflow that takes a ticket is listed, grouped by where it comes from (yours,
  the project's, the starters), each row its description, its jobs and the types it's for.
- Those that fit the issue come first in each group, marked ●, and the first of them is selected. A workflow fits when
  the issue's type is in its `for:`, or when the issue has its `workflow:NAME` label. The others are marked ○ and
  dimmed.

In a project no tracker serves, it asks for a task instead ([below](#on-a-task)).

From the shell, without `--workflow`, an issue's workflow is its `workflow:NAME` label's, else the one whose `for` has
its type.

An issue is refused, and the others started, when it's closed, already has a run, has no workflow that fits (or
several), or its workflow takes no ticket. So is a project's workflow you don't trust yet, from the shell
([Trust](#trust)). In a project no tracker serves, issues are refused, saying to run on a task.

- A run whose issue is blocked is queued until its blockers close, saying by what. It's looked at again every
  `agent-workflow-queue-check` seconds (30).
- A free agent goes to the highest-priority run first (its issue's priority), then to the run started first.
- A run started from Emacs opens its [pane](#a-runs-pane). One started from the shell prints its log instead
  ([From the shell](#from-the-shell)).

### On a task

`M-x agent-workflow-run-task` runs a workflow on a task you type, in any project, with a tracker or without. It reads
the task's text (a line, its title; `C-q C-j`, then its description), then asks its workflow as an issue's is asked,
those for `task` first. From the shell: `agent-workflow run --task TEXT`, `-` reading the text from stdin. Without
`--workflow`, its workflow is the one whose `for` has `task` (the starters' `feature`).

- Its first line is its title, the rest its description. Its type is `task`, its priority 2, and it has no labels.
- Its id is `task-N`, the project's next: `task-1 · feature`. It stands where an issue's id would: in its folder, its
  worktree, its log, `{issue}`, and `logs task-1`, `status task-1`.
- Its branch is named by its type and title: `task/task-1-lexer-read-string-escapes`.
- It's kept in its run (its `state.json`). Nothing is written in a tracker, its merge closes nothing, and only its
  branch is watched ([Changed by hand](#changed-by-hand)).
- `{issue.acceptance}` and `{issue.notes}` are empty.
- A workflow that takes no ticket is refused.

### Without a ticket

`M-x agent-workflow-run` starts a workflow that takes no ticket (one that doesn't say `ticket: true`). It asks which, in rows as an
issue's workflow is asked, each marked ▶, then each of its [inputs](workflows.md#inputs), if it has some. From the
shell: `agent-workflow run --workflow NAME`, its inputs given with `--input NAME=VALUE`, once each.

```sh
agent-workflow run --workflow release --input version=1.4.0 --input kind=minor
agent-workflow run --workflow release --input version=1.4.0 --input notes=- < notes.md
```

- The run is named by its workflow and its number: `release · run 3`. The workflow's name stands where an issue's id
  would: in its folder, its worktree, its log, and `logs NAME`, `status NAME`.
- Its branch is its own, `run/release-3`, cut from your checkout's HEAD.
- It uses no issue: nothing is written in a tracker, and its merge closes nothing.
- A workflow has one run at a time. If its last run's worktree is still there (cancelled, failed), it's removed first,
  and its branch kept. If that worktree has uncommitted changes, the new run is refused, and nothing is lost.
- Its inputs are checked before anything starts: one it doesn't have, a value its input doesn't take, or a required
  one missing refuses the run, each said (`release: version 1.4: doesn't match its pattern, ^[0-9]+\.[0-9]+\.[0-9]+$`).
  One not given takes its default. The run keeps them, and its pane says them at its top.

## How its jobs run

A run's jobs start once their `needs` are done. A job whose `if` doesn't hold at that moment is skipped. Jobs that don't
need each other run at once, as the pool and the [limits](#limits) allow. They all share the issue's branch:

- **A job that edits** (one of its agents may edit) works in the issue's worktree, one at a time. The next one waits and
  says so: `tests: waiting for docs, which edits the branch`.
- **A job that only reads** works on a snapshot of the branch: a worktree of its own,
  `.agent-shell/agent-workflow/worktrees/ISSUE@JOB`, detached at the branch's commit when the job starts, removed when
  it's over. It runs beside the others.
- Each job's start in the journal says which commit it saw.

The issue's worktree is `.agent-shell/agent-workflow/worktrees/ISSUE`, on the issue's branch
(`feat/demo-a1b-lexer-escapes`, `fix/` for a bug). It's made from your checkout's HEAD the first time a job needs it,
locked with the issue as its reason, and kept out of git (`.agent-shell/` goes in the repository's `info/exclude`).

Git makes worktrees and snapshots in the background, with your repository's `post-checkout` hook, however long that
takes. The job's first step starts once they're there. Until then the job says `waiting for its worktree`, and counts for
the [limits](#limits). If git fails, the run asks you, with what git said: go on (try again), skip the step, or stop.

A job running a whole workflow (`workflow: leaks`) has its jobs put in the run, named `leaks.audit`, `leaks.fix`: they
run, wait and are sent back as the run's own ([A job running a workflow](workflows.md#a-job-running-a-workflow)).

A job's steps run in order. A job with an agent step keeps that agent to its last step.

- The agent ends its step itself with `agent-workflow done OUTCOME "notes"`, then ends its turn
  ([Ending its step](agents.md#ending-its-step)).
- A turn that ends without it leaves the run waiting for you: tell the agent in its session, or run its step again.
- When a job is over, its agent stops and the next jobs start.

A job that can't start says why, in its pane and in `status`:

```text
build: waiting for an agent: 3 of 3 work
build: waiting: feature at its limit, 3 of 3 agents
merge: waiting: merge at its limit, 1 of 1
docs: waiting for build, which edits the branch
build: waiting for its worktree
build: waiting: runs are paused
```

### When it's done

The run is done when every job is done or skipped.

- Its worktree is removed, unless it has uncommitted changes.
- Its branch is deleted too (`branch: delete`, the default), once its work is in the main branch: merged by the run's
  merge, or before. No commit is ever lost.
- If it isn't merged, or its worktree was kept, the branch stays. Its log says why:
  `its branch feat/demo-a1b-lexer kept: not merged into main`.
- `branch: keep` always keeps it.
- A run that's cancelled or fails keeps its branch ([Stopped, then on again](#stopped-then-on-again)).

### In your checkout

A workflow with `runs-in: checkout` runs in your checkout, with no worktree and no branch of its own.

- Its jobs that edit work in your checkout, on the branch it's on, and commit there. A job that only reads works on a
  snapshot of its HEAD.
- A job that edits starts only while your checkout has no uncommitted changes, since its agent would commit them. Until
  then it waits: `build: waiting: your checkout has changes not committed (commit or stash them)`.
- A project's checkout has one such run at a time.
- Going back with its work discarded (`C-u`, `--discard`) is refused there: it would reset your checkout.
- On your tracker's issue, the issue is closed once the run is done.
- Its pane's git line says where it works: `⎇ main   your checkout, from 881e46c · 1 commit of its`.
- Its commits are those made while one of its agents that edit worked, from its step's (or its fix's) start to its
  `done`. Your commits before, between and after aren't listed as its, nor are their files, nor those you make while a
  job that only reads works (it works on a snapshot and commits nothing in your checkout). One you make while its agent
  that edits works is counted as its: git can't tell them apart.
- Uncommitted changes are counted (`· 2 not committed`), not listed.

## A run's pane

A run started from Emacs opens its **pane**, in the window you're in: an [Agent
UI](https://github.com/smyrgeorge/agent-ui) canvas named `ISSUE · WORKFLOW`, with `· run N` added for the issue's later
runs. Each run gets its own. Emacs draws it from the run's state, journal and log; no agent writes it.

![A run's pane as it runs](images/pane.png)

Under the issue's title come its tiles, then a box for its branch and one for its jobs (its jobs at work last, what
it asks you under the one it's about), then Notes and Log, each in a box titled with what it holds:

```text
demo-a1b: Lexer escapes
┌State────────┐┌Time───────────────┐┌Cost──────────┐┌Tokens──┐┌Jobs────────┐
│◆ needs you  ││15m 12s  of 3h 00m ││$1.24  of $15 ││182k    ││1 / 4  done │
└─────────────┘└───────────────────┘└──────────────┘└────────┘└────────────┘
⏵ Cancel
╭─ ⎇ feat/demo-a1b-lexer-escapes ──────────────────────────────────────────╮
│ from main@62651d7 → into main                                            │
│ ⏵ Worktree   ⏵ Magit                                                     │
│                                                                          │
│ 2 commits                        │ 2 files changed · 1 not committed     │
│ 5f20fa9  Lexer: escapes tested   │ M lexer.el       +2 −0  not committed │
│ 2b437d2  Lexer: string escapes   │ A test-lexer.el  +1 −0                │
╰──────────────────────────────────────────────────────────────────────────╯
╭─ Jobs · 1 of 4 done · ◆ review needs you ────────────────────────────────╮
│ ✓ build      2m 34s  agent bu…   │ [build ✓ r2] → [docs ✓ r2]            │
│ – security           its if: …   │   → [review ◆ r2] → [merge ○]         │
│ ◆ review    12m 56s  agent re…   │                     (a graph)         │
│ ○ merge                          │                                       │
│ ──────────────────────────────────────────────────────────────────────── │
│ ◆  review  agent review · Opus 5.5 · high effort · step 1     asks you   │
│    │ ≡ Read lexer.el                                                     │
│    │ ? Should the escape table also cover Unicode escapes?               │
│    ╰ 2 actions in this turn · waiting for your answer                    │
│ ⏵ Go to it                                                               │
│                                                                          │
│ Unicode                                                                  │
│ needs you · review                                                       │
│ review asks: Should the escape table also cover Unicode escapes?         │
│  ( ) Yes, \u{…} and \U…  the table gets both forms                       │
│  ( ) No, not now         a ticket of its own for later                   │
│  ✎ Add a note                                                            │
│  ⏵ Answer   ⏵ Go to it                                                   │
╰──────────────────────────────────────────────────────────────────────────╯
╭─ Notes · 3 ──────────────────────────────────────────────────────────────╮
│ ✓ build             13:04 · Escapes read; tests in test-lexer.el         │
│ ✓ review            13:07 · changes · \u isn't read (lexer.el:42)        │
│ ✓ build · round 2   13:10 · \u read too, with its test                   │
╰──────────────────────────────────────────────────────────────────────────╯
╭─ Log ────────────────────────────────────────────────────────────────────╮
│ ◆ 1 warning · 12 events                   13:01 – 13:13 · 12m 05s        │
│ 13:10  ✓  build   done                      2m 34s                       │
│        ┊  3m 00s                                                         │
│ 13:13  ◆  review  waits for you: review: its agent asks you: Should th…  │
╰──────────────────────────────────────────────────────────────────────────╯
```

From the top:

- **Its title**, over the tiles: its issue's title, for a run on a ticket. For a workflow's own run with
  [inputs](workflows.md#inputs), what it was given instead: a list under `inputs`, an input a line, its name then its
  value whole (a long one wraps).
- **Tiles:**
  - **State**, coloured by it: ● running, ◆ needs you, ○ queued, ✓ done, ✗ cancelled, ✗ failed. What it's at, what it
    waits for and why it ended are further down: its jobs' box (what it asks you), its Log.
  - **Time** it has run, **Cost** spent, and **Tokens** (shown when it has a token budget, or has spent some). Each is
    shown against its budget, if it has one. A cost with `+` (`$1.50+`) leaves out an agent that reports none.
  - **Jobs:** how many are done, of all.
- **Cancel**, under the tiles while the run isn't over. It asks first, saying what it stops and what it keeps (its
  branch and worktree). It's the same as `M-x agent-workflow-cancel`.
- **Close**, in its place once the run is over (done, failed or cancelled): it closes the pane, as `q` does. Nothing
  stops, and its branch, worktree and folder stay.
- **Its branch**, where its work is, in a box titled ⎇ its branch (`⎇ main · your checkout` for a run in your
  checkout):
  - Its first line says where it started, the branch and commit of your checkout (`from main@62651d7`), and → the
    branch its merge goes into. Once merged or deleted, it says so; `no commit · deleted` means there was nothing to
    merge. It also says when its worktree is removed, and shows a reading job's snapshot. A run in your checkout says
    its commits and what isn't committed, else `no commit of its own, nothing changed`.
  - **Worktree** opens its worktree in Dired, and **Magit** in Magit. Once the run is over, **Remove worktree** removes
    a worktree it kept (asked first).
  - Its latest commits and its files changed since it started, side by side (one under the other where the pane is
    narrow): `RET` on a commit shows it, on a file opens it. Uncommitted files are marked.
  - Started from a branch other than the main branch, it says so: that branch's commits not in the main branch are
    merged with it.
  - A worktree about to be removed by itself counts down, with **Keep worktree** ([Cancelling](#cancelling)).
  - It's looked at again every 15 seconds while a window shows the pane (`agent-workflow-pane-where-every`), git read
    in the background: Emacs doesn't wait on it. A pane in no window is looked at once it's shown again.
- **Its jobs**, in a box titled `Jobs · 1 of 4 done` (`Jobs · 4` before the first is done, `Jobs · 4 done` at the end;
  `· ◆ review needs you` after it while the run waits for you):
  - Its checklist and the graph of its jobs side by side, each half the box (one under the other where the pane is
    narrow). In the graph, each job and its `needs`, marked and coloured by its state, with its round past 1.
  - The jobs of a workflow it [imports](workflows.md#a-job-running-a-workflow) are a group, named after the job that
    runs it, one inside another when that workflow imports one too. In the graph, a titled border around them, with one
    arrow from what the job `needs` and one to what needs it. In the checklist, a line with how many of them are done
    (`2 of 5 done · 1 skipped`), its jobs under it.
    - Inside, a job's name is without the group's: `leaks.audit` is `audit`. The checklist keeps the whole name of two
      jobs that would read the same. Everywhere else, the names are whole, as the commands take them
      (`agent-workflow answer publish leaks.history`).
    - A group's mark and colour are what matters most in it: ◆ a job waits for you, ✗ failed, ● running or between two
      jobs (○ in the checklist between two), ⊘ cancelled, ✓ done, – all skipped, ○ to come.
    - `RET` or a click on a group of the graph folds it to one box, with its mark and how many jobs it holds, and again
      unfolds it. It stays so as the pane is drawn again.
  - The checklist: each job with its steps under it: status, agent and its model (`agent review (Opus 5.5)`), round,
    try, time. The model is the one the agent's session runs on while it's there, and once it's gone, the one it ran
    on, as the run's journal kept it.
  - In the checklist, a job waiting for you is ◆, timed. A skipped job shows its `if`. A job that edits but committed
    nothing says `no commit`. The merge says `merged` or `nothing to merge`. A job waiting to start says why.
  - A failed step that an agent is fixing shows ✗, who and the try (`ci fixing it · try 1 of 6`), and its job says
    `fixing`.
  - A job stopped by the run's cancel or failure is grey and says `cancelled`; the graph shows it ⊘.
  - A job that started unfolds to its rounds (`RET` on it, `▸` before its detail): when each started and ended, how
    long it took, and how it ended if not done (`changes`, `replaced`, `cancelled`, `failed`). One that runs says
    `running`. What you unfold stays unfolded as the pane is drawn again.
- **A box per running job**, last in its jobs' box, each redrawn every second while a window shows the pane (in none,
  behind another tab or in another workspace, it's redrawn as it's shown again). Its header shows ● running or ◆
  waiting for you, the job in its Log colour, what it runs, and how long. Its last lines follow on a rail
  (`agent-workflow-pane-box-lines`, 5), and a footer closes them.
  - **A script's box:** its step, `step 2 of 3` and its try, then its command (muted) and the last lines of its output.
    Errors are red and warnings yellow. Colour codes are removed, and a line redrawn in place shows its last state. Its
    footer says `the last 5 of 214 lines · 1 error`, with **Show output**.
  - **An agent's box:** what it runs on, as its session reports it (`agent build · Opus 5.5 · high effort · step 2
    (implement)`), and how long its turn has been. Until the session reports, it shows what was asked.
  - Then the agent's last actions, each marked by its kind: ❯ a command, ≡ read, ◎ search, ↓ fetch, ± edit, ⊖ delete, →
    move, ∴ think. The latest is bright, the earlier ones muted.
  - Then what it asks you (?, `asks you`), `4 actions in this turn`, and **Show session** (**Go to it** while it asks).
  - Right under it, with no line between them, what the run asks you about that job, while it waits for you: a line
    says on what (`needs you · review`), and its answers are buttons ([What a run asks you](#what-a-run-asks-you)).
    What you choose or type in it stays as the box changes. A question about a job with no box at work (a result
    waiting for your OK) comes last in the jobs' box.
- **Notes**, in a box titled with how many, once an agent wrote some: each agent's verdict when it ended its step, one
  line each, in order. A line shows its job (with its round
  past 1), the time, its outcome (unless `done`) and its verdict. The verdict is the first line of its notes (agents are
  told to start with it, 80 characters at most), else their first sentence. `RET` shows a note whole.
- **Log**, in a box: its last 12 events, shorter than its `log.txt`, one line each in columns:
  - Each line has the time (shown when it changes), a mark (below), the job in its own colour (none for the run's own
    events), what happened, and how long it took (a script, a fix, a job, the run).
  - A step's line starts with its name, muted except for what went wrong: `push exited 1`.
  - A pause of 5 minutes or more shows between two lines (`┊ 17m 00s`).
  - A job's agent step starting and ending is left out: the job's own lines say it.
  - Above the lines: its errors and warnings counted, its events, and its span (`16:22 – 17:24 · 1h 02m`). It scrolls
    back through its last `agent-workflow-pane-log-lines` (200).

| Mark | In the Log |
|---|---|
| ▸ / › | Started / a step started |
| ✓ / ✗ | Done / failed |
| – | Skipped |
| ↻ | An agent (or its `on-fail` script) fixing it |
| ↺ | Run again from a step |
| ◆ | Waits for you |
| ✎ | Answered |
| ↶ | Sent back |
| ⎇ | Merged, rebased, its branch deleted or kept |
| ⊘ | Cancelled, interrupted |
| ★ | The run done |

### Its keys

The pane is an Agent UI canvas: its keys are the canvas's ([Agent UI's canvas](https://github.com/smyrgeorge/agent-ui/blob/main/docs/canvas.md#keys)).

| Key | Action |
|---|---|
| `RET` or a click (on a button) | Press it |
| `RET` (on a commit, a file, a note) | Show the commit, open the file, show the note whole |
| `q` | Close the pane; the run goes on |

The pane stays until you close it with `q`, whether the run is done or not. Nothing closes it by itself. A done run
shows ✓ done.

- Closing the pane stops nothing. It's made again when you look (`M-x agent-workflow-list`, `RET`).
- A pane that's open (its run started from Emacs, or you looked) comes back into a window by itself when its run needs
  you, if its window was closed: another window, not the one you're in.
- A run started from the shell gets its pane when you look.
- `agent-workflow-pane-on-start` says how a run started from Emacs shows its pane: `here`, in the window you're in (the
  default); `hidden`, in no window, listed [under treemacs](#under-treemacs) only, and not opening by itself even when
  its run needs you; or a function of yours, called with the run.

### The runs' list

`M-x agent-workflow-list` lists every run of the project, the latest started first: those this Emacs runs (started from
here or from the shell), and those over, read from their folders. Each line shows when it started (`2026-12-07 20:22`),
its issue, which run of it, its workflow, its state, how long it ran, what it spent, and what it waits for or which
jobs work. It follows the runs as they change.

| Key | Action |
|---|---|
| `RET` | Open the run's pane, in the list's window (a window already showing it is selected instead) |
| `g` | Read the runs again |
| `q` | Close the list |

### Under treemacs

While [treemacs](https://github.com/Alexander-Miller/treemacs) is shown, a small window under it lists the open runs of
the projects it shows. A run is open while it isn't over (queued, running or waiting for you, its pane open or not, one
started from the shell too), and once it's over while its pane is open: close its pane (`q`) and it goes. No open run
left, or treemacs hidden, and the window goes too. Each frame has its own, for the projects its treemacs shows (a Doom
workspace's). Two lines a run:

```text
 WORKFLOWS                  ● 1  ◆ 1  ✓ 1
 ● sample-ui · run 2                     12s
   ■■□ 1/3 · second, third
 ◆ demo-a1b · feature                 4m 10s
   ■■■□ 3/4 · review: its result waits for your OK
 ✓ demo-c3d · quick                  12m 14s
   ■■■ 3/3 · done
```

- Its state's mark: ● running, ◆ needs you, ○ queued; once it's over, ✓ done, ✗ failed, ✗ cancelled (muted). Its
  name, its time at the right. The header counts them by state.
- A cell a job, in its workflow's order, coloured by its state (done, running, needs you, failed; □ not yet), how many
  are done, then what it's at: the jobs working, what it waits for, or how it ended.
- `RET` or a click on a run shows its pane: the window already showing it, else the window that has it as a tab (Emacs's
  tab line), else the window you were in (never treemacs's, nor a side window's: the one you were in last before them).
  A click on its header opens the runs' list.
- While a run waits for one of its agents, what it waits for (yellow, short: `needs review`, the job's name; whole when
  you hover over it) opens that agent's session instead, shown the same way: when the agent asks you something in its
  session (at its question), or ended its turn without saying it's done.
  You answer it there, not in the pane. Whatever else a run waits for (a script that failed, your OK on a result, a
  question of the run's own) opens its pane, and its name always does. Hovering over a run shows what it waits for, or
  why it failed, whole.
- It's as tall as its runs, `agent-workflow-sidebar-runs` (6) at most, then they scroll. Under agent-workspace's crew,
  if that's shown too.
- It's on by default. `agent-workflow-sidebar` set to nil: never; `M-x agent-workflow-toggle-sidebar` switches it there
  and then.

## What a run asks you

A run waits for you when it can't go on alone. Its state is ◆ waiting, its jobs' box says why (`needs you · JOB`, its
title `· ◆ JOB needs you`): under the job's live box, else at its end, and its log
says how to answer from the shell. `agent-workflow-needs-you-functions` is called then, for a notification of your own
([Hooks](lisp.md#hooks)).

| It asks | In its pane | Elsewhere |
|---|---|---|
| A result waits for your OK (`approve: true`) | **Approve**, **Reject…** | `M-x agent-workflow-approve`, `M-x agent-workflow-reject`; `agent-workflow approve ISSUE`, `reject ISSUE NOTE` |
| A job sent the work back too often, or a round changed nothing | A form: go on, accept it as it is, or stop, with a note for each job | `M-x agent-workflow-confirm`; `confirm ISSUE go\|accept\|stop [--note-to JOB NOTE]` |
| A script's retries are used up | **Go on**, **Go on, with a note…**, **Skip its step**, **Stop** | `confirm ISSUE go\|skip\|stop` |
| A step broke, or was interrupted | **Go on**, **Skip its step**, **Stop** | `confirm ISSUE go\|skip\|stop` |
| Its merge waits (your changes, or its branch changes `.agent-workflow/`) | **Go on**, **Stop** | `confirm ISSUE go\|stop` |
| Its budget is used up | A form: go on with more (dollars, tokens, time), or stop | `confirm ISSUE go --more-cost N --more-tokens N --more-time 1h`, or `stop` |
| Its issue was closed or deferred by hand | **Go on (the issue in progress again)**, **Cancel the run** | `confirm ISSUE go\|cancel` |
| Its branch lost a job's commits | **Go on**, **Stop** | `confirm ISSUE go\|stop` |
| Its agent ended its turn without `done` | **Run its step again**, **Run it again, with a note…**, **Cancel the run** | Tell the agent in its session; `back ISSUE JOB[.STEP] NOTE` (its step again), or `cancel ISSUE` |
| Its agent asks in its session | Its own buttons, or its form | Its session ([below](#when-an-agent-asks-you)) |
| An [ask step](workflows.md#ask-steps) asks you its question | A choice of its options (several, if it takes several), a note if it takes one | `M-x agent-workflow-answer`; `agent-workflow answer ISSUE JOB OPTION... [--note NOTE]` |

`M-x agent-workflow-confirm` answers every question but an approval, an ask step's and an agent's: it picks the run if
several ask,
then offers the answers its question takes, and asks for notes or more budget when they apply. `go` on a step that broke
runs it again; on a merge, tries it again. `stop` leaves the run waiting.

```text
10:42:07  demo-a1b  build  waits for you: build: its result waits for your OK → agent-workflow approve demo-a1b, or reject demo-a1b NOTE
```

### When an agent asks you

An agent that asks you something in its session holds its turn: for a permission (a tool its agent doesn't allow without
asking), or with a question (its form). Its run waits for you and says what:
`build: its agent asks for your permission: npm install`.

- Its jobs' box shows it, right under its agent's box. A permission's own buttons (Allow, Reject...) work from there.
- A question's form is shown as Agent UI's own and answered there: a question with options (or a yes or no) is a
  choice, with your free answer as its note. Several such questions are a choice each, in order (`1 of 2`, `2 of 2`):
  each answered is kept, and the last one sends them all. Questions with a text or a number among them make a form.
  agent-shell's form gets the answer, as its Submit gives it.
- **Go to it** shows its session at the question.
- Once you answer, there or in its session, the run goes on.

## Approval

Every step's result is taken as it is, and the run goes on by itself. A step with `approve: true` waits for your OK once
it's done; on a job, its last step waits. The run says so, with what to look at: its outcome and notes, what the branch
got since the job started, a script's output.

| Command | Action |
|---|---|
| **Approve** / **Reject…** (last in the pane's jobs' box) | Approve it, or reject it with a note |
| `M-x agent-workflow-approve` | Approve it: the run goes on |
| `M-x agent-workflow-reject` | Reject it, with a note |

- A rejected agent step goes back to its agent, in its session or resumed, told your note. Its result waits for your OK
  again once it's done.
- A rejected script step stops the run for you: run it again, skip it, or stop.
- The journal keeps who decided.

```sh
agent-workflow approve demo-a1b
agent-workflow reject demo-a1b "name it lexer-escapes.el"
```

## Going back

`M-x agent-workflow-back` sends a run back to a job that has run (or a step of it), with your note, to refine what it
did. Nothing is reset: the branch and its commits stay, and uncommitted changes stay in the worktree.

| Command | Action |
|---|---|
| `M-x agent-workflow-back` | Send a run back to a job, with a note |
| `C-u M-x agent-workflow-back` | The same, discarding the work since the job's round started |

- That job and the jobs that need it, directly or not, run again, one round more. A step of theirs that's running is
  stopped first. The other jobs keep their results.
- The job's agent has its session resumed, and is told your note and what the branch has now. If its session can't be
  resumed, a fresh one is told the same.
- The journal keeps the earlier rounds.
- With `C-u`, the work since the job's round started is discarded: its commits and the uncommitted changes. You're told
  what's lost, and asked first. It's refused in a run in your checkout.

```sh
agent-workflow back demo-a1b build "handle the empty list too"
agent-workflow back demo-a1b build.2 - < note.txt     # its second step; the note from stdin
agent-workflow back demo-a1b build --discard          # the work since, gone
```

## Loops

An agent's outcome can send the work back. `changes: rerun build` sends it to build as going back does, with the
outcome's notes as its note, and build and every job after it run again. Going back makes loops, so they're counted,
per edge (review to build) and in all:

- **Past `max-rounds`** (the job's, else the workflow's, else `agent-workflow-max-rounds`: 10), or past 3 times that in
  all, the run asks you.
- **A round that changed nothing** on the branch (no commit, no uncommitted change) asks you at once.

The question shows what each round said. Answer it in the pane, with `M-x agent-workflow-confirm`, or from the shell:

| Answer | Does |
|---|---|
| go | Go on. The count starts again, with your note for the job that sends it back, the one it's sent to, or both |
| accept | Take it as it is: the run goes on as if the outcome had been `continue` |
| stop | The run waits |

```sh
agent-workflow confirm demo-a1b go --note-to review "only bugs from now on" --note-to build "use a table"
agent-workflow confirm demo-a1b accept
```

Your own going back isn't counted, and doesn't start the count again.

## Budget

A workflow's `budget` caps each of its runs: its cost in dollars, its tokens, and its time. `agent-workflow-budget` is
the budget of a workflow without one. Time counts while the run runs or waits for an agent, not while it waits for you.

- **What it spent** is its agents'. Those gone are kept with the run, and those working are read from their sessions.
- **Its cost** is each agent session's, as the agent reports it: for Claude Code, what its tokens would cost on the API,
  at list prices (a running total). On a subscription, it's an estimate: the run bills nothing.
- **An agent that reports no cost** counts nothing. The pane's cost then shows `+` (`$1.50+`), and the budget's message
  says an agent's cost isn't known. Its tokens and time count all the same.
- **Its tokens** are every turn's of each agent, added up as each turn ends. Cache reads are included, and they're most
  of them.
- **At 80%** of any of them, it's said once, in its journal and as a message.
- **At its budget**, its running steps stop. Their work is kept, and their agents' sessions are kept to resume them. The
  run asks you: go on with more, or stop.

Go on in the pane's form (go on, with more dollars, tokens or time; or stop), with `M-x agent-workflow-confirm`, or
from the shell:

```sh
agent-workflow confirm demo-a1b go --more-cost 5 --more-time 1h
```

## Limits

Two keys limit how much works at once, within the pool's size (`agent-workflow-pool`):

- **A workflow's `concurrency`** is how many of the pool's agents work on its runs at once. Every agent counts: a later
  step's, and an `on-fail` agent fixing a step, which waits for a free one the same way.
- **A job's `concurrency`** is how many of it run at once across its workflow's runs, its scripts too. `merge: 1` keeps
  merges from overlapping.
- A job held back waits, saying why: `build: waiting: feature at its limit, 3 of 3 agents`,
  `merge: waiting: merge at its limit, 1 of 1`.
- Runs of several workflows go side by side, each within its own limits.

## Steps that aren't an agent's

A `run:` step's text is a script, run by its `shell`: bash by default, or `python3`, `node`, any interpreter. It runs in
the job's place: the issue's worktree, or a reading job's snapshot.

- A single line naming a file of `.agent-workflow/` runs your checkout's copy of it, never the branch's. So an agent
  can't change the check it's run against.
- Its environment has `ISSUE`, `BRANCH`, `MAIN` (your checkout), `MAIN_BRANCH`, `WORKTREE`, `JOB`, `ROUND` and `TRY`,
  and its run's [inputs](workflows.md#inputs), `INPUT_NAME` each. On your tracker's issue, it has the tracker's
  variables too (its `:environment`: [Issue trackers](trackers.md#what-an-agent-is-told-and-given)).
- It may run for its `timeout`, else `agent-workflow-script-timeout` (30 minutes).
- Its output is kept in the run's `logs/`.

What it returns decides what comes next:

| It returns | Then |
|---|---|
| 0 | The next step |
| 1 | The work is wrong. Its output goes to the job's agent (or, in a job without one, the step's `on-fail` agent), which fixes it and says done. The step runs again, from its `retry-from` step with those between, up to its `retries` (0 by default). Its `on-fail` script runs first, if it has one ([Retries and on-fail](workflows.md#retries-and-on-fail)) |
| 3 | It can't go on: the run fails, its last line saying why. It ends as a cancelled run does: its agents stop, its issue is open again, and its branch is kept. For what no agent can fix: a tool missing, the wrong branch |
| Another code, or past its `timeout` | It broke: no agent is sent, and the run asks you |

When its retries are used up, or a step broke, the run asks you:

| Command | Action |
|---|---|
| `M-x agent-workflow-confirm` | Go on (with a note for the agent fixing it; a step that broke runs again), skip the step, or stop |
| `agent-workflow confirm ISSUE go\|skip\|stop` | The same from the shell |

An `elisp:` step runs in your Emacs, with the same helpers as `if:` ([if:](workflows.md#if)). Returning normally is 0,
`(signal 'agent-workflow-fail '("why"))` is 1, and `(signal 'agent-workflow-abort '("why"))` is 3. Any other error means
it broke. It blocks Emacs while it runs, so keep it quick.

`uses: merge` merges the issue's branch into the main branch (origin's HEAD, else `main`, else `master`). It never
pushes:

1. If it's merged already, it's done. If its branch changes `.agent-workflow/`, it waits for your go first.
2. It's tried first in a worktree of its own. On a conflict, the branch is rebased onto the main branch if that goes
   cleanly, and tried again. Otherwise the `on-fail` agent rebases it, resolving the conflicts. The run then goes back
   to its first job that edits, so its checks and its review run again on what was resolved. That first rebase runs in
   the background, its git hooks too, for as long as the step's `timeout` at most. Cancelling or pausing the run undoes
   it. Git can ask nothing there: a commit signature that needs a passphrase typed in a terminal fails, and the rebase
   goes to the agent.
3. Its suite (`with: {suite: make test}`) runs there, on the merge. A failure (1) goes to the `on-fail` agent, as a
   script's does.
4. Then it goes into the main branch. If your checkout has the main branch checked out, the merge happens there, as long
   as none of the files it changes has a change of yours. Otherwise it waits for you, naming them (**Go on** tries
   again). If another worktree has the main branch checked out, it waits for you too. If no worktree has it checked
   out, the branch is simply moved to the merge, and no files are touched.
5. The issue is closed, by your tracker. A task's run, or one without a ticket, closes nothing.

The merge's commit, and the commits that first rebase makes, are in your name: git's `user.name` and `user.email` for the
project. What git has none of is `agent workflow` and `agent-workflow@localhost`. A rebased commit keeps its author.

If the main branch moves while the suite runs, the merge is tried again on it, its suite too. One merge runs at a time
in a project: another run's waits for it. Your own code can merge a branch the same way, with no run:
[Merging a branch](lisp.md#merging-a-branch).

## Changed by hand

Each run not over is looked at again every `agent-workflow-queue-check` seconds (30). It notices what you change by
hand in its issue and its branch. Only your tracker's issues are looked at: a task's run, or one without a ticket,
has its branch looked at alone. `M-x agent-workflow-watch` looks at the runs again now. A tracker that reads later
(`:issue-later`) has Emacs not wait for these reads ([Reading later](trackers.md#reading-later)).

- **Its issue closed or deferred:** its running steps stop, their work and their agents' sessions kept. The run asks: go
  on (the issue in progress again), or cancel it.
- **Blocked by a new dependency:** no new job starts until it's unblocked, and the run says by what. Running jobs
  finish.
- **Its type or its `workflow:` label changed:** the run keeps its workflow, and its journal says so.
- **Its title, description, acceptance or notes edited:** the next steps read them anew.
- **Its branch:** your commits on it are work like any other. If a job's commits are no longer on it (a reset, a
  force-push), the run stops and asks: go on as it is now, or stop. A rebase the run did, or its agent does for a
  merge's conflicts, isn't that; nor is a step of its own that rewrites the branch's history (`rewrites-history:
  true`): the run is left alone while it runs, and its jobs' commits follow it once it's over.

## Stopped, then on again

A run's `state.json` holds all it needs to come back. Once Emacs has started (and been idle a second), the runs not over
are read back, each with the workflow it started with (`agent-workflow-mode`). A command that uses a project's runs
before then reads them back first. A job that was running is interrupted, and waits for you.

| Command | Action |
|---|---|
| `M-x agent-workflow-continue` | Continue every interrupted run of the project |
| `C-u M-x agent-workflow-continue` | The same, each run taking its workflow as it is now (its jobs kept by name) |
| `M-x agent-workflow-pause` | Start nothing new; running steps finish |
| `C-u M-x agent-workflow-pause` | Stop the running steps at once, interrupted |
| `M-x agent-workflow-unpause` | On again |
| `M-x agent-workflow-cancel` | Cancel a run (or **Cancel** in its pane) |
| `M-x agent-workflow-remove-worktree` | Remove the worktree a finished run kept (or **Remove worktree** in its pane) |

```sh
agent-workflow continue                   # every interrupted run of the project
agent-workflow continue demo-a1b --current
agent-workflow cancel demo-a1b
agent-workflow pause --now
agent-workflow unpause
```

- **Continuing** resumes an agent step's session in the same worktree, telling it it was interrupted and what the branch
  has now. If it can't be resumed, a fresh session is told the same. A script runs again from its start. Steps already
  done never run again.
- `agent-workflow-continue-on-start` continues them by itself as Emacs starts.
- Instead of continuing, you can skip the step (`agent-workflow confirm ISSUE skip`), go back to a job, or cancel the
  run.

### Cancelling

- **Cancelling** stops its agents and kills its scripts. Its running or waiting jobs end `cancelled` (in its pane, in
  `status`, and when read back). Its issue is open again, and its branch is kept.
- Its worktree is then removed by itself 10 seconds later (`agent-workflow-worktree-removal-delay`; nil: never), its
  pane counting down. **Keep worktree** stops it. It's removed only if nothing in it would be lost (no uncommitted
  changes); otherwise it stays. Its branch then goes too, if it has no commit of its own.
- Cancelled while git makes a job's worktree or snapshot, git and its hook stop, and what they left half made is removed.
  That job never started: it stays pending.
- A run that fails is handled the same way.
- **Removing a worktree** that a finished run kept (you kept it, or it had uncommitted changes) asks first, saying what
  goes: its uncommitted changes are lost. Its branch is deleted if it has no commit of its own; otherwise it's kept.

## From the shell

`agent-workflow run` prints its runs' logs as they go, one line per event (time, issue, job, what happened), until
they all end. It exits 0 when they're all done, and 1 when one was cancelled or failed. A line about what needs you says
how to answer it from the shell. Ctrl-C stops following, never the runs.

```sh
agent-workflow run demo-a1b              # followed to its end
agent-workflow run demo-a1b --detach     # started, the reply only
agent-workflow logs demo-a1b -f          # its log, followed until it ends
agent-workflow status                    # every run not over, as JSON (where its work is too)
```

A run started from the shell opens no pane: it gets one when you look (`M-x agent-workflow-list`, `RET`). Every
operation: [The command line](command-line.md).

## What a run keeps

| Where | What |
|---|---|
| `.agent-shell/agent-workflow/runs/ISSUE/N/journal.jsonl` | Every event of the issue's run N, one JSON line each, as it happens |
| `state.json` beside it | The run as it stands, made again from the journal: its inputs too |
| `workflow.yml` beside it | The workflow as the run started |
| `workflows/` beside it | The workflows its jobs run (`workflow: NAME`), as the run started |
| `log.txt` beside it | The journal as lines to read. If it's gone, it's made again from the journal |
| `logs/` beside it | The scripts' output |
| The issue, in your tracker | What the run writes through the tracker: in progress, its summary (its state, its jobs', the job running), what each job said; closed once merged ([What a run writes](trackers.md#what-a-run-writes)). A task's run keeps its issue in its `state.json` |

The projects that had runs are noted in `agent-workflow-projects-file`, so their runs come back as Emacs starts.

## Trust

A workflow's scripts, `elisp` steps and `if` run as you, with everything you may do. So a project's own workflows (its
`.agent-workflow/`) run only once you trust the project. The trust is Agent UI's: one trust per project, for its
dashboards and its workflows.

- The first time a project's own workflow runs from Emacs, you're asked: run it this once, trust the project (confirmed
  with a typed `yes`), or no.
- From the shell, it's refused until you trust the project.
- The starters and yours (out of git) are trusted.
- A file under `.agent-shell/agent-workflow/` that the repository tracks (someone committed it) is the project's, not
  yours.
- A workflow that runs one of the project's (`workflow: NAME`) runs the project's code: it's asked for, or refused, as
  the project's own.

| Command | Action |
|---|---|
| `M-x agent-ui-trust-project` | Trust the current project: all of its code runs, unasked |
| `M-x agent-ui-forget-project` | Stop trusting a project, picked from those you trust |

Agents can't change what runs them:

- Every agent is denied editing what runs it: `.agent-workflow/`, and your own workflows and agents
  (`.agent-shell/agent-workflow/workflows/`, `agents/`, trusted without asking), and a run's copies of the workflows it
  runs (`runs/ISSUE/N/workflow.yml`, `workflows/`), which it continues with. This holds where it works, and in your
  checkout by their absolute paths. Bash isn't covered: its agent's own rules have to watch it.
- A branch that changes `.agent-workflow/` is merged only once you say so (`confirm ISSUE go`), whatever the workflow's
  `approve` says.
- The check warns about a `run:` naming a file elsewhere (`tests/run.sh`): an agent could change it to make it pass. A
  file of `.agent-workflow/` runs your checkout's copy.

## A dry run

`M-x agent-workflow-dry-run` tries a workflow before it spends tokens. Nothing runs and nothing changes: no worktree,
branch, issue or session. It walks the workflow as a run would, wave by wave.

| Command | Action |
|---|---|
| `M-x agent-workflow-dry-run` | Walk a workflow, nothing run, in `*agent-workflow dry run*` |
| `agent-workflow dry-run NAME` | The same from the shell, as JSON |

![A dry run's buffer](images/dry-run.png)

- It asks which workflow, in the same rows, every workflow listed, each saying the tickets it takes (`for bug`, or
  `no ticket`); then the issue its `if:` reads, the agents' outcomes and the scripts' exit codes.
- It shows what would run and which jobs at once, what would wait and why, and what each `if` skips.
- It shows what an outcome sends back (counted against `max-rounds`), a script fixed and run again, and where the run
  would stop to ask you, or fail. Or, once it ends, what happens to its branch.
- You choose the agents' outcomes, one per round (`review=changes,approved`), and the scripts' exit codes, one per try
  (`build.2=1,0`: step 2 of build). Without a choice, an outcome is `done` and an exit code is 0. Approvals are given.
- An ask step's answer is chosen the same way, a round each: an option's label (any case) or its outcome
  (`verdict=changes`). Without a choice, it's its first option.
- An `if` reads the issue you give (`--issue ID`, your tracker's), or else an issue of the first type the workflow is
  for. A workflow with [inputs](workflows.md#inputs): its `if` reads those you give (`--input NAME=VALUE`; asked in
  one line in Emacs, `version=1.4.0 dry=true`), each one not given its default. A required one not given is empty, not
  refused.
- A project's workflow you don't trust yet has its `if` not evaluated: each is taken as true, and it says so.

```sh
agent-workflow dry-run feature --outcome review=changes,approved --exit build.2=1,0
```

```text
A dry run of feature on (none): nothing runs, nothing changes.

1.
   build: its agent (build) works
   build: done (done)
2.
   security: skipped (its if)
   docs: its agent (docs) works
   docs: done (done)
3.
   review: its agent (review) works
   review: changes: build and every job after it again
...
It ends: every job done or skipped. Its branch: deleted, merged into the main branch.
```

## Checking them

`M-x agent-workflow-check` reads the project's workflows and agents again (the starters, the project's, yours) and
lists every problem in `*agent-workflow check*`, each line `FILE:LINE: error|warning: what`. `RET` or a click on a line
takes you to its file and line. With no problem, it says so in the echo area.

| Command | Action |
|---|---|
| `M-x agent-workflow-check` | Check the project's workflows and agents |
| `agent-workflow check` | The same from the shell, as JSON ([The command line](command-line.md#check)) |
| `agent-workflow check FILE` | Check one file, anywhere: a workflow (`.yml`) or an agent (`.md`) |

- A file with an error is left out. Errors include a `needs` naming no job, `needs` that go round in a circle, an
  `agent` naming no agent, an `if` that isn't one Lisp form, and a variable that isn't one
  ([What the check refuses](workflows.md#what-the-check-refuses)).
- A file with only warnings is kept.
- Neither `if` nor `elisp` is run to check them.
