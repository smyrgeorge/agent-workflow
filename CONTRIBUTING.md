# Contributing to Agent workflow

## Before contributing

When submitting a PR, please keep the checkboxes from the [PR template](.github/PULL_REQUEST_TEMPLATE.md) and check
them off as applicable.

Before implementing a new feature, please **file a [feature request](https://github.com/smyrgeorge/agent-workflow/issues/new/choose)
first** to discuss the proposal. This helps ensure alignment with the project's direction and prevents unnecessary
work.

As the maintainer, I must be mindful of every feature I accept, since I inherit the code to maintain it. Some features
are better suited outside the package:

- **An issue tracker** (Beads, GitHub's issues, Jira...): trackers don't ship with the package. One is a few functions
  in your own configuration ([Issue trackers](docs/trackers.md)).
- **Workflows and agents**: your project's own, in its `.agent-workflow/`, or yours, in `.agent-shell/agent-workflow/`
  ([Workflows](docs/workflows.md), [Agents](docs/agents.md)).
- **Reacting to runs** (a notification, another tool's agents kept apart): the hooks
  ([Emacs Lisp interface](docs/lisp.md#hooks)).

I'll gladly link to what you build.

Found a bug? `agent-workflow check` prints every problem of a project's workflows and agents, and
`agent-workflow status ISSUE` a run's state as JSON: paste them into your report.

## Getting set up

You need Emacs 29.1 or later and git. `make melpazoid` also needs Docker and python3.

```sh
make deps        # clone the dependencies into .deps/ (Agent UI, agent-shell, acp, shell-maker, vui, yaml, ...)
make compile     # byte-compile everything, the tests too, warnings as errors
make lint        # package-lint and checkdoc
make test        # the unit tests, in emacs -Q --batch (git on PATH)
make melpazoid   # the checks MELPA's reviewers run (Docker; Agent UI installed first)
```

Agent workflow is built on Agent UI. To work against your own checkout of it instead of `.deps/agent-ui`, set
`AGENT_UI`: `make AGENT_UI=~/dev/agent-ui test`. To use your own checkouts of every dependency, override `DEPS`.

## Style (or personal preference TBH)

There are lots of ways to accomplish things in Emacs Lisp. Some of the following are merely preferences, but as the
maintainer, it really simplifies things for me when the code base does each thing one way.

### Runs are structs; what they hold is plists

A run and an agent of the pool are structs, `agent-workflow-run` (`agent-workflow-runs.el`) and `agent-workflow-agent`
(`agent-workflow-pool.el`). What they hold is plists: a workflow, a job, a step, an issue. Please stick with plists and
`plist-get` for these, rather than converting to alists or hash tables. Hash tables are for caches and registries
looked up by key.

```elisp
(plist-get step :retries)
(agent-workflow-run-state run)
```

A workflow's YAML comes in as yaml.el's alists with string keys (`agent-workflow--yaml-parse`) and becomes plists where
it's read and checked (`agent-workflow-workflows.el`). agent-shell's own state is alists: read it where Agent workflow
meets agent-shell, with `map-elt` and `map-nested-elt` as agent-shell does.

### New state of a run goes in its struct

When a run needs to keep something new, add it as a slot of `agent-workflow-run`, with a comment like the others, so
the struct gives the whole picture of a run. A run is saved to its `state.json` (`agent-workflow--save-state`) and read
back after Emacs restarts (`agent-workflow--read-run`), maybe from a file written before the slot existed: save it,
read it back, and give runs saved without it a sensible default.

### Workflows follow GitHub Actions

A workflow describes the work as GitHub Actions does: `jobs`, `needs`, `steps`, `if:`, `run:`, `uses:`. When adding a
key that GitHub Actions has an idea for, take its name and shape before inventing one. Keys are kebab-case, as its are
(`runs-in`, `max-rounds`, `retry-from`, `on-fail`), and so are Lisp keywords (`:on-fail-run`).

### cl-lib, seq.el, map.el and subr-x, and no new dependencies

The code base uses `cl-lib` (`cl-defstruct`, `cl-loop`, `cl-incf`, `cl-flet`, `cl-defun`), `seq.el`, `map.el` and
`subr-x`. Use `cl-defun` with `&key` for optional, named arguments.

Please don't add a dependency. `Package-Requires` is Emacs 29.1, agent-shell, Agent UI and yaml, and every user
installs what's listed there. If you think one is worth it, say so in an issue first.

### Flatten `when`/`if`/`let` blocks

Overall, try to flatten things. Look out for unnecessarily nested blocks and flatten them if possible. LLMs are
especially generous with nesting. For example, prefer `when-let*` over nested `let` + `when` to reduce indentation and
improve readability.

```elisp
;; Avoid
(let ((run (agent-workflow-run-of project issue)))
  (when run
    (agent-workflow-pane run t)))

;; Prefer (flatten let + when into when-let*)
(when-let* ((run (agent-workflow-run-of project issue)))
  (agent-workflow-pane run t))
```

Similarly, flatten `when-let*` + a nested `when` or `unless` by using boolean guard clauses as bindings in `when-let*`.

```elisp
;; Avoid
(when-let* ((timeout (plist-get step :timeout)))
  (unless (agent-workflow--duration timeout)
    (problem 'error path "timeout: a duration (45s, 10m, 3h, 1h30m)")))

;; Prefer (use a boolean binding as a guard clause)
(when-let* ((timeout (plist-get step :timeout))
            ((not (agent-workflow--duration timeout))))
  (problem 'error path "timeout: a duration (45s, 10m, 3h, 1h30m)"))
```

### Prefer `let` over `let*`

Only use `let*` when bindings depend on each other. LLMs tend to default to `let*` even when there are no dependencies
between bindings.

For conditional bindings, use `when-let*` and `if-let*`. The non-star `when-let` and `if-let` are obsolete as of
Emacs 31.1, and CI byte-compiles on 31.1 with warnings as errors.

### Avoid unnecessary `let`/local variables

Prefer inlining single-use expressions rather than binding them in a `let`, unless the binding significantly improves
readability. LLMs tend to introduce local variables for something like `plist-get` (the equivalent of saving
`foo.someField` to a local variable in other languages).

```elisp
;; Avoid
(let ((name (plist-get step :name))
      (retries (plist-get step :retries)))
  (format "%s, %d retries" name retries))

;; Prefer
(format "%s, %d retries" (plist-get step :name) (plist-get step :retries))
```

### Prefer `when`/`unless` over single-branch `if`

Use `when` or `unless` instead of `if` when there's only one branch.

```elisp
;; Avoid
(if (not (agent-workflow-project))
    (user-error "Not in a git repository"))

;; Prefer
(unless (agent-workflow-project)
  (user-error "Not in a git repository"))
```

### Problems and errors say what's wrong and what's right

Users and agents fix their workflows, agents and calls from the message alone:

- The check (`agent-workflow-workflows.el`, `agent-workflow-check.el`) gives each problem its file and line, and says
  what's accepted: `a duration (45s, 10m, 3h, 1h30m)`, `true or false`. A key someone can get wrong gets a problem.
- A command's mistakes are `user-error`s (`agent-workflow--refuse` keeps a message's apostrophes as written).
- `bin/agent-workflow` replies `{"ok": false, "error": ...}` with the error's message, so the same care goes there.
- An `elisp:` step that fails signals `agent-workflow-fail` (exit 1) or `agent-workflow-abort` (exit 3, the run
  failed), as a script's exit status would say.

Use `ignore-errors` only around a best-effort call whose failure is harmless, such as resizing or deleting a window
that may be gone. Elsewhere, check for the failure first, catch only the error you expect with `condition-case`, or
demote it with a message saying what failed (`with-demoted-errors`).

### Emacs is the engine: don't make it wait

Runs go on while the user works in the same Emacs. A step's script runs as a process Emacs doesn't wait on
(`agent-workflow-steps.el`), and what happens later is driven by timers and process sentinels. A quick git query with
`process-file` is fine; anything that can take long isn't.

### Load nothing at Emacs's start

Only `agent-workflow.el` loads with Emacs. The rest (`agent-workflow-parts.el`) loads the first time a command is used,
`bin/agent-workflow` asks something, or runs come back as Emacs starts. Please keep it that way:

- User options live in `agent-workflow.el`, grouped under their headings, so they exist before the rest loads.
- A new command goes into the autoload list in `agent-workflow.el`, so `M-x` finds it before the rest loads.
- Use `declare-function` and `defvar` for what another file defines, instead of requiring it only to silence the
  compiler.
- Don't add hooks or advice when a file loads. `agent-workflow-mode` adds them, and removes them when turned off.

### The hooks are the user's

`agent-workflow-run-functions`, `agent-workflow-needs-you-functions` and the other hooks are for users. Agent workflow's
own handlers aren't added to them: they're called first, where the hook runs (`agent-workflow--run-hook`).

### Names

Public names start with `agent-workflow-`, internal ones with `agent-workflow--`. Hook functions end in `-h` and advice
in `-a` (`agent-workflow--kill-emacs-h`, `agent-workflow--system-prompt-a`).

Users' code and trackers call the public functions ([docs/lisp.md](docs/lisp.md)). Treat their names and arguments as
an API: don't rename them or change their arguments in passing.

### The pane is an Agent UI canvas

A run's pane, with what the run asks you, is drawn with Agent UI's components through its public functions
(`agent-ui-show`, `agent-ui-section`, `agent-ui-face`...). The runs' list and the runs under treemacs are buffers of
their own, using Agent UI's faces and helpers too. Never call Agent UI's internals (`agent-ui--`): they change without
notice. If Agent UI can't draw something you need, that's a feature request for Agent UI.

### Trust: code from a repository runs only once trusted

A workflow's scripts, its `elisp:` steps and its `if:` conditions run as the user. Keep these true
(`agent-workflow-trust.el`):

- A project's own workflows (`.agent-workflow/`, committed) run only once the user trusts the project. The trust is
  Agent UI's. The starters and the user's own workflows are trusted.
- Agents can't change what runs them. Every agent of the pool is denied editing `.agent-workflow/`
  (`agent-workflow-pool.el`); a `run:` step naming a file of `.agent-workflow/` runs the checkout's copy, never the
  branch's; and a branch that changes `.agent-workflow/` is merged only once the user says so.
- What acts for the user from `bin/agent-workflow` (starting runs, sending a run back, confirming, approving) is
  refused from an agent's session, and `done`, which ends an agent's step, is refused from anywhere else. A new
  operation decides which side it's on.

Look out for new ways in: a new key whose value runs, a file name an agent can write, a command's arguments.

### Move substantial functionality to separate files

The code is split by concern: workflows, runs, the queue, steps, the pool, the pane... `agent-workflow-pane.el`,
`agent-workflow-workflows.el` and `agent-workflow-queue.el` are already large: when adding substantial new
functionality, put it in a file of its own, required from `agent-workflow-parts.el`.

### Avoid premature customization

Don't add a `defcustom` for a new feature right away. Start with opinionated defaults and let the feature settle before
opening it up for customization. Every `defcustom` becomes public API to maintain. When one is warranted, put it in
`agent-workflow.el` with the others, and add it to [docs/customization.md](docs/customization.md), which lists every
option.

### Docstrings: checkdoc-clean, with examples

`make checkdoc` must pass on Emacs 29 and 30, whose checkdoc wants docstring lines within 80 columns and a first line
that's a complete sentence. They measure a line as it is in the file, an escaped quote (`\"`) counting 2. Emacs 31's
checkdoc doesn't measure lines, so `make checkdoc` measures them there as 29 and 30 do.

Include concrete examples in docstrings, so readers can understand a function without reading its implementation.
This is especially useful for inputs that are converted into some output: `agent-workflow--duration`'s docstring says
it reads `45s`, `10m`, `3h` and `1h30m` as seconds.

### Comments say why; no LLM-generated comments or emojis

A comment says why the code is the way it is, not what the next line does. Remove comments obviously written by an
LLM (such as ones referencing "previous code" or restating the obvious). Avoid emojis in code and output strings; the
pane's own glyphs (● running, ◆ needs you, ✓ done, ✗ failed) are deliberate.

### File headers

A new file starts with the same header as the others: its name and summary with `lexical-binding: t`, the copyright,
`Author:`, `Assisted-by: TOOL:MODEL` when an AI tool helped write it, `URL:`, the GPL notice, a `Commentary:` saying
what the file is for, and the closing `provide` and `;;; FILE.el ends here`.

### Code/feature consistency

Please look for a similar feature in the code base and follow its pattern where possible. A new kind of step, for
example, is best started from the newest one, `ask:`.

### Keep PRs small and focused

Prefer smaller PRs whenever possible. They're easier to review and less likely to introduce issues. If a change can be
split into independent steps, submit them as separate PRs.

Don't include unrelated changes (whitespace, indentation, formatting) in your PR. If you'd like to do a cleanup, please
submit it as a separate PR.

Commit subjects name the area, then say what's true after the change, in one line, such as
`Pane: opened in the window you're in`. Add the issue's number when there is one: `(#42)`.

## Code checks

Before submitting a PR, please run:

```sh
make compile   # byte-compile warnings are errors, for the package and its tests
make lint      # package-lint and checkdoc
make test
```

CI runs the same on Emacs 29.1, 30.2, 31.1 and a snapshot, plus melpazoid, with Agent UI and agent-shell at their
latest commits. Code must work on Emacs 29.1, the oldest version supported: use nothing newer without a fallback.

## Personally review your own code

If you're using LLM-assisted tools to write code, personally review the code yourself before submitting a PR. Make sure
you understand the code and are in a position to explain what it does and how it does it, and that you will personally
vouch for its quality.

## Tests

Every change comes with tests: a new feature, tests for it; a fix, a test that fails without it.

Tests live under the `tests` directory, a file for each area (`tests/agent-workflow-AREA-tests.el`: files, flows, jobs,
merge, pane, pick, pool, runs, sidebar, skill, steps, tracker), named `agent-workflow-AREA/what-it-checks`:

```sh
ls tests/*-tests.el
```

`tests/agent-workflow-test-helper.el` is loaded first. It gives each run a temp folder of its own and the tools the
tests share: throwaway git projects, their issues a test tracker's (`agent-workflow-test-tracker`, in memory), and
stand-in agents (`tests/stand-in.el`, run by agent-shell's mock agent). `agent-workflow-test-awr` runs a test's body in
a new project of its own, trusted, its issues the test tracker's, its agents the stand-in.

## Running tests

```sh
make test   # every test, in emacs -Q --batch
make test TEST_FILES="tests/agent-workflow-test-helper.el tests/agent-workflow-skill-tests.el"   # one file's
make AGENT_UI=~/dev/agent-ui test   # against your checkout of Agent UI
```

`make test` runs `scripts/test.sh`, which keeps the tests out of reach of your Emacs server. Their Emacs gets an
`XDG_RUNTIME_DIR` and a `TMPDIR` of its own (where Emacs puts its server's socket and `emacsclient` looks for it), and
no `EMACS_SOCKET_NAME`. A test that starts a server binds `server-socket-dir` to a temp folder of its own too. If your
socket (`server`, in `$TMPDIR/emacsUID/` or `$XDG_RUNTIME_DIR/emacs/`) was deleted or made anew during the run, the run
fails and says so: `M-x server-start` makes it again.

Run the tests in batch, not in your own Emacs: the test helper points `user-emacs-directory`,
`temporary-file-directory` and Agent UI's trust file at a temp folder, sets `GIT_CONFIG_GLOBAL` and
`GIT_CONFIG_NOSYSTEM` in Emacs's environment, advises `server-start`, and adds a mock agent kind, none of which you
want in your session.

### On a Mac, in Docker

On a Mac with Docker running, `make test` runs the tests in a Linux container (`scripts/test-docker.sh`), where programs
start faster. The output, the exit status and the variables are the same: `TEST_FILES`, `AGENT_UI` and `DEPS`.

- **Without Docker** (not installed, or not running), they run on the Mac, and a line says so. The same with an
  `EMACS` of your own.
- **On the Mac on purpose:** `TESTS_ON=local make test`. A change that touches what differs there (processes, files,
  sockets, the display) needs it: CI runs the tests on Ubuntu only, so nothing else runs them on macOS.
- **In Docker or not at all:** `TESTS_ON=docker make test`, on Linux too. Without Docker it fails and says why, and runs
  no test. It's refused with an `EMACS` of your own, as the container has its own.
- **A test that fails in Docker is a failure.** It isn't run again on the Mac.
- **Its image** has Emacs 31.1 (`scripts/test.Dockerfile`). It's built the first time, in two minutes or so, and again
  when that file changes. `TESTS_IMAGE` names another; one named `doom-config-tests`, the maintainer's, is used when
  it's there.
- **The tests get a copy of your checkout.** What they write there is gone with the container. A failed run's logs are
  on the Mac, at the path it prints, when it prints one.

On Linux, `make test` runs them directly. With `TESTS_ON=docker` it runs them in the same container, as your user, so
it needs only `make` and Docker there.

## Documentation

The user's documentation is in [docs/](docs/) and the [README](README.md). What agents read is the two skills, which
ship with the package, and what they're told in their session:

- [skills/agent-workflow/](skills/agent-workflow/) (`SKILL.md` and its references): writing, checking and running
  workflows. Every agent-shell session is told where it is (`agent-workflow-skill-context`).
- [skills/agent-workflow-step/](skills/agent-workflow-step/): the agent doing a job of a run, told where it is with its
  job (`agent-workflow-agent-context`).

A change to what users write or agents do (a workflow's keys, a kind of step, an operation, a reply) updates both. The
tests check them:

- each `SKILL.md` has its front matter, stays under 12,000 bytes (every agent reads all of it, so what's needed only at
  times goes into a reference), and its references exist;
- every workflow in `skills/agent-workflow/` checks with no error or warning, and every agent file in it with no error;
- the step's skill shows how an agent ends its step (`agent-workflow done changes`);
- every `M-x agent-workflow-...` that the README, the docs, the skill or the code names is a command;
- the starters check with no problem, and `feature` and `bugfix` run through to the merge.

The README's screenshots are made by `make media` (macOS; see `scripts/media.sh`). Don't edit them by hand.

## Adding a workflow key or a kind of step

A new key or kind of step is checked, run, journaled, kept and walked by the dry run:

1. `agent-workflow-workflows.el`: read and checked, with a problem for each way to get it wrong, so
   `agent-workflow check` lists them.
2. The engine: a job in `agent-workflow-runs.el`, a script or Lisp in `agent-workflow-steps.el`, the merge in
   `agent-workflow-merge.el`, a question in `agent-workflow-answers.el`. What happens is written to the run's
   journal, and what the run needs to come back is saved with it and read back (`agent-workflow-resume.el`).
3. `agent-workflow-dry.el`: the dry run walks it, without running anything.
4. The pane (`agent-workflow-pane*.el`) if the user sees or answers it there, and `bin/agent-workflow` with
   `agent-workflow-request.el` if it has an operation or appears in a reply.
5. Tests: read and checked (`agent-workflow-files-tests.el`), run (`agent-workflow-runs-tests.el`,
   `agent-workflow-steps-tests.el`), shown (`agent-workflow-pane-tests.el`).
6. `docs/workflows.md` (every key), `docs/running.md` and `docs/command-line.md` as they apply, and the skill:
   `skills/agent-workflow/references/format.md` (a workflow's keys), and `SKILL.md` if agents should reach for it.

A new command also goes into the autoload list in `agent-workflow.el`. A new starter (`starters/workflows/`,
`starters/agents/`) ships to every user: the starters' test lists them by name.
