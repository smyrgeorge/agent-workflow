# Issue trackers

A run on an issue reads it from the project's **issue tracker**, and writes there as it goes: in progress, what each
job said, closed once merged. A tracker is a plist of functions, yours: none comes with the package. Add yours to
`agent-workflow-trackers`. A project's tracker is the first whose `:detect` says it tracks the project's issues.

## When you need one

- **Runs on your issues** need one: `M-x agent-workflow-run-ticket`, `agent-workflow run ISSUE...`. The tracker reads
  the issue, lists the open ones for the picker, and takes what the run writes.
- **A task** needs none: `M-x agent-workflow-run-task`, `agent-workflow run --task TEXT`. Its text is its issue, kept in
  its run ([On a task](running.md#on-a-task)).
- **A workflow with no ticket** (one that doesn't say `ticket: true`) needs none ([Without a ticket](running.md#without-a-ticket)).

In a project no tracker serves, `M-x agent-workflow-run-ticket` asks for a task instead, and `agent-workflow run ISSUE`
is refused, saying so.

## Its keys

Its functions take the project's folder (its main checkout) first, PROJECT. ID is an issue's id, a string, and JOB a
job's name.

| Key | What |
|---|---|
| `:name` | Its name, said in messages: `"GitHub"` |
| `:detect` | `(PROJECT)`: non-nil if it tracks PROJECT's issues. It's asked each time the tracker is needed: keep it quick |
| `:issue` | `(PROJECT ID)`: the issue, a plist ([An issue](#an-issue)); nil if there's none |
| `:issues` | `(PROJECT)`: the open issues, those in progress too, as `:issue` gives them (their `:blockers` may be left out). Each has `:data` too: all the tracker has of it, in its own form, for the picker's look (`agent-workflow-issue-affixes-function`). The picker lists them in this order |

These are optional:

| Key | What |
|---|---|
| `:children` | `(PROJECT ID)`: the ids of the open issues of the epic ID ([Epics](#epics)). Without it, an epic isn't run |
| `:issue-later` | `(PROJECT ID CALLBACK)`: the issue read without making Emacs wait, then CALLBACK called with it, once ([Reading later](#reading-later)) |
| `:update` | `(PROJECT ID CHANGES)`: CHANGES written on the issue ([What a run writes](#what-a-run-writes)). It must return at once |
| `:close` | `(PROJECT ID REASON)`: the issue closed, REASON saying why: its branch merged, or its run done in your checkout |
| `:wait` | `(TIMEOUT)`: wait until what it writes later is written, TIMEOUT seconds at most; non-nil if it is. Called as Emacs quits |
| `:types` | Its issue types, strings. A workflow's `for` naming another is warned about. Without it, none is |
| `:environment` | `(PROJECT ID JOB)`: environment variables (`"NAME=VALUE"`) for the agent and the scripts doing JOB on issue ID |
| `:tools` | Rules in Claude Code's syntax, added to the `tools` of an agent doing a job on one of its issues: reading the issue without asking, `"Bash(bd show:*)"` |
| `:context` | `(PROJECT ID JOB)`: what the agent doing JOB on issue ID is told of the tracker, a sentence or two: how it reads the issue |

`:issue` and `:issues` may signal a `user-error` saying why they can't read: a run is refused with it. What `:update`,
`:close` or `:wait` signals is said in a message, never raised: the run goes on, and its journal keeps the record.

## An issue

`:issue` gives a plist with these keys. One it leaves out takes its default.

| Key | What | Default |
|---|---|---|
| `:id` | Its id, a string: `"42"`, `"demo-a1b"`. It names its run's folder, its worktree and its branch | Required |
| `:title` | Its title | `""` |
| `:description` | Its text | `""` |
| `:acceptance` | Its acceptance criteria | `""` |
| `:notes` | Its notes: what earlier jobs said, for one | `""` |
| `:type` | Its type: `"bug"`, `"feature"`, `"epic"`... A workflow fits it when its `for` has it. Its branch is named by it (`fix/` for a bug, `feat/` for a feature) | `"task"` |
| `:priority` | A number, 0 the highest: a free agent goes to the highest-priority run first | `2` |
| `:status` | `"open"`, `"in_progress"`, `"closed"` or `"deferred"` ([below](#statuses)) | `"open"` |
| `:labels` | Strings. A `workflow:NAME` label picks its workflow | None |
| `:blockers` | The ids of the issues it waits for, still open. A run on it is queued until there are none | None |

Prompts and `if:` read them: `{issue.title}`, `{issue.acceptance}`, `(issue-type)`, `(issue-labels)`...
([Variables](workflows.md#variables)).

### Statuses

An issue's `:status` is one of four: `"open"`, `"in_progress"`, `"closed"` and `"deferred"`. Map your tracker's own onto
them.

- A run doesn't start on a closed issue.
- A run writes `"in_progress"` as it starts, `"open"` once it's cancelled or fails, and closes the issue once merged
  (or done in your checkout).
- An issue closed or deferred by hand while its run goes stops the run's running steps, their work kept. The run asks:
  go on (the issue in progress again), or cancel it ([Changed by hand](running.md#changed-by-hand)).

### Epics

An issue of type `"epic"` stands for its open issues, which `:children` gives. Picked in
`M-x agent-workflow-run-ticket`, or named to `agent-workflow run`, it's its issues that are run, never the epic. Without
`:children`, an epic is refused.

## What a run writes

A run on one of its issues writes there through `:update` and `:close`. A tracker without them is written nothing, and
its runs go on the same. A task's run, and a workflow's own, write nothing outside their run.

`:update` gets CHANGES, a plist:

| Key | When | What |
|---|---|---|
| `:status` | As the run starts, or goes on after its issue was closed or deferred by hand; once it's cancelled or fails | `"in_progress"`; `"open"` |
| `:notes` | As a job ends its step, a result is rejected, or the run is sent back | A text to add to its notes: `review (changes): src/lexer.el:42: \u isn't read` |
| `:summary` | As the run starts, as a job starts or ends, as the run ends | The run as it is: `(:workflow NAME :run N :state STATE :jobs ((JOB . STATUS)...) :running JOB)` |

In a summary, STATE is the run's (`"queued"`, `"running"`, `"waiting"`, `"done"`, `"cancelled"`, `"failed"`), each
STATUS its job's (`"pending"`, `"running"`, `"done"`...), and `:running` the job running, or nil. Write it where it
shows: fields of the issue, a label for the job running, a comment edited in place.

`:close` gets why, as REASON: `Merged feat/42-lexer-escapes into main`, `Done in your checkout, on main`.

### Writing later

`:update` is called often, from Emacs's own loop: it must return at once, or Emacs waits. Queue what it's given, and
write it later in a process of its own (`make-process`), one write after another, in order. A summary not written yet
may be replaced by a newer one: only the run as it is now matters. Queue `:close` the same way, after what's before it.

`:issue` may wait for the writes queued for its issue first, so that it reads what they write.

`:wait` is called as Emacs quits, with 10: it waits for what's left, 10 seconds at most.

### Reading later

Each run not over has its issue read again every `agent-workflow-queue-check` seconds (30), to see what you changed by
hand ([Changed by hand](running.md#changed-by-hand)). With `:issue` alone, Emacs waits for each read. Give the tracker
`:issue-later` too, and it doesn't:

- It's called with the project, the issue's id and CALLBACK, and returns at once. It reads the issue in a process of
  its own (`make-process`), then calls CALLBACK once with the issue as `:issue` gives it, or with nil if there's none
  or it couldn't be read.
- Queue it after the writes queued before it, as `:issue` waits for them: it reads what they write.
- CALLBACK may be called from anywhere, a process's sentinel or your `:wait`: the run is looked at later, from a timer.

## What an agent is told and given

On one of its issues (not a task), the agent doing a job, and its scripts, get what the tracker says:

- **`:environment`'s variables**: in the agent's environment, beside `AGENT_WORKFLOW_ISSUE` and `AGENT_WORKFLOW_JOB`;
  in a script's, beside `ISSUE`, `JOB`... Who it writes as, for one, or where the issues are (it works in a worktree).
- **`:tools`' rules**, added to its agent's `tools` (an agent file with none too): the command reading the issue,
  allowed without asking.
- **`:context`'s text**, in its system prompt, after what it never does: `gh issue view 42 --comments reads the issue.`

An agent never changes the issue: it's told so, and only its run writes there.

## Adding yours

```elisp
(add-to-list 'agent-workflow-trackers my-tracker)
```

Put it in your init file. The list is defined in `agent-workflow.el`, the only file loaded with Emacs, so the rest of
the package needn't be loaded; installed as a package, its autoloads define it before then, so it works anywhere. From
a checkout of your own, put it after `(require 'agent-workflow)`, in `use-package`'s `:config`, or in
`(with-eval-after-load 'agent-workflow ...)`.

`add-to-list` puts it first: of two trackers that both detect a project, the one added last serves it.

## An example: GitHub's issues

A sketch, not a finished tracker: GitHub's issues through the `gh` command, in a project with a `.github` folder.

- An issue's type is its label `bug`, `feature` or `chore`, else `task`.
- A job's notes go on the issue as a comment. Once merged, it's closed, its reason a comment too.
- Each write runs at once, in a process of its own. A real one would queue them, one after another.
- It has no `:children`, so an epic isn't run, and it writes no summary.

```elisp
(defun my-gh-json (project &rest args)
  "The JSON gh prints for ARGS in PROJECT, read."
  (let ((default-directory project))
    (with-temp-buffer
      (unless (eql 0 (apply #'process-file "gh" nil '(t nil) nil args))
        (user-error "gh %s %s failed" (car args) (cadr args)))
      (goto-char (point-min))
      (json-parse-buffer :object-type 'plist :array-type 'list))))

(defun my-gh-issue (gh)
  "The issue GH (gh's JSON) as a tracker gives one."
  (let ((labels (mapcar (lambda (label) (plist-get label :name)) (plist-get gh :labels))))
    (list :id (number-to-string (plist-get gh :number))
          :title (plist-get gh :title)
          :description (plist-get gh :body)
          :type (or (seq-find (lambda (type) (member type labels)) '("bug" "feature" "chore")) "task")
          :status (if (equal (plist-get gh :state) "CLOSED") "closed" "open")
          :labels labels)))

(defvar my-gh-writing nil "The gh commands writing, not done yet.")

(defun my-gh-later (project &rest args)
  "Run gh with ARGS in PROJECT, not waiting for it."
  (let ((default-directory project))
    (push (make-process :name "gh" :command (cons "gh" args) :connection-type 'pipe :noquery t
                        :sentinel (lambda (process _event)
                                    (setq my-gh-writing (delq process my-gh-writing))))
          my-gh-writing)))

(defconst my-gh-fields "number,title,body,labels,state")

(defconst my-github-tracker
  (list :name "GitHub"
        :detect (lambda (project) (file-directory-p (expand-file-name ".github" project)))
        :issue (lambda (project id)
                 (my-gh-issue (my-gh-json project "issue" "view" id "--json" my-gh-fields)))
        :issues (lambda (project)
                  (mapcar (lambda (gh) (append (my-gh-issue gh) (list :data gh)))
                          (my-gh-json project "issue" "list" "--state" "open" "--limit" "100"
                                      "--json" my-gh-fields)))
        :update (lambda (project id changes)
                  (let ((notes (plist-get changes :notes)))
                    (when notes
                      (my-gh-later project "issue" "comment" id "--body" notes))))
        :close (lambda (project id reason)
                 (my-gh-later project "issue" "close" id "--comment" reason))
        :wait (lambda (timeout)
                (let ((end (+ (float-time) (or timeout 10))))
                  (while (and my-gh-writing (< (float-time) end))
                    (accept-process-output nil 0.1))
                  (null my-gh-writing)))
        :types '("bug" "feature" "chore" "task")
        :tools '("Bash(gh issue view:*)")
        :context (lambda (_project id _job)
                   (format "gh issue view %s --comments reads the issue, its comments too." id))))

(add-to-list 'agent-workflow-trackers my-github-tracker)
```

A Beads tracker is a natural one to write the same way: `bd show ID --json` reads an issue, `bd list --json` the open
ones and an epic's (`--parent ID`), `bd update` writes on it (`--status`, `--append-notes`), and `bd close ID --reason`
closes it. Its `:environment` can give `BEADS_ACTOR` (`ISSUE/JOB`, so its history says which job did what) and
`BEADS_DIR` (the project's `.beads`, since an agent works in a worktree), and its `:tools` `Bash(bd show:*)`.

From Lisp, the project's tracker and what it gives: [Trackers](lisp.md#trackers).
