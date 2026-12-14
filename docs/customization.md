# Customization

Agent workflow's user options are in the `agent-workflow` customization group
(`M-x customize-group RET agent-workflow`), or can be set with `setq` in your init file:

```elisp
(setq agent-workflow-pool 4
      agent-workflow-budget '(:cost 15 :time 10800)
      agent-workflow-continue-on-start t)
```

Every user option is defined in `agent-workflow.el`, which loads with Emacs, so they can be set or bound with `let`
at any time. A few settings are plain variables rather than user options, defined in Agent workflow's parts; they're
marked *(variable)* below. Set them with `setq` at any time; to bind one with `let` before Agent workflow was used,
`(require 'agent-workflow-parts)` first ([Getting started](getting-started.md#setting-it-up)). A few are constants,
marked *(constant)*: where the package's files are. Paths under `user-emacs-directory` are given as `~/.emacs.d/`; they
follow wherever yours is.

## Where they are

| Option | Default | What it does |
|---|---|---|
| `agent-workflow-directory` | `".agent-workflow"` | Where a project keeps its workflows and agents, committed: its `workflows/` and `agents/`, relative to its main checkout. |
| `agent-workflow-local-directory` | `".agent-shell/agent-workflow"` | Where a project keeps your own workflows and agents, out of git. They replace the project's and the starters of the same name. A run's files (`runs/`) and the issues' worktrees (`worktrees/`) are kept there too. |
| `agent-workflow-starters-directory` *(variable)* | `starters/` in the package's folder | Where the starters are: its `workflows/` and `agents/`. |

## The pool and its agents

| Option | Default | What it does |
|---|---|---|
| `agent-workflow-pool` | `3` | How many agent sessions of the pool run at once, in every project. |
| `agent-workflow-kind` | `claude-code` | The kind of agent a step runs when neither it nor its agent file says (`kind:`). A key of `agent-workflow-kinds`. |
| `agent-workflow-kinds` | Claude Code, Codex, Gemini CLI, OpenCode, Qwen Code, Copilot, Goose, Cursor | The agents the pool can run. Each is a kind (a symbol, agent-shell's identifier for it) and a plist: `:config`, a function returning agent-shell's config for it; `:claude-code`, non-nil if it's Claude Code (its tools go to its options). [The list](agents.md#agents-other-than-claude-code). |
| `agent-workflow-permission-mode` | `"auto"` | The permission mode a Claude Code agent starts in when its agent file gives none (`mode:`): one of `agent-workflow-modes`. `auto` lets Claude decide what needs your OK. nil: Claude Code's own default. |
| `agent-workflow-session-rules-function` | `nil` | For an agent other than Claude Code: a function called in its session's buffer as it starts, with its rules in Claude Code's syntax, `(:tools RULES :deny RULES)`, to answer its permission requests by them. nil: its requests are asked of you. |
| `agent-workflow-exit-timeout` | `7` | Seconds a stopped session's processes have to exit, before any left is killed. |
| `agent-workflow-models` *(variable)* | `("fable" "opus" "sonnet" "haiku")` | The models a Claude Code agent names by their short names (a model's id, `claude-...`, is fine too). Another is warned about. |
| `agent-workflow-efforts` *(variable)* | `("low" "medium" "high" "xhigh" "max")` | The efforts a Claude Code agent may name. Another is warned about. |

## What agents are told

| Option | Default | What it does |
|---|---|---|
| `agent-workflow-system-prompt` | `t` | Tell sessions of agent workflows in their system prompt: every session, where the agent-workflow skill is; an agent of the pool, the job it does, how it ends a step and its agent's instructions (an agent that takes no system prompt, in its first message). nil: neither; tell them yourself ([What agents are told](lisp.md#what-agents-are-told)). |
| `agent-workflow-command` *(constant)* | `bin/agent-workflow` in the package's folder | The command, its full path: what you run from a shell, and what an agent runs to end its step. |
| `agent-workflow-skill` *(constant)* | `skills/agent-workflow/SKILL.md` in the package's folder | The skill to write, check and run workflows. |
| `agent-workflow-step-skill` *(constant)* | `skills/agent-workflow-step/SKILL.md` in the package's folder | The skill for doing a job of a run, as its agent. |

## Runs

| Option | Default | What it does |
|---|---|---|
| `agent-workflow-max-rounds` | `10` | How many times a job may send the work back before the run asks you, unless the job's or the workflow's `max-rounds` says. Past 3 times that in all, it asks too. |
| `agent-workflow-budget` | `nil` | A run's budget when its workflow says none: a plist `(:cost DOLLARS :tokens N :time SECONDS)`, any of them, such as `(:cost 15 :tokens 2000000 :time 10800)`. nil: no cap. |
| `agent-workflow-script-timeout` | `1800` | Seconds a step's script may run, unless its step's `timeout:` says. |
| `agent-workflow-queue-check` | `30` | Seconds between looks at the runs waiting for something outside Emacs (their issue's blockers closing), and at the runs not over, for what you changed by hand. |
| `agent-workflow-worktree-removal-delay` | `10` | Seconds after a run is cancelled or fails before its worktree is removed by itself, only if nothing in it would be lost. Its pane counts them down, **Keep worktree** stopping it. nil: never by itself. A run done removes its own at once. |
| `agent-workflow-continue-on-start` | `nil` | Non-nil: runs read back as Emacs starts are continued by themselves. nil: they wait for `M-x agent-workflow-continue`. |
| `agent-workflow-projects-file` | `~/.emacs.d/agent-workflow-projects.eld` | Where the projects that had runs are noted. Their runs are read back as Emacs starts (`agent-workflow-mode`). |

## Issue trackers

| Option | Default | What it does |
|---|---|---|
| `agent-workflow-trackers` *(variable)* | `nil` | The issue trackers runs read their issues from, and write on: plists of functions. A project's is the first whose `:detect` says it tracks its issues. Defined in `agent-workflow.el`, so add to it once that's loaded. [Issue trackers](trackers.md). |

## The issue picker

| Option | Default | What it does |
|---|---|---|
| `agent-workflow-issue-affixes-function` | `agent-workflow-issue-affixes` | Gives an issue's look in `M-x agent-workflow-run-ticket`'s picker. Called with the issue as its tracker lists it (a plist: `:id`, `:title`, `:type`, `:priority`, `:status`, `:labels`..., and `:data`, all the tracker has of it, in its own form) and the open issues' statuses (a hash table, id to status); returns `(PREFIX . SUFFIX)`, shown before its id and after its title. The default shows its labels after it. |

For example, its priority before it and its status after it:

```elisp
(setq agent-workflow-issue-affixes-function
      (lambda (issue _statuses)
        (cons (format "P%s " (plist-get issue :priority))
              (concat "  " (plist-get issue :status)))))
```

## The pane

| Option | Default | What it does |
|---|---|---|
| `agent-workflow-pane-log-lines` | `200` | How many of a run's last log lines its pane keeps. Its Log shows the last 12, scrolling back through these. |
| `agent-workflow-pane-where-every` *(variable)* | `15` | Seconds between looks at where the work of runs not over is (a commit, files changed), while a window shows their panes. |
| `agent-workflow-pane-box-lines` *(variable)* | `5` | How many lines a job's live box shows: its agent's last actions, its script's last lines of output. |
| `agent-workflow-pane-on-start` | `here` | How a run started from Emacs shows its pane: `here`, in the window you're in; `hidden`, in no window, listed under treemacs only (it doesn't open by itself, even when its run needs you); or a function, called with the run. |
| `agent-workflow-sidebar` | `t` | The open runs of the projects treemacs shows, under it: those not over, and those over while their pane is open ([Under treemacs](running.md#under-treemacs)). `M-x agent-workflow-toggle-sidebar` switches it there and then. |
| `agent-workflow-sidebar-runs` | `6` | How many runs the window under treemacs shows at once; more scroll. |

The pane is an Agent UI canvas: its colours, its keys and its layout in the session's pane follow Agent UI's options
([Agent UI's customization](https://github.com/smyrgeorge/agent-ui/blob/main/docs/customization.md)). So does the trust
in a project's code (`agent-ui-trust-file`).

## Hooks

Hooks for your own code (a notification when a run needs you, a project where another tool's agents work) are listed in
[Emacs Lisp interface](lisp.md#hooks).
