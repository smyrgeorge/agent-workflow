# Agent workflow - Project Guidelines

Agent workflow is an Emacs Lisp package: it runs the work on an issue as jobs and steps, some of them an LLM in
[agent-shell](https://github.com/xenodium/agent-shell), each run shown in an
[Agent UI](https://github.com/smyrgeorge/agent-ui) pane. This file is for agents working **on** this repository. The
guides for agents **using** it ship with the package: [skills/agent-workflow/SKILL.md](skills/agent-workflow/SKILL.md)
(writing, checking and running workflows) and [skills/agent-workflow-step/SKILL.md](skills/agent-workflow-step/SKILL.md)
(the agent doing a job of a run). Change them only when what agents are told changes.

## Communication norms

PR and issue conversations are human relationships. The maintainer prefers talking directly to humans.

When contributing:

- Write your own PR descriptions and issue comments. Don't have AI generate them.
- If you used AI to research something, summarize the findings in your own words and give your level of endorsement
  rather than pasting AI output verbatim. Concise, human-written summaries save the maintainer from having to parse
  lengthy generated text.
- Review all code in your PR yourself and vouch for its quality.

## Contributing

This is an Emacs Lisp project. See [CONTRIBUTING.md](CONTRIBUTING.md) for style guidelines, code checks, documentation
and testing. Please adhere to these guidelines.

In short, before a change is done:

- `make deps` once, then `make compile` (warnings are errors, the tests' too), `make lint` (package-lint and checkdoc)
  and `make test` all pass. CI runs them on Emacs 29.1, 30.2, 31.1 and a snapshot, so use nothing newer than Emacs 29.1
  without a fallback. `make AGENT_UI=~/dev/agent-ui test` runs them against a working copy of Agent UI.
- The change comes with tests (`tests/agent-workflow-AREA-tests.el`). A fix comes with a test that fails without it.
- Tests run with `make test`, in `emacs -Q --batch`, with git on PATH. Don't load the test files into a running Emacs:
  the test helper points `user-emacs-directory` and Agent UI's trust file at a temp folder and sets `GIT_CONFIG_GLOBAL`
  in Emacs's environment.
- On a Mac with Docker running, `make test` runs them in a Linux container. `TESTS_ON=local make test` runs them on the
  Mac, for a change to what differs there: CI doesn't ([CONTRIBUTING.md](CONTRIBUTING.md#on-a-mac-in-docker)).
- A change to a workflow's keys, a kind of step, a `bin/agent-workflow` operation or its reply updates
  [docs/](docs/) and the skills with it. The tests check the skills' workflows and agents as `agent-workflow check`
  does, and that every `M-x agent-workflow-...` the docs and the skill name is a command.
- A run and an agent of the pool are structs (`agent-workflow-run`, `agent-workflow-agent`); what they hold (a
  workflow, a job, a step, an issue) is plists (`plist-get`). Only `agent-workflow.el` loads with Emacs; everything else
  loads when first used, so don't make Emacs's startup load more.
- A project's own workflows run code (scripts, `elisp:` steps, `if:`) only once the project is trusted, and agents
  can't change what runs them. Keep both true.
- A new file starts with the header the others have, with `;; Assisted-by: TOOL:MODEL` under its Author line when an
  AI tool helped write it.
