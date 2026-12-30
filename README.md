# Agent workflow

**The work on an issue in jobs and steps, some of them an LLM, run by Emacs.**

Agent workflow describes the work on an issue the way GitHub Actions does: jobs, the order they run in (`needs`), which
run in parallel, and their steps. A step is a script (`run:`), Lisp in your Emacs (`elisp:`), a built-in merge
(`uses: merge`), or an **agent**: an LLM in an [agent-shell](https://github.com/xenodium/agent-shell) session, its
tools, rules and instructions a Markdown file. Emacs is the engine. Each run has a pane, an
[Agent UI](https://github.com/smyrgeorge/agent-ui) canvas, where you follow it and answer what it asks.

![A run's pane as it runs: its state, its branch, its flow and jobs, a live box per job at work, its agents' notes, its log](docs/images/pane.png)

> [!NOTE]
> Agent workflow is young and under active development. A run starts only when you start it: there are no other
> triggers yet. Expect rough edges, and please [report what you find](https://github.com/smyrgeorge/agent-workflow/issues).

## Features

- **Workflows as GitHub Actions writes them**: jobs, `needs`, jobs in parallel, steps in order, `if:` conditions,
  retries, approvals, outcomes that send the work back to an earlier job. A job can run a whole workflow, given its
  inputs, so workflows are put together in one run (`workflow: leaks`).
- **Five kinds of step**: a script in any interpreter, Lisp, the built-in merge, a question for you (picked from its
  options, in the run's pane), or an agent.
- **Agents as Markdown files**: what each may do without asking, what it may never do, its model, effort, permission
  mode and instructions. Claude Code by default; Codex, Gemini CLI, OpenCode, Qwen Code, Copilot, Goose and Cursor
  through agent-shell.
- **A pool of agent sessions** across all your projects (3 at once by default). An agent has no role or name of its own:
  it does one job of a run (`demo-a1b · review`).
- **A worktree and a branch per issue.** Jobs that edit take it one at a time; jobs that only read work on a snapshot,
  beside them.
- **A pane per run**: its state, time and cost, its branch and commits, its jobs as a graph and a checklist, a live box
  per job at work, what it needs from you (answered there), its agents' notes, its log. **Under treemacs**, the project's
  open runs: each with its progress or how it ended, a click away from its pane.
- **Guards**: loops counted, a round that changed nothing caught, budgets of cost, tokens and time, a reset branch
  noticed.
- **Runs come back** after Emacs restarts. Continue them, pause, cancel, or send a run back to a job with a note.
- **Your issue tracker**: runs on its issues and epics, in priority order, waiting for their blockers. A run moves its
  issue and writes what each job said on it. A tracker is a few functions you add ([Issue trackers](docs/trackers.md)).
- **Tasks**: a run on a task you type, in any project, kept in its run. Workflows that take no ticket need no tracker
  either, and take inputs as they start: a release, its version (`--input version=1.4.0`), checked before it starts.
- **Driven from the shell** with one command, `bin/agent-workflow` (JSON replies): for you, your scripts, and the agents.
- **Safe by default**: a project's own workflows run only once you trust the project, and agents are denied editing
  what runs them.
- **Checked before they run**: `M-x agent-workflow-check` lists every problem with its file and line, and
  `M-x agent-workflow-dry-run` walks a workflow without spending a token.
- **Guides for agents**: a skill to write, check and run workflows, and one for the agent doing a job.

## A workflow

A YAML file in the project's `.agent-workflow/workflows/`:

```yaml
name: feature
description: A feature, built with its tests, documented, reviewed, merged.
ticket: true
for: [feature, task]
budget: {cost: 15, time: 3h}

jobs:
  build:
    steps:
      - agent: build
        prompt: |
          Build {issue}: {issue.title}.
          {issue.acceptance}
      - run: make test
        timeout: 15m
        retries: 3

  docs:
    needs: build
    agent: docs

  review:
    needs: [build, docs]
    agent: review
    outcomes:
      approved: continue
      changes: rerun build

  merge:
    needs: review
    concurrency: 1
    uses: merge
    on-fail: build
```

`agent: build` is an agent file, `agents/build.md`: its front matter says what it may do, the text after it is its
instructions. The package ships starters of both: the workflows `feature`, `bugfix` and `quick`, and the agents
`build`, `test`, `docs`, `review`, `investigate` and `security`. Every key: [Workflows](docs/workflows.md).

### Examples

This repository has two workflows of its own, in [`.agent-workflow/workflows/`](.agent-workflow/workflows/), samples
to look at a run's pane with. Both take no ticket: `M-x agent-workflow-run`, or `agent-workflow run --workflow NAME`.

- [`sample-ui`](.agent-workflow/workflows/sample-ui.yml): does nothing. Three scripts that print a line every 2
  seconds for 20 seconds, one then two at once, in your checkout (`runs-in: checkout`: no worktree, no branch), and no
  agent: a run of about 40 seconds, to look at its pane.
- [`sample-agent`](.agent-workflow/workflows/sample-agent.yml): the same with an agent,
  [`fruit`](.agent-workflow/agents/fruit.md), that asks you which fruits are your favourites and how you like them,
  two questions to pick from: in the pane's jobs' box, right under its agent's box, a choice each, while a script
  counts beside it. Its agent may do nothing else, on Haiku.

## Screenshots

A run's pane as it runs: its jobs, a live box per job at work, its agents' notes, its log:

![A run's pane: its tiles, its branch, its flow and checklist, live boxes, notes and log](docs/images/pane.png)

| Waiting for you | A dry run |
|---|---|
| ![A run waiting for your approval, answered in its pane](docs/images/needs-you.png) | ![A dry run's buffer: wave by wave, what would run, what would be sent back, how it ends](docs/images/dry-run.png) |

### Runs under treemacs

While [treemacs](https://github.com/Alexander-Miller/treemacs) is shown, a small window under it lists the open runs
of its project, each with its progress: its state (● running, ◆ needs you, ○ queued; ✓ done, ✗ failed, ✗ cancelled),
its time, a cell per job coloured by its state, and what it's at. A run is open while it isn't over, and once it's
over while its pane is open: close its pane and it goes. `RET` or a click on a run shows its pane: the window already
showing it, else the window that has it as a tab, else the window you were in (never treemacs's). Once no run is open,
the window goes.

| As you work | A run clicked: its pane |
|---|---|
| ![Treemacs, a file open, and under treemacs five runs: two running, one needing you, one queued, one done](docs/images/sidebar.png) | ![The same, demo-1 clicked under treemacs: its pane in the window of your work](docs/images/sidebar-pane.png) |

Two options set how it behaves:

```elisp
;; How a run started from Emacs shows its pane: `here' (the default) in the
;; window you're in; `hidden' in none, listed under treemacs only (it doesn't
;; open by itself, even when its run needs you); or a function of yours,
;; called with the run.
(setq agent-workflow-pane-on-start 'hidden)

;; The runs under treemacs: on by default. nil turns them off;
;; M-x agent-workflow-toggle-sidebar switches them there and then.
(setq agent-workflow-sidebar nil)
```

## Requirements

- Emacs 29.1 or later, running as a server (`M-x server-start`): the command reaches Emacs through `emacsclient`.
- [agent-shell](https://github.com/xenodium/agent-shell) and [yaml.el](https://github.com/zkry/yaml.el), installed as
  dependencies.
- [Agent UI](https://github.com/smyrgeorge/agent-ui), not on MELPA yet: install it from GitHub first.
- `git`.
- An agent agent-shell runs: Claude Code by default.

## Install

Agent workflow and Agent UI aren't on MELPA yet. Install both from GitHub.

With `package-vc` (Emacs 29+):

```elisp
(package-vc-install "https://github.com/smyrgeorge/agent-ui")
(package-vc-install "https://github.com/smyrgeorge/agent-workflow")
```

With `use-package` (Emacs 30+):

```elisp
(use-package agent-ui
  :vc (:url "https://github.com/smyrgeorge/agent-ui" :rev :newest)
  :config (agent-ui-mode 1))

(use-package agent-workflow
  :vc (:url "https://github.com/smyrgeorge/agent-workflow" :rev :newest)
  :config
  (server-start)
  (agent-workflow-mode 1))
```

With [straight.el](https://github.com/radian-software/straight.el):

```elisp
(straight-use-package
 '(agent-ui :host github :repo "smyrgeorge/agent-ui"
            :files (:defaults "bin" "skills" "assets")))
(straight-use-package
 '(agent-workflow :host github :repo "smyrgeorge/agent-workflow"
                  :files (:defaults "bin" "skills" "starters")))
```

With Doom Emacs, in `packages.el`:

```elisp
(package! agent-ui
  :recipe (:host github :repo "smyrgeorge/agent-ui"
           :files (:defaults "bin" "skills" "assets")))
(package! agent-workflow
  :recipe (:host github :repo "smyrgeorge/agent-workflow"
           :files (:defaults "bin" "skills" "starters")))
```

The package needs its `bin/`, `skills/` and `starters/` folders, not only its Lisp files: keep them in your recipe's
`:files`.

## Setup

```elisp
(require 'agent-workflow)
(server-start)            ; bin/agent-workflow reaches Emacs through it
(agent-workflow-mode 1)
```

`agent-workflow-mode` ties Agent workflow to Emacs. Runs not over come back once Emacs has started and been idle a
second, the pool's sessions end with Emacs, and every session is told where the agent-workflow skill is (in its system
prompt, for the agents that take one). Only `agent-workflow.el` loads with Emacs: the rest loads the first time you use
it. Turn on Agent UI too
(`(agent-ui-mode 1)`, see [its setup](https://github.com/smyrgeorge/agent-ui#setup)), so the agents of a run get their
canvases.

Then, in a project your issue tracker serves ([Issue trackers](docs/trackers.md)), `M-x agent-workflow-run-ticket`
picks issues and a workflow for each, and opens each run's pane. In any project, `M-x agent-workflow-run-task` runs a
workflow on a task you type. [Getting started](docs/getting-started.md) goes through a first workflow and a first run.

## Try it from a shell

The command is `bin/agent-workflow` in the package's folder (its full path is in `agent-workflow-command`). Any shell
in a project can use it while Emacs runs its server:

```sh
alias agent-workflow="$(emacsclient --eval 'agent-workflow-command' | tr -d '"')"

agent-workflow check                                            # the project's workflows and agents, checked
agent-workflow dry-run feature --outcome review=changes,approved # what a run would do, nothing run
agent-workflow run demo-a1b --detach                            # a run started on the issue demo-a1b
agent-workflow run --task "Lexer: read string escapes" --detach # a run on a task you type
agent-workflow status demo-a1b                                  # how it stands: its jobs, what it asks
```

Every reply is JSON: `{"ok":true,...}`, or `{"ok":false,"error":"..."}` saying what's wrong. Without `--detach`, `run`
prints its runs' logs as they go, until they end. [The command line](docs/command-line.md) has every operation.

## How it works

![You start a run, in Emacs or with agent-workflow run; Emacs, the engine, starts each job once its needs are done:
it gives agent steps to the pool's agent-shell sessions, which end them with agent-workflow done OUTCOME, and runs
scripts, Lisp and the merge itself; the run's pane is drawn from its journal, your answers there go back to the
engine, and the issue in your tracker is kept up to date](docs/images/how-it-works.svg)

Emacs reads the workflow, starts each job once its `needs` are done, gives agent steps to sessions of the pool, runs
scripts, merges the branch, and moves the issue in your tracker. Every event goes into the run's journal
(`.agent-shell/agent-workflow/runs/ISSUE/N/journal.jsonl`), and the pane is drawn from it: no agent writes it. An agent
never hands work on. It ends its step with `agent-workflow done OUTCOME "notes"`, and the workflow says what follows.

## Documentation

- [Getting started](docs/getting-started.md)
- [Workflows](docs/workflows.md): every key, jobs, steps, conditions, outcomes, variables
- [Agents](docs/agents.md): agent files, the pool, what an agent is told
- [Running workflows](docs/running.md): starting, on issues or tasks, the pane, what a run asks, going back, budgets,
  stopping, trust
- [Issue trackers](docs/trackers.md): runs on your issues, the functions a tracker gives, an example
- [The command line](docs/command-line.md)
- [Customization](docs/customization.md), [the Emacs Lisp interface](docs/lisp.md)
- The agents' guides: [writing and running workflows](skills/agent-workflow/SKILL.md),
  [doing a job of a run](skills/agent-workflow-step/SKILL.md)

## Development

```sh
make deps        # clone the dependencies into .deps/
make compile     # byte-compile, warnings as errors
make lint        # package-lint and checkdoc
make test        # the unit tests, in emacs -Q (git on PATH); on a Mac, in Docker
make AGENT_UI=~/dev/agent-ui test   # against a working copy of Agent UI
make melpazoid   # the checks MELPA's reviewers run (scripts/melpazoid.sh: Docker; Agent UI installed first)
scripts/release.sh   # a release: agent-workflow.el's version tagged (vX.Y.Z) and pushed, checked first
```

The screenshots in this README are made by a script, `scripts/media.sh` (macOS: it uses `screencapture`):

```sh
make media-deps   # the dependencies, and doom-themes for the look
make media        # every screenshot, into docs/images/
```

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
