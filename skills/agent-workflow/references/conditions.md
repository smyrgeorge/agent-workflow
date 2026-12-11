# if: and the variables

Part of the agent-workflow skill: read [SKILL.md](../SKILL.md) first.

## if:

One Lisp form, evaluated in the user's Emacs as the job is about to start (its needs done). It holds: the job runs;
else it's skipped (and counts as done for those that need it). An error in it: the run waits for the user. The check
only reads it.

| Helper | Is |
|---|---|
| `(issue-id)` | its id: `"demo-a1b"` |
| `(issue-type)` | its type, a symbol: `'bug`, `'feature` |
| `(issue-labels)` | its labels, a list of strings |
| `(issue-priority)` | 0 to 4 |
| `(issue-title)` | its title |
| `(job-outcome 'review)` | what a job said: `"approved"`, `"changes"`, `"done"`; nil before it |
| `(job-status 'build)` | `done`, `skipped`, `running`, `pending`... |
| `(job-answer 'scope)` | what the user picked of a job's `ask` step's options, a list: `("The lexer")`; nil before it |
| `(input 'version)` | its run's input ([format.md](format.md#inputs)): a string; a boolean `t` or `nil`; a number a number; empty `nil` |

In a workflow a job runs (`workflow: leaks`), they name its own jobs and inputs: `(job-outcome 'audit)` is
`leaks.audit`'s. Outside it, a job of it is `'leaks.audit`.

```yaml
if: (member "security" (issue-labels))
if: (and (eq (issue-type) 'bug) (<= (issue-priority) 1))
if: (not (equal (job-outcome 'review) "approved"))
```

In YAML, a form with `: ` in it goes in quotes, or under `if: |`.

## Variables

In a step's `prompt` and an agent's instructions, as `{NAME}`; in an agent's `tools` and `deny` too (filled in
shell-quoted). Anything else in braces that looks like one (`{word}`, `{a.b}`) is refused; `{ "a": 1 }` isn't one.

| Variable | Is |
|---|---|
| `{issue}`, `{issue.title}`, `{issue.description}`, `{issue.acceptance}`, `{issue.notes}` | the issue |
| `{branch}`, `{worktree}` | the issue's branch, where the step's agent works |
| `{main}`, `{main-branch}`, `{project}` | the user's checkout, its main branch, its folder's name |
| `{diff.stat}` | the branch's changes against the main branch |
| `{jobs.JOB.outcome}`, `{jobs.JOB.notes}` | what an earlier job said (JOB one of the workflow's, or `IMPORT.JOB`: one of the workflow a job of its runs) |
| `{jobs.JOB.answer}` | what the user picked of its `ask` step's options, commas between |
| `{inputs.NAME}` | what its run was given for its input NAME (a workflow with no ticket); empty if none |
| `{output}` | a failing script's output |
| `{note}` | the user's, when it sent the work back |
| `{round}`, `{try}` | how many times round, how many tries |
