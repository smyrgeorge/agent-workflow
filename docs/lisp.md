# Emacs Lisp interface

The commands and `bin/agent-workflow` are built on functions your own code can call too: a command of yours, a hook, a
script run by `emacsclient`. A run is an `agent-workflow-run` structure, and an agent of the pool an
`agent-workflow-agent` structure.

## Loading

Only `agent-workflow.el` is loaded with Emacs. These functions are autoloaded from it, so calling one loads the rest:
`agent-workflow-project`, `agent-workflow-workflows`, `agent-workflow-flows`, `agent-workflow-jobs-components`,
`agent-workflow-runs-of`, `agent-workflow-run-of`, `agent-workflow-start-run`, `agent-workflow-start-workflow-run`,
`agent-workflow-start-task-run`, `agent-workflow-merge-branch`, `agent-workflow-merge-batch`,
`agent-workflow-merge-branches`, `agent-workflow-merge-stop`, `agent-workflow-tracker-wait`, `agent-workflow-pane` and
`agent-workflow-agent-context`, and every command.
`agent-workflow-skill-context` and `agent-workflow-trackers` are in
`agent-workflow.el` itself. For the others, `(require 'agent-workflow-parts)` first.

## Projects, workflows, agents

| Function | What it does |
|---|---|
| `(agent-workflow-project &optional DIRECTORY)` | The project of DIRECTORY (default: `default-directory`): its git repository's main checkout, from one of its worktrees too, or nil. Every PROJECT below is one. |
| `(agent-workflow-workflows &optional PROJECT)` | The project's workflows (default: the current project's): an alist of a name and its workflow, the starters, the project's and yours, a later one replacing an earlier one's. A workflow is a plist: `:name`, `:file`, `:origin` (`starter`, `project` or `local`), `:description`, `:for`, `:ticketless`, `:checkout`, `:concurrency`, `:budget`, `:max-rounds`, `:branch`, `:jobs`. |
| `(agent-workflow-agent-definitions &optional PROJECT)` | The project's agents, the same way: an alist of a name and its definition, a plist (`:description`, `:kind`, `:tools`, `:deny`, `:model`, `:effort`, `:mode`, `:icon`, `:glyph`, `:verb`, `:colour`, `:instructions`, `:origin`). |
| `(agent-workflow-check-problems &optional PROJECT FILE)` | The problems of the project's workflows and agents, all read anew, or of FILE alone: each `(LEVEL "FILE:LINE: what" FILE LINE "what")`, LEVEL `error` or `warning`. |

## Flows

A [flow](workflows.md#flows) says how issues move between the roles of a crew. Nothing here runs one: your code reads
it.

| Function | What it does |
|---|---|
| `(agent-workflow-flows DIRECTORY &key roles repositories project code-steps merge-repositories runs-on holds-changed batch)` | The flows of DIRECTORY (its `NAME.yml` files), read and checked anew: `(FLOWS . PROBLEMS)`. ROLES: the names of the roles there are, a list; another is an error, but `user`, always known. Not given, roles aren't checked. REPOSITORIES: the names of the repositories a step may [hold](workflows.md#the-repositories-a-step-holds), or a merge [merge too](workflows.md#a-merge-in-several-repositories), a list; another is an error, but `project`, always known. Not given, they aren't checked. PROJECT: whose workflows a `workflow` names (default: DIRECTORY's project). CODE-STEPS: non-nil if your code knows [the steps that code does](workflows.md#a-step-that-code-does); else each is an error, and its flow is left out. MERGE-REPOSITORIES: non-nil if your code merges a merge's `:repositories` with the project's branch ([`agent-workflow-merge-branches`](#several-repositories-as-one)); else they're an error too. RUNS-ON: non-nil if your code runs a step's commands on a machine with [the label it names](workflows.md#on-another-machine); else `runs-on` is an error too. HOLDS-CHANGED: non-nil if your code finds the repositories that an issue's work changed, for a command that holds [`changed`](workflows.md#the-repositories-a-step-holds); else that's an error too. BATCH: non-nil if your code does a step once for [several issues that wait](workflows.md#once-for-several-issues), a merge ([`agent-workflow-merge-batch`](#several-branches-one-suite)) as well as a command; else `batch` is an error too. nil if there's no such folder. |

FLOWS is an alist of a name and its flow, those with errors left out. PROBLEMS are as `agent-workflow-check-problems`
gives them. A flow is a plist:

- `:name`, `:file`, `:description`.
- `:jobs`, `((NAME . JOB)...)` in the file's order, JOB a plist: `:name`, `:needs` (a list of jobs), `:role` (a string,
  `"user"` for yours) or `:workflow` (its name), `:parts`, `((PART . REGEXP)...)` in order, or nil, and
  `:outcomes`, `((OUTCOME . THEN)...)`, never empty.
- A job that code does has a `:kind` in place of the role and the workflow: `merge`, with its `:suite` (a command, or
  nil) and its `:repositories` (the others it merges, `((NAME . COMMAND)...)`, COMMAND nil for no tests), or `run`,
  with its `:command`. Its `:runs-on` is the label of the machine its commands need, if the file names one. Its
  `:holds` is the list of the repositories it works on, each once, `"project"` for the project's own, and `"changed"`, of
  a command, for those that the issue's work changed; there's none if the file doesn't say. Its `:batch` is
  how many issues one run of its command, or of its suite, is for, at most, if the file says. Its outcomes always have
  `"done"`. Without `"failed"`, a failure is the user's.
- `:workflows`, `((NAME . WORKFLOW)...)`: those its jobs name, as `agent-workflow-workflows` gives them.

THEN is `continue`, `end`, `(rerun JOB)`, `(goto JOB)`, or `(flow (FLOW JOB)...)`, a pair for each issue it leads to.
JOB is FLOW's first when the file names none, and nil only if FLOW's own file can't be read or has no jobs.

```elisp
;; The steps of each flow that wait for you.
(cl-loop for (name . flow) in (car (agent-workflow-flows "~/project/flows/"))
         collect (cons name (cl-loop for (job . spec) in (plist-get flow :jobs)
                                     when (equal (plist-get spec :role) "user") collect job)))
```

## Runs

| Function | What it does |
|---|---|
| `(agent-workflow-runs-of &optional PROJECT)` | This Emacs's runs (PROJECT: only its), in the order they were started. |
| `(agent-workflow-run-of PROJECT ISSUE)` | ISSUE's run in PROJECT not over yet, or nil. |
| `(agent-workflow-project-runs PROJECT)` | The project's runs as its list shows them: this Emacs's, and those over read from their folders, those not over first. |
| `(agent-workflow-run-name RUN)` | How RUN is known: `"demo-a1b · feature"`; a run with no ticket, `"release · run 3"`. |
| `(agent-workflow-run-ticket-p RUN)` | Whether RUN is on a ticket: an issue of its tracker's, or a task. |
| `(agent-workflow-run-tracked-p RUN)` | Whether RUN is on an issue of its project's tracker: not a task's run, nor a workflow's own. |
| `(agent-workflow-run-summary RUN)` | RUN as its tracker writes it on its issue: `(:workflow NAME :run N :state STATE :jobs ((JOB . STATUS)...) :running JOB)`, STATE and each STATUS strings, JOB the one running or nil. |
| `(agent-workflow-run-checkout-p RUN)` | Whether RUN works in your checkout (`runs-in: checkout`). |
| `(agent-workflow-asking RUN)` | What RUN asks you: `(JOB . ASK)`, ASK a plist whose `:kind` says which question (nil: the loop guard), or nil. |
| `(agent-workflow-agent-asking RUN)` | RUN's job whose agent asks you in its session: `(JOB . ASKS)`, ASKS `(:kind permission\|question :what WORDS :why WHY)`, or nil. |
| `(agent-workflow-run-where RUN &optional FRESH)` | Where RUN's work is: a plist with `:worktree`, `:branch`, `:base`, `:into`, its commits and files changed. FRESH: read from git again. |
| `(agent-workflow-run-spent-now RUN)` | What RUN spent so far: `(:cost DOLLARS :tokens N :time SECONDS :cost-unknown BOOL)`. |
| `(agent-workflow-run-budget RUN)` | Its budget, with what you added: `(:cost :tokens :time)`, each nil without a cap. |
| `(agent-workflow-log-file RUN)` | Its `log.txt`, made from its journal if it isn't there. |
| `(agent-workflow-log-lines RUN &optional COUNT)` | Its log's lines, its last COUNT of them (nil: all). |

A run's fields are read with `agent-workflow-run-` and the field's name: `project`, `issue` (its issue's id; a run with
no ticket, its workflow's name), `n` (which run of the issue), `dir` (its folder), `workflow` (as it started, a plist),
`info` (its issue as it started, a plist; a task's has `:task t`), `inputs` (what a run with no ticket was given,
`((NAME . VALUE)...)`, every input of its workflow in order, each VALUE a string), `state` (`queued`, `running`,
`waiting`, `done`, `cancelled`, `failed`), `why` (what it waits for, in words), `jobs` (each job's state,
`((NAME . PLIST)...)`, its `:status`, `:outcome`, `:round`...) and `pane`.

```elisp
;; Every run of this project waiting for you, and why.
(seq-keep (lambda (run)
            (and (eq (agent-workflow-run-state run) 'waiting)
                 (cons (agent-workflow-run-name run) (agent-workflow-run-why run))))
          (agent-workflow-runs-of (agent-workflow-project)))
```

### Starting them

| Function | What it does |
|---|---|
| `(agent-workflow-start-run PROJECT ISSUE &key workflow by ask)` | Starts a run on ISSUE with the workflow WORKFLOW (a name; default: its label's, else the one for its type), started BY (`"you"` by default): returns the run. A user error, nothing started, if it can't: closed, an epic, a run already, no workflow or several, a project's workflow you don't trust. ASK: ask you about the trust instead of refusing. A blocked issue's run is queued. |
| `(agent-workflow-start-task-run PROJECT TEXT &key workflow by ask)` | Starts a run on the task TEXT (its first line its title, the rest its description) with WORKFLOW (default: the one for a task): returns the run. A user error, nothing started, if it can't: no text, no workflow or several, a workflow that takes no ticket, a project's workflow you don't trust. |
| `(agent-workflow-start-workflow-run PROJECT WORKFLOW &key by ask inputs)` | Starts the run of WORKFLOW, a workflow that takes no ticket, given INPUTS (an alist of an input's name and its value, a string or as Lisp has it: `'(("version" . "1.4.0") ("dry" . t))`): returns the run, or a user error as above, or saying each input missing or wrong. |
| `(agent-workflow-run-ticket ISSUES &optional WORKFLOW PROJECT)` | The command: runs on ISSUES (ids), each with WORKFLOW, else its own. Returns `(STARTED . REFUSED)`: runs, and `(ISSUE . WHY)` each. Runs `agent-workflow-started-functions`, so their panes open. Interactively, in a project no tracker serves, it asks for a task instead. |
| `(agent-workflow-run-task TEXT &optional WORKFLOW PROJECT)` | The command: a run on the task TEXT, with WORKFLOW, else the one for a task. Returns `(STARTED . REFUSED)`, as `agent-workflow-run-ticket` does. |
| `(agent-workflow-run WORKFLOW &optional PROJECT INPUTS)` | The command: the run of WORKFLOW, no ticket, given INPUTS (interactively, each asked). Returns `(STARTED . REFUSED)`. |
| `(agent-workflow-inputs-given WORKFLOW GIVEN)` | WORKFLOW's inputs (a plist, as `agent-workflow-workflows` gives it) given GIVEN, as a run would have them: `((NAME . VALUE)...)`, checked, defaults filled in; a user error saying each one missing or wrong. |

`agent-workflow-start-run`, `agent-workflow-start-task-run` and `agent-workflow-start-workflow-run` start the run and
nothing more: no pane opens, and `agent-workflow-started-functions` isn't run. To open a run's pane,
`(agent-workflow-pane RUN t)`.

`agent-workflow-start-run` is a user error too in a project no tracker serves.

### Tasks

A task's issue is kept in its run: its id is `task-N`, the project's next, its type `task`, and nothing is written in a
tracker ([On a task](running.md#on-a-task)).

| Function | What it does |
|---|---|
| `(agent-workflow-task-info ID TEXT)` | The issue of the task ID whose text is TEXT, a plist as `agent-workflow-issue` gives one: its first line its title, the rest its description, its type `task`, and `:task t`. |

```elisp
;; A run on a task, with quick, from your own command.
(agent-workflow-start-task-run (agent-workflow-project) "Lexer: read string escapes" :workflow "quick")
```

### Answering them

The commands take a run, so they can be called from Lisp too: `(agent-workflow-approve RUN)`,
`(agent-workflow-reject RUN NOTE)`, `(agent-workflow-answer RUN JOB PICKS &optional NOTE)` (an ask step's: PICKS its
options' labels, a list), `(agent-workflow-confirm RUN CHOICE &optional NOTES MORE)` (NOTES
`((JOB . NOTE)...)`, MORE `(:cost N :tokens N :time SECONDS)`), `(agent-workflow-back RUN JOB STEP NOTE &optional
DISCARD)` (STEP from 0). `(agent-workflow-cancel RUN)` and `(agent-workflow-remove-worktree RUN)` ask you first, as
the commands do.

### Its pane

| Function | What it does |
|---|---|
| `(agent-workflow-pane RUN &optional SHOW)` | RUN's pane, made (drawn from its state, journal and log) if it has none: an Agent UI canvas buffer. SHOW: shown if it's in no window, in another window, and opening by itself from now on when its run needs you; `select`: its window selected too; `here`: in the selected window, as when you open it (a window of its frame already showing it is selected instead); `reveal`: where it is, else in the window with it as a tab, else in the window you were in last (not treemacs's, nor a side window's), selected (as from under treemacs). |

## Jobs drawn from data

A run's pane shows its jobs as a checklist beside a graph. Your code can draw the same two from data of its own, with no
run: an issue's steps in a [flow](#flows), say.

| Function | What it does |
|---|---|
| `(agent-workflow-jobs-components JOBS &optional GROUPS)` | JOBS, in [GROUPS](#groups-of-jobs) if given, as `(CHECKLIST GRAPH)`, two Agent UI components (a `steps`, its id `jobs`, and a `graph`, its id `graph`), to show with `agent-ui-show`, side by side in a `panel` or as you like. |

Each job is a plist. Only its `:name` is needed:

| Key | What it is |
|---|---|
| `:name` | The job's name. |
| `:status` | A symbol, as below (default: `pending`). |
| `:needs` | The names of the jobs it comes after: an arrow from each. One that isn't in JOBS has none. |
| `:round` | Its round, a number: said past 1. |
| `:who` | Who does it, in words, first after its name in the checklist. |
| `:started`, `:ended` | When, in seconds, as `float-time` gives them: its time counts while it runs or waits, and is how long it took once done. |
| `:detail` | What else to say of it in the checklist, in words: its cost, what it waits for. |
| `:body` | What its line unfolds to (`RET` on it), Markdown. |
| `:steps` | Its own steps, under it in the checklist: plists like it. |
| `:to`, `:reason` | Of a job that sent the work back (`back`): the job it went back to, and why. |
| `:group` | The name of the group it's in, one of GROUPS. |

| `:status` | In the graph | Is |
|---|---|---|
| `pending` | `○` | To come. |
| `queued` | `●` | Its turn, but nobody is on it yet: still to come in the checklist. |
| `running` | `●` | At work. |
| `waiting` | `◆` | Waiting for you. |
| `done` | `✓` | Done. |
| `back` | `↩` | Done, and it sent the work back: in the warning colour, `:reason` on its arrow to the round that does it again (cut to 40 columns; whole in the checklist). |
| `skipped`, `failed`, `cancelled` | `–`, `✗`, `⊘` | As they say. |

**Rounds.** Give a job once, and it's one node, whatever its `:round`, as in a run's pane. Give it several times, and
each is a round with a node and a line of its own: `build`, `build r2`. Give JOBS in the order they happened then, those
to come last: a job's arrow comes from the last round of what it needs before it.

```elisp
;; Reviewed once, sent back, and being built again.
(agent-ui-show
 (list :id "flow" :type "panel" :title "demo-a1b" :layout "row"
       :children (agent-workflow-jobs-components
                  `((:name "build" :status done :who "ken" :started 1000.0 :ended 1600.0)
                    (:name "review" :status back :who "ada" :needs ("build")
                           :to "build" :reason "misses the escapes")
                    (:name "build" :status running :who "ken" :started ,(float-time))
                    (:name "review" :needs ("build")))))
 :canvas (agent-ui-canvas "demo-a1b"))
```

### Groups of jobs

GROUPS puts jobs in groups, as a run's pane does with the workflows a run
[imports](workflows.md#a-job-running-a-workflow): a line of the checklist with its jobs under it, and a group of the
graph, which folds. Each is a plist:

| Key | What it is |
|---|---|
| `:name` | The group's name, no job's. A job or a group in it is drawn without it: `leaks.audit` in `leaks` is `audit`. |
| `:needs` | The names of the jobs and groups it comes after: an arrow from each. |
| `:group` | The group it's in, if any. |

A job's `:needs` may name a group too. A group's status, time and count are worked out from its jobs. One with no job
isn't drawn. The graph nests groups 4 deep, and the checklist 4 levels, jobs and their steps counted: the jobs of a
deeper one are in the group around it, without its arrows.

```elisp
(agent-workflow-jobs-components
 '((:name "leaks.audit" :group "leaks" :status done)
   (:name "leaks.fix" :group "leaks" :status running :needs ("leaks.audit"))
   (:name "github.check" :group "github"))
 '((:name "leaks") (:name "github" :needs ("leaks"))))
```

## Merging a branch

`uses: merge` merges a run's branch ([step by step](running.md#steps-that-arent-an-agents)). Your code can merge any
branch the same way, with no run, in a project without a `.agent-workflow/` too.

| Function | What it does |
|---|---|
| `(agent-workflow-merge-branch PROJECT BRANCH CALLBACK &key suite name message go environment log timeout grace)` | Merges BRANCH into PROJECT's main branch, never pushing: tried in a worktree of its own, its suite run there, then the main branch moved forward to it. Returns the merge at once, and calls CALLBACK later, once, with its result. |
| `(agent-workflow-merge-batch PROJECT BRANCHES CALLBACK &key suite name environment log timeout grace)` | Merges several branches into PROJECT's main branch, with one run of the suite, all or none ([below](#several-branches-one-suite)). |
| `(agent-workflow-merge-branches MERGES CALLBACK)` | Merges several repositories' branches as one, all or none ([below](#several-repositories-as-one)). |
| `(agent-workflow-merge-stop MERGE)` | Stops MERGE, one that `agent-workflow-merge-branch`, `agent-workflow-merge-batch` or `agent-workflow-merge-branches` returned: its result is `stopped`. Returns nil if it's too late: it's over, or the main branch (the first of several) is moving to it. |

| Key | What it is |
|---|---|
| `:suite` | A script's text, run on the merge with bash. A line that names a file of `.agent-workflow/` runs your checkout's copy. Default: none. |
| `:name` | Its worktree's name, and its log's (default: BRANCH). |
| `:message` | Its commit's message (default: `Merge BRANCH (NAME)`, or `Merge BRANCH` without a name). |
| `:go` | Non-nil: the user agreed to BRANCH changing `.agent-workflow/`. |
| `:environment` | Variables for the suite, `("NAME=VALUE"...)`, beside `BRANCH`, `BRANCHES` (the same branch: [several](#several-branches-one-suite) have one a line), `MAIN` (your checkout), `MAIN_BRANCH` and `WORKTREE` (where it runs). |
| `:log` | The file its suite's output goes to (default: `.agent-shell/agent-workflow/merges/NAME.log`). |
| `:timeout` | The seconds its suite may take (default: `agent-workflow-script-timeout`). |
| `:grace` | The seconds its suite gets to end by itself when the merge is stopped: it's sent `SIGTERM`, and killed after them. For a suite that has something to stop elsewhere, such as a job on another machine. Default: none, it's killed at once with what it started. |

The result is a plist: `:branch`, `:into` (the main branch, nil if it wasn't known yet) and `:result`, with what goes
with it:

| `:result` | With | Is |
|---|---|---|
| `merged` | `:commit` | Merged: the main branch is at `:commit`. |
| `nothing` | | The main branch has it already. |
| `conflict` | `:files` | It conflicts in these. |
| `suite-failed` | `:status`, `:log`, `:output` | Its suite's exit status, or `timeout`. |
| `waiting` | `:why`, `:files` | Your changes to these files are in the way. With no `:files`, the main branch is checked out in another worktree. |
| `needs-go` | `:files` | It changes these files of `.agent-workflow/`, which run the workflows. |
| `stopped` | `:why` | You stopped it. |
| `broken` | `:why` | Something else went wrong: no such branch, a hook of git's refused it. |

- **Each result ends the merge.** Its worktree is gone, and your checkout is as it was, unless it's `merged`. After
  `waiting` or `needs-go`, call it again once the files are out of the way, or with `:go t`.
- **It's safe to call again**, also after Emacs stopped in the middle: what was left is removed, and it starts over, or
  answers `nothing` if it had merged.
- **One at a time in a project.** The next begins once the one before is over, a run's merges too.
- **Its commit is in your name**: git's identity for the project, or `agent workflow <agent-workflow@localhost>` if it has
  none.
- **It closes no issue and deletes no branch**: that's yours to do.

```elisp
(agent-workflow-merge-branch
 (agent-workflow-project) "fix/lexer"
 (lambda (result)
   (pcase (plist-get result :result)
     ('merged (message "Merged as %s" (plist-get result :commit)))
     ('conflict (message "Conflicts in %s" (string-join (plist-get result :files) ", ")))
     (other (message "Not merged: %s %s" other (or (plist-get result :why) "")))))
 :suite "make test")
```

### Several branches, one suite

`agent-workflow-merge-batch` merges several branches into one repository with one run of the suite: all of them, or none.
BRANCHES is a list of plists: a `:branch`, and its own `:name`, `:message` and `:go`. The other keys are the whole's.

```elisp
(agent-workflow-merge-batch
 (agent-workflow-project)
 '((:branch "fix/lexer" :name "a1b") (:branch "feat/pane" :name "c2d"))
 (lambda (result)
   (dolist (merge (plist-get result :merges))
     (message "%s: %s" (plist-get merge :branch) (plist-get merge :result))))
 :suite "make test")
```

1. The branches are merged in the order given, in one worktree, each with a merge commit of its own.
2. A branch that can't be merged is left out, and the next ones are tried without it. So one call finds every branch that
   can't: it conflicts, it needs your go, a file of yours is in its way, or it isn't there. It then ends, with no suite
   run and none merged. Call it again with the others.
3. The suite runs once, on the last merge. For several branches its environment has no `BRANCH`: `BRANCHES` has those it
   tests, one a line.
4. The main branch moves to the last merge, once. If it moved while the suite ran, all of it is tried again.

It calls CALLBACK later, once. `:merges` has each branch's own result, in the order given, as `agent-workflow-merge-branch`
would give it. `:into` is the main branch, and `:result` the whole's:

| `:result` | With | Is |
|---|---|---|
| `merged` | `:commit` | Every branch is in the main branch now, which is at `:commit`. |
| `nothing` | | Every one was already. |
| `conflict`, `needs-go`, `waiting`, `broken` | `:branch`, and what goes with it above | The first branch that can't be merged. `:merges` has each of them. |
| `suite-failed` | `:status`, `:log`, `:output` | The suite failed on all of them together: which one is at fault isn't known. |
| `stopped`, `broken` | `:why` | The whole's, with no `:branch`. |

- **A branch's own result may be `held`**, with its `:why`: nothing is wrong with it, but it didn't land, as the whole
  didn't.
- **A `conflict` in `:merges` may have `:with`**, the branches merged before it. It may conflict with one of those, and
  still merge without them. With no `:with`, it conflicts with the main branch.
- **A branch that an earlier one has all of** gets no merge commit: its result is `nothing`.

### Several repositories as one

`agent-workflow-merge-branches` merges a branch in each of several repositories: all of them, or none. MERGES is a list
of plists: a repository's folder (`:project`), its `:branch`, and any key above, its own `:suite` for one.

```elisp
(agent-workflow-merge-branches
 '((:project "~/dev/lib/" :branch "fix/lexer" :suite "make test")
   (:project "~/dev/app/" :branch "fix/lexer"))
 (lambda (result)
   (dolist (merge (plist-get result :merges))
     (message "%s: %s" (plist-get merge :project) (plist-get merge :result)))))
```

1. It begins once it's the next merge in every one of its repositories.
2. Each is tried in a worktree of its own, its suite run there, side by side.
3. One that can't be merged stops the others, and none lands.
4. Once all pass, each is looked at before any lands. A file of yours in the way of one: none lands. A main branch that
   moved: that merge is tried and tested again first.
5. They land one after another, in the order given.

It calls CALLBACK later, once. `:merges` has each repository's own result, in the order given: its `:project`, and what
`agent-workflow-merge-branch` would give. `:result` is the whole's:

| `:result` | With | Is |
|---|---|---|
| `merged` | | Every branch is in its main branch now. |
| `nothing` | | Every one was already. |
| `partly` | `:project` | Some landed, then this repository's couldn't. |
| `stopped` | `:why` | You stopped it: none landed. |
| `conflict`, `suite-failed`, `waiting`, `needs-go`, `broken` | `:project`, and what goes with it above | This repository's merge kept them all from landing. |

A repository's own result may be two more, each with its `:why`:

| `:result` | Is |
|---|---|
| `held` | It didn't land, because another couldn't. |
| `moved` | Its main branch moved after another landed. |

- **`partly` is rare, but can happen.** Git can't move the branches of several repositories at once, so something may
  change between two of them. What landed stays, and those after the one that couldn't don't land. Call it again: those
  that landed answer `nothing`, and the rest merge.
- **A repository twice in MERGES is an error**, as is a key there isn't, signalled at once.

## Trackers

A project's issues come from its tracker, the first of `agent-workflow-trackers` whose `:detect` says it tracks them
([Issue trackers](trackers.md)). These ask it:

| Function | What it does |
|---|---|
| `(agent-workflow-tracker PROJECT)` | PROJECT's tracker (a plist), or nil if none serves it. |
| `(agent-workflow-issue PROJECT ID)` | Issue ID, read by its tracker: a plist (`:id`, `:title`, `:description`, `:acceptance`, `:notes`, `:type`, `:priority`, `:status`, `:labels`, `:blockers`), each key it lacks at its default. A user error if there's none, or no tracker. |
| `(agent-workflow-open-issues PROJECT)` | PROJECT's open issues, as its tracker lists them: plists as `agent-workflow-issue` gives them, each with `:data` (all the tracker has of it, in its own form). A user error without a tracker. |
| `(agent-workflow-epic-issues PROJECT ID)` | The ids of the open issues of the epic ID. nil if its tracker has no `:children`. |
| `(agent-workflow-issue-types PROJECT)` | Its tracker's issue types (`:types`), or nil. |
| `(agent-workflow-tracker-write PROJECT ID CHANGES)` | CHANGES (`:status`, `:notes`, `:summary`) written on issue ID by its tracker's `:update`. Nothing if it has none; an error is said, never raised. |
| `(agent-workflow-tracker-close PROJECT ID REASON)` | Issue ID closed for REASON by its tracker's `:close`. Nothing if it has none; an error is said, never raised. |
| `(agent-workflow-tracker-wait &optional TIMEOUT)` | Waits until what every tracker writes later is written (their `:wait`), TIMEOUT seconds at most each. Non-nil if it is. |
| `(agent-workflow-tracker-environment PROJECT ID JOB)` | The environment variables (`"NAME=VALUE"`) its tracker gives the agent and the scripts doing JOB on issue ID. |
| `(agent-workflow-tracker-tools PROJECT)` | The rules its tracker adds to an agent's tools (`:tools`), in Claude Code's syntax. |
| `(agent-workflow-tracker-context PROJECT ID JOB)` | What its tracker tells the agent doing JOB on issue ID (`:context`), trimmed, or nil. |

```elisp
;; The open bugs of this project, as its tracker has them.
(seq-filter (lambda (issue) (equal (plist-get issue :type) "bug"))
            (agent-workflow-open-issues (agent-workflow-project)))
```

## Agents of the pool

| Function | What it does |
|---|---|
| `(agent-workflow-agents &optional PROJECT)` | The pool's agents (PROJECT: only its), as they started. |
| `(agent-workflow-buffer-agent &optional BUFFER)` | The agent whose session BUFFER (default: the current buffer) is, or nil. |
| `(agent-workflow-agent-name AGENT)` | How it's known: `"demo-a1b · review"`. |
| `(agent-workflow-pool-used)` | How many of the pool's agents work. |

An agent's fields are read with `agent-workflow-agent-` and the field's name: `project`, `issue`, `job`, `definition`
(its agent's name), `kind`, `model`, `effort`, `worktree`, `branch`, `buffer` (its session) and `tokens`. Its session's
permission buttons are Agent UI's to read and press (`agent-ui-permission-buttons`, `agent-ui-press-permission`).

```elisp
;; Allow what the agent of demo-a1b's review asks, from anywhere.
(when-let* ((agent (seq-find (lambda (agent) (equal (agent-workflow-agent-name agent) "demo-a1b · review"))
                             (agent-workflow-agents))))
  (agent-ui-press-permission (agent-workflow-agent-buffer agent) "Allow"))
```

## What agents are told

With `agent-workflow-system-prompt` set to nil, sessions are told nothing of agent workflows. These give the text to
tell them yourself:

| Function | What it does |
|---|---|
| `(agent-workflow-skill-context)` | The line every session is told: where the agent-workflow skill is, and the command. nil while Emacs runs no server. |
| `(agent-workflow-agent-context)` | What an agent of the pool is told, while its session starts (its config is being made): the job it does and where, how it ends a step, what it never does, then its agent's instructions. nil for any other session. |

`agent-workflow-agent-context` knows its agent only while the pool starts its session: call it from code that runs
then, such as the config function of its kind (`agent-workflow-kinds`), not later.

## Hooks

These hooks are yours: Agent workflow's own handlers aren't on them, and run before them.

| Hook | Called |
|---|---|
| `agent-workflow-started-functions` | With each run started by `agent-workflow-run-ticket`, `agent-workflow-run-task` or `agent-workflow-run`, from Emacs or the shell, and whether it was started from the shell (`agent-workflow-from-shell`). |
| `agent-workflow-run-functions` | With a run, whenever it changes (its state, a job's). |
| `agent-workflow-journal-functions` | With a run, an event's name (a string: `"job-started"`, `"waiting"`, `"merged"`...) and its data (a plist), once the event is in the run's journal. |
| `agent-workflow-log-functions` | With a run and a line of its log, once it's in its `log.txt`. |
| `agent-workflow-needs-you-functions` | With a run and what it waits for you on (words), once it starts waiting for you, or for something else; or once it failed (`"failed: WHY"`). |
| `agent-workflow-agent-event-functions` | With an agent of the pool and an event of its session (agent-shell's: an alist, its `:event` `turn-complete`, `permission-request`, `clean-up`...), as they come. |
| `agent-workflow-agent-stop-functions` | With an agent about to be stopped, its session still there. |
| `agent-workflow-quit-hook` | As Emacs quits, before the pool's agents are stopped (`agent-workflow-mode`). |
| `agent-workflow-project-busy-functions` | With a project's folder. The first to return text (why) keeps runs on its tracker's issues from starting there, and the pool's agents from starting for them: another tool's agents work on its issues. A run on no ticket, or a task, isn't kept. |
| `agent-workflow-issue-busy-functions` | With a project's folder and an issue's id. The first to return text (why) keeps a run on that issue from starting: another tool's agent works on it. |

For example, a message when a run needs you (swap in your notification tool of choice), and its pane shown:

```elisp
(add-hook 'agent-workflow-needs-you-functions
          (lambda (run why)
            (message "%s: %s" (agent-workflow-run-name run) why)
            (agent-workflow-pane run t)))
```

A project where another tool's agents work, known by a file of theirs:

```elisp
(add-hook 'agent-workflow-project-busy-functions
          (lambda (project)
            (when (file-exists-p (expand-file-name ".other-agents.lock" project))
              "another tool's agents work on its issues here")))
```

Only the issues another tool's agents hold, the rest run (`my-other-tool-holder` standing for how you'd know):

```elisp
(add-hook 'agent-workflow-issue-busy-functions
          (lambda (project issue)
            (when-let* ((holder (my-other-tool-holder project issue)))
              (format "%s is %s's, in the other tool" issue holder))))
```

## Errors

An `elisp:` step signals these to end with a script's exit code ([Scripts, Lisp and the merge](workflows.md#scripts-lisp-and-the-merge)):

| Error | Is |
|---|---|
| `agent-workflow-fail` | Exit 1: the work is wrong, its message the output the job's agent is told. |
| `agent-workflow-abort` | Exit 3: the run can't go on, and fails. |
