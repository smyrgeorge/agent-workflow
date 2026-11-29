# Getting started

Agent workflow runs the work on an issue as a **workflow**: jobs, their order, their steps. Some steps are scripts or
Lisp, and some are **agents**, LLMs in [agent-shell](https://github.com/xenodium/agent-shell) sessions. Emacs is the
engine, and each run has a **pane**, an [Agent UI](https://github.com/smyrgeorge/agent-ui) canvas, where you follow it
and answer what it asks. From a shell, one command does the same: `bin/agent-workflow`.

![A run's pane: its state, its branch, its flow and jobs, a live box per job at work, its agents' notes, its log](images/pane.png)

## The model

- A **workflow** is a YAML file, `NAME.yml`. It lists its **jobs**, each with its **steps**. A job runs once the jobs
  it `needs` are done; jobs that don't need each other run in parallel. A job's steps run in order.
- A **step** does one thing: a script (`run:`), Lisp in your Emacs (`elisp:`), the built-in merge (`uses: merge`), or
  an agent (`agent:`).
- An **agent** is a Markdown file, `NAME.md`: its front matter says what it may do (its tools, what it's denied, its
  model and permission mode), and the text after it is its instructions. A step names it: `agent: review` is
  `agents/review.md`.
- A **run** takes an issue through a workflow. Its jobs share the issue's branch, in a worktree of its own. It ends
  when every job is done or skipped. Its merge (`uses: merge`) merges the branch into the main branch and closes the
  issue.
- The **pool** is the agent sessions running at once, across all your projects (`agent-workflow-pool`, 3). A session
  has no role or name: it does one job of a run, and is known by the issue and the job, `demo-a1b · review`. It ends
  its step itself, with `agent-workflow done OUTCOME "notes"`.
- A run's **journal** holds every event, one JSON line each. Its pane, its log and its state come from it.

Issues come from your issue tracker: a few functions of yours, in `agent-workflow-trackers`, that read and write its
issues ([Issue trackers](trackers.md)). None comes with the package. Without one, a run takes a **task** you type, its
first line its title, kept in the run. A workflow takes a ticket only when it says `ticket: true` (the starters do);
without it, it runs on its own.

## Requirements

| What | Used for |
|---|---|
| Emacs 29.1 or later, running as a server | Everything. `bin/agent-workflow` reaches it through `emacsclient`. |
| [agent-shell](https://github.com/xenodium/agent-shell) 0.99.0 or later | The agents' sessions. |
| [Agent UI](https://github.com/smyrgeorge/agent-ui) 0.1.0 or later | The runs' panes, the agents' canvases, and the trust in a project's code. Not on MELPA yet. |
| [yaml.el](https://github.com/zkry/yaml.el) 1.2.0 or later | Reading workflows. |
| `git` | The issues' worktrees and branches, the merge. |
| Your issue tracker, optional ([Issue trackers](trackers.md)) | Runs on its issues: reading them, moving them, writing on them. A task needs none. |
| `bash` and `emacsclient` | `bin/agent-workflow`. |
| An agent agent-shell runs | Agent steps. Claude Code by default; others with `kind:` ([Agents](agents.md#agents-other-than-claude-code)). |

Optional: [Magit](https://magit.vc) opens a run's worktree and commits from its pane (without it, Dired and
`git show`).

## Installing

Agent workflow isn't on MELPA yet, and neither is Agent UI: install both from their repositories. Whichever way you
use, the package's `bin/`, `skills/` and `starters/` folders must be installed with its Lisp files: the command, the
guides agents read, and the starter workflows and agents live there.

With Emacs's built-in `package-vc` (Emacs 29.1 or later), Agent UI first:

```elisp
(package-vc-install "https://github.com/smyrgeorge/agent-ui")
(package-vc-install "https://github.com/smyrgeorge/agent-workflow")
```

This installs the other dependencies (agent-shell, yaml) from your package archives.

With `use-package` and its `:vc` keyword (built in from Emacs 30):

```elisp
(use-package agent-ui
  :vc (:url "https://github.com/smyrgeorge/agent-ui" :rev :newest)
  :config (agent-ui-mode 1))

(use-package agent-workflow
  :vc (:url "https://github.com/smyrgeorge/agent-workflow" :rev :newest)
  :config
  (require 'server)
  (unless (server-running-p) (server-start))
  (agent-workflow-mode 1))
```

With [straight.el](https://github.com/radian-software/straight.el):

```elisp
(straight-use-package
 '(agent-ui :type git :host github :repo "smyrgeorge/agent-ui"
            :files (:defaults "bin" "assets" "skills")))
(straight-use-package
 '(agent-workflow :type git :host github :repo "smyrgeorge/agent-workflow"
                  :files (:defaults "bin" "skills" "starters")))
```

With Doom Emacs, in `packages.el`:

```elisp
(package! agent-ui
  :recipe (:host github :repo "smyrgeorge/agent-ui"
           :files (:defaults "bin" "assets" "skills")))
(package! agent-workflow
  :recipe (:host github :repo "smyrgeorge/agent-workflow"
           :files (:defaults "bin" "skills" "starters")))
```

## Setting it up

```elisp
(require 'agent-workflow)
(server-start)            ; bin/agent-workflow reaches Emacs through its server
(agent-workflow-mode 1)
```

Loading the package changes nothing by itself. `agent-workflow-mode` is a global minor mode that ties Agent workflow
to Emacs and agent-shell, and turning it off removes it again:

- **Runs not over come back** once Emacs has started and been idle a second: those of the projects that had runs
  (noted in `agent-workflow-projects-file`), each with the workflow it started with. A job that was running is
  interrupted and waits for you, unless `agent-workflow-continue-on-start` continues it
  ([Stopped, then on again](running.md#stopped-then-on-again)).
- **The pool's sessions end with Emacs**, asking nothing.
- **Every session is told where the agent-workflow skill is**, in its system prompt, for the agents that take one
  ([What the agent is told](#what-the-agent-is-told)).

Emacs must run a server: the command talks to it through `emacsclient`. Without one, the command fails with exit
status 3 and says so, and sessions aren't told of workflows.

Only `agent-workflow.el` is loaded with Emacs, so Emacs's start doesn't wait for it. The rest, its parts
(`agent-workflow-parts.el`), is loaded the first time it's used: a command, a request from `bin/agent-workflow`, or
runs coming back. Every user option is defined in `agent-workflow.el`, so set or bind them at any time
([Customization](customization.md)).

Turn on Agent UI as well, `(agent-ui-mode 1)` ([its setup](https://github.com/smyrgeorge/agent-ui#setup)): it gives
each session, the pool's too, a canvas to show its plan and ask its questions on.

## A first workflow

The package ships starters: three workflows (`feature`, `bugfix`, `quick`) and six agents (`build`, `test`, `docs`,
`review`, `investigate`, `security`). They're there in every project, so any project can run them as they are, on its
tracker's issues or on a task ([The starters](workflows.md#the-starters)).

A project's own workflows are committed in `.agent-workflow/workflows/`. One with a starter's name replaces it. This
one replaces `quick` with a version that runs the tests after the build:

```yaml
# .agent-workflow/workflows/quick.yml
name: quick
description: Something small, built and tested, reviewed, merged.
ticket: true
for: [chore]

jobs:
  build:
    steps:
      - agent: build
      - run: make test
        timeout: 15m
        retries: 2

  review:
    needs: build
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

- `build` has two steps: the `build` agent builds the issue and commits, then `make test` runs. If it exits 1, its
  output goes back to the build agent, which fixes it; the tests run again, twice more at most.
- `review` starts once `build` is done. Its agent ends with an outcome: `approved` goes on, `changes` sends the work back
  to `build` with the review's notes, and `review` runs again after it.
- `merge` merges the issue's branch into the main branch, one merge at a time across runs. On a conflict, the build
  agent rebases the branch.

Your own workflows and agents, out of git, go in `.agent-shell/agent-workflow/workflows/` and `agents/`. They replace
the project's and the starters of the same name. Every key: [Workflows](workflows.md) and [Agents](agents.md).

## Checking it

`M-x agent-workflow-check` reads the project's workflows and agents again and lists every problem, each line taking
you to its file and line. From a shell, `agent-workflow check` does the same. (The examples call `bin/agent-workflow`
by its name alone: its full path is in `agent-workflow-command`, see [The command line](command-line.md).)

```sh
agent-workflow check
```

```json
{"ok":true,"project":"/home/you/src/demo","workflows":["bugfix","feature","quick"],"agents":["build","docs","investigate","review","security","test"],"problems":[]}
```

`M-x agent-workflow-dry-run` then walks a workflow as a run would, nothing run and nothing changed. You choose the
agents' outcomes, a round each:

```sh
agent-workflow dry-run quick --outcome review=changes,approved
```

In Emacs, it shows the walk in a buffer, wave by wave:

```text
A dry run of quick on (none): nothing runs, nothing changes.

1.
   build: its agent (build) works
   build: its run step 2 passes
   build: done (done)
2.
   review: its agent (review) works
   review: changes: build and every job after it again
...
It ends: every job done or skipped. Its branch: deleted, merged into the main branch.
```

More: [Dry runs](running.md#a-dry-run) and [Checking them](running.md#checking-them).

## A first run

In a git repository your issue tracker serves ([Issue trackers](trackers.md)), make an issue: a chore,
`Lexer: read string escapes`, with its acceptance criteria. Then, in Emacs, in the project:

1. `M-x agent-workflow-run-ticket`, and pick the issue. Several at once work too, or an epic for its open issues.
2. Pick its workflow. Those that fit the issue come first, marked ●: here `quick`, since it's for chores.
3. The project's own workflows run as you, so the first time you're asked: run it this once, trust the project, or no
   ([Trust](running.md#trust)).

The run's pane opens in the window you're in: `demo-a1b · quick`. The issue goes in progress, and a worktree is made for it, on its branch
(`.agent-shell/agent-workflow/worktrees/demo-a1b`, on `chore/demo-a1b-read-string-escapes`). The build agent's
session starts there, and its box in the pane shows what it does. When it ends its step, the tests run, then the review,
then the merge. The issue is closed, the worktree removed, and the branch deleted once merged.

When the run needs you (an approval, a question, a loop that goes round too often), the pane says so in its jobs'
box, under the job's live box if it has one, with the answers as buttons ([A run's pane](running.md#a-runs-pane)).

From a shell, the same run:

```sh
agent-workflow run demo-a1b --detach   # started, the reply only
agent-workflow logs demo-a1b -f        # its log, followed until it ends
agent-workflow status demo-a1b         # how it stands, as JSON
```

### On a task

No tracker yet? Run it on a task: `M-x agent-workflow-run-task`, type `Lexer: read string escapes` (its title;
`C-q C-j`, then its description), and pick `quick` (a task's type is `task`, so those for tasks come first). Its id is
`task-1`, its pane `task-1 · quick`, its branch `task/task-1-lexer-read-string-escapes`, and nothing is written outside
its run. In a project no tracker serves, `M-x agent-workflow-run-ticket` asks for a task too. From a shell:

```sh
agent-workflow run --task "Lexer: read string escapes" --workflow quick --detach
```

More: [On a task](running.md#on-a-task).

## What the agent is told

While Emacs runs a server, every agent-shell session whose agent takes a system prompt is told, in it, where the
agent-workflow skill is:

```text
Agent workflows: to write, check or run a project's agent workflows (its .agent-workflow/, ~/…/bin/agent-workflow), read ~/…/skills/agent-workflow/SKILL.md first.
```

So you can ask any session to "write a bugfix workflow" or "start a run on demo-a1b": it reads the skill, checks its
draft with `agent-workflow check`, and tells you where it goes.

An agent of the pool is told more: the job it does and where it works, what it never does (switch branches, push,
change the issue), how it ends its step, and the agent-workflow-step skill to read; then its agent file's
instructions ([What an agent is told](agents.md#what-an-agent-is-told)). An agent that takes no system prompt gets
this in its first message.

`agent-workflow-system-prompt` (`t`) turns both on. Set it to nil to tell agents yourself, with
`(agent-workflow-skill-context)` and `(agent-workflow-agent-context)` ([Emacs Lisp interface](lisp.md)).

### The skills

The guides agents read are in the package, so there's nothing to install:

- `skills/agent-workflow/SKILL.md` (`agent-workflow-skill`): writing, checking and running workflows. Read first, it
  says what a workflow is, the command, an example, and how to write one. Its `references/` hold the rest, each read
  when a task needs it: every key (`format.md`), `if:` and the variables (`conditions.md`), agents (`agents.md`),
  scripts and the merge (`scripts.md`), running them (`running.md`), and patterns (`patterns.md`).
- `skills/agent-workflow-step/SKILL.md` (`agent-workflow-step-skill`): doing a job of a run, as its agent. Reading the
  issue and what the jobs before it said, working in the worktree or a snapshot, its canvas, ending its step, being
  sent back. Its `references/outcomes.md`: what outcomes, approval, loops and budgets do.

## Next steps

- [Workflows](workflows.md): every key, with examples.
- [Running workflows](running.md): the pane, what a run asks you, going back, budgets.
- [Customization](customization.md): the options.
