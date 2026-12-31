# Workflows

A workflow describes the work on an issue the way GitHub Actions does: its **jobs**, the order they run in, which run
in parallel, and their **steps**. A step is a script, Lisp, a built-in, a question for you, or an **agent**: an LLM in
agent-shell with its own tools, permissions and instructions ([Agents](agents.md)).

## Where they are

A workflow is a YAML file, `NAME.yml` (or `.yaml`). An agent is a Markdown file, `NAME.md`. `NAME` is a lowercase
letter, then lowercase letters, digits or `-`. Both come from three places, each in its folder's `workflows/` and
`agents/`:

| Place | Committed | What |
|---|---|---|
| `starters/` in the package (`agent-workflow-starters-directory`) | with the package | The starters ([below](#the-starters)) |
| `.agent-workflow/` (`agent-workflow-directory`) | yes | The project's, read from your checkout, never from an agent's worktree |
| `.agent-shell/agent-workflow/` (`agent-workflow-local-directory`) | no | Yours |

A file replaces one of the same name from a place above it: the project's replace the starters, and yours replace
both. A file under `.agent-shell/agent-workflow/` that the repository tracks (someone committed it) counts as the
project's, not yours. The project's workflows run only once you trust the project ([Trust](running.md#trust)).

## A workflow

A workflow lists its jobs, and each job its steps. This one builds a feature with its tests, checks the coverage,
writes the docs, reviews the work and merges it:

```yaml
name: feature
description: A feature built with its tests, reviewed, merged.
ticket: true
for: [feature, task]
concurrency: 3
budget:
  cost: 15
  time: 3h

jobs:
  build:
    steps:
      - agent: build
        prompt: |
          Build {issue}: {issue.title}.
          {issue.acceptance}
      - run: .agent-workflow/scripts/check.sh
        timeout: 15m
        retries: 3

  coverage:
    needs: build
    steps:
      - run: make coverage
      - shell: python3
        run: |
          import json, sys
          sys.exit(0 if json.load(open("coverage.json"))["percent"] >= 80 else 1)
        on-fail: build

  docs:
    needs: build
    if: (not (eq (issue-type) 'task))
    agent: docs

  review:
    needs: [build, docs]
    agent: review
    prompt: "The builder said: {jobs.build.notes}"
    approve: true
    outcomes:
      approved: continue
      changes: rerun build
    max-rounds: 10

  merge:
    needs: [review, coverage]
    concurrency: 1
    steps:
      - uses: merge
        on-fail: build
```

- `build` runs first: the `build` agent, then a check script. A check that fails (exit 1) goes back to the agent with
  its output, three times at most.
- `coverage` and `docs` both need `build`, so they're ready once it's done. Both may edit the branch (the `docs` agent,
  and `build`, the agent that fixes `coverage`'s check), so they take it one at a time. `docs` is skipped for a task.
- `review` waits for its OK from you once its agent is done. Its outcome `changes` sends the work back to `build`.
- `merge` runs once `review` and `coverage` are both done, one merge at a time across the workflow's runs.

## Every key

A workflow's keys:

| Key | What | Check |
|---|---|---|
| `name` | Its file's name | Another name: an error |
| `description` | What it's for, shown where it's picked | None: a warning |
| `ticket` | `true`: it runs on a ticket, an issue or a task, and only on one. `false` by default: it runs only without a ticket ([below](#without-a-ticket)) | Neither: an error |
| `runs-in` | Where its jobs work: `worktree` (the default: a worktree and branch of its own) or `checkout` (yours, on its branch: [below](#in-your-checkout)) | Another value: an error |
| `for` | The issue types it's offered for: a type, or a list (`[feature, task]`), in a workflow on a ticket | Not one of its tracker's types, or in a workflow with no ticket: a warning |
| `concurrency` | How many of the pool's agents work on its runs at once | A whole number above 0 |
| `budget` | What a run may spend: `cost` (dollars), `tokens`, `time` (`3h`, `90m`, `1h30m`) | Numbers above 0, a duration |
| `max-rounds` | How many times a job may send the work back before the run asks you | A whole number above 0 |
| `branch` | The issue's branch once a run is done: `delete` (the default, once its work is in the main branch) or `keep` | Another value: an error |
| `inputs` | What its run is given as it starts, in a workflow with no ticket ([below](#inputs)) | In a workflow on a ticket: an error |
| `jobs` | Its jobs, each its name, then its keys | None: an error |

The types are your tracker's. One it doesn't list is warned about, if it lists them (its `:types`:
[Issue trackers](trackers.md)). A task's type is `task` ([On a task](running.md#on-a-task)).

A job's name is a lowercase letter, then lowercase letters, digits or `-`. A job's keys:

| Key | What |
|---|---|
| `needs` | The job it runs after, or a list of them. Jobs that don't need each other run in parallel |
| `if` | One Lisp form: the job runs only if it holds as it's about to start ([below](#if)) |
| `steps` | Its steps, in order. Or one step's keys on the job itself (`agent: docs`) |
| `approve` | `true`: its last step's result waits for your OK ([below](#approval)) |
| `outcomes` | What an agent's outcome does: `continue`, or `rerun JOB` ([below](#outcomes)) |
| `max-rounds` | How many times this job may send the work back. The workflow's otherwise |
| `concurrency` | How many of it run at once, across the workflow's runs (`merge: 1`) |
| `workflow` | A whole workflow, run as this job: its jobs are put in the run ([below](#a-job-running-a-workflow)). Such a job takes only `needs`, `if` and `with` |
| `with` | What a job running a workflow gives that workflow's [inputs](#inputs) |

A step does one thing, and only one:

| Key | Does | With |
|---|---|---|
| `agent` | An LLM in agent-shell, with that agent | `prompt`: its first message, its variables filled in; none: its job on the issue. `kind`, `model`, `effort`: over its agent's, for this step's session |
| `run` | A program, or a script (`run: \|`) | `shell`: its interpreter, bash by default (`python3`, `node`...) |
| `elisp` | Lisp in your Emacs. Keep it quick: it blocks Emacs | Lisp containing `: ` goes under `elisp: \|` |
| `uses` | A built-in: `merge` | `with`: `{suite: make test}` |
| `ask` | A question for you, in the run's pane ([below](#ask-steps)) | `options`, `multiple`, `note` |

Any step can also have:

| Key | What |
|---|---|
| `name` | Its name, unique in its job. The pane, the log and `retry-from` use it |
| `timeout` | How long its script may run: `45s`, `10m`, `1h30m`. Default: `agent-workflow-script-timeout` (30 minutes) |
| `retries` | How many times a script failing with 1 is fixed and run again. 0 by default |
| `retry-from` | Where a retry starts again: an earlier step of its job, by name or number from 1 |
| `on-fail` | The agent a failing step goes to, in a job with no agent of its own; or a script tried first ([below](#retries-and-on-fail)) |
| `approve` | `true`: its result waits for your OK |
| `rewrites-history` | `true`, on a `run` or `elisp` step that gives the branch's commits new ids (a filter of its history, a rewrite of what's pushed): its job edits the branch (in your checkout, it waits for your changes to be committed), and the jobs' commits it rewrites aren't taken for a reset of yours ([Running](running.md#changed-by-hand)) |

## Jobs, in order and in parallel

A job starts once the jobs it `needs` are done (or skipped). Jobs that don't need each other start at once, as the
pool and the limits allow ([Limits](running.md#limits)). They all share the issue's branch:

- **A job that edits** works in the issue's worktree, one at a time. A job edits when one of its agents (its agent
  steps', its steps' `on-fail` agents) may edit: an agent may, unless its file denies both `Edit` and `Write`. The next
  one waits, saying so: `tests: waiting for docs, which edits the branch`.
- **A job that only reads** (none of its agents may edit, or it has none: scripts, Lisp) works on a snapshot of the
  branch: a worktree of its own, detached at the branch's commit when the job starts, removed when it's over. It runs
  beside the others.

A job's steps run in order. A job with an agent step keeps that agent to its last step: a later agent step continues in
the same session, and a script after it that fails goes back to it.

## if:

One Lisp form, evaluated in your Emacs as the job is about to start (its needs done). If it holds, the job runs;
otherwise it's skipped, and counts as done for those that need it. An error in it makes the run wait for you. The check
only reads it, and a dry run of a project you don't trust takes it as true.

| Helper | Is |
|---|---|
| `(issue-id)` | The issue's id: `"demo-a1b"` |
| `(issue-type)` | Its type, a symbol: `'bug`, `'feature` |
| `(issue-labels)` | Its labels, a list of strings |
| `(issue-priority)` | 0 to 4 |
| `(issue-title)` | Its title |
| `(job-outcome 'review)` | What a job said: `"approved"`, `"changes"`, `"done"`; nil before it |
| `(job-status 'build)` | `done`, `skipped`, `running`, `pending`... |
| `(job-answer 'scope)` | What you picked of a job's [ask step](#ask-steps)'s options, a list: `("The lexer")`; nil before it |
| `(input 'version)` | What its run was given for an [input](#inputs): a string; a boolean `t` or `nil`; a number a number; empty, `nil` |

```yaml
if: (member "security" (issue-labels))
if: (and (eq (issue-type) 'bug) (<= (issue-priority) 1))
if: (not (equal (job-outcome 'review) "approved"))
```

In YAML, a form with `: ` in it goes in quotes, or under `if: |`. `elisp:` steps have the same helpers.

## Agent steps

`agent: NAME` starts a session of the pool with the agent `agents/NAME.md`, in the job's place (the issue's worktree,
or a reading job's snapshot). It's told its job and how to end it, then its agent's instructions, then the step's
`prompt` as its first message ([Agents](agents.md)). Without a `prompt`, its first message is its job on the issue:
`Do your job, review, on demo-a1b:` and the issue's title and description.

```yaml
- agent: review
  prompt: |
    Review {branch}, for {issue}: {issue.title}.
    The builder said: {jobs.build.notes}
  model: sonnet
  effort: low
```

`kind`, `model` and `effort` replace its agent's for this step's session, so the same agent can run on another model
in another workflow. A job keeps the session of its first agent step to its end: on a later agent step of the same job,
they're only warned about.

The agent ends its step itself, with `agent-workflow done OUTCOME "notes"` ([Ending its step](agents.md#ending-its-step)).
A turn that ends without it leaves the run waiting for you.

## Scripts, Lisp and the merge

A `run:` step's text is a script, run by its `shell` (bash by default, or `python3`, `node`, any interpreter), in the
job's place. One line naming a file of `.agent-workflow/` runs your checkout's copy of it, never the branch's: an agent
can't change the check it's run against. A file elsewhere (`tests/run.sh`) is warned about by the check, for that
reason.

What it returns decides what comes next:

| It returns | Then |
|---|---|
| 0 | The next step |
| 1 | The work is wrong: its output goes to the job's agent, which fixes it; then the step runs again, up to its `retries` |
| 3 | It can't go on: the run fails, its last line saying why |
| Another code, or past its `timeout` | It broke: no agent is sent, and the run asks you |

An `elisp:` step runs in your Emacs, with the same helpers as `if:`. Returning normally is 0,
`(signal 'agent-workflow-fail '("why"))` is 1, and `(signal 'agent-workflow-abort '("why"))` is 3. Any other error
means it broke.

`uses: merge` merges the issue's branch into the main branch, never pushing. Its `suite` runs on the merge first:

```yaml
merge:
  needs: review
  concurrency: 1
  uses: merge
  with: {suite: make test}
  on-fail: build
```

Their environment, their output, and the merge step by step: [Steps that aren't an agent's](running.md#steps-that-arent-an-agents).

## Ask steps

`ask:` asks you a question, with no agent: its job waits for you while the rest of the run goes on. Its `options` are
what you pick from, in the run's pane ([What a run asks you](running.md#what-a-run-asks-you)), with
`M-x agent-workflow-answer`, or from the shell: `agent-workflow answer ISSUE JOB OPTION... [--note NOTE]`.

```yaml
jobs:
  scope:
    ask: Which part should the review cover?
    options: [The lexer, The parser, Everything]
    note: true

  review:
    needs: scope
    agent: review
    prompt: |
      Review {jobs.scope.answer}. The user adds: {jobs.scope.notes}

  security:
    needs: scope
    if: (member "Everything" (job-answer 'scope))
    agent: security

  verdict:
    needs: [review, security]
    ask: The review's notes are in the pane. Is it done?
    options:
      - Ship it
      - label: Another round
        detail: back to review, with your note
        outcome: changes
    outcomes:
      changes: rerun review
```

| Key | What |
|---|---|
| `ask` | The question |
| `options` | Two or more, each a label (`Yes`), or `label`, `detail` (a few words beside it) and `outcome`. Labels are unique, in any case. A label YAML reads otherwise (`true`, `null`) goes in quotes |
| `multiple` | `true`: you may pick several |
| `note` | `true`: a note of yours beside your answer, in the pane |

What you answer:

- **What you picked** is the job's answer: `{jobs.JOB.answer}` in later prompts, `(job-answer 'JOB)` in an `if:` or
  `elisp:`.
- **Your note**, if you give one, is the job's notes (`{jobs.JOB.notes}`), as an agent's are.
- **An option's `outcome`** is the job's outcome, routed by its `outcomes` as an agent's is: `rerun review` sends the
  work back to review, told your note. Without one, the job's outcome stays as it was (`done`). An outcome is `done`
  or one of its job's `outcomes`, and takes a single answer: not with `multiple: true`.

The job's checklist line in the pane says `ask`, then what you picked. A dry run answers it as you choose, a round
each, by an option's label or its outcome (`--outcome verdict=changes,"Ship it"`); none chosen, its first option.

## Retries and on-fail

A script that exits 1 goes to the job's agent, told its output. In a job with no agent, it goes to the step's `on-fail`
agent. The agent fixes the work and says done; the step runs again, up to its `retries`.

`retry-from` makes the retry start at an earlier step, those between running again too. For a check of what an earlier
step made, a push, then its CI watched:

```yaml
steps:
  - name: push
    run: .agent-workflow/scripts/push.sh
  - name: watch
    run: .agent-workflow/scripts/watch.sh
    retries: 5
    retry-from: push        # fixed: pushed again, then watched
    on-fail: ci
```

`on-fail` takes an agent, a script, or both:

```yaml
on-fail: ci                    # the ci agent

on-fail:                       # a script alone
  run: .agent-workflow/scripts/rerun-flaky.sh

on-fail:                       # the script first, then the agent if it couldn't
  run: .agent-workflow/scripts/rerun-flaky.sh
  agent: ci
```

An `on-fail` script runs on an exit 1, first, where the step ran. Its environment is a step's, plus `FAILED_STEP` (the
step's name, else its number) and `FAILED_OUTPUT` (the last 200 lines of its output). Its output goes to a log of its
own, and the step's box in the pane shows it as it comes. It's for a fix with no judgement in it: running a flaky CI
job again, making a file again, clearing a cache.

| It returns | Then |
|---|---|
| 0 | It fixed it. The step runs again (from its `retry-from` step) without an agent, and the try counts |
| 1 | It couldn't. The step goes to the job's agent, else the `on-fail` one, told the step's output and the script's. With no agent, the run asks you |
| Another code, or past the step's `timeout` | It broke. The run asks you: run the step again, skip it, or stop |

When the retries are used up, the run asks you: go on (with a note for the agent fixing it), skip the step, or stop.

## Outcomes

An agent ends its step with an outcome: `done`, or one of its job's `outcomes`. Each says what follows:

| Outcome's value | Then |
|---|---|
| `continue` | The job is done, and the jobs that need it start |
| `rerun JOB` | JOB and every job after it run again, one round more. The outcome's notes are JOB's note |

```yaml
review:
  needs: build
  agent: review
  outcomes:
    approved: continue
    changes: rerun build
```

`done` is always an outcome, and goes on. An outcome the job doesn't have is refused, and the agent is told which it
has.

## Loops

`rerun` makes loops, so they're counted, for each edge (`review` to `build`) and in all. Past `max-rounds` (the
job's, else the workflow's, else `agent-workflow-max-rounds`: 10), or past 3 times that in all, the run asks you. A
round that changed nothing on the branch (no commit, no uncommitted change) asks you at once
([Loops](running.md#loops)).

## Approval

Every step's result is taken as it is, and the run goes on by itself. A step with `approve: true` waits for your OK
once it's done; on a job, its last step waits. Rejected, an agent step goes back to its agent with your note, and a
script step stops the run for you ([Approval](running.md#approval)).

## Variables

Prompts and agent files use these, written `{issue}`. In an agent's `tools` and `deny`, they're filled in
shell-quoted.

| Variable | Is |
|---|---|
| `{issue}`, `{issue.title}`, `{issue.description}`, `{issue.acceptance}`, `{issue.notes}` | The issue |
| `{branch}`, `{worktree}` | The issue's branch, and where the step's agent works |
| `{main}`, `{main-branch}`, `{project}` | Your checkout, its main branch, its folder's name |
| `{diff.stat}` | The branch's changes against the main branch |
| `{jobs.JOB.outcome}`, `{jobs.JOB.notes}` | What an earlier job said (JOB one of the workflow's, or `IMPORT.JOB`: a job of the workflow a job of its [runs](#a-job-running-a-workflow)) |
| `{jobs.JOB.answer}` | What you picked of its [ask step](#ask-steps)'s options, with commas between |
| `{inputs.NAME}` | What its run was given for the [input](#inputs) NAME; empty if nothing was |
| `{output}` | A failing script's output |
| `{note}` | Your note, when you send the work back or answer |
| `{round}`, `{try}` | Which round, which try |

Anything else in braces that looks like a variable (`{word}`, `{a.b}`) is an error; `{ "a": 1 }` isn't one.
`{jobs.X.notes}` of a job that doesn't come before is only warned about: it's empty then.

## Concurrency

Two keys limit how much works at once, within the pool (`agent-workflow-pool`):

- **A workflow's `concurrency`** is how many of the pool's agents work on its runs at once. Every agent counts: a
  later step's, and an `on-fail` agent fixing a step.
- **A job's `concurrency`** is how many of it run at once across the workflow's runs, its scripts too. `merge: 1`
  keeps merges from overlapping.

## Budgets

```yaml
budget:
  cost: 15          # dollars
  tokens: 2000000
  time: 3h
```

A workflow's `budget` caps each of its runs, and `agent-workflow-budget` is the budget of a workflow without one. At
80% of any of them, it's said once. At the budget, the run's running steps stop, their work kept, and the run asks
you: go on with more, or stop ([Budget](running.md#budget)).

## The branch, once it's done

The run is done when every job is done or skipped. Its worktree is removed, unless it has uncommitted changes. With
`branch: delete` (the default), its branch is deleted too, once its work is in the main branch: merged by the run's
merge, or before. If it isn't merged, it stays, and the run's log says why. `branch: keep` always keeps it.

## Without a ticket

A workflow runs on no issue unless it says `ticket: true`: `M-x agent-workflow-run`, or `agent-workflow run --workflow
NAME`.

- Its run is named by the workflow and its number: `release · run 3`. The workflow's name stands where an issue's id
  would: in its folder, its worktree, its log, and `{issue}`.
- Its branch is its own, `run/release-3`, cut from your checkout's HEAD.
- It uses no issue: nothing is written in a tracker, and its merge closes nothing. It runs in a project no tracker
  serves too.
- A workflow has one run at a time ([Without a ticket](running.md#without-a-ticket)).
- `{issue.title}` and the other issue variables are empty: a prompt naming them is warned about.
- It can take [inputs](#inputs): what you give its run as it starts.

## Inputs

A workflow with no ticket takes **inputs**: its run's arguments, given as it starts. A release takes its version:

```yaml
name: release
description: A release, its changelog written, tagged unless it's a dry run.
inputs:
  version:
    description: The version to release
    required: true
    pattern: '^[0-9]+\.[0-9]+\.[0-9]+$'
  kind:
    description: What it bumps
    options: [patch, minor, major]
    default: patch
  notes:
    description: Anything the agents should know
    type: text
  dry:
    type: boolean
jobs:
  changelog:
    agent: docs
    prompt: |
      Write the changelog of {inputs.version}, a {inputs.kind} release.
      {inputs.notes}
  tag:
    needs: changelog
    if: (not (input 'dry))
    run: .agent-workflow/scripts/tag.sh
```

Each input is a name (a lowercase letter, then lowercase letters, digits or `-`), then its keys, or none (`notes:`
alone is an optional text):

| Key | What |
|---|---|
| `description` | What it is, said where it's asked |
| `type` | `string` (the default), `text` (several lines), `number`, or `boolean` |
| `options` | A string input's choices, two or more: its value is one of them, taken in any case and kept as written |
| `default` | Its value when none is given. One its input takes |
| `required` | `true`: a run isn't started without it. Ignored with a `default`, or on a boolean |
| `pattern` | An Emacs regexp a string's or text's value must match (`string-match-p`, case counting: anchor it with `^` and `$`) |

They're given as the run starts:

- `M-x agent-workflow-run` asks each in turn, once you've picked the workflow: a choice of its options, a boolean as
  y or n, text with its default offered (`C-q C-j` for a new line in a text). A value it doesn't take is asked again,
  saying why.
- From the shell, `--input NAME=VALUE`, once for each: `agent-workflow run --workflow release --input version=1.4.0
  --input kind=minor`. `--input notes=-` reads its value from stdin.
- From Lisp, `:inputs` ([Emacs Lisp interface](lisp.md#starting-them)).

They're all checked before anything starts: an input it doesn't have, a value its input doesn't take (a boolean is
`true` or `false`, `yes` or `no`; a number is digits), or a required one missing refuses the run, each said. An input
not given takes its default, else is empty (a boolean, `false`).

The run keeps them (its `state.json`, and its journal's first event). Its log's first line says them, and its pane
lists them at its top, over its tiles, an input a line, each value whole. They're read:

- As `{inputs.NAME}` in prompts and agents ([Variables](#variables)). An agent's file naming one its run's workflow
  doesn't have gets it empty.
- As `(input 'NAME)` in `if:` and `elisp:`: a boolean `t` or `nil`, a number a number, empty `nil`.
- As `INPUT_NAME` in its scripts' environment, `-` as `_` (`INPUT_DRY_RUN` for `dry-run`).

A [dry run](running.md#a-dry-run) takes them too, and its `if:` reads them; one not given, its default.

## In your checkout

A workflow about your branch itself (push it, keep its CI green) runs in your checkout: `runs-in: checkout`. It has no
worktree and no branch of its own.

- Its jobs that edit work in your checkout, on the branch it's on, and commit there. A job that only reads works on a
  snapshot of its HEAD.
- There's nothing to merge: the check refuses `uses: merge` there, and warns that `branch:` is ignored.
- A job that edits starts only while your checkout has no uncommitted changes: its agent would commit them.
- Its agents run Claude Code only: another kind is an error, since nothing would keep it from editing `.agent-workflow/`
  there.
- A project's checkout has one such run at a time.

More: [In your checkout](running.md#in-your-checkout).

## A job running a workflow

A job can run a whole workflow, as a reusable workflow does in GitHub Actions. Each workflow stays one you can run on
its own, and another puts them together. Here, your commits are audited for leaks before they're pushed, and the push
waits for the audit:

```yaml
name: publish
description: Your commits audited for leaks, then pushed and watched on GitHub.
runs-in: checkout
budget: {cost: 30, time: 5h}
jobs:
  leaks:
    workflow: leaks
    with: {pushed: 5}
  github:
    needs: leaks
    workflow: github
```

The workflow it names is the project's, as `agent-workflow check` lists them: a starter, the project's or yours.

- **One run.** Its jobs become the run's jobs, named after the job that runs them: `leaks.audit`, `leaks.fix`,
  `github.check`. They're in one journal, one pane (a
  [group](running.md#a-runs-pane) there) and one budget, and `back`, `status` and a dry run name them so
  (`agent-workflow back publish leaks.fix "..."`).
- **The order.** Its jobs that need none of its own come after the job's `needs`. A job that needs it waits for all of
  its jobs, done or skipped. The job's `if` holds for every one of them: when it doesn't, they're all skipped.
- **Inside, names are its own.** Its `needs`, `rerun`, `if` and `elisp` (`(job-outcome 'audit)`), `{jobs.audit.notes}`
  and its inputs (`{inputs.pushed}`, `(input 'pushed)`, `INPUT_PUSHED`) mean what they mean when it runs alone.
- **Outside**, a job of it is `IMPORT.JOB`: `{jobs.leaks.fix.notes}`, `(job-outcome 'leaks.fix)`.
- **Its inputs** come from `with`, each a value its input takes. Text can name the importing workflow's inputs:
  `with: {pushed: '{inputs.pushed}'}`, filled in as the run starts. An input not given has its default; a required one
  must be given.
- **What's the importing workflow's:** its `budget`, `concurrency`, `for`, `branch` and `description`. The imported
  workflow's `max-rounds` stays with its jobs.
- **A failure fails the whole run:** a step of it exiting 3, or an `elisp` step's abort, stops the jobs after it too.
- **What the run keeps.** The workflows it runs are kept beside its copy (`workflows/NAME.yml`), so the run continues
  as it started after Emacs restarts.
- **Trust.** A workflow of yours that runs one of the project's runs only once you trust the project
  ([Trust](running.md#trust)).

The check refuses:

- a workflow that isn't there, one with errors, or one that runs itself, directly or not (`a → b → a`);
- one that works elsewhere (`runs-in`), or one on a ticket run by one on none;
- a `with` key that isn't one of its inputs, a value its input doesn't take, a required input not given;
- any key on the job but `needs`, `if` and `with`;
- another job's `rerun` of it, or `{jobs.X.notes}` of it (name one of its jobs: `{jobs.X.JOB.notes}`).

## Flows

A **flow** is written as a workflow is, but nothing runs it: it says how an issue moves between the roles of a crew,
agents that each take issues by themselves. Whose step comes after whose, and what each step's outcome does. Another
package or your own code reads it, to show it or follow it, with `agent-workflow-flows`
([Emacs Lisp interface](lisp.md#flows)).

Flows are the `NAME.yml` files of a folder of their own, the reader's choice, never `.agent-workflow/workflows/`:

```yaml
name: change
description: A change, built, reviewed, merged; you decide what the reviewer won't.
jobs:
  build:
    role: builder
    parts:
      suite: "make test"
  review:
    needs: build
    role: reviewer
    outcomes:
      ok: goto merge
      ask: continue
  decide:
    needs: review
    role: user
    outcomes:
      approved: continue
      changes: rerun build
      dropped: end
  merge:
    needs: decide
    role: reviewer
    outcomes:
      merged: end
      follow-up: [flow change, flow audit check]
```

A flow has a `name`, a `description` (which issues it's for) and its `jobs`. A job takes `needs`, `outcomes`, `parts`,
`holds`, and exactly one of these:

| Key | Whose step it is |
|---|---|
| `role: NAME` | An agent's of that role: any free one. A role may have several steps |
| `role: user` | Yours: the issue waits for you |
| `workflow: NAME` | A workflow of the project's, whole |
| `uses: merge` | No agent's: the issue's branch is merged ([below](#a-step-that-code-does)) |
| `run: COMMAND` | No agent's: a command is run |

An issue is at one step at a time, and an outcome says where it goes:

| Outcome's value | Then |
|---|---|
| `continue` | On to the job that needs this one. None does: the issue closes |
| `rerun JOB` | Back to JOB, a job before this one (or this one), one round more |
| `goto JOB` | On to JOB, a job after this one by `needs`, directly or not; those between are skipped |
| `flow NAME`, `flow NAME JOB` | The issue closes, and another one is at JOB of the flow NAME (its first that needs none, without JOB). A list of them: several issues. NAME is a flow of the same folder, itself too |
| `end` | The issue closes |

A job without `outcomes` has one, `done`, which is `continue`. A job with `outcomes` has only those.

### A step that code does

A merge or a script needs no agent. Here, a script publishes what the reviewer approved, then the branch is merged:

```yaml
name: publish
description: A change, published and merged with no agent once it's approved.
jobs:
  build:
    role: builder
  review:
    needs: build
    role: reviewer
    outcomes:
      approved: continue
      changes: rerun build
  publish:
    needs: review
    run: scripts/publish.sh
    holds: [project, lib]
    outcomes:
      done: continue
      failed: rerun build
  merge:
    needs: publish
    uses: merge
    with:
      suite: tests/run.sh all
    outcomes:
      done: end
      failed: rerun build
```

`uses`, `with` and `run` mean what they mean [in a workflow](#scripts-lisp-and-the-merge):

- **`uses: merge`** merges the issue's branch. Its `with` takes `suite`, the command that tests the merge first
  (without it, the merge runs no tests), and `repositories` ([below](#a-merge-in-several-repositories)).
- **`run`** is one command, on one line, run in the project's main checkout. Several go in a script.
- **Its outcomes** are `done` and `failed`, no others. A command that exits 0 is `done`, and 1 is `failed`: the work is
  wrong. Any other exit status means that it broke, which is no outcome.
- **An outcome left out:** `done` continues, and `failed` goes to the user.
- **`holds`** names the repositories the step works on ([below](#the-repositories-a-step-holds)).
- **`runs-on`** names the kind of machine its commands need ([below](#on-another-machine)).
- **`batch`** says for how many waiting issues its command, or its `suite`, may run once
  ([below](#once-for-several-issues)).
- **It needs a job before it:** no issue starts at such a step, so no other flow's outcome may lead to one.

Agent workflow only reads and checks these steps. Whoever follows the flow does them, and has to know them: it says so
as it reads the flows ([`:code-steps`](lisp.md#flows)). An agent-workspace from before these steps doesn't, so each one
is an error there that says to update it, and the flow is left out. An agent-workflow from before them refuses `uses`
and `run` as keys that a flow doesn't take. Update the two packages together: both are still at version 0.1.0, so the
number doesn't tell.

### The repositories a step holds

`holds` says which repositories a merge or a script works on, so that whoever follows the flow can run steps on
different repositories at the same time:

```yaml
publish:
  needs: review
  run: scripts/publish.sh
  holds: [project, lib]
```

- It's a list of names, inline or one on each line, or a single name.
- `project` is the project's own repository. Any other name is the name of a repository's folder: `lib` for `~/dev/lib`.
- Whoever reads the flows says which repositories there are ([`:repositories`](lisp.md#flows)). Another name is then an
  error. If it doesn't say, names aren't checked.
- `changed`, of a `run` alone, is every repository that the issue's work changed, whichever those are. It can stand
  beside names: `holds: [project, changed]`.
  - Whoever follows the flow finds them, and has to say that it does as it reads the flows
    ([`:holds-changed`](lisp.md#flows)). For one that doesn't, `changed` is an error that says to update it.
  - A merge finds its repositories itself, so `changed` is an error there.
  - Like `project`, the word is taken: a repository whose folder is called `changed` can't be named in `holds`.
- Without `holds`, the flow doesn't say what the step works on. What that means is up to whoever follows the flow.

### A merge in several repositories

An issue may change other repositories than the project's, on a branch in each. `repositories` names those whose branch
merges with the project's, all of them or none:

```yaml
merge:
  needs: review
  uses: merge
  with:
    suite: make test        # the project's own
    repositories:
      lib: make test
      docs:
```

- Each is a repository's name, as in [`holds`](#the-repositories-a-step-holds), then the command that tests its merge,
  run in that repository. Nothing after the name: no tests.
- `project` isn't one of them: it's merged already, and its tests are `suite`.
- One that conflicts, or whose tests fail, keeps them all from merging.
- Whoever follows the flow merges them ([`agent-workflow-merge-branches`](lisp.md#several-repositories-as-one)), and has
  to say that it does as it reads the flows ([`:merge-repositories`](lisp.md#flows)). For one that doesn't,
  `repositories` is an error that says to update it: it would go on with branches not merged.
- A workflow's `uses: merge` doesn't take it.

### On another machine

`runs-on` says that a step's commands need another machine than yours, by a label:

```yaml
merge:
  needs: review
  uses: merge
  runs-on: heavy
  with:
    suite: make test
```

- It's one label: letters, digits, `.`, `_` and `-`, the first a letter or a digit.
- Of a `run`, its command runs there. Of a merge, its `suite` and its `repositories`' commands do: the merge itself is
  made on your computer. A merge with none of them gets a warning.
- Which machines have the label, and how a command gets there, is up to whoever follows the flow. It has to say that it
  does as it reads the flows ([`:runs-on`](lisp.md#flows)). For one that doesn't, `runs-on` is an error that says to
  update it: it would run the command on your computer.
- A workflow's steps don't take it.

### Once for several issues

`batch` says that one run of a command, or of a merge's `suite`, may do the step of several issues that wait there:

```yaml
publish:
  needs: review
  run: scripts/publish.sh
  holds: changed
  batch: 4
merge:
  needs: publish
  uses: merge
  batch: 4
  with:
    suite: make test
```

- It's a whole number above 0: how many issues one run is for, at most. Without it, a run is for one issue.
- Of a merge, the issues' branches are merged one after another, each with a merge commit of its own, and the `suite` runs
  once on them all ([`agent-workflow-merge-batch`](lisp.md#several-branches-one-suite)). Its environment then has
  `BRANCHES`, one a line, and no `BRANCH`.
- A merge with `repositories` doesn't take it: that's an error.
- Which issues run together, how a command is told of them, and what a failure means for each are up to whoever
  follows the flow. It has to say that it knows `batch` as it reads the flows ([`:batch`](lisp.md#flows)). For one that
  doesn't, `batch` is an error that says to update it.
- Write a `run`'s command for it: it has to work on every issue it's told of, and be safe to run again on some of them after it
  failed.
- A workflow's steps don't take it.

### What's inside a step

An agent's step may list its `parts`, in order: each a name, and a regexp of the commands that
are it. Whoever shows the flow says which part a step is in from the commands its agent runs: the agent reports nothing.
Before its first part, the step has only its own name.

- The regexp is an Emacs one (`\(a\|b\)` for a or b), matched anywhere in the command, its case minded. `^` is the
  start of a line of it.
- In double quotes, YAML wants each backslash twice: `"run\\.sh"`, or `'run\.sh'` in single ones.
- Name the command itself rather than a word of it: `git merge` alone also matches a `grep` for it, `^git merge ` doesn't.

### What leaves a flow out

- YAML that doesn't parse, no jobs, a name that isn't one, `needs` naming no job or going round, as in a workflow.
- A job with none of `role`, `workflow`, `uses` and `run`, or several; a role there isn't; a workflow the project
  doesn't have, or with errors.
- `uses` other than `merge`; a key of `with` other than `suite` and `repositories`; `with` without `uses`; a command
  that's empty, or has several lines; an outcome of such a step other than `done` and `failed`; such a step that needs
  no job.
- `holds` of a step that code doesn't do; an empty one; an item that isn't a name; a repository there isn't.
- `runs-on` of a step that code doesn't do; one that isn't a label; any at all, when whoever reads the flow doesn't run
  commands on another machine.
- `batch` of a merge with `repositories`, or of a step that code doesn't do; one that isn't a whole number above 0; any at
  all, when whoever reads the flow doesn't do a step for several issues at once.
- `repositories` with none in it; `project` among them; a name that isn't one, or a repository there isn't; any at all,
  when whoever reads the flow doesn't merge them.
- `approve`, `if`, `steps`, or another key of a workflow's jobs and steps.
- An outcome that isn't one above; one naming no job or no flow; a `rerun` of a job that isn't before it, a `goto` of
  one that isn't after it.
- A part whose regexp isn't one, or matches any command, or named as its step; `parts` of a step of yours, or of a
  workflow.

Warnings: no description, an unknown key, `continue` from a job that several need (`goto` says which), `runs-on` of a
merge with no command.

A flow isn't among the workflows you pick from. Asked to run one, Agent workflow refuses, and says it's a flow. In a
workflow, `role`, `goto`, `flow` and `end` are errors.

## A pattern

Reviews in parallel, an approval gate, a suite on the merge:

```yaml
name: careful
description: Built and checked, reviewed and audited at once, approved by you, merged after its suite.
ticket: true
for: [feature]
budget: {cost: 20}
jobs:
  build:
    steps:
      - agent: build
      - run: make test
        timeout: 20m
        retries: 2
  review:
    needs: build
    agent: review
    outcomes:
      approved: continue
      changes: rerun build
  security:
    needs: build
    agent: security
  approve:
    needs: [review, security]
    elisp: |
      (message "Ready for your OK: %s" (issue-title))
    approve: true
  merge:
    needs: approve
    concurrency: 1
    uses: merge
    with: {suite: make test}
    on-fail: build
```

`review` and `security` only read (their agents deny `Edit` and `Write`), so they run at once, each on a snapshot of
the branch. More patterns are in the skill's [patterns.md](../skills/agent-workflow/references/patterns.md).

## The starters

These workflows and agents ship with the package, in `starters/`. A project's or yours with the same name replaces
one.

| Workflow | For | Jobs |
|---|---|---|
| `feature` | feature, task | build; security (only labelled `security`) and docs, after it; review (changes: build again); merge |
| `bugfix` | bug | reproduce (a failing test); fix; review (changes: fix again); merge |
| `quick` | chore | build; review (changes: build again); merge |

Their merges run no test suite: a project's own copy can add its tests with `with: {suite: make test}`. The starter
agents: [Agents](agents.md#the-starters).

## What the check refuses

`M-x agent-workflow-check` (or `agent-workflow check`) reads every workflow and agent again ([Checking
them](running.md#checking-them)). An error leaves the workflow out; a warning keeps it.

Errors:

- YAML that doesn't parse; no jobs; a job's name that isn't one; `name:` that isn't the file's.
- `needs` naming no job, or its own; needs going round (`a → b → a`).
- A step with no kind, or two; `agent` or `on-fail` naming no agent; `uses` naming no built-in; `shell` without `run`.
- An `ask` without two options or more, or with two the same label; `options`, `multiple` or `note` on a step that
  isn't an `ask`; an option's `outcome` that isn't `done` nor one of its job's `outcomes`, or with `multiple: true`.
- A step's `name` that isn't one, or another's of its job; `retry-from` naming no step of its job, or one after it.
- `prompt`, `kind`, `model` or `effort` on a step that isn't an agent's; a `kind` that isn't one of
  `agent-workflow-kinds`.
- An agent other than Claude Code in a workflow that runs in your checkout; `uses: merge` there.
- An `if` that isn't one Lisp form; `elisp` that isn't Lisp.
- A variable that isn't one; `jobs.X...` of no job; an outcome's `rerun` naming no job.
- `role`, or an outcome that is `goto`, `flow` or `end`: only in a [flow](#flows).
- A number, duration or `true`/`false` that isn't one; `branch` neither `delete` nor `keep`; `ticket` neither `true`
  nor `false`; `runs-in` neither `worktree` nor `checkout`.
- `inputs` in a workflow on a ticket; an input's name that isn't one; a `type` that isn't one; `options` (fewer than
  two, or two the same) or `pattern` (not a regexp) on an input that isn't a string's; a `default` its input doesn't
  take; `{inputs.X}` of no input.
- A job running a workflow: one that isn't there, has errors, goes round, works elsewhere, or is on a ticket in a
  workflow on none; a `with` its inputs don't take, a required input not given; another key than `needs`, `if` and
  `with`; a `rerun` of it, or `{jobs.X...}` of it rather than of one of its jobs ([above](#a-job-running-a-workflow)).

Warnings:

- An unknown key; a `for` type its tracker doesn't list (when it lists its types); a `for` in a workflow with no
  ticket; no description.
- `{jobs.X...}` of a job not before it; `{issue.title}`... in a workflow with no ticket.
- `retries`, `retry-from` or `on-fail` on an agent step; `timeout`, `retries`, `retry-from`, `on-fail` or `approve`
  on an `ask` step.
- A `model` or `effort` that isn't one there is; `kind`, `model` or `effort` on an agent step after its job's first.
- A `run:` of a file outside `.agent-workflow/`; `branch:` in a workflow that runs in your checkout.
- `required` with a `default`, or on a boolean; `(input 'X)` in an `if` or `elisp` of no input (nil then).

Neither `if` nor `elisp` is run to check them.
