# Patterns

Part of the agent-workflow skill: read [SKILL.md](../SKILL.md) first. Each checks with no error (the starters'
agents).

## Something small

```yaml
name: quick
description: Something small, built, reviewed, merged.
ticket: true
for: [chore]
jobs:
  build:
    agent: build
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

## A bug, a failing test first

```yaml
name: bugfix
description: A bug, reproduced as a failing test first, fixed, reviewed, merged.
ticket: true
for: [bug]
jobs:
  reproduce:
    agent: test
    prompt: |
      Reproduce {issue}: {issue.title}, as a test that fails because of it.
  fix:
    needs: reproduce
    agent: build
    prompt: "Fix {issue}. The test that shows it: {jobs.reproduce.notes}"
  review:
    needs: fix
    agent: review
    outcomes:
      approved: continue
      changes: rerun fix
  merge:
    needs: review
    concurrency: 1
    uses: merge
    on-fail: build
```

## Reviews in parallel, an approval gate, a suite on the merge

```yaml
name: careful
description: Built and checked, reviewed and audited at once, approved by the user, merged after its suite.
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

## A release, given its version

No ticket: the run is given its inputs as it starts (`agent-workflow run --workflow release --input version=1.4.0`,
or asked in `M-x agent-workflow-run`), checked before anything starts ([format.md](format.md#inputs)).

```yaml
name: release
description: A release, its version given as it starts, its changelog written, tagged unless it's a dry run.
inputs:
  version:
    description: The version to release
    required: true
    pattern: '^[0-9]+\.[0-9]+\.[0-9]+$'
  kind:
    options: [patch, minor, major]
    default: patch
  dry:
    type: boolean
jobs:
  changelog:
    agent: docs
    prompt: |
      Write the changelog of {inputs.version}, a {inputs.kind} release, from the commits since the last tag.
  tag:
    needs: changelog
    if: (not (input 'dry))
    run: .agent-workflow/scripts/tag.sh
```

`tag.sh` reads `INPUT_VERSION` from its environment.

## Workflows put together

A job runs a whole workflow (`workflow: NAME`): each stays one you can run alone, and this one puts them in order,
in one run. Its jobs are named after the job (`audit.JOB`, `push.JOB`), and its inputs come from `with`
([format.md](format.md#a-job-running-a-workflow)).

```yaml
name: publish
description: Your commits audited for leaks, then pushed and their CI watched.
runs-in: checkout
budget: {cost: 30, time: 5h}
inputs:
  pushed:
    type: number
    default: 5
jobs:
  audit:
    workflow: leaks
    with: {pushed: '{inputs.pushed}'}
  push:
    needs: audit
    workflow: github
```

`leaks` and `github` must work where it does (`runs-in: checkout`). A credential `leaks` finds fails the run before
anything is pushed.
