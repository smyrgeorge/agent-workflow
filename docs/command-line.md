# The command line

`bin/agent-workflow`, in the package's folder (`agent-workflow-command`), starts and answers runs, and checks the
workflows and agents of the project it's run in. It's for you, your scripts, an agent writing a workflow, and an agent
of a run ending its step. It reaches Emacs through `emacsclient`, and Emacs does the work: each call is one quick round
trip, its reply JSON on stdout. Only `run` and `logs -f` stay, to print a run's log as it goes.

The examples call it `agent-workflow`. To have it by that name in a shell:

```sh
alias agent-workflow="$(emacsclient --eval 'agent-workflow-command' | tr -d '"')"
```

The project is the git repository of the folder it's run in: its main checkout, from one of its worktrees too.

## Operations

```sh
agent-workflow run demo-a1b demo-c3d          # runs on these issues, each with its own workflow, followed
agent-workflow run demo-epic --workflow quick --detach   # an epic's open issues, with quick: started only
agent-workflow run --workflow release --input version=1.4.0   # a workflow with no ticket: its own run, its inputs
agent-workflow run --task - < task.md         # a run on a task you type (--task TEXT: its text given)
agent-workflow logs demo-a1b -f               # its run's log, followed until it ends (--json: its journal)
agent-workflow status                         # every run not over (status ISSUE: its latest)
agent-workflow done changes "notes"           # from an agent of a run: its step is done
agent-workflow back demo-a1b build "note"     # a run sent back to a job, the work kept
agent-workflow confirm demo-a1b go            # a run's question answered: go, accept, skip, stop or cancel
agent-workflow approve demo-a1b               # the result waiting for your OK: on (reject ISSUE "note": back)
agent-workflow answer demo-a1b scope "The lexer"   # an ask step's question answered
agent-workflow continue                       # interrupted runs on again (cancel ISSUE, pause, unpause)
agent-workflow dry-run feature --outcome review=changes,approved   # nothing run: what would happen
agent-workflow check                          # every workflow and agent of the project
agent-workflow check draft.yml                # one file: a workflow (.yml) or an agent (.md), anywhere
```

| Operation | Arguments | What it does |
|---|---|---|
| `run` | `ISSUE... [--workflow NAME] [--detach] [--json]` | Starts runs on the issues, and follows them ([below](#run)) |
| `run` | `--task TEXT\|- [--workflow NAME] [--detach] [--json]` | Starts a run on a task you type, and follows it |
| `run` | `--workflow NAME [--input NAME=VALUE]... [--detach] [--json]` | Starts the run of a workflow that takes no ticket, given its inputs |
| `logs` | `ISSUE [-f] [--json]` | Prints the issue's latest run's log; `-f`: followed until the run ends |
| `status` | `[ISSUE]` | The issue's latest run, or every run of the project not over, as JSON |
| `done` | `[OUTCOME] [NOTES\|-]` | From an agent of a run, in its session: its step is done |
| `back` | `ISSUE JOB[.STEP] [NOTE\|-] [--discard]` | Sends the issue's run back to a job, or a step of it (from 1) |
| `confirm` | `ISSUE go\|accept\|skip\|stop\|cancel [--note-to JOB NOTE]... [--more-cost N] [--more-tokens N] [--more-time 1h]` | Answers the run's question |
| `approve` | `ISSUE` | Approves the result the run waits for your OK on |
| `reject` | `ISSUE NOTE\|-` | Rejects it, with a note |
| `answer` | `ISSUE JOB OPTION... [--note NOTE\|-]` | Answers a job's ask step: one of its options, or several if it takes several |
| `continue` | `[ISSUE] [--current]` | Continues interrupted runs: the issue's, or every one of the project's |
| `cancel` | `ISSUE` | Cancels the issue's run: its agents stopped, its work kept |
| `pause` | `[--now]` | Nothing new starts; `--now`: running steps stopped, interrupted |
| `unpause` | | On again |
| `dry-run` | `WORKFLOW [--issue ID] [--outcome JOB=OUT,OUT]... [--exit JOB.N=CODE,CODE]... [--input NAME=VALUE]...` | Walks a workflow, nothing run or changed |
| `check` | `[FILE]` | Checks the project's workflows and agents, or one file |

A NOTE or NOTES of `-` is read from stdin. `agent-workflow --help` prints the command's own summary.

## Replies and exit statuses

The reply is JSON on stdout, errors included:

| Reply | Meaning |
|---|---|
| `{"ok": true, ...}` | Done. |
| `{"ok": false, "error": "demo-a1b has no run"}` | Not done, and why. |

| Status | Meaning |
|---|---|
| `0` | Done. |
| `1` | Not done; the reply says why. For `check`, it found errors. For `run` followed, a run was cancelled or failed. |
| `2` | A wrong use: an unknown operation, a missing or extra argument. |
| `3` | No Emacs to talk to: no server answered, or Emacs runs without Agent workflow (`(require 'agent-workflow)`). |

## run

```sh
agent-workflow run ISSUE... [--workflow NAME] [--detach] [--json]
agent-workflow run --task TEXT|- [--workflow NAME] [--detach] [--json]
agent-workflow run --workflow NAME [--input NAME=VALUE]... [--detach] [--json]
```

Starts a run on each issue of the project's tracker: an epic's id stands for its open issues. Each runs with
`--workflow NAME`, else its `workflow:NAME` label's workflow, else the one whose `for` has its type. With no issue,
`--workflow NAME` starts the run of a workflow that takes no ticket (one that doesn't say `ticket: true`). An issue that can't start is
refused, and the others started: closed, a run already, no workflow fits or several do, a workflow that takes no ticket,
a project's workflow you don't trust yet ([Starting runs](running.md#starting-runs)). In a project no tracker serves,
every issue is refused, saying to run on a task.

`--task TEXT` starts a run on a task instead, in any project: TEXT's first line is its title, the rest its description,
and `-` reads it from stdin. It runs with `--workflow NAME`, else the one whose `for` has `task`. Its id is `task-N`,
the project's next, and stands for the issue in `logs`, `status` and the others ([On a task](running.md#on-a-task)).
Issues and `--task` don't go together.

`--input NAME=VALUE` gives a workflow with no ticket one of its [inputs](workflows.md#inputs), once for each; a name
given twice, its last. `--input NAME=-` reads its value from stdin. They're checked before anything starts: one it
doesn't have, a value its input doesn't take, or a required one missing refuses the run, `"error": "nothing started:
..."` saying each. One not given takes its default. `--input` on issues or a task is a wrong use (2).

```sh
agent-workflow run --workflow release --input version=1.4.0 --input kind=minor --detach
```

Without `--detach`, it prints its runs' logs as they go, until they all end, a line per event: the time, the issue,
the job, and what happened. What needs you comes with the command that answers it. The issues refused, if any, are
said on stderr first.

```text
10:42:07  demo-a1b  review  started
10:51:30  demo-a1b  review  waits for you: review: its result waits for your OK → agent-workflow approve demo-a1b, or reject demo-a1b NOTE
```

- It exits 0 when all its runs are done, and 1 when one was cancelled or failed, or none started.
- Ctrl-C stops following the log, never the runs.
- With `--json`, it prints the reply, then the journals' lines as they come, each with its `"issue"` (and nothing on
  stderr).

With `--detach`, it prints the reply only, at once. An agent starting a run should detach, then read `status` or
`logs`: a run can take hours.

```json
{"ok": true,
 "started": [{"issue": "demo-a1b", "workflow": "feature", "run": 1, "state": "queued", "why": null, "inputs": [],
              "log": "/home/you/src/demo/.agent-shell/agent-workflow/runs/demo-a1b/1/log.txt",
              "journal": "/home/you/src/demo/.agent-shell/agent-workflow/runs/demo-a1b/1/journal.jsonl",
              "state_file": "/home/you/src/demo/.agent-shell/agent-workflow/runs/demo-a1b/1/state.json"}],
 "refused": [{"issue": "demo-c3d", "error": "demo-c3d is closed"}]}
```

`ok` is true when one started. When none did, it's false, with `"error": "nothing started: ..."` listing why.

On a task, `started` has its run and `refused` is empty. When it can't start, `ok` is false, with
`"error": "nothing started: ..."` saying why.

```json
{"ok": true,
 "started": [{"issue": "task-1", "workflow": "feature", "run": 1, "state": "queued", "why": null, "inputs": [],
              "log": "...", "journal": "...", "state_file": "..."}],
 "refused": []}
```

A run started from the shell opens no pane: it gets one when you look (`M-x agent-workflow-list`, `RET`).

## logs

```sh
agent-workflow logs ISSUE [-f] [--json]
```

Prints the issue's latest run's `log.txt`, made again from its journal if it's gone. With `-f`, it follows it until the
run ends, as `run` does, with the same exit statuses. With `--json`, it prints the journal instead: every event, a JSON
line each. For a workflow with no ticket, ISSUE is the workflow's name; for a task, its id (`task-1`).

## status

```sh
agent-workflow status [ISSUE]
```

The issue's latest run, or every run of the project not over:

```json
{"ok": true, "runs": [{"issue": "demo-a1b", "workflow": "feature", "run": 1, "state": "waiting",
  "why": "review: its result waits for your OK", "inputs": [], "log": "...", "journal": "...", "state_file": "...",
  "jobs": [{"name": "build", "status": "done", "outcome": "done", "round": 1, "why": null}, ...],
  "asking": {"job": "review", "kind": "approve"},
  "where": {"worktree": "...", "branch": "feat/demo-a1b-lexer-escapes", "deleted": false,
            "base": {"branch": "main", "commit": "62651d7..."}, "into": "main", "own": 2, "with": 0,
            "uncommitted": 1, "merged": false, "checkout": false},
  "spent": {"cost": 1.24, "tokens": 182000, "time": 912},
  "budget": {"cost": 15, "tokens": null, "time": 10800}}]}
```

| Key | What |
|---|---|
| `state` | `queued`, `running`, `waiting` (for you, saying why), `done`, `cancelled`, `failed` |
| `inputs` | What a workflow's own run was given, in its workflow's order, defaults filled in: `[{"name": "version", "value": "1.4.0"}, ...]`; empty on a ticket |
| `jobs` | Each job's `status` (`pending`, `running`, `waiting`, `done`, `skipped`, `failed`, `cancelled`), `outcome`, `round` and `why` |
| `asking` | What it asks, or null: `kind` is `approve`, `loop`, `retries`, `broke`, `interrupted`, `merge`, `protected`, `budget`, `closed`, `moved`; or `agent` (its agent asks in its session), with its `question` and `session` |
| `where` | Where its work is: its `worktree` (null once gone), its `branch` (`deleted` once the run deleted it), the `base` it started from, what it merges `into`, its `own` commits, the base branch's commits it takes `with` it, its `uncommitted` changes, whether it's `merged`, and whether it works in your `checkout` |
| `spent`, `budget` | What it spent so far (dollars, tokens, seconds), and its budget (null without one) |

## done

```sh
agent-workflow done [OUTCOME] [NOTES|-]
```

From an agent of a run, in its session: its step is done, with OUTCOME (default `done`) and NOTES, what the next jobs
and you need to know. With one argument, a word is the OUTCOME (`done changes`) and text with spaces the NOTES. `-`
reads the notes from stdin.

```json
{"ok": true, "issue": "demo-a1b", "job": "review", "outcome": "changes"}
```

It's refused from anywhere else: Emacs tells which agent ran it by its processes, not by its environment. An outcome its
job doesn't have is refused, and the reply says which it has ([Ending its step](agents.md#ending-its-step)).

## back

```sh
agent-workflow back ISSUE JOB[.STEP] [NOTE|-] [--discard]
```

Sends the issue's run back to JOB (its step STEP, from 1), with NOTE: the branch kept, JOB and the jobs that need it run
again. `--discard`: the work since JOB's round started is gone, its commits and its uncommitted changes
([Going back](running.md#going-back)).

```json
{"ok": true, "issue": "demo-a1b", "job": "build", "step": 0, "replaced": ["build", "docs", "review"], "lost": []}
```

`step` counts from 0 in the reply. `replaced` is the jobs that run again, and `lost` what `--discard` discarded.

## confirm

```sh
agent-workflow confirm ISSUE go|accept|skip|stop|cancel [--note-to JOB NOTE]... [--more-cost N] [--more-tokens N] [--more-time 1h]
```

Answers what the issue's run asks:

| It asks | Answers |
|---|---|
| A job sent the work back too often, or a round changed nothing | `go` (with `--note-to JOB NOTE`, for the job that sends it back, the one it's sent to, or both), `accept`, `stop` |
| A script's retries are used up | `go` (`--note-to JOB NOTE` for the agent fixing it), `skip`, `stop` |
| A step broke, or was interrupted | `go` (run it again), `skip`, `stop` |
| Its merge waits | `go` (try it again), `stop` |
| Its budget is used up | `go` with `--more-cost N`, `--more-tokens N` or `--more-time 1h`, `stop` |
| Its issue was closed by hand | `go` (in progress again), `cancel` |
| Its branch lost a job's commits | `go`, `stop` |

```json
{"ok": true, "issue": "demo-a1b", "job": "review", "choice": "go"}
```

A result waiting for your OK is answered with `approve` or `reject`, and an agent asking in its session in its session,
or in the run's pane.

## approve, reject

```sh
agent-workflow approve ISSUE
agent-workflow reject ISSUE NOTE|-
```

The result the run waits for your OK on: approved, the run goes on; rejected with NOTE, an agent step goes back to its
agent, and a script's stops the run for you ([Approval](running.md#approval)).

```json
{"ok": true, "issue": "demo-a1b", "job": "review"}
```

## answer

```sh
agent-workflow answer ISSUE JOB OPTION... [--note NOTE|-]
```

The question of JOB's [ask step](workflows.md#ask-steps): OPTION one of its options' labels, in any case (several, if
it takes several), NOTE beside it (`-` reads it from stdin). Its job goes on: what you picked is its answer, your note
its notes, the option's outcome its outcome. `status` says what a run's ask step asks: its `asking` has its
`question`, `options` and `multiple`.

```json
{"ok": true, "issue": "demo-a1b", "job": "scope", "answer": ["The lexer"]}
```

## continue, cancel, pause, unpause

```sh
agent-workflow continue [ISSUE] [--current]   # -> {"ok": true, "continued": [{"issue": "demo-a1b", "jobs": ["build"]}]}
agent-workflow cancel ISSUE                   # -> {"ok": true, "issue": "demo-a1b"}
agent-workflow pause [--now]                  # -> {"ok": true, "paused": true}
agent-workflow unpause                        # -> {"ok": true, "paused": false}
```

- `continue` continues interrupted runs (Emacs stopped, or paused at once): the issue's, or every one of the project's.
  `--current`: with the workflow as it is now, its jobs kept by name. With no run interrupted, it's refused.
- `cancel` stops the run's agents and kills its scripts; its issue is open again, and its branch and worktree kept.
- `pause`: nothing new starts, running steps finish. `--now`: they stop at once, interrupted.

[Stopped, then on again](running.md#stopped-then-on-again).

## dry-run

```sh
agent-workflow dry-run WORKFLOW [--issue ID] [--outcome JOB=OUT,OUT]... [--exit JOB.N=CODE,CODE]...
                       [--input NAME=VALUE]...
```

Walks WORKFLOW as a run would, nothing run or changed ([A dry run](running.md#a-dry-run)). `--outcome` gives a job's
agent's outcome each round (none: `done`), `--exit` step N's exit code each try (none: 0), `--issue` the issue its
`if:` reads (none: one of the first type it's for), and `--input` its [inputs](workflows.md#inputs) (none: their
defaults; a required one, empty). The reply's `inputs` are those it read.

```sh
agent-workflow dry-run quick --outcome review=changes,approved
```

```json
{"ok": true,
 "inputs": [],
 "waves": [["build: its agent (build) works", "build: done (done)"],
           ["review: its agent (review) works", "review: changes: build and every job after it again"],
           ["build: its agent (build) works, round 2", "build: done (done)"],
           ["review: its agent (review) works, round 2", "review: done (approved)"],
           ["merge: its uses step 1 passes", "merge: done (done)", "merge: merged, the issue closed"]],
 "end": {"build": "done", "review": "done", "merge": "done"},
 "stopped": null,
 "branch": "deleted, merged into the main branch"}
```

`stopped` says where the run would stop to ask you, or fail; `branch`, once it ends, what happens to its branch.

## check

```sh
agent-workflow check [FILE]
```

The project's workflows and agents, read anew and checked; or only FILE, a workflow (`.yml`) or an agent (`.md`),
anywhere. Check a draft before saving it in place.

```json
{"ok": true, "project": "/home/you/src/demo",
 "workflows": ["bugfix", "feature", "quick"],
 "agents": ["build", "docs", "investigate", "review", "security", "test"],
 "problems": []}
```

Each problem is `{"level": "error"|"warning", "file", "line", "message"}`. `ok` is false, with `"error": "2 errors"`,
and the exit status 1, when there's an error; warnings don't count. With FILE, `workflows` and `agents` are empty.

## From an agent of a run

Emacs knows a request from an agent of a run by its processes: the agent whose session ran the command. Such an agent:

- ends its step with `done`, which nothing else may run;
- is refused `run`, `back`, `confirm`, `approve`, `reject`, `continue`, `cancel`, `pause` and `unpause`: they're
  yours (`run: yours to do, not an agent's`).

`check`, `dry-run`, `logs` and `status` are any shell's. An agent you ask in a session of your own, not the pool's, may
do everything you may.

An [agent-workspace](https://github.com/smyrgeorge/agent-workspace) crew's role may name the command `{agent-workflow}`,
filled in as its agent's session starts with its path as every session is told it (`~/` for your home folder): its
starter lead's `Bash({agent-workflow}:*)` lets it run the command without Claude Code asking you each time, for the
runs you tell it to start or answer. Without Agent workflow loaded, a rule naming it is left out.

## Environment

| Variable | What it does |
|---|---|
| `EMACSCLIENT` | The client the command runs (default `emacsclient`). Set it when `emacsclient` isn't on the `PATH`. |
| `EMACS_SOCKET_NAME` | The server `emacsclient` talks to, when it isn't the default one. |
| `TMPDIR` | Where the command writes its request for Emacs (default `/tmp`). |

On Linux, run outside a desktop session (cron: no `XDG_RUNTIME_DIR`, no `EMACS_SOCKET_NAME`), it finds a desktop Emacs's
server in `/run/user/UID/emacs/server`, where `emacsclient` alone wouldn't look.

Emacs answers each request through its server, so it must run one (`M-x server-start`). Without one, the command fails
with exit status 3 and says so; it says so too when Emacs runs but Agent workflow isn't loaded. The request is written
to a temporary folder that Emacs reads, so nothing of it is quoted into Lisp.
