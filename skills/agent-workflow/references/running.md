# Running workflows

Part of the agent-workflow skill: read [SKILL.md](../SKILL.md) first. All of this is the user's to do: an agent of a run
is refused, but an agent the user asks (in its own session) does it.

## Starting

`agent-workflow run ISSUE...` (the project's tracker's issues; an epic's id: its open issues): each with its
`workflow:NAME` label's workflow, else the one whose `for` has its type, else `--workflow NAME`. Refused (the others
started): closed, a run already, no workflow or several fitting, a workflow that takes no ticket, a project whose
workflows the user doesn't trust; every one, in a project no tracker serves.

`agent-workflow run --task TEXT` (`-`: from stdin), in any project: a run on a task, its first line its title, the rest
its description, its type `task`, its id `task-N` (the project's next: `logs task-1`, `status task-1`), its branch
`task/task-N-WORDS`; with `--workflow NAME`, else the one whose `for` has `task`. Kept in its run (`state.json`):
nothing written in a tracker, its merge closes nothing.

`agent-workflow run --workflow NAME [--input NAME=VALUE]...`, no issue: a workflow that takes no ticket (no `ticket:
true`), its own run (`NAME · run N`; `NAME` where an issue's id goes: `logs NAME`, `status NAME`), given its inputs
([format.md](format.md#inputs); `--input` once each, `VALUE` `-` from stdin; refused, nothing started, if one is
missing or wrong). One at a time; no issue; its branch
`run/NAME-N`, cut from the user's HEAD; one with `runs-in: checkout`, no branch: in the user's checkout, on its branch,
starting once it has no changes not committed; one run in a checkout at a time. Blocked: queued until its blockers close. The
queue: priority, then the order started.

From the shell, `run` follows its runs: their logs printed as they go, a line per event (`10:42:07  demo-a1b  review
started`), until they all end (exit 0 done, 1 one cancelled or failed); what needs the user says the command answering it. An
agent running it should start it with `--detach` (the reply only, at once) and read later: `agent-workflow logs ISSUE`
(its log; `-f`: followed to its end; `--json`: its journal), `agent-workflow status [ISSUE]` (JSON: its state, jobs,
question, spend, where its work is: worktree, branch, base, what it merges into; without ISSUE, every run not over).

Started from Emacs (`M-x agent-workflow-run-ticket` on tickets, `M-x agent-workflow-run-task` on a task,
`M-x agent-workflow-run` a workflow with no ticket), each run opens its pane, in the user's window: an Agent UI canvas
drawn by Emacs: the run, what needs the user (answered there), a section per agent (its own canvas), its log. In a
project no tracker serves, `M-x agent-workflow-run-ticket` asks for a task. `M-x agent-workflow-list` lists every run,
`RET` opening its pane there.

## A run

Its jobs start once their `needs` are done; those that don't need each other at once, within the pool
(`agent-workflow-pool`), the workflow's and the job's `concurrency`. A job that can't start says why (`build: waiting:
feature at its limit, 3 of 3 agents`). An agent step ends with the agent's `agent-workflow done OUTCOME "notes"`;
a turn ending without it, the run waits for the user.

States: `queued`, `running`, `waiting` (for the user, saying why), `done`, `cancelled`, `failed` (a script's exit 3,
saying why: its issue open again, its branch kept).

## Its questions

| It asks | Answers (`agent-workflow confirm ISSUE ANSWER`) |
|---|---|
| a job sent the work back too often, or a round changed nothing | `go` (with `--note-to JOB NOTE`), `accept`, `stop` |
| a script's retries used up | `go` (`--note-to JOB NOTE` for its fixer), `skip`, `stop` |
| a step broke, or was interrupted (Emacs stopped, paused) | `go`, `skip`, `stop` |
| its merge waits (your changes, its branch changing `.agent-workflow/`) | `go`, `stop` |
| its budget is used up | `go` (`--more-cost N`, `--more-tokens N`, `--more-time 1h`), `stop` |
| its issue was closed by hand | `go`, `cancel` |
| its branch lost a job's commits | `go`, `stop` |
| its agent asks in its session (a permission, a question) | none: answered in its session, or its pane |

A result waiting for the user's OK (`approve: true`): `agent-workflow approve ISSUE`, or `reject ISSUE "note"` (an agent
step back to its agent; a script's stops the run).

An `ask` step's question: `agent-workflow answer ISSUE JOB OPTION... [--note NOTE]` (OPTION one of its options' labels,
any case; several if it takes several). `status` gives its `question`, `options` and `multiple` under `asking`.

## Going back, loops

`agent-workflow back ISSUE JOB[.STEP] "note"`: that job and those that need it run again, the work kept, its agent's
session resumed and told the note; `--discard`: the work since the job's round started gone. An outcome's `rerun JOB`
does the same, sent by the job: counted, past `max-rounds` (10) or after a round that changed nothing, the run asks.

## Stopping, continuing

`agent-workflow pause` (nothing new starts; `--now`: running steps stopped, interrupted), `unpause`, `cancel ISSUE`,
`continue [ISSUE] [--current]` (interrupted ones on again: agents' sessions resumed, scripts again; `--current`: with
the workflow as it is now). Runs not over are read back as Emacs starts, waiting for `continue`.

## Its files

`.agent-shell/agent-workflow/runs/ISSUE/N/`: `journal.jsonl` (every event, a JSON line), `state.json` (the run as it
stands), `workflow.yml` (as it started), `log.txt` (the journal as lines you read), `logs/` (scripts' output). On the
issue, through the project's tracker: in progress, its summary (its state, its jobs', the job running), each job's
notes, closed once merged; the journal is the record. A task's run writes nothing there (its issue in `state.json`).
