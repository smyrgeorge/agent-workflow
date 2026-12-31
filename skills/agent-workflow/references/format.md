# A workflow's keys

Part of the agent-workflow skill: read [SKILL.md](../SKILL.md) first.

A workflow is `NAME.yml` (or `.yaml`): `NAME` a lowercase letter, then lowercase letters, digits or `-`.

## The workflow

| Key | Value | Check |
|---|---|---|
| `name` | its file's name | another name: an error |
| `description` | what it's for | none: a warning |
| `ticket` | `true`: it runs on a ticket (an issue, or a task), and only so; `false` by default: it runs on no ticket, and only so (its run named NAME · run N, its branch run/NAME-N, no issue) | neither: an error; with no ticket, `{issue.title}`... in its prompts a warning (empty), `for` a warning (ignored) |
| `runs-in` | where its jobs work: `worktree` (the default: its own, on its own branch) or `checkout` (the user's, on its current branch: no branch made, nothing merged; a job that edits waits while the checkout has changes not committed; one such run at a time) | another value: an error; `uses: merge` in it an error, `branch` a warning |
| `for` | an issue type, or a list: `[feature, task]` (a task's type: `task`), in a workflow on a ticket | not one of the project's tracker's types, if it lists them: a warning; in a workflow with no ticket: a warning |
| `concurrency` | how many of the pool's agents work on its runs at once | a whole number above 0 |
| `budget` | `cost` (dollars), `tokens`, `time` (`3h`, `90m`, `1h30m`) a run may spend | numbers above 0, a duration |
| `max-rounds` | how many times a job may send the work back before the run asks | a whole number above 0 |
| `branch` | its issue's branch once a run is done: `delete` (the default: once merged into the main branch, else kept, its log saying why) or `keep` | another value: an error |
| `inputs` | what its run is given as it starts, in a workflow with no ticket: each a name, then its keys ([below](#inputs)) | in a workflow on a ticket: an error |
| `jobs` | its jobs, each a name, then its keys | none: an error |

## Inputs

A workflow with no ticket takes inputs: its run's arguments, given as it starts (`M-x agent-workflow-run` asks each;
`agent-workflow run --workflow NAME --input version=1.4.0`), all checked before anything starts.

```yaml
inputs:
  version:
    description: The version to release
    required: true
    pattern: '^[0-9]+\.[0-9]+\.[0-9]+$'
  kind: {options: [patch, minor, major], default: patch}
  dry: {type: boolean}
  notes:                  # no keys: a text, optional
```

| Key | Value |
|---|---|
| `description` | what it is, shown where it's asked |
| `type` | `string` (the default), `text` (several lines), `number`, `boolean` (`true`, `false`, `yes`, `no`...: false unless given) |
| `options` | a string input's choices, two or more: its value one of them (taken in any case) |
| `default` | its value when none is given; one its input takes |
| `required` | `true`: a run isn't started without it (ignored with a `default`, or on a boolean) |
| `pattern` | an Emacs regexp a string's or text's value must match (`string-match-p`: anchor it with `^`, `$`) |

Read as `{inputs.NAME}` in prompts and agents, `(input 'NAME)` in `if:` and `elisp:` (a boolean `t` or `nil`, a number
a number, empty `nil`), `INPUT_NAME` in its scripts' environment (`-` as `_`). One not given and with no default is
empty. A dry run takes them too (`--input`), its `if:` reading them; one not given, its default.

## A job

| Key | Value |
|---|---|
| `needs` | the job, or the list of jobs, it runs after; jobs that don't need each other run in parallel |
| `if` | one Lisp form: the job runs only if it holds as it's about to start ([conditions.md](conditions.md)) |
| `steps` | its steps, a list, in order; or one step's keys on the job itself (`agent: docs`) |
| `approve` | `true`: its last step's result waits for the user's OK |
| `outcomes` | what an agent's outcome does: `continue`, or `rerun JOB` (that job and every job after it again) |
| `max-rounds` | how many times this job may send the work back |
| `concurrency` | how many of it run at once, across the workflow's runs (`merge: 1`) |
| `workflow` | a whole workflow (a project's, by name), run as this job; it takes only `needs`, `if` and `with` |
| `with` | what a job running a workflow gives that workflow's inputs (`{pushed: 5}`); text can name this workflow's inputs (`'{inputs.pushed}'`) |

### A job running a workflow

Its workflow's jobs are put in the run, named after the job: `leaks.audit`, `leaks.fix`. Those needing none of its own
come after the job's `needs`; a job needing it waits for all of them; the job's `if` holds for each, or they're all
skipped. Inside it, names are its own: its `needs`, `rerun`, `if`, `elisp`, `{jobs.audit.notes}` and its inputs
(`{inputs.pushed}`, `(input 'pushed)`, `INPUT_PUSHED`, given by `with`, else their defaults) mean what they mean when it
runs alone. Outside, a job of it is `IMPORT.JOB` (`{jobs.leaks.fix.notes}`, `(job-outcome 'leaks.fix)`). The run, its
budget, `concurrency` and the rest are the importing workflow's; one step failing the run (exit 3) fails it all. The
imported workflow must work where this one does (`runs-in`), and be on no ticket unless this one is on one.

## A step

One of these, and only one:

| Key | Does | With |
|---|---|---|
| `agent` | an LLM in agent-shell, with that agent | `prompt`: its first message (its variables filled in); none: its job on the issue. `kind`, `model`, `effort`: over its agent's, for this step's session (a job keeps its first agent step's session to its end) |
| `run` | a script, by its shell | `shell`: bash by default, `python3`, `node`, any interpreter |
| `elisp` | Lisp in the user's Emacs | (quick: it blocks Emacs) |
| `uses` | a built-in: `merge` | `with`: `{suite: make test}` |
| `ask` | a question for the user (its job waits for the answer; no agent) | `options`: two or more, each a label or `{label, detail, outcome}`; `multiple: true` (several picks), `note: true` (a note beside it) |

An `ask` step's answer: `{jobs.JOB.answer}` (the picks, commas between) and `(job-answer 'JOB)` (a list) after it; the
user's note its job's notes (`{jobs.JOB.notes}`); an option's `outcome` its job's outcome, routed by its `outcomes`
(`Another round` → `outcome: changes` → `changes: rerun build`). The user answers in the run's pane, with
`M-x agent-workflow-answer`, or `agent-workflow answer ISSUE JOB OPTION... [--note NOTE]`.

And: `name` (a name, its own in its job), `timeout` (a duration: a script's), `retries` (how many times a script
failing with 1 is fixed and run again; 0 by default), `retry-from` (where its retry starts again: an earlier step of
its job, its name or number from 1), `on-fail` (the agent sent to fix a step, in a job with no agent of
its own; or `{run: SCRIPT}`, a script tried first, alone, or `{run: SCRIPT, agent: AGENT}`, the script then the
agent if it couldn't: scripts.md), `approve`, `rewrites-history` (`true`, a `run` or `elisp` step giving the branch's
commits new ids: its job edits, and the jobs' commits it rewrites aren't taken for a reset by the user, which would
stop the run).

## Flows

A **flow** is written like a workflow, in a folder of its own, but nothing runs it: it says how issues move between the
roles of a crew's agents. Only its jobs take `role: NAME` (`role: user`: the user's step), and only its outcomes may be
`goto JOB`, `flow NAME [JOB]` (or a list of them) or `end`. In a workflow, each is an error. A flow's jobs take `needs`,
`outcomes`, one of `role`, `workflow`, `uses: merge` and `run: COMMAND` (the last two: steps that code does), and, an
agent's, `parts` (a name and the regexp of the commands that are it, each). A step that code does takes `holds` too, the
repositories it works on (`project`, or a repository's folder's name; a list for several; of a `run`, `changed` too: those
that the issue's work changed, an error when whoever reads the flow can't find them), and a merge `with: suite`
and `repositories` (the others whose branch merges with the project's, all or none: `lib: make test` each, or `lib:` for
no tests). Either takes `runs-on: LABEL` too, one label: the machine its commands need, for a `run` its command, for a
merge its `suite` and each command of its `repositories`, not the merge itself. On any other job it's an error, and so
it is when whoever reads the flow can't run commands elsewhere. Either takes `batch: NUMBER` too, a whole number above 0:
for how many issues that wait at the step one run may be, at most (without it, one), a merge's branches merged one after
another, with one run of its `suite`. On a merge with `repositories`, or any other job, it's an error, and so it is when
whoever reads the flow doesn't know it. Nothing else. Its format: `docs/workflows.md` of the
package, "Flows".

## What the check refuses

An error leaves the workflow out: YAML that doesn't parse; no jobs; a job's name that isn't one; `needs` naming no job,
or its own; needs going round (`a → b → a`); a step with no kind, or two; `agent` or `on-fail` naming no agent of the
project's; `uses` naming no built-in; `shell` without `run`; a step's `name` that isn't one, or another's of its job;
`retry-from` naming no step of its job, or one after it; `prompt`, `kind`, `model` or `effort` on a step that isn't an
agent's; a `kind` not one there is; an agent other than Claude Code in a workflow that runs in the user's checkout; an
`if` that isn't one Lisp form; `elisp` that isn't Lisp; a variable that isn't one; `jobs.X.notes` of no job; an
outcome's `rerun` naming no job; a number, duration or `true`/`false` that isn't one; an `ask` without two options or
more, or two the same label; `options`, `multiple` or `note` on a step not an `ask`; `rewrites-history` on a step not
a `run` nor an `elisp`; an option's `outcome` not `done`
nor one of its job's `outcomes`, or with `multiple: true`; `inputs` in a workflow on a ticket; an input's name that
isn't one, a `type` not one there is, `options` (fewer than two, or two the same) or `pattern` (not a regexp) on an
input not a string's, a `default` its input doesn't take; `{inputs.X}` of no input; a job running a workflow (`workflow`)
that isn't there, has errors, runs itself (directly or not), works elsewhere (`runs-in`) or is on a ticket in a
workflow on none, with a `with` its inputs don't take, a required input not given, or another key than `needs`, `if`
and `with`; a `rerun` of it, or `{jobs.X.notes}` of it (not of one of its jobs, `{jobs.X.JOB.notes}`).

A warning keeps it: an unknown key; a `for` type the project's tracker doesn't list; a `for` with no `ticket: true`;
`{jobs.X.notes}` of a job not before it (empty then); `retries`, `retry-from` or `on-fail` on an agent step (or an
`ask`, with `timeout` and `approve`); a `model`
or `effort` not one there is, or on an agent step after its job's first (its session goes on, as it started); no
description; a `run:` of a file outside `.agent-workflow/`; `required` with a `default` or on a boolean; `(input 'X)`
in an `if` or `elisp` of no input (nil then).
