# Agents

An agent is what an agent step may do: its tools, what it's denied, its model, its permission mode, and its
instructions. It's a Markdown file, `NAME.md`, in a place's `agents/` ([Where they are](workflows.md#where-they-are)):
a step's `agent: review` is `agents/review.md`. The agent has no role of its own. Sessions of the **pool** run agents,
one job of a run each.

## An agent file

A front matter, then its instructions:

```markdown
---
description: builds an issue with its tests
tools: Read, Grep, Glob, Edit, Write, Bash(git add:*), Bash(git commit:*), Bash(git -C {worktree} status:*)
deny: Bash(git push:*)
model: opus
effort: high
mode: acceptEdits
icon: md-hammer ⚙
verb: building
colour: blue
---
Build what the issue asks for, with its tests. Commit as you go. Never push.
```

| Key | What | Check |
|---|---|---|
| `name` | Its file's name, if given | Another: an error |
| `description` | What it's for (required) | None: an error |
| `kind` | Which agent runs it: `claude-code`, `codex`, `gemini-cli`, `opencode`, `qwen-code`, `copilot`, `goose`, `cursor` (`agent-workflow-kinds`). Default: `agent-workflow-kind` (`claude-code`) | Another: an error |
| `tools` | Allowed without asking: Claude Code's `allowedTools`. A comma-separated line, or a YAML list | Each `Tool` or `Tool(pattern)` |
| `deny` | Never available: Claude Code's `disallowedTools` | The same |
| `model` | Claude Code's `fable`, `opus`, `sonnet`, `haiku`, or a model's id (`claude-...`); another agent's own. None, or `inherit`: your default model | Claude Code's not one: a warning |
| `effort` | How hard it thinks: Claude Code's `low`, `medium`, `high`, `xhigh`, `max`; another agent's own. None, or `default`: its model's | Claude Code's not one: a warning |
| `mode` | Its permission mode: Claude Code's `default`, `acceptEdits` (or `accept-edits`), `plan`, `auto`, `dontAsk`, `bypassPermissions`; another agent's own. None: `agent-workflow-permission-mode` (`auto`) for Claude Code, another agent's own default | Claude Code's not one: an error |
| `icon` | A nerd icon (`md-NAME` or `cod-NAME`), then a glyph for a terminal | Not a nerd icon: a warning |
| `verb` | What it does, in a word: `building` | |
| `colour` (or `color`) | `blue`, `magenta`, `green`, `yellow`, `cyan`, `red`, `white` or `black` | Another: an error |

Other warnings: an unknown key, a key given twice, a tool both allowed and denied, no instructions. Errors: no front
matter or one not closed, a line that isn't a key, a variable that isn't one.

`icon`, `verb` and `colour` are read and checked, and kept in the agent's definition
(`agent-workflow-agent-definitions`) for code that shows agents.

### Its instructions

The text after the front matter is added to its session's system prompt, after what every agent of a run is told
([below](#what-an-agent-is-told)). It may name [variables](workflows.md#variables), `{branch}`, `{main-branch}`...,
filled in as its session starts. Variables in its `tools` and `deny` are filled in shell-quoted, so a rule can name an
exact command: `Bash(git -C {worktree} commit:*)`.

### Reading or editing

An agent whose `deny` has both `Edit` and `Write` only reads. Its jobs work on a snapshot of the branch, beside the
others. An agent that may edit takes the issue's worktree, one job at a time
([Jobs, in order and in parallel](workflows.md#jobs-in-order-and-in-parallel)).

### Always, whatever its file says

- It may run `agent-workflow done` without asking (Claude Code: `Bash(…/bin/agent-workflow done:*)` among its allowed
  tools).
- It may never edit what runs it: `.agent-workflow/`, and your own workflows and agents
  (`.agent-shell/agent-workflow/workflows/` and `agents/`). This holds where it works, and in your checkout by their
  absolute paths. Bash isn't covered: its agent's own rules have to watch it.

## The starters

These agents ship with the package, in `starters/agents/`. A project's or yours with the same name replaces one.

| Agent | May | Does |
|---|---|---|
| `build` | Edit, commit; never push | Builds what the issue asks for, with its tests |
| `test` | Edit `tests/`, commit; never push. Anything else, it asks first | Writes and runs tests; reproduces a bug as a failing test |
| `docs` | Edit `docs/` and Markdown, commit; never push. Anything else, it asks first | Documents what the branch adds, for those who use it |
| `review` | Read; no edits, no commits | Reviews the branch against its issue: `approved`, or `changes` with what to change |
| `investigate` | Read, search the web; no edits | Finds what's wrong and why, and outlines a fix |
| `security` | Read, search the web; no edits | Looks for vulnerabilities in the branch, each with its severity and fix |

None of them sets a model, an effort or a mode: they run on your defaults.

## The pool

Agents run in agent-shell, at most `agent-workflow-pool` (3) at once across all your projects. A run's agent step
waits for a free one, saying so: `build: waiting for an agent: 3 of 3 work`. A free agent goes to the highest-priority
run first, then to the run started first.

An agent of the pool does one job of an issue's run, and is known by the issue and the job: `demo-a1b · review`, also
its session buffer's name. Its permissions, questions, usage and resuming work as in any agent-shell session.

- **Its agent** is its step's: its tools, deny, model, effort and mode, with the step's `kind`, `model` and `effort`
  over its own. The effort is set after the model; an effort the model doesn't offer is skipped, and the session says
  so. On your tracker's issue, the tracker's tools are added to its `tools` (its `:tools`: reading the issue).
- **A job keeps its agent** from its first agent step to its end. A later agent step continues in the same session,
  and a script after it that fails goes back to it. When the job is over, its agent stops.
- **It works** in the issue's worktree, `.agent-shell/agent-workflow/worktrees/ISSUE`, on the issue's branch
  (`fix/demo-a1b-lexer-escapes` for a bug, `feat/` for a feature, the type's name for the others: `chore/`). The
  worktree is made from your checkout's HEAD the first time a job needs it, locked with the issue as its reason, and
  kept out of git. A reading job's agent works on its snapshot instead: `.agent-shell/agent-workflow/worktrees/ISSUE@JOB`.
- **Its environment** has `AGENT_WORKFLOW_ISSUE` and `AGENT_WORKFLOW_JOB`. On your tracker's issue, it has the
  tracker's variables too (its `:environment`: [Issue trackers](trackers.md#what-an-agent-is-told-and-given)).
- **Its canvas** (Agent UI's, as any session's) opens no pane of its own while it works, unless it asks you something
  there: it stays with its session. The run's pane shows its job's live box, and the box's **Show session** opens the
  session.

Stopping an agent asks nothing; its processes get `agent-workflow-exit-timeout` seconds (7) to exit, then they're
killed. Its session's id is kept, to resume it: when the run is sent back to its job, continued after Emacs stopped,
or given more budget.

## What an agent is told

An agent of the pool is told, after agent-shell's system prompt:

- The job it does, on which issue, in which project, and its name (`demo-a1b · review`).
- Where it works: the issue's worktree and branch, committing there and never in your checkout; or, for a job that
  only reads, its snapshot, changing nothing and committing nothing.
- That it never switches, makes or renames branches, pushes, or changes, relabels or closes the issue: the workflow
  does that. On your tracker's issue, what the tracker tells it (its `:context`): how it reads the issue, for one.
- How it ends its job, with the command's full path and its outcomes ([below](#ending-its-step)).
- To read the agent-workflow-step skill first (`skills/agent-workflow-step/SKILL.md`): reading the issue and what came
  before, its canvas, being sent back, and what its outcomes do.

Its agent's instructions follow. Its first message is its step's `prompt` (or its job on the issue), and, when it's
sent back, why and what the branch has now.

An agent that takes no system prompt gets all this at the start of its first message instead. With
`agent-workflow-system-prompt` set to nil, it's told nothing of it: `(agent-workflow-agent-context)`, called while its
session starts, gives the text to tell it yourself ([Emacs Lisp interface](lisp.md#what-agents-are-told)).

## Ending its step

The agent ends its step itself, then ends its turn:

```sh
agent-workflow done "Built the lexer's escapes, with tests (tests/lexer-test.el)."
agent-workflow done changes "src/lexer.el:42: \\u isn't read. Add a test for it."
agent-workflow done approved "Reads well; the tests cover the acceptance criteria."
```

- **The outcome** comes first, when its job has `outcomes`: `done`, or one of them. Without one, it's `done`. One
  argument that's a word is the outcome; text with spaces is the notes. `-` reads the notes from stdin.
- **The notes** start with a line of its verdict, 80 characters at most: the pane shows it, a line per agent. Then what
  the next jobs and you need to know, in a few short bullets (`file:line`). They go on the issue, and into the next
  jobs' prompts (`{jobs.build.notes}`).
- Only an agent of a run can end a step, from its own session: Emacs tells which agent ran the command by its
  processes.
- **A turn that ends without it** leaves the run waiting for you: tell the agent in its session, or run its step again
  from the pane.
- Said too early, before its work is committed, the next jobs start without that work.

The reply is `{"ok": true, "issue": "demo-a1b", "job": "review", "outcome": "changes"}`. An outcome the job doesn't have
is refused, and the reply lists those it has.

## Agents other than Claude Code

`kind:` (on the agent, or on a step) runs another agent agent-shell knows. `agent-workflow-kinds` lists them, each with
the function making its agent-shell config:

| Kind | agent-shell's config |
|---|---|
| `claude-code` | `agent-shell-anthropic-make-claude-code-config` |
| `codex` | `agent-shell-openai-make-codex-config` |
| `gemini-cli` | `agent-shell-google-make-gemini-config` |
| `opencode` | `agent-shell-opencode-make-agent-config` |
| `qwen-code` | `agent-shell-qwen-make-agent-config` |
| `copilot` | `agent-shell-github-make-copilot-config` |
| `goose` | `agent-shell-goose-make-agent-config` |
| `cursor` | `agent-shell-cursor-make-agent-config` |

Only Claude Code takes `tools` and `deny` as options. For another kind:

- Its `model`, `effort` and `mode` are its own names, taken as they are.
- Its permission requests are asked of you, unless `agent-workflow-session-rules-function` answers them. That function
  is called in its session's buffer as it starts, with its rules in Claude Code's syntax: `(:tools RULES :deny RULES)`,
  its agent's plus the command that ends its step (allowed) and what runs it (denied). Nothing is hidden from the agent
  this way: it's weaker than Claude Code's.
- A branch that changes `.agent-workflow/` still merges only once you say so.
- A workflow that runs in your checkout (`runs-in: checkout`) runs Claude Code only: another kind is an error.

## A project where other agents work

A project where another tool's agents already work on its issues gets no runs on its issues from the pool: they would
take the same issues. Functions on `agent-workflow-project-busy-functions` say so: each is called with the project's
folder, and the first to return text (why) keeps runs on its tracker's issues from starting there, and agents from
starting for them ([Hooks](lisp.md#hooks)). A run on no ticket, or on a task, takes no issue: it runs all the same.

To keep only the issues the other tool's agents hold, use `agent-workflow-issue-busy-functions` instead: each is called
with the project's folder and the issue's id, and the first to return text keeps a run on that issue from starting.
