# Agent workflow documentation

Agent workflow describes the work on an issue the way GitHub Actions does: jobs, the order they run in, which run in
parallel, and their steps. A step is a script, Lisp in your Emacs, a built-in merge, or an agent: an LLM in an
[agent-shell](https://github.com/xenodium/agent-shell) session with its own tools, rules and instructions. Emacs runs
it, and shows each run in a pane, an [Agent UI](https://github.com/smyrgeorge/agent-ui) canvas.

![A run's pane: its state, its branch, its flow and jobs, a live box per job at work, its agents' notes, its log](images/pane.png)

## Contents

- [Getting started](getting-started.md): the model, installing it, turning it on, a first workflow, checking it, a
  first run, and what agents are told.
- [Workflows](workflows.md): where they are, every key of a workflow, a job and a step, `needs` and jobs in parallel,
  `if:` conditions, outcomes, approval, retries and `on-fail`, variables, workflows without a ticket or in your
  checkout, a job running a whole workflow, budgets, the starters, and what the check refuses.
- [Agents](agents.md): agent files and their keys, the starters' agents, the pool, what an agent is told and never
  does, how it ends its step, and agents other than Claude Code.
- [Running workflows](running.md): starting runs, on issues or on tasks, how their jobs run, a run's pane, the runs'
  list, what a run asks you, approval, going back, loops, budgets, scripts and the merge, changes made by hand, stopping
  and continuing, what a run keeps, trust, dry runs and the check.
- [Issue trackers](trackers.md): when runs need one, the keys a tracker gives, an issue and its statuses, epics, what a
  run writes on an issue, what agents are told and given, adding yours, and an example.
- [The command line](command-line.md): every `bin/agent-workflow` operation, its options, its JSON reply, exit
  statuses, the environment, and what an agent of a run may not do.
- [Customization](customization.md): every user option, grouped, with its default.
- [Emacs Lisp interface](lisp.md): runs, starting them, tasks, panes, trackers, agents, what agents are told, and
  hooks.
