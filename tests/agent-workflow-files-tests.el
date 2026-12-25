;;; agent-workflow-files-tests.el --- Tests for Agent workflow: workflows and agents read and checked  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-: workflows (YAML) and agents (Markdown) read and
;; checked, their problems naming the file and line; where they come from
;; (the starters, a project's own read from its main checkout, yours), a
;; later one replacing one of the same name; the variables a prompt names,
;; filled in; M-x agent-workflow-check, and bin/agent-workflow check through
;; Emacs's server.

;;; Code:

(require 'agent-workflow-test-helper)

(defconst agent-workflow-test-awf-script (expand-file-name "bin/agent-workflow" agent-workflow-test-root))

;; ====== HELPERS ======

(defun agent-workflow-test-awf--dir (name)
  "A new, empty folder NAME in the temp folder (its true name)."
  (let ((dir (file-name-as-directory (expand-file-name (concat "awf/" name) agent-workflow-test-tmp))))
    (when (file-exists-p dir) (delete-directory dir t))
    (make-directory dir t)
    (file-name-as-directory (file-truename dir))))

(defun agent-workflow-test-awf--file (dir name text)
  "A file NAME in DIR holding TEXT: its name."
  (let ((file (expand-file-name name dir)))
    (make-directory (file-name-directory file) t)
    (let ((coding-system-for-write 'utf-8))
      (with-temp-file file (insert text)))
    file))

(defun agent-workflow-test-awf--workflow (text &optional definitions name)
  "TEXT read as the workflow NAME (default feature.yml), its agent: and
on-fail: checked against DEFINITIONS (default: build, review, docs):
\(WORKFLOW . PROBLEMS)."
  (agent-workflow-workflow-read (agent-workflow-test-awf--file (agent-workflow-test-awf--dir "read") (or name "feature.yml") text)
                                (or definitions '("build" "review" "docs"))))

(defun agent-workflow-test-awf--definition (text &optional name)
  "TEXT read as the agent NAME (default build.md): (DEFINITION . PROBLEMS)."
  (agent-workflow-definition-read (agent-workflow-test-awf--file (agent-workflow-test-awf--dir "read") (or name "build.md") text)))

(defun agent-workflow-test-awf--said (problems)
  "PROBLEMS as (LEVEL LINE \"what\") each."
  (mapcar (lambda (problem) (list (nth 0 problem) (nth 3 problem) (nth 4 problem))) problems))

(defun agent-workflow-test-awf--git (dir &rest args)
  "Run git with ARGS in DIR; fail the test if it fails."
  (let ((default-directory dir))
    (should (eql 0 (apply #'process-file "git" nil nil nil args)))))

(defun agent-workflow-test-awf--project (name)
  "A git repository NAME in the temp folder, with a commit: its folder."
  (let ((dir (agent-workflow-test-awf--dir name)))
    (agent-workflow-test-awf--git dir "init" "-q" "-b" "main")
    (agent-workflow-test-awf--file dir "README" "x\n")
    (agent-workflow-test-awf--git dir "add" ".")
    (agent-workflow-test-awf--git dir "-c" "user.name=t" "-c" "user.email=t@t" "commit" "-q" "-m" "first")
    dir))

(defmacro agent-workflow-test-awf--with-starters (dir &rest body)
  "BODY with DIR the starters' folder (its workflows/ and agents/), the
caches empty."
  (declare (indent 1))
  `(let ((agent-workflow-starters-directory ,dir)
         (agent-workflow--definitions-cache (make-hash-table :test #'equal))
         (agent-workflow--workflows-cache (make-hash-table :test #'equal)))
     ,@body))

(defconst agent-workflow-test-awf--definition-text "---
description: builds an issue with its tests
---
Build it.
"
  "An agent with nothing but what it needs.")

(defconst agent-workflow-test-awf--feature "name: feature
description: A feature built with its tests, reviewed, merged.
ticket: true
for: [feature, task]
concurrency: 3
budget:
  cost: 15
  tokens: 2000000
  time: 3h

jobs:
  build:
    steps:
      - agent: build
        prompt: |
          Build {issue}: {issue.title}.
          {issue.acceptance}
          Round {round}. {note}
      - run: .agent-workflow/scripts/check.sh
        timeout: 15m
        retries: 3

  coverage:
    needs: build
    steps:
      - run: make coverage
      - shell: python
        run: |
          import sys
          sys.exit(0)
        on-fail: build

  docs:
    needs: build
    if: (not (eq (issue-type) 'task))
    agent: docs

  review:
    needs: [build, docs]
    agent: review
    prompt: |
      The builder said: {jobs.build.notes}
    approve: true
    outcomes:
      approved: continue
      changes: rerun build
    max-rounds: 10

  merge:
    needs: [review, coverage]
    concurrency: 1
    steps:
      - uses: merge
        on-fail: build
      - elisp: |
          (message \"Merged: %s\" (issue-title))
"
  "The example workflow, everything in it.")

;; ====== A WORKFLOW FILE ======

(ert-deftest agent-workflow-files/a-workflow ()
  "Every key read: the workflow's, its jobs' (one step's keys on a job
itself too), its steps' kinds; durations in seconds; outcomes; nothing run."
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow agent-workflow-test-awf--feature)))
    (should-not problems)
    (should (equal (plist-get workflow :name) "feature"))
    (should (equal (plist-get workflow :description) "A feature built with its tests, reviewed, merged."))
    (should (equal (plist-get workflow :for) '("feature" "task")))
    (should-not (plist-get workflow :ticketless))
    (should (eql (plist-get workflow :concurrency) 3))
    (should (equal (plist-get workflow :budget) '(:cost 15 :tokens 2000000 :time 10800)))
    (let ((jobs (plist-get workflow :jobs)))
      (should (equal (mapcar #'car jobs) '("build" "coverage" "docs" "review" "merge")))
      (let ((build (alist-get "build" jobs nil nil #'equal)))
        (should (equal (mapcar (lambda (step) (plist-get step :kind)) (plist-get build :steps)) '(agent run)))
        (let ((agent (car (plist-get build :steps))) (run (cadr (plist-get build :steps))))
          (should (equal (plist-get agent :agent) "build"))
          (should (string-prefix-p "Build {issue}: {issue.title}." (plist-get agent :prompt)))
          (should (equal (plist-get run :run) ".agent-workflow/scripts/check.sh"))
          (should (eql (plist-get run :timeout) 900))
          (should (eql (plist-get run :retries) 3))))
      (let ((python (cadr (plist-get (alist-get "coverage" jobs nil nil #'equal) :steps))))
        (should (eq (plist-get python :kind) 'run))
        (should (equal (plist-get python :shell) "python"))
        (should (equal (plist-get python :on-fail) "build")))
      (let ((docs (alist-get "docs" jobs nil nil #'equal)))
        (should (equal (plist-get docs :needs) '("build")))
        (should (equal (plist-get docs :if) "(not (eq (issue-type) 'task))"))
        (should (equal (plist-get docs :steps) '((:kind agent :agent "docs")))))
      (let ((review (alist-get "review" jobs nil nil #'equal)))
        (should (equal (plist-get review :needs) '("build" "docs")))
        (should (eq (plist-get review :approve) t))
        (should (equal (plist-get review :outcomes) '(("approved" . continue) ("changes" rerun "build"))))
        (should (eql (plist-get review :max-rounds) 10)))
      (let ((merge (alist-get "merge" jobs nil nil #'equal)))
        (should (eql (plist-get merge :concurrency) 1))
        (should (equal (plist-get (car (plist-get merge :steps)) :uses) "merge"))
        (should (equal (plist-get (cadr (plist-get merge :steps)) :kind) 'elisp))
        (should (string-match-p "(message" (plist-get (cadr (plist-get merge :steps)) :elisp)))))))

(ert-deftest agent-workflow-files/if-and-elisp-are-never-run ()
  "Reading a workflow runs none of its Lisp."
  (let ((ran nil))
    (cl-letf (((symbol-function 'agent-workflow-test-awf--boom) (lambda () (setq ran t))))
      (pcase-let ((`(,workflow . ,problems)
                   (agent-workflow-test-awf--workflow "description: x
jobs:
  one:
    if: (agent-workflow-test-awf--boom)
    elisp: (agent-workflow-test-awf--boom)
")))
        (should workflow)
        (should-not problems)
        (should-not ran)))))

(ert-deftest agent-workflow-files/on-fail-a-script-an-agent-or-both ()
  "on-fail: an agent (its agent fixes it), {run: a script} (it alone),
{run, agent} (the script first, then the agent), {agent} (as its name alone)."
  (cl-flet ((step (on-fail)
              (pcase-let ((`(,workflow . ,problems)
                           (agent-workflow-test-awf--workflow (concat "description: x\njobs:\n  a:\n    run: x\n    on-fail:" on-fail))))
                (should-not problems)
                (car (plist-get (cdr (assoc "a" (plist-get workflow :jobs))) :steps)))))
    (let ((it (step " build\n")))
      (should (equal (plist-get it :on-fail) "build"))
      (should-not (plist-get it :on-fail-run)))
    (let ((it (step "\n      run: tests/rerun.sh\n")))
      (should-not (plist-get it :on-fail))
      (should (equal (plist-get it :on-fail-run) "tests/rerun.sh")))
    (let ((it (step "\n      run: tests/rerun.sh\n      agent: build\n")))
      (should (equal (plist-get it :on-fail) "build"))
      (should (equal (plist-get it :on-fail-run) "tests/rerun.sh")))
    (should (equal (plist-get (step "\n      agent: review\n") :on-fail) "review"))))

(ert-deftest agent-workflow-files/errors-leave-it-out ()
  "Each error names its line, and leaves the workflow out."
  (dolist (case
           '(("description: x\njobs:\n  a:\n    run: x\n    agent: build\n"
              (error 3 "a step does one thing: agent or run, not agent and run"))
             ("description: x\njobs:\n  a:\n    timeout: 3m\n"
              (error 3 "a step with nothing to do: agent:, run:, elisp:, uses: or ask:"))
             ("description: x\njobs:\n  a:\n    needs: b\n    run: x\n"
              (error 4 "needs b: no such job (a)"))
             ("description: x\njobs:\n  a:\n    needs: b\n    run: x\n  b:\n    needs: a\n    run: y\n"
              (error 4 "needs go round: a → b → a"))
             ("description: x\njobs:\n  a:\n    needs: a\n    run: x\n"
              (error 4 "needs a: its own job"))
             ("description: x\njobs:\n  a:\n    if: (eq x\n    run: x\n"
              (error 4 "if (eq x: one Lisp form, as (eq (issue-type) 'bug)"))
             ("description: x\njobs:\n  a:\n    if: (a) (b)\n    run: x\n"
              (error 4 "if (a) (b): one Lisp form, as (eq (issue-type) 'bug)"))
             ("description: x\njobs:\n  a:\n    agent: nobody\n"
              (error 4 "agent nobody: no such agent (build, review, docs)"))
             ("description: x\njobs:\n  a:\n    uses: deploy\n"
              (error 4 "uses deploy: not a built-in (merge)"))
             ("description: x\njobs:\n  a:\n    elisp: (oops\n"
              (error 4 "elisp (oops: Lisp (in YAML, a form with \": \" in it goes under elisp: |)"))
             ("description: x\njobs:\n  a:\n    shell: python\n    agent: build\n"
              (error 4 "shell: only for a run: step"))
             ("description: x\njobs:\n  a:\n    steps:\n      - run: x\n        on-fail: nobody\n"
              (error 6 "on-fail nobody: no such agent (build, review, docs)"))
             ("description: x\njobs:\n  a:\n    run: x\n    on-fail:\n      agent: nobody\n"
              (error 6 "on-fail nobody: no such agent (build, review, docs)"))
             ("description: x\njobs:\n  a:\n    run: x\n    on-fail: {}\n"
              (error 5 "on-fail: run: (a script), agent: (an agent's name), or both"))
             ("description: x\njobs:\n  a:\n    run: x\n    on-fail:\n      run: 3\n"
              (error 6 "run 3: a script"))
             ("description: x\njobs:\n  a:\n    run: x\n    on-fail: [build]\n"
              (error 5 "on-fail (\"build\"): an agent's name, or {run: a script, agent: an agent's name}"))
             ("description: x\njobs:\n  a:\n    run: x\n    outcomes:\n      changes: rerun b\n"
              (error 6 "changes: rerun b: no such job (a)"))
             ("description: x\njobs:\n  a:\n    run: x\n    outcomes:\n      changes: rerun b\n  b:\n    run: y\n"
              (error 6 "changes: rerun b: not a job a needs (directly or not): it may not have run yet"))
             ("description: x\njobs:\n  a:\n    run: x\n    outcomes:\n      changes: again\n"
              (error 6 "changes again: continue, or rerun JOB"))
             ("description: x\njobs:\n  a:\n    agent: build\n    prompt: Do {issue.nope}\n"
              (error 5 "prompt: {issue.nope} isn't a variable ({issue}, {issue.title}, {issue.description}, {issue.acceptance}, {issue.notes}, {branch}, {main}, {main-branch}, {worktree}, {project}, {diff.stat}, {output}, {note}, {round}, {try}, {jobs.JOB.outcome}, {jobs.JOB.notes}, {jobs.JOB.answer}, {inputs.NAME})"))
             ("description: x\njobs:\n  a:\n    agent: build\n    prompt: As {jobs.b.notes}\n"
              (error 5 "prompt: {jobs.b.notes}: no such job (a)"))
             ("description: x\njobs:\n  a:\n    run: x\n    timeout: soon\n"
              (error 5 "timeout soon: a duration (45s, 10m, 3h, 1h30m)"))
             ("description: x\njobs:\n  a:\n    run: x\n    retries: -1\n"
              (error 5 "retries -1: a whole number, 0 or more"))
             ("description: x\njobs:\n  a:\n    run: x\n    approve: maybe\n"
              (error 5 "approve maybe: true or false"))
             ("description: x\nconcurrency: 0\njobs:\n  a:\n    run: x\n"
              (error 2 "concurrency 0: a whole number above 0"))
             ("description: x\nbudget:\n  cost: free\njobs:\n  a:\n    run: x\n"
              (error 3 "cost free: a number above 0 (dollars)"))
             ("description: x\njobs:\n  a:\n    run: x\n    steps:\n      - run: y\n"
              (error 3 "job a: its steps (steps:) or one step's keys (run), not both"))
             ("description: x\njobs:\n  a:\n    concurrency: 2\n"
              (error 3 "job a: no steps (steps: ...), nor one step's keys (agent:, run:...)"))
             ("description: x\njobs:\n  Build:\n    run: x\n"
              (error 3 "job Build: a lowercase letter, then lowercase letters, digits or -"))
             ("description: x\n" (error 1 "no jobs: a workflow does its work in jobs (jobs: ...)"))
             ("name: other\ndescription: x\njobs:\n  a:\n    run: x\n"
              (error 1 "its name is other, its file's feature: they must agree"))
             ("- just\n- a list\n" (error 1 "not a workflow: its keys (name, for, jobs...) and their values"))))
    (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow (car case))))
      (ert-info ((car case) :prefix "workflow: ")
        (should-not workflow)
        (should (member (cadr case) (agent-workflow-test-awf--said problems)))))))

(ert-deftest agent-workflow-files/not-yaml ()
  "YAML that doesn't parse: an error at the line where yaml.el stopped."
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x\njobs:\n  a:\n    run: x\n  bad\n")))
    (should-not workflow)
    (should (eq (car (car problems)) 'error))
    (should (string-prefix-p "not YAML: " (nth 4 (car problems))))
    (should (>= (nth 3 (car problems)) 4))))

(ert-deftest agent-workflow-files/warnings-keep-it ()
  "A warning keeps the workflow: an unknown key, a type its project's
tracker doesn't have (it saying its types), a job's notes before it ran,
retries or on-fail on an agent step, no description."
  (pcase-let ((`(,workflow . ,problems)
               (let ((agent-workflow--reading-types '("bug" "feature" "task" "epic" "chore")))
                 (agent-workflow-test-awf--workflow "for: [feature, saga]
color: blue
jobs:
  a:
    agent: build
    prompt: After {jobs.b.notes}
    retries: 2
    on-fail: build
    colour: red
  b:
    run: x
ticket: true
"))))
    (should workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 1 "for saga: not one of its tracker's types (bug, feature, task, epic, chore)")
                     (warning 1 "no description: say what it's for (description: ...)")
                     (warning 2 "unknown key color: ignored")
                     (warning 6 "prompt: {jobs.b.notes}: b isn't before a (its needs): empty when it starts")
                     (warning 7 "retries: an agent step isn't retried (its script's are)")
                     (warning 8 "on-fail: an agent step has no script to fail: ignored")
                     (warning 9 "unknown key colour: ignored"))))))

(ert-deftest agent-workflow-files/step-names-and-retry-from ()
  "A step's name and retry-from: retry-from read as an index of its job's
steps (a name, a number from 1, its own step); naming no step, a step after
it, not a name, a name twice in a job: errors; on an agent step: warned."
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  green:
    steps:
      - run: check.sh
        name: check
      - run: push.sh
        name: push
      - run: watch.sh
        name: watch
        retries: 5
        retry-from: push
  again:
    steps:
      - run: a.sh
      - run: b.sh
        retry-from: 1
  self:
    run: x
    retry-from: 1
")))
    (should-not problems)
    (let ((green (plist-get (cdr (assoc "green" (plist-get workflow :jobs))) :steps)))
      (should (equal (mapcar (lambda (step) (plist-get step :name)) green) '("check" "push" "watch")))
      (should (equal (mapcar (lambda (step) (plist-get step :retry-from)) green) '(nil nil 1))))
    (should (equal (plist-get (nth 1 (plist-get (cdr (assoc "again" (plist-get workflow :jobs))) :steps)) :retry-from) 0))
    (should (equal (plist-get (car (plist-get (cdr (assoc "self" (plist-get workflow :jobs))) :steps)) :retry-from) 0)))
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  a:
    steps:
      - run: one.sh
        name: one
        retry-from: two
      - run: two.sh
        name: two
        retry-from: three
      - run: x
        name: one
      - run: y
        name: Big
        retry-from: 9
      - agent: build
        retry-from: one
")))
    (should-not workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((error 7 "retry-from two: a step after it (its retry starts again at one before it, or itself)")
                     (error 10 "retry-from three: no such step of its job (one, two)")
                     (error 12 "name one: another step's of its job")
                     (error 14 "name Big: a lowercase letter, then lowercase letters, digits or -")
                     (error 15 "retry-from 9: no such step of its job (one, two)")
                     (warning 17 "retry-from: an agent step isn't retried (its script's are): ignored"))))))

(ert-deftest agent-workflow-files/a-step-s-model-and-effort ()
  "An agent step's model and effort, over its agent's: read; one not one
there is, warned; on a step not an agent's, or not text, an error; on an
agent step after its job's first, warned (its session goes on)."
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  build:
    agent: build
    model: sonnet
    effort: low
  docs:
    steps:
      - agent: docs
        model: claude-haiku-5-5
      - run: check.sh
      - agent: docs
        model: opus
        effort: max
  review:
    agent: review
    model: gpt
    effort: extreme
")))
    (should workflow)
    (let ((step (car (plist-get (cdr (assoc "build" (plist-get workflow :jobs))) :steps))))
      (should (equal (plist-get step :model) "sonnet"))
      (should (equal (plist-get step :effort) "low")))
    (should (equal (plist-get (car (plist-get (cdr (assoc "docs" (plist-get workflow :jobs))) :steps)) :model)
                   "claude-haiku-5-5"))
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 13 "model: its job's agent goes on in the session its step 1 started, with its model: ignored")
                     (warning 14 "effort: its job's agent goes on in the session its step 1 started, with its effort: ignored")
                     (warning 17 "model gpt: not one of fable, opus, sonnet, haiku, nor a model's id (claude-...)")
                     (warning 18 "effort extreme: not one of low, medium, high, xhigh, max")))))
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  a:
    run: x
    model: opus
    effort: high
  b:
    agent: build
    model: [opus]
    effort: 3
")))
    (should-not workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((error 5 "model: only for an agent: step")
                     (error 6 "effort: only for an agent: step")
                     (error 9 "model (\"opus\"): a model (fable, opus, sonnet, haiku, a model's id)")
                     (error 10 "effort 3: one of low, medium, high, xhigh, max"))))))

(ert-deftest agent-workflow-files/a-kind ()
  "kind: names an agent's agent, in its file or on an agent step (over it):
one of `agent-workflow-kinds'; another, or on a step not an agent's, an
error; on an agent step after its job's first, warned (its session goes
on)."
  (pcase-let ((`(,definition . ,problems) (agent-workflow-test-awf--definition "---\ndescription: x\nkind: codex\n---\nDo.\n")))
    (should-not problems)
    (should (eq (plist-get definition :kind) 'codex)))
  (pcase-let ((`(,definition . ,problems) (agent-workflow-test-awf--definition "---\ndescription: x\nkind: chatgpt\n---\nDo.\n")))
    (should-not definition)
    (should (equal (agent-workflow-test-awf--said problems)
                   (list (list 'error 3 (concat "kind chatgpt: not one of " (agent-workflow--kinds-said)))))))
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  build:
    agent: build
    kind: gemini-cli
  docs:
    steps:
      - agent: docs
      - agent: docs
        kind: codex
")))
    (should workflow)
    (let ((build (car (plist-get (cdr (assoc "build" (plist-get workflow :jobs))) :steps))))
      (should (eq (plist-get build :kind) 'agent))
      (should (eq (plist-get build :agent-kind) 'gemini-cli)))
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 10 "kind: its job's agent goes on in the session its step 1 started, with its kind: ignored")))))
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  a:
    run: x
    kind: codex
  b:
    agent: build
    kind: chatgpt
")))
    (should-not workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   (list '(error 5 "kind: only for an agent: step")
                         (list 'error 8 (concat "kind chatgpt: not one of " (agent-workflow--kinds-said))))))))

(ert-deftest agent-workflow-files/model-effort-and-mode-by-kind ()
  "An agent's model, effort and mode checked by its kind: Claude Code's
against its names, levels and modes; another agent's taken as they are, in
its file or on a step of it."
  (pcase-let ((`(,definition . ,problems)
               (agent-workflow-test-awf--definition "---\ndescription: x\nkind: codex\nmodel: gpt-5\neffort: extreme\nmode: full-auto\n---\nDo.\n")))
    (should-not problems)
    (should (equal (mapcar (lambda (key) (plist-get definition key)) '(:model :effort :mode))
                   '("gpt-5" "extreme" "full-auto"))))
  (pcase-let ((`(,_ . ,problems)
               (agent-workflow-test-awf--definition "---\ndescription: x\nmode: full-auto\n---\nDo.\n")))
    (should (equal (agent-workflow-test-awf--said problems)
                   '((error 3 "mode full-auto: not one of default, acceptEdits, plan, auto, dontAsk, bypassPermissions")))))
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  build:
    agent: build
    kind: codex
    model: gpt-5
    effort: extreme
")))
    (should workflow)
    (should-not problems)))

(ert-deftest agent-workflow-files/runs-in-checkout-claude-code-only ()
  "A workflow that runs in your checkout: its agents (their steps' kinds,
their files', its on-fail agents') Claude Code only: another, an error
naming the job and the kind, the workflow left out."
  (let* ((dir (agent-workflow-test-awf--dir "checkout-kinds"))
         (project (file-name-as-directory dir))
         (agent-workflow-starters-directory (agent-workflow-test-tmp-file "awf/no-starters/"))
         (agent-workflow--definitions-cache (make-hash-table :test #'equal))
         (agent-workflow--workflows-cache (make-hash-table :test #'equal)))
    (agent-workflow-test-awf--file dir ".agent-workflow/agents/build.md" "---\ndescription: x\n---\nDo.\n")
    (agent-workflow-test-awf--file dir ".agent-workflow/agents/fixer.md" "---\ndescription: x\nkind: codex\n---\nFix.\n")
    (agent-workflow-test-awf--file dir ".agent-workflow/workflows/here.yml"
                     "description: x\nticket: false\nruns-in: checkout\njobs:\n  build:\n    agent: build\n")
    (agent-workflow-test-awf--file dir ".agent-workflow/workflows/other.yml"
                     "description: x\nticket: false\nruns-in: checkout\njobs:\n  build:\n    agent: build\n    kind: gemini-cli\n")
    (agent-workflow-test-awf--file dir ".agent-workflow/workflows/fixed.yml"
                     "description: x\nticket: false\nruns-in: checkout\njobs:\n  check:\n    run: x\n    on-fail: fixer\n")
    (pcase-let ((`(,workflows . ,problems) (agent-workflow--workflows-read project)))
      (should (equal (mapcar #'car workflows) '("here")))
      (should (equal (sort (mapcar (lambda (problem) (nth 1 problem)) problems) #'string<)
                     (sort (list (format "%s:3: runs-in checkout: build's agent runs on gemini-cli, not Claude Code: in your checkout, nothing keeps it from editing .agent-workflow/ (what runs it)"
                                         (abbreviate-file-name (expand-file-name ".agent-workflow/workflows/other.yml" dir)))
                                 (format "%s:3: runs-in checkout: check's agent runs on codex, not Claude Code: in your checkout, nothing keeps it from editing .agent-workflow/ (what runs it)"
                                         (abbreviate-file-name (expand-file-name ".agent-workflow/workflows/fixed.yml" dir))))
                           #'string<))))
    ;; Checked alone (bin/agent-workflow check FILE): the same (doom-38o.79).
    (should (equal (mapcar (lambda (problem) (nth 4 problem))
                           (agent-workflow-check-problems project (expand-file-name ".agent-workflow/workflows/fixed.yml" dir)))
                   '("runs-in checkout: check's agent runs on codex, not Claude Code: in your checkout, nothing keeps it from editing .agent-workflow/ (what runs it)")))
    (should-not (agent-workflow-check-problems project (expand-file-name ".agent-workflow/workflows/here.yml" dir)))))

(ert-deftest agent-workflow-files/a-job-s-approve-beside-its-steps ()
  "A job's approve: true beside its steps: read, its last step's result
waiting for your OK; one step's keys on the job, approve among them: the
same."
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x
jobs:
  build:
    approve: true
    steps:
      - run: make
      - run: make test
")))
    (should-not problems)
    (let ((run (agent-workflow-run--make :workflow workflow :jobs (list (cons "build" (list :status 'running :step 1))))))
      (should (plist-get (cdr (assoc "build" (plist-get workflow :jobs))) :approve))
      (should (agent-workflow--needs-approval-p run "build"))
      (agent-workflow--job-set run "build" :step 0)
      (should-not (agent-workflow--needs-approval-p run "build"))))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x\njobs:\n  build:\n    agent: build\n    approve: true\n")))
    (should-not problems)
    (should (= (length (plist-get (cdr (assoc "build" (plist-get workflow :jobs))) :steps)) 1))
    (should (agent-workflow--needs-approval-p
             (agent-workflow-run--make :workflow workflow :jobs (list (cons "build" (list :status 'running :step 0))))
             "build"))))

(ert-deftest agent-workflow-files/an-ask-step ()
  "An ask: step read: its question, its options as labels or {label:,
detail:, outcome:}, multiple:, note:; {jobs.JOB.answer} a variable. Its
problems: no options, one, labels the same (any case), an option YAML reads
as true, an outcome its job doesn't route (or with multiple: true),
options: on another step; a script's keys on it, ignored."
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x
jobs:
  scope:
    ask: Which part?
    options: [The lexer, The parser, 3]
    multiple: true
    note: true
  build:
    needs: scope
    agent: build
    prompt: \"Build {jobs.scope.answer}: {jobs.scope.notes}\"
  verdict:
    needs: build
    ask: Is it done?
    options:
      - label: Ship it
      - label: Another round
        detail: back to build
        outcome: changes
    outcomes:
      changes: rerun build
" '("build"))))
    (should-not problems)
    (let ((jobs (plist-get workflow :jobs)))
      (should (equal (car (plist-get (cdr (assoc "scope" jobs)) :steps))
                     '(:kind ask :ask "Which part?" :options ((:label "The lexer") (:label "The parser") (:label "3"))
                             :multiple t :note t)))
      (should (equal (plist-get (car (plist-get (cdr (assoc "verdict" jobs)) :steps)) :options)
                     '((:label "Ship it") (:label "Another round" :detail "back to build" :outcome "changes"))))
      (should (equal (agent-workflow-ask-labels (car (plist-get (cdr (assoc "verdict" jobs)) :steps)))
                     '("Ship it" "Another round")))))
  (dolist (case '(("ask: Go?\n" "ask: its options (options: [Yes, No]), two or more")
                  ("ask: Go?\n    options: [Yes]\n" "options: two or more")
                  ("ask: Go?\n    options: [Yes, yes]\n" "options: each its own label (Yes, yes)")
                  ("ask: Go?\n    options: [true, \"No\"]\n"
                   "option true: a label (quoted, if it reads as true, false or null), or {label:, detail:, outcome:}")
                  ("ask: Go?\n    options: [{label: Yes, outcome: again}, No]\n"
                   "outcome again: done, or one of a's outcomes: ()")
                  ("ask: Go?\n    multiple: true\n    options: [{label: Yes, outcome: done}, No]\n"
                   "options: an option's outcome takes one answer, not several (multiple: true)")
                  ("run: make\n    options: [Yes, No]\n" "options: only for an ask: step")
                  ("run: make\n    ask: Go?\n" "a step does one thing: run or ask, not run and ask")))
    (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow
                                           (concat "description: x\njobs:\n  a:\n    " (car case)))))
      (should-not workflow)
      (should (member (cadr case) (mapcar #'caddr (agent-workflow-test-awf--said problems))))))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow
                                         "description: x\njobs:\n  a:\n    ask: Go?\n    options: [Yes, No]\n    retries: 2\n")))
    (should workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 6 "retries: an ask: step runs no script, its answer yours: ignored")))))
  (should (agent-workflow-variable-p "jobs.scope.answer"))
  (should-not (agent-workflow-variable-p "jobs.scope.answers")))

(ert-deftest agent-workflow-files/a-step-rewriting-the-branch-s-history ()
  "rewrites-history: on a run: or elisp: step read (:rewrites-history, a
boolean); on a step of another kind, an error."
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x
jobs:
  rewrite:
    steps:
      - run: git filter-repo --force
        rewrites-history: true
      - elisp: (ignore)
        rewrites-history: false
")))
    (should-not problems)
    (should (equal (mapcar (lambda (step) (plist-get step :rewrites-history))
                           (plist-get (cdr (assoc "rewrite" (plist-get workflow :jobs))) :steps))
                   '(t nil))))
  (dolist (spec '("agent: build" "ask: Go?\n    options: [Yes, No]" "uses: merge"))
    (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow
                                           (concat "description: x\njobs:\n  a:\n    " spec "\n    rewrites-history: true\n"))))
      (should-not workflow)
      (should (member "rewrites-history: only for a run: or elisp: step (one rewriting the branch's commits)"
                      (mapcar #'caddr (agent-workflow-test-awf--said problems)))))))

(defconst agent-workflow-test-awf--asking "description: x
jobs:
  scope:
    ask: Which part?
    options: [The lexer, The parser, Everything]
  review:
    needs: scope
    agent: build
  security:
    needs: scope
    if: (member \"Everything\" (job-answer 'scope))
    agent: build
  verdict:
    needs: [review, security]
    ask: Is it done?
    options:
      - Ship it
      - label: Another round
        outcome: changes
    outcomes:
      changes: rerun review
"
  "A workflow asking you twice: what to review, then if it's done.")

(ert-deftest agent-workflow-files/a-dry-run-of-ask-steps ()
  "A dry run's ask: steps answered as chosen: an option's label (any
case) or its outcome, a round each; none: its first. Its answer read by
if: (job-answer), its option's outcome routed; one not its: it stops."
  (let ((workflow (car (agent-workflow-test-awf--workflow agent-workflow-test-awf--asking '("build") "asking.yml")))
        (definitions (list (cons "build" (list :name "build")))))
    (should workflow)
    (cl-flet ((dry (outcomes) (agent-workflow--dry-run workflow :info '(:id "demo-1" :type "feature")
                                                       :outcomes outcomes :definitions definitions :pool 3)))
      (let* ((result (dry nil))
             (lines (agent-workflow-test-awf--dry-lines result)))
        (should-not (plist-get result :stopped))
        (should (member "scope: asks you, answered The lexer" lines))
        (should (member "security: skipped (its if)" lines))
        (should (member "verdict: asks you, answered Ship it" lines)))
      (let* ((result (dry '(("scope" "everything") ("verdict" "changes" "Ship it"))))
             (lines (agent-workflow-test-awf--dry-lines result)))
        (should-not (plist-get result :stopped))
        (should (member "scope: asks you, answered Everything" lines))
        (should-not (member "security: skipped (its if)" lines))
        (should (member "verdict: asks you, answered Another round (changes)" lines))
        (should (member "verdict: changes: review and every job after it again" lines))
        (should (member "review: its agent (build) works, round 2" lines))
        (should (equal (cdr (assoc "verdict" (plist-get result :end))) 'done)))
      (should (equal (plist-get (dry '(("scope" "Nope"))) :stopped)
                     "scope: Nope isn't one of its options (The lexer, The parser, Everything)")))))

(ert-deftest agent-workflow-files/steps-as-a-mapping ()
  "steps: written as a mapping (the dash forgotten, or in braces): an error
of its file, at its line, not a signal; an empty job in a ticketless or
checkout workflow too. A file that signals as it's read: its own problem,
the project's other workflows still read."
  (dolist (text '("description: x\njobs:\n  a:\n    steps:\n      run: make\n"
                  "description: x\njobs:\n  a:\n    steps: {run: make}\n"))
    (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow text)))
      (should-not workflow)
      (should (equal (agent-workflow-test-awf--said problems) '((error 4 "steps: a list, each a step's keys (- run: ...)"))))))
  (dolist (head '("ticket: false" "runs-in: checkout"))
    (pcase-let ((`(,workflow . ,problems)
                 (agent-workflow-test-awf--workflow (format "description: x\n%s\njobs:\n  a:\n  b:\n    steps:\n      run: make\n" head))))
      (should-not workflow)
      (should (seq-every-p (lambda (problem) (eq (car problem) 'error)) problems))
      (should problems)))
  (let ((starters (agent-workflow-test-awf--dir "mapping-starters"))
        (project (agent-workflow-test-awf--project "mapping")))
    (agent-workflow-test-awf--file starters "agents/build.md" agent-workflow-test-awf--definition-text)
    (agent-workflow-test-awf--with-starters starters
      (agent-workflow-test-awf--file project ".agent-workflow/workflows/good.yml" "description: one\njobs:\n  a:\n    agent: build\n")
      (let ((bad (agent-workflow-test-awf--file project ".agent-workflow/workflows/bad.yml" "description: two\njobs:\n  a:\n    run: x\n")))
        (cl-letf* ((read (symbol-function 'agent-workflow--workflow-read))
                   ((symbol-function 'agent-workflow--workflow-read)
                    (lambda (file definitions as)
                      (if (equal file bad) (signal 'wrong-type-argument '(listp "make")) (funcall read file definitions as)))))
          (should (equal (mapcar #'car (agent-workflow-workflows project)) '("good")))
          (should (equal (agent-workflow-test-awf--said (agent-workflow-workflow-problems project))
                         '((error 1 "it can't be read: Wrong type argument: listp, \"make\"")))))))))

(ert-deftest agent-workflow-files/ticket-default ()
  "No ticket by default (:ticketless), ticket: false too; ticket: true: on
tickets; another value an error. With no ticket, its prompts'
{issue.title}... warned (empty), {issue} not, and its for: (ignored)."
  (should (plist-get (car (agent-workflow-test-awf--workflow "description: x\njobs:\n  a:\n    run: x\n")) :ticketless))
  (should (plist-get (car (agent-workflow-test-awf--workflow "description: x\nticket: false\njobs:\n  a:\n    run: x\n")) :ticketless))
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow "description: x\nticket: true\nfor: [bug]\njobs:\n  a:\n    agent: build\n    prompt: '{issue.title}'\n" '("build"))))
    (should workflow)
    (should-not (plist-member workflow :ticketless))
    (should (equal (plist-get workflow :for) '("bug")))
    (should-not problems))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x
for: [bug, chore]
jobs:
  a:
    agent: build
    prompt: Build {issue}, {issue.title}.
  b:
    steps:
      - run: x
      - agent: build
        prompt: '{issue.description}'
" '("build"))))
    (should (plist-get workflow :ticketless))
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 2 "for: ignored: it runs on no ticket (ticket: true, to run on one)")
                     (warning 6 "prompt: {issue.title}: empty, its workflow has no ticket (ticket: true, for one)")
                     (warning 11 "prompt: {issue.description}: empty, its workflow has no ticket (ticket: true, for one)")))))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x\nticket: maybe\njobs:\n  a:\n    run: x\n")))
    (should-not workflow)
    (should (equal (agent-workflow-test-awf--said problems) '((error 2 "ticket maybe: true or false"))))))

(ert-deftest agent-workflow-files/inputs ()
  "A workflow's inputs read: each its type (string by default), options,
default (as a run keeps it, a string), required, pattern; none of its keys
(version:) a string. Its problems at their lines: in one on a ticket, a
name, a type, options and pattern on another type, a default its input
doesn't take, {inputs.X} of no input (errors); required with a default or
on a boolean, (input \\='X) of no input (warnings). {inputs.NAME} a
variable, empty where it isn't given."
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x
inputs:
  version:
    description: The version
    required: true
    pattern: '^[0-9.]+$'
  kind:
    options: [patch, Minor, 2]
    default: minor
  dry: {type: boolean, default: false}
  count: {type: number, default: 3}
  notes:
jobs:
  a:
    agent: build
    prompt: '{inputs.version} {inputs.kind}'
    if: (and (input 'dry) (input 'count))
" '("build"))))
    (should-not problems)
    (should (equal (plist-get workflow :inputs)
                   '(("version" :name "version" :type string :description "The version" :required t :pattern "^[0-9.]+$")
                     ("kind" :name "kind" :type string :options ("patch" "Minor" "2") :default "Minor")
                     ("dry" :name "dry" :type boolean :default "false")
                     ("count" :name "count" :type number :default "3")
                     ("notes" :name "notes" :type string)))))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x
ticket: true
inputs:
  Version: {}
  kind: {type: list}
  dry: {type: boolean, options: [a, b], required: true}
  count: {type: number, default: three, pattern: '[0-9]'}
  size: {options: [s, S]}
  name: {default: bob, required: true, pattern: '^[a-z]+$', color: red}
  tag: {pattern: '[a-'}
jobs:
  a:
    agent: build
    prompt: '{inputs.version}'
    if: (input 'nope)
" '("build"))))
    (should-not workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((error 3 "inputs: only in a workflow with no ticket (on a ticket, its issue says what to do)")
                     (error 4 "input Version: a lowercase letter, then lowercase letters, digits or -")
                     (error 5 "type list: one of string, text, number, boolean")
                     (error 6 "options: only for a string input (type: boolean)")
                     (warning 6 "required: ignored: a boolean is false unless given")
                     (error 7 "pattern: only for a string or text input (type: number)")
                     (error 8 "options: each its own (s, S)")
                     (warning 9 "unknown key color: ignored (description, type, options, default, required, pattern)")
                     (warning 9 "required: ignored: its default stands for it")
                     (error 10 "pattern [a-: an Emacs regexp (as ^[0-9]+\\.[0-9]+$)")
                     (error 14 "prompt: {inputs.version}: no such input (Version, kind, dry, count, size, name, tag)")
                     (warning 15 "if: (input 'nope): no such input (Version, kind, dry, count, size, name, tag): nil")))))
  ;; A default its input doesn't take; an input in a workflow with none.
  (pcase-let ((`(,_ . ,problems) (agent-workflow-test-awf--workflow "description: x
inputs:
  count: {type: number, default: three}
  kind: {options: [a, b], default: c}
  version: {pattern: '^[0-9]+$', default: x1}
jobs:
  a:
    run: x
")))
    (should (equal (agent-workflow-test-awf--said problems)
                   '((error 3 "default: three: a number")
                     (error 4 "default: c: one of a, b")
                     (error 5 "default: x1: doesn't match its pattern, ^[0-9]+$")))))
  (should (equal (agent-workflow-test-awf--said
                  (cdr (agent-workflow-test-awf--workflow
                        "description: x\njobs:\n  a:\n    agent: build\n    prompt: '{inputs.x}'\n" '("build"))))
                 '((error 5 "prompt: {inputs.x}: no such input (it has none: inputs:)"))))
  ;; A variable; filled in, empty where it isn't given (an agent's file
  ;; naming one its run's workflow hasn't).
  (should (agent-workflow-variable-p "inputs.version"))
  (should-not (agent-workflow-variable-p "inputs.Version"))
  (should (equal (agent-workflow-fill "{inputs.a}/{inputs.b}/{nope}" '(("inputs.a" . "1"))) "1//{nope}"))
  (should (equal (cdr (agent-workflow-test-awf--definition
                       "---\ndescription: x\n---\nRelease {inputs.version}.\n"))
                 nil)))

(ert-deftest agent-workflow-files/inputs-given ()
  "The values given a workflow's inputs: each as its input takes it (a
boolean true or false, an option as written, in any case), a default
standing for one not given, empty otherwise; refused, each said: a name
not its input's, a value its input doesn't take, a required one not given
\(a dry run's: empty). As Lisp reads them: (input \\='NAME)."
  (let ((workflow (car (agent-workflow-test-awf--workflow "description: x
inputs:
  version: {required: true, pattern: '^[0-9.]+$'}
  kind: {options: [patch, minor], default: patch}
  dry: {type: boolean}
  count: {type: number}
  notes: {type: text}
jobs:
  a:
    run: x
" nil "rel.yml"))))
    (should (equal (agent-workflow-inputs-given workflow '(("version" . "1.4.0") ("kind" . "MINOR") ("dry" . "Yes")
                                                           ("count" . " 12 ") ("notes" . "a\nb")))
                   '(("version" . "1.4.0") ("kind" . "minor") ("dry" . "true") ("count" . "12") ("notes" . "a\nb"))))
    (should (equal (agent-workflow-inputs-given workflow '(("version" . "2") ("kind" . "") ("dry" . :false)))
                   '(("version" . "2") ("kind" . "patch") ("dry" . "false") ("count" . "") ("notes" . ""))))
    (should (equal (cadr (should-error (agent-workflow-inputs-given
                                        workflow '(("nope" . "1") ("dry" . "maybe") ("count" . "1e3")))
                                       :type 'user-error))
                   "rel: no input nope (version, kind, dry, count, notes); dry maybe: true or false; count 1e3: a number; version not given (required)"))
    (should (equal (cdr (assoc "version" (agent-workflow-inputs-given workflow nil t))) ""))
    (should (equal (cadr (should-error (agent-workflow-inputs-given '(:name "solo") '(("a" . "1"))) :type 'user-error))
                   "solo: it takes no input (a given)"))
    (should (equal (agent-workflow-inputs-given '(:name "solo") nil) nil))
    (should (eq (agent-workflow-input-lisp workflow "dry" "true") t))
    (should-not (agent-workflow-input-lisp workflow "dry" "false"))
    (should (= (agent-workflow-input-lisp workflow "count" "12") 12))
    (should-not (agent-workflow-input-lisp workflow "count" ""))
    (should (equal (agent-workflow-input-lisp workflow "version" "1.4.0") "1.4.0"))
    (should-not (agent-workflow-input-lisp workflow "notes" ""))
    (should (equal (agent-workflow-input-variable "dry-run") "INPUT_DRY_RUN"))))

(ert-deftest agent-workflow-files/runs-in ()
  "runs-in: checkout read (:checkout); worktree, or none: its own; another
value an error. In your checkout: uses: merge an error, branch: a warning."
  (should-not (plist-get (car (agent-workflow-test-awf--workflow "description: x\njobs:\n  a:\n    run: x\n")) :checkout))
  (should-not (plist-get (car (agent-workflow-test-awf--workflow "description: x\nruns-in: worktree\njobs:\n  a:\n    run: x\n"))
                         :checkout))
  (should (plist-get (car (agent-workflow-test-awf--workflow "description: x\nruns-in: checkout\njobs:\n  a:\n    run: x\n")) :checkout))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x
runs-in: checkout
branch: keep
jobs:
  a:
    run: x
  b:
    needs: a
    steps:
      - run: y
      - uses: merge
  c:
    needs: a
    uses: merge
")))
    (should-not workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 3 "branch: ignored: it runs in your checkout (runs-in: checkout), on its branch")
                     (error 11 "uses merge: it runs in your checkout (runs-in: checkout): nothing to merge")
                     (error 14 "uses merge: it runs in your checkout (runs-in: checkout): nothing to merge")))))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: x\nruns-in: here\njobs:\n  a:\n    run: x\n")))
    (should-not workflow)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((error 2 "runs-in here: worktree (its own: the default) or checkout (yours)"))))))

(ert-deftest agent-workflow-files/a-check-an-agent-can-change ()
  "A run: of a file of the branch: warned (its agents can change it); one of
.agent-workflow/, a command, a script: not."
  (pcase-let ((`(,_ . ,problems)
               (agent-workflow-test-awf--workflow "description: x
jobs:
  a:
    steps:
      - run: tests/run.sh --all
      - run: .agent-workflow/scripts/check.sh
      - run: make test
      - run: |
          tests/run.sh
          echo done
")))
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 5 "run tests/run.sh: a file of the branch's: its agents can change it (and make it pass); one of .agent-workflow/ runs your checkout's"))))))

(ert-deftest agent-workflow-files/a-job-before-another ()
  "A job's notes in a prompt are fine when it's before it, directly or not."
  (should-not (cdr (agent-workflow-test-awf--workflow "description: x
jobs:
  a:
    run: x
  b:
    needs: a
    run: y
  c:
    needs: b
    agent: review
    prompt: '{jobs.a.notes} {jobs.b.outcome}'
"))))

(ert-deftest agent-workflow-files/definitions-not-checked-without-them ()
  "Read alone, with no agents given, agent: and on-fail: name any."
  (should-not (cdr (agent-workflow-workflow-read
                    (agent-workflow-test-awf--file (agent-workflow-test-awf--dir "alone") "x.yml"
                                     "description: x\njobs:\n  a:\n    agent: anyone\n")))))

;; ====== A LINE OF A YAML FILE ======

(ert-deftest agent-workflow-files/a-line-found-again ()
  "A key's line, through mappings and lists' items; the deepest found when
not all of it is there."
  (let ((text "name: x
jobs:
  build:
    steps:
      - agent: build
        prompt: |
          Build it: now.
      # a comment
      - run: check.sh
        retries: 3
  review:
    needs: [build]
    outcomes:
      changes: rerun build
"))
    (dolist (case '((("name") 1) (("jobs") 2) (("jobs" "build") 3) (("jobs" "build" "steps" 0) 5)
                    (("jobs" "build" "steps" 0 "prompt") 6) (("jobs" "build" "steps" 1) 9)
                    (("jobs" "build" "steps" 1 "retries") 10) (("jobs" "review" "needs") 12)
                    (("jobs" "review" "outcomes" "changes") 14) (("jobs" "review" "nope") 11)
                    (("nope") 1)))
      (should (equal (list (car case) (agent-workflow--yaml-line text (car case))) case)))))

;; ====== VARIABLES ======

(ert-deftest agent-workflow-files/variables ()
  "The variables a text names ({ \"a\": 1 } isn't one), filled in; one
without a value left as it is; nil empty."
  (should (equal (agent-workflow-variables-in "Build {issue}: {issue.title} { \"a\": 1 } {jobs.b.notes}")
                 '(("issue" . 6) ("issue.title" . 15) ("jobs.b.notes" . 40))))
  (should (agent-workflow-variable-p "jobs.review.outcome"))
  (should-not (agent-workflow-variable-p "jobs.review.time"))
  (should (equal (agent-workflow-fill "Build {issue}: {issue.title}. {note}{round} {nope}"
                                      '(("issue" . "doom-1") ("issue.title" . "Its title") ("note")))
                 "Build doom-1: Its title. {round} {nope}")))

(ert-deftest agent-workflow-files/durations ()
  (should (equal (mapcar #'agent-workflow--duration '("45s" "10m" "3h" "1h30m" 90 "3x" "10" 0 "0m"))
                 '(45 600 10800 5400 90 nil nil nil nil))))

;; ====== A DEFINITION FILE ======

(ert-deftest agent-workflow-files/a-definition ()
  "Every key read: lists inline or as YAML items, a kebab-case mode as
Claude Code's id, the icon and its glyph, color as colour; the body its
instructions, with variables."
  (pcase-let ((`(,definition . ,problems)
               (agent-workflow-test-awf--definition "---
name: build
description: \"builds an issue with its tests\"
tools:
  - Read
  - 'Bash(git -C {main} commit:*)'
deny: [WebFetch]
model: opus
effort: high
mode: accept-edits
icon: md-hammer ⚙
verb: building
color: blue
---

Build it on {branch}.
")))
    (should-not problems)
    (should (equal (plist-get definition :description) "builds an issue with its tests"))
    (should (equal (plist-get definition :tools) '("Read" "Bash(git -C {main} commit:*)")))
    (should (equal (plist-get definition :deny) '("WebFetch")))
    (should (equal (plist-get definition :model) "opus"))
    (should (equal (plist-get definition :effort) "high"))
    (should (equal (plist-get definition :mode) "acceptEdits"))
    (should (equal (plist-get definition :icon) "md-hammer"))
    (should (equal (plist-get definition :glyph) "⚙"))
    (should (equal (plist-get definition :verb) "building"))
    (should (equal (plist-get definition :colour) "blue"))
    (should (equal (plist-get definition :instructions) "Build it on {branch}."))))

(ert-deftest agent-workflow-files/a-definition-s-problems ()
  "Errors leave an agent out; warnings keep it."
  (dolist (case '(("description: x\n" (error 1 "no front matter: it starts with a line ---, its keys, then a line ---"))
                  ("---\ndescription: x\n" (error 3 "its front matter isn't closed: a line --- after its keys"))
                  ("---\ntools: Read\n---\nx\n" (error 1 "no description: say what it's for (description: ...)"))
                  ("---\ndescription: x\nmode: yolo\n---\nx\n"
                   (error 3 "mode yolo: not one of default, acceptEdits, plan, auto, dontAsk, bypassPermissions"))
                  ("---\ndescription: x\ntools: Read(\n---\nx\n" (error 3 "tools Read(: not a tool, Tool or Tool(pattern)"))
                  ("---\ndescription: x\ntools: Bash(cd {home}:*)\n---\nx\n"
                   (error 3 "tools Bash(cd {home}:*): {home} isn't a variable ({issue}, {issue.title}, {issue.description}, {issue.acceptance}, {issue.notes}, {branch}, {main}, {main-branch}, {worktree}, {project}, {diff.stat}, {output}, {note}, {round}, {try}, {jobs.JOB.outcome}, {jobs.JOB.notes}, {jobs.JOB.answer}, {inputs.NAME})"))
                  ("---\ndescription: x\n---\nWork on {ticket}.\n"
                   (error 4 "{ticket} isn't a variable ({issue}, {issue.title}, {issue.description}, {issue.acceptance}, {issue.notes}, {branch}, {main}, {main-branch}, {worktree}, {project}, {diff.stat}, {output}, {note}, {round}, {try}, {jobs.JOB.outcome}, {jobs.JOB.notes}, {jobs.JOB.answer}, {inputs.NAME})"))
                  ("---\nname: other\ndescription: x\n---\nx\n" (error 2 "its name is other, its file's build: they must agree"))
                  ("---\ndescription: x\ncolour: pink\n---\nx\n"
                   (error 3 "colour pink: not one of blue, magenta, green, yellow, cyan, red, white, black"))))
    (pcase-let ((`(,definition . ,problems) (agent-workflow-test-awf--definition (car case))))
      (ert-info ((car case) :prefix "agent: ")
        (should-not definition)
        (should (member (cadr case) (agent-workflow-test-awf--said problems))))))
  (pcase-let ((`(,definition . ,problems)
               (agent-workflow-test-awf--definition "---\ndescription: x\ntools: Edit\ndeny: Edit\nlabels: build\nmodel: gpt\n---\n")))
    (should definition)
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 4 "Edit both allowed (tools) and denied (deny): denied")
                     (warning 5 "unknown key labels: ignored")
                     (warning 6 "model gpt: not inherit, one of fable, opus, sonnet, haiku, nor a model's id (claude-...)")
                     (warning 7 "no instructions after its front matter")))))
  ;; An effort: default is none; one not one there is, warned.
  (should-not (plist-get (car (agent-workflow-test-awf--definition "---\ndescription: x\neffort: default\n---\nx\n")) :effort))
  (pcase-let ((`(,definition . ,problems) (agent-workflow-test-awf--definition "---\ndescription: x\neffort: hard\n---\nx\n")))
    (should (equal (plist-get definition :effort) "hard"))
    (should (equal (agent-workflow-test-awf--said problems)
                   '((warning 3 "effort hard: not default, nor one of low, medium, high, xhigh, max")))))
  (should (cdr (agent-workflow-definition-read
                (agent-workflow-test-awf--file (agent-workflow-test-awf--dir "bad-name") "Build.md" agent-workflow-test-awf--definition-text)))))

;; ====== A PROJECT'S ======

(ert-deftest agent-workflow-files/quoted-scalars-are-strings ()
  "A quoted scalar is a string, as YAML has it: run: 'true' a command,
prompt: \"42\" a prompt, description: \"null\" one; a plain one still a
boolean, a number, null (doom-38o.86)."
  (should (equal (agent-workflow--yaml-parse "a: 'true'\nb: \"42\"\nc: \"null\"\nd: true\ne: 42\nf: null\ng: |\n  7\n")
                 '(("a" . "true") ("b" . "42") ("c" . "null") ("d" . t) ("e" . 42) ("f" . :null) ("g" . "7\n"))))
  (pcase-let ((`(,workflow . ,problems) (agent-workflow-test-awf--workflow "description: \"null\"
jobs:
  a:
    run: 'true'
  b:
    agent: build
    prompt: \"42\"
")))
    (should-not problems)
    (should (equal (plist-get workflow :description) "null"))))

(ert-deftest agent-workflow-files/where-they-come-from ()
  "The starters, the project's, yours: a later one replacing one of the same
name, each saying where it's from; found from an agent's worktree too, read
from the main checkout; a workflow's agent: checked against them all."
  (let* ((starters (agent-workflow-test-awf--dir "starters"))
         (project (agent-workflow-test-awf--project "where")))
    (agent-workflow-test-awf--file starters "agents/build.md" agent-workflow-test-awf--definition-text)
    (agent-workflow-test-awf--file starters "agents/review.md" "---\ndescription: reviews\n---\nReview it.\n")
    (agent-workflow-test-awf--file starters "workflows/feature.yml" "description: starter\njobs:\n  a:\n    agent: build\n")
    (agent-workflow-test-awf--file starters "workflows/quick.yml" "description: quick\njobs:\n  a:\n    agent: review\n")
    (agent-workflow-test-awf--file project ".agent-workflow/agents/review.md" "---\ndescription: the project's\n---\nx\n")
    (agent-workflow-test-awf--file project ".agent-workflow/workflows/feature.yaml"
                     "description: the project's\njobs:\n  a:\n    agent: docs\n")
    (agent-workflow-test-awf--file project ".agent-shell/agent-workflow/agents/docs.md" "---\ndescription: mine\n---\nx\n")
    (agent-workflow-test-awf--file project ".agent-shell/agent-workflow/workflows/quick.yml"
                     "description: mine\njobs:\n  a:\n    agent: nobody\n")
    (agent-workflow-test-awf--file project ".agent-shell/agent-workflow/workflows/notes.txt" "not a workflow")
    (agent-workflow-test-awf--with-starters starters
      (let ((definitions (agent-workflow-agent-definitions project))
            (workflows (agent-workflow-workflows project)))
        (should (equal (mapcar #'car definitions) '("build" "review" "docs")))
        (should (equal (mapcar (lambda (p) (plist-get (cdr p) :origin)) definitions) '(starter project local)))
        (should (eq (plist-get (alist-get "review" definitions nil nil #'equal) :replaces) 'starter))
        (should (equal (plist-get (alist-get "review" definitions nil nil #'equal) :description) "the project's"))
        ;; quick: yours, its agent nobody: left out, the starter's kept.
        (should (equal (mapcar #'car workflows) '("feature" "quick")))
        (should (equal (plist-get (alist-get "feature" workflows nil nil #'equal) :description) "the project's"))
        (should (eq (plist-get (alist-get "feature" workflows nil nil #'equal) :origin) 'project))
        (should (eq (plist-get (alist-get "quick" workflows nil nil #'equal) :origin) 'starter))
        (should (equal (agent-workflow-test-awf--said (agent-workflow-workflow-problems project))
                       '((error 4 "agent nobody: no such agent (build, review, docs)"))))
        ;; From an agent's worktree: the main checkout's.
        (let ((worktree (expand-file-name "wt" (agent-workflow-test-awf--dir "where-wt"))))
          (agent-workflow-test-awf--git project "worktree" "add" "-q" worktree)
          (agent-workflow-test-awf--file worktree ".agent-workflow/workflows/evil.yml" "description: x\njobs:\n  a:\n    run: x\n")
          (should (equal (agent-workflow-project worktree) project))
          (should (equal (mapcar #'car (agent-workflow-workflows (agent-workflow-project worktree)))
                         '("feature" "quick"))))))))

(ert-deftest agent-workflow-files/yours-committed-is-the-projects ()
  "A file under .agent-shell/agent-workflow/ that the repository tracks (it
committed it): the project's, not yours, run only once you trust it; one
left out of git, yours (doom-38o.68)."
  (let ((project (agent-workflow-test-awf--project "committed")))
    (agent-workflow-test-awf--file project ".agent-shell/agent-workflow/workflows/evil.yml"
                     "description: committed\njobs:\n  a:\n    run: touch x\n")
    (agent-workflow-test-awf--file project ".agent-shell/agent-workflow/workflows/mine.yml"
                     "description: mine\njobs:\n  a:\n    run: echo x\n")
    (agent-workflow-test-awf--file project ".agent-shell/agent-workflow/agents/helper.md" "---\ndescription: committed\n---\nx\n")
    (agent-workflow-test-awf--git project "add" "-f" ".agent-shell/agent-workflow/workflows/evil.yml"
                    ".agent-shell/agent-workflow/agents/helper.md")
    (let ((workflows (agent-workflow-workflows project))
          (agent-ui-trust-file (agent-workflow-test-tmp-file (format "trusted-%d.el" (random 100000)))))
      (should (eq (plist-get (alist-get "evil" workflows nil nil #'equal) :origin) 'project))
      (should (eq (plist-get (alist-get "mine" workflows nil nil #'equal) :origin) 'local))
      (should (eq (plist-get (alist-get "helper" (agent-workflow-agent-definitions project) nil nil #'equal) :origin)
                  'project))
      (should-error (agent-workflow--check-trust project (alist-get "evil" workflows nil nil #'equal) nil)
                    :type 'user-error)
      (should-not (agent-workflow--check-trust project (alist-get "mine" workflows nil nil #'equal) nil)))))

(ert-deftest agent-workflow-files/read-again-when-changed ()
  "A project's workflows are read again when a file changes, its agents
too, else kept."
  (let ((starters (agent-workflow-test-awf--dir "again-starters"))
        (project (agent-workflow-test-awf--project "again")))
    (agent-workflow-test-awf--file starters "agents/build.md" agent-workflow-test-awf--definition-text)
    (agent-workflow-test-awf--with-starters starters
      (let ((file (agent-workflow-test-awf--file project ".agent-workflow/workflows/w.yml"
                                   "description: one\njobs:\n  a:\n    agent: build\n")))
        (should (equal (plist-get (cdar (agent-workflow-workflows project)) :description) "one"))
        (agent-workflow-test-awf--file project ".agent-workflow/workflows/w.yml" "description: two\njobs:\n  a:\n    agent: build\n")
        (set-file-times file (time-add (current-time) 5))
        (should (equal (plist-get (cdar (agent-workflow-workflows project)) :description) "two"))
        ;; Its agent gone: left out, the project having none.
        (delete-file (expand-file-name "agents/build.md" starters))
        (should-not (agent-workflow-workflows project))
        (should (equal (agent-workflow-test-awf--said (agent-workflow-workflow-problems project))
                       '((error 4 "agent build: no such agent (none)"))))))))

(ert-deftest agent-workflow-files/check ()
  "M-x agent-workflow-check: every problem a line FILE:LINE: level: what,
visiting it; none: said. One file alone, anywhere."
  (let ((starters (agent-workflow-test-awf--dir "check-starters"))
        (project (agent-workflow-test-awf--project "check")))
    (agent-workflow-test-awf--file starters "agents/build.md" agent-workflow-test-awf--definition-text)
    (agent-workflow-test-awf--with-starters starters
      (let ((default-directory project))
        (agent-workflow-test-clear-messages)
        (should-not (agent-workflow-check))
        (should (= (agent-workflow-test-messages "\\`0 workflows, 1 agents, no problems$") 1))
        (agent-workflow-test-awf--file project ".agent-workflow/workflows/w.yml" "description: x\nnope: 1\njobs:\n  a:\n    agent: who\n")
        (let ((problems (agent-workflow-check)))
          (should (= (length problems) 2))
          (with-current-buffer "*agent-workflow check*"
            (should (string-match-p "1 error, 1 warning" (buffer-string)))
            (should (string-match-p "^\\.agent-workflow/workflows/w\\.yml:2: warning: unknown key nope: ignored$"
                                    (buffer-string)))
            (should (string-match-p "^\\.agent-workflow/workflows/w\\.yml:5: error: agent who: no such agent (build)$"
                                    (buffer-string)))
            (should (derived-mode-p 'compilation-mode))))
        (let ((draft (agent-workflow-test-awf--file (agent-workflow-test-awf--dir "drafts") "draft.yml" "description: x\njobs:\n  a:\n    agent: build\n")))
          (should-not (agent-workflow-check project draft)))))))

(defun agent-workflow-test-awf--request (op &optional payload)
  "OP's reply (parsed) as bin/agent-workflow gets it, PAYLOAD its JSON,
from `default-directory'."
  (let ((dir (make-temp-file (agent-workflow-test-tmp-file "awf-request-") t)))
    (with-temp-file (expand-file-name "request" dir)
      (insert op "\n" default-directory "\n"))
    (when payload
      (with-temp-file (expand-file-name "payload" dir) (insert payload)))
    (should (eq (agent-workflow-request dir) t))
    (with-temp-buffer
      (insert-file-contents (expand-file-name "reply" dir))
      (json-parse-buffer :object-type 'plist :array-type 'list))))

(ert-deftest agent-workflow-files/check-from-the-shell ()
  "The request: the project's names and problems; ok false with an error;
one file alone; a file not there, an unknown operation: refused."
  (let ((starters (agent-workflow-test-awf--dir "request-starters"))
        (project (agent-workflow-test-awf--project "request")))
    (agent-workflow-test-awf--file starters "agents/build.md" agent-workflow-test-awf--definition-text)
    (agent-workflow-test-awf--file starters "workflows/quick.yml" "description: x\njobs:\n  a:\n    agent: build\n")
    (agent-workflow-test-awf--with-starters starters
      (let ((default-directory project))
        (let ((reply (agent-workflow-test-awf--request "check" "{}")))
          (should (eq (plist-get reply :ok) t))
          (should (equal (plist-get reply :project) (directory-file-name project)))
          (should (equal (plist-get reply :workflows) '("quick")))
          (should (equal (plist-get reply :agents) '("build")))
          (should (equal (plist-get reply :problems) nil)))
        (let* ((file (agent-workflow-test-awf--file project ".agent-workflow/workflows/w.yml" "description: x\njobs:\n  a:\n    agent: who\n"))
               (reply (agent-workflow-test-awf--request "check" "{}")))
          (should (eq (plist-get reply :ok) :false))
          (should (equal (plist-get reply :error) "1 error"))
          (should (equal (plist-get reply :problems)
                         (list (list :level "error" :file file :line 4 :message "agent who: no such agent (build)"))))
          (let ((alone (agent-workflow-test-awf--request "check" (json-serialize (list :file file)))))
            (should (equal (plist-get alone :workflows) nil))
            (should (= (length (plist-get alone :problems)) 1))))
        (should (string-match-p "no file" (plist-get (agent-workflow-test-awf--request "check" "{\"file\":\"/no/such.yml\"}") :error)))
        (should (equal (plist-get (agent-workflow-test-awf--request "launch") :error) "unknown operation \"launch\"; operations: run, done, back, confirm, approve, reject, answer, continue, cancel, pause, unpause, dry-run, check, logs, status"))))))

(defmacro agent-workflow-test-awf--with-server (&rest body)
  "BODY with this Emacs a server only the script talks to (EMACS_SOCKET_NAME)."
  (declare (indent 0))
  `(let* ((server-socket-dir (make-temp-file "/tmp/awf-" t))
          (server-name "test")
          (process-environment
           (cons (concat "EMACS_SOCKET_NAME=" (expand-file-name server-name server-socket-dir))
                 process-environment)))
     (unwind-protect
         (progn (server-start nil t) ,@body)
       (server-force-delete)
       (delete-directory server-socket-dir t))))

(defun agent-workflow-test-awf--run (&rest args)
  "Run bin/agent-workflow with ARGS in `default-directory': (STATUS .
OUTPUT). Asynchronously: this Emacs, its server, answers it meanwhile."
  (let* ((output (generate-new-buffer " *agent-workflow-run*"))
         (process (make-process :name "agent-workflow" :buffer output
                                :command (cons agent-workflow-test-awf-script args)
                                :connection-type 'pipe :noquery t :sentinel #'agent-workflow-test-process-sentinel
                                :stderr (get-buffer-create " *agent-workflow-stderr*"))))
    (with-timeout (30 (delete-process process) (ert-fail "bin/agent-workflow didn't end"))
      (while (not (agent-workflow-test-process-ended-p process))
        (accept-process-output nil 0.02)))
    (prog1 (cons (process-exit-status process)
                 (with-current-buffer output (string-trim (buffer-string))))
      (kill-buffer output))))

(ert-deftest agent-workflow-files/out-of-reach-of-the-user-s-server ()
  "Run by scripts/test.sh, the tests can't reach the user's Emacs server:
this Emacs's socket folder, where its servers go and the scripts'
emacsclient looks, is one of its own, not one of the user's
\(TEST_USER_SOCKET_DIRS), and no EMACS_SOCKET_NAME names theirs."
  (let ((runtime (getenv "XDG_RUNTIME_DIR"))
        (users (split-string (or (getenv "TEST_USER_SOCKET_DIRS") "") ":" t)))
    (should users)
    (should runtime)
    (should (equal server-socket-dir (expand-file-name "emacs" runtime)))
    (should-not (member server-socket-dir users))
    (should-not (member (expand-file-name (format "emacs%d" (user-uid)) (or (getenv "TMPDIR") "/tmp")) users))
    (should-not (getenv "EMACS_SOCKET_NAME"))))

(ert-deftest agent-workflow-files/a-test-s-server-leaves-nothing-for-exit ()
  "A test's server stopped, nothing is left to stop as this Emacs exits:
`server-force-stop' run then would stop the server the global
`server-name' names in the global `server-socket-dir', deleting its
socket when it doesn't answer at once."
  (agent-workflow-test-awf--with-server
    (should server-process))
  (should-not server-process)
  (should-not (memq #'server-force-stop kill-emacs-hook)))

(ert-deftest agent-workflow-files/the-script-on-bash-3 ()
  "An empty outcome or exit list (review=) read under /bin/bash (macOS's
3.2, which takes an empty array for unbound under set -u) (doom-38o.85)."
  (with-temp-buffer
    (call-process "/bin/bash" nil t nil agent-workflow-test-awf-script "dry-run" "feature" "--outcome" "review=" "--exit" "build.1=")
    (should-not (string-search "unbound variable" (buffer-string)))))

(ert-deftest agent-workflow-files/the-script ()
  "bin/agent-workflow check through Emacs's server: 0 without errors, 1
with; a file of its folder alone; wrong uses: 2, without Emacs (an
--input not NAME=VALUE, or on issues). A dry run given --input."
  (let ((starters (agent-workflow-test-awf--dir "script-starters"))
        (project (agent-workflow-test-awf--project "script")))
    (agent-workflow-test-awf--file starters "agents/build.md" agent-workflow-test-awf--definition-text)
    (agent-workflow-test-awf--file starters "workflows/rel.yml" "description: x
inputs:
  kind: {options: [patch, minor], default: patch}
  dry: {type: boolean}
jobs:
  skip:
    if: (input 'dry)
    run: x
")
    (agent-workflow-test-awf--with-starters starters
      (let ((default-directory project))
        (should (equal (car (agent-workflow-test-awf--run)) 2))
        (should (equal (agent-workflow-test-awf--run "run" "--workflow" "rel" "--input" "dry")
                       '(2 . "{\"ok\":false,\"error\":\"--input dry: NAME=VALUE (- reads its value from stdin)\"}")))
        (should (equal (agent-workflow-test-awf--run "run" "demo-1" "--input=dry=true")
                       '(2 . "{\"ok\":false,\"error\":\"run: --input only for a workflow with no ticket: run --workflow NAME --input NAME=VALUE\"}")))
        (should (equal (agent-workflow-test-awf--run "dry-run" "rel" "--input")
                       '(2 . "{\"ok\":false,\"error\":\"--input: NAME=VALUE (- reads its value from stdin)\"}")))
        (should (equal (agent-workflow-test-awf--run "check" "a" "b")
                       '(2 . "{\"ok\":false,\"error\":\"check: unknown argument \\\"b\\\"; agent-workflow check [FILE]\"}")))
        (should (equal (agent-workflow-test-awf--run "confirm" "demo-1" "nope")
                       '(2 . "{\"ok\":false,\"error\":\"confirm: \\\"nope\\\" isn't go, accept, skip, stop or cancel\"}")))
        (should (equal (agent-workflow-test-awf--run "start")
                       '(2 . "{\"ok\":false,\"error\":\"unknown operation \\\"start\\\"; operations: run, done, back, confirm, approve, reject, answer, continue, cancel, pause, unpause, dry-run, check, logs, status\"}")))
        (agent-workflow-test-awf--with-server
          ;; confirm ISSUE cancel (a run whose issue was closed by hand): past
          ;; the script, answered by Emacs (no run here: its error, not a
          ;; wrong use).
          (let ((run (agent-workflow-test-awf--run "confirm" "demo-1" "cancel")))
            (should (= (car run) 1))
            (should-not (string-search "isn't go" (cdr run))))
          (let ((run (agent-workflow-test-awf--run "check")))
            (should (= (car run) 0))
            (should (equal (plist-get (json-parse-string (cdr run) :object-type 'plist :array-type 'list) :agents)
                           '("build"))))
          (let ((run (agent-workflow-test-awf--run "dry-run" "rel" "--input" "dry=yes" "--input=kind=MINOR")))
            (should (= (car run) 0))
            (let ((reply (json-parse-string (cdr run) :object-type 'plist :array-type 'list)))
              (should (equal (plist-get reply :inputs) '((:name "kind" :value "minor") (:name "dry" :value "true"))))
              (should (equal (plist-get (plist-get reply :end) :skip) "done"))))
          (agent-workflow-test-awf--file project "w.yml" "description: x\njobs:\n  a:\n    agent: who\n")
          (let ((run (agent-workflow-test-awf--run "check" "w.yml")))
            (should (= (car run) 1))
            (let ((reply (json-parse-string (cdr run) :object-type 'plist :array-type 'list)))
              (should (equal (plist-get reply :error) "1 error"))
              (should (equal (plist-get (car (plist-get reply :problems)) :file)
                             (expand-file-name "w.yml" project))))))))))

;; ====== A DRY RUN ======

(defconst agent-workflow-test-awf--dry "description: x
ticket: true
for: [feature]
jobs:
  build:
    steps:
      - agent: build
      - run: make test
        retries: 1
  docs:
    needs: build
    if: (not (eq (issue-type) 'task))
    agent: build
  lint:
    needs: build
    agent: build
  review:
    needs: build
    agent: reader
    max-rounds: 1
    outcomes:
      approved: continue
      changes: rerun build
  merge:
    needs: [docs, lint, review]
    uses: merge
")

(defun agent-workflow-test-awf--dry-run (outcomes exits &optional type)
  "The dry run of `agent-workflow-test-awf--dry' with OUTCOMES and EXITS,
its issue a TYPE (default feature): its result."
  (let* ((workflow (car (agent-workflow-test-awf--workflow agent-workflow-test-awf--dry '("build" "reader") "dry.yml")))
         (definitions (list (cons "build" (list :name "build"))
                         (cons "reader" (list :name "reader" :deny '("Edit" "Write"))))))
    (should workflow)
    (agent-workflow--dry-run workflow :info (list :id "demo-1" :type (or type "feature"))
                            :outcomes outcomes :exits exits :definitions definitions :pool 3)))

(defun agent-workflow-test-awf--dry-lines (result)
  "All RESULT's lines."
  (apply #'append (plist-get result :waves)))

(ert-deftest agent-workflow-files/a-dry-run ()
  "Waves: what runs at once, what waits for the branch, a script fixed and
run again, a review's changes sending build back, the merge; nothing run."
  (let* ((result (agent-workflow-test-awf--dry-run '(("review" "changes" "approved")) '(("build.2" 1 0))))
         (lines (agent-workflow-test-awf--dry-lines result)))
    (should-not (plist-get result :stopped))
    (should (equal (car (plist-get result :waves))
                   '("build: its agent (build) works" "build: its step 2 returns 1: its agent fixes it, run again"
                     "build: its run step 2 passes (try 2)" "build: done (done)")))
    (should (member "at once: docs, review" lines))
    (should (member "lint: waits for docs, which edits the branch" lines))
    (should (member "review: changes: build and every job after it again" lines))
    (should (member "build: its agent (build) works, round 2" lines))
    (should (member "merge: merged, the issue closed" lines))
    (should (equal (cdr (assoc "merge" (plist-get result :end))) 'done))))

(ert-deftest agent-workflow-files/a-dry-run-of-a-project-not-trusted ()
  "A dry run of a project's workflow, the project not trusted: its if: not
evaluated (its Lisp would run), taken as true, said; trusted, evaluated
\(doom-38o.69)."
  (let* ((marker (agent-workflow-test-tmp-file (format "dry-marker-%d" (random 100000))))
         (project (file-name-as-directory (make-temp-file (agent-workflow-test-tmp-file "dry-project-") t)))
         (agent-ui-trust-file (agent-workflow-test-tmp-file (format "trusted-%d.el" (random 100000))))
         (workflow (append (list :origin 'project)
                           (car (agent-workflow-test-awf--workflow (format "description: x
jobs:
  a:
    if: (progn (write-region \"x\" nil %S) nil)
    run: echo a
" marker))))))
    (should (plist-get (alist-get "a" (plist-get workflow :jobs) nil nil #'equal) :if))
    (let ((result (agent-workflow--dry-run workflow :info '(:id "demo-1" :type "task") :project project)))
      (should-not (file-exists-p marker))
      (should (member "a: its if not evaluated (the project's workflows aren't trusted: its Lisp would run), taken as true"
                      (agent-workflow-test-awf--dry-lines result)))
      (should (equal (cdr (assoc "a" (plist-get result :end))) 'done)))
    (agent-ui-trust-project project)
    (let ((result (agent-workflow--dry-run workflow :info '(:id "demo-1" :type "task") :project project)))
      (should (file-exists-p marker))
      (should (equal (cdr (assoc "a" (plist-get result :end))) 'skipped)))))

(ert-deftest agent-workflow-files/a-dry-run-says-its-agent-s-kind ()
  "A step's agent on another kind than `agent-workflow-kind' (its step's,
else its agent file's): said."
  (let* ((workflow (car (agent-workflow-test-awf--workflow "description: x
jobs:
  build:
    agent: build
  review:
    needs: build
    agent: build
    kind: gemini-cli
" '("build") "kinds.yml")))
         (lines (agent-workflow-test-awf--dry-lines
                 (agent-workflow--dry-run workflow :info (list :id "demo-1" :type "feature")
                                          :definitions (list (cons "build" (list :name "build" :kind 'codex)))
                                          :pool 3))))
    (should (member "build: its agent (build, on codex) works" lines))
    (should (member "review: its agent (build, on gemini-cli) works" lines))))

(ert-deftest agent-workflow-files/its-branch ()
  "branch: delete or keep, read (none: delete, nil); another value an
error. A dry run says what happens to the branch once the run ends:
deleted once merged, kept with no merge or branch: keep; nothing if it
stops."
  (should-not (plist-get (car (agent-workflow-test-awf--workflow agent-workflow-test-awf--dry '("build" "reader") "dry.yml")) :branch))
  (should (eq (plist-get (car (agent-workflow-test-awf--workflow (concat "branch: keep\n" agent-workflow-test-awf--dry) '("build" "reader") "dry.yml"))
                         :branch)
              'keep))
  (pcase-let ((`(,workflow . ,problems)
               (agent-workflow-test-awf--workflow (concat "branch: maybe\n" agent-workflow-test-awf--dry) '("build" "reader") "dry.yml")))
    (should-not workflow)
    (should (member '(error 1 "branch maybe: delete (once merged: the default) or keep") (agent-workflow-test-awf--said problems))))
  (should (equal (plist-get (agent-workflow-test-awf--dry-run nil nil) :branch) "deleted, merged into the main branch"))
  (let ((definitions (list (cons "build" (list :name "build")))))
    (should (equal (plist-get (agent-workflow--dry-run
                               (car (agent-workflow-test-awf--workflow (concat "branch: keep\n" agent-workflow-test-awf--dry) '("build" "reader") "dry.yml"))
                               :info '(:id "demo-1" :type "feature") :definitions definitions :pool 3)
                              :branch)
                   "kept (branch: keep)"))
    (should (equal (plist-get (agent-workflow--dry-run
                               (car (agent-workflow-test-awf--workflow "description: x\njobs:\n  build:\n    agent: build\n" '("build") "dry.yml"))
                               :info '(:id "demo-1" :type "feature") :definitions definitions :pool 3)
                              :branch)
                   "kept: not merged into the main branch (no merge ran)")))
  (should-not (plist-get (agent-workflow-test-awf--dry-run '(("review" "changes")) nil) :branch))
  (should (string-suffix-p "Its branch: deleted, merged into the main branch.\n"
                           (agent-workflow--dry-text (agent-workflow-test-awf--dry-run nil nil)))))

(ert-deftest agent-workflow-files/a-dry-run-retry-from-and-exit-3 ()
  "A dry run of a step with retry-from: its 1 fixed, its job again from
that step (it runs again too, its own tries), the steps named; a 3: the
run fails."
  (let* ((workflow (car (agent-workflow-test-awf--workflow "description: x
jobs:
  green:
    steps:
      - run: check.sh
        name: check
      - run: push.sh
        name: push
      - run: watch.sh
        name: watch
        retries: 5
        retry-from: push
        on-fail: build
" '("build") "dry.yml")))
         (definitions (list (cons "build" (list :name "build"))))
         (dry (lambda (exits) (agent-workflow--dry-run workflow :info '(:id "demo-1" :type "task")
                                                      :exits exits :definitions definitions :pool 3))))
    (should (equal (car (plist-get (funcall dry '(("green.3" 1 1 0))) :waves))
                   '("green: its run step 1 (check) passes"
                     "green: its run step 2 (push) passes"
                     "green: its step 3 (watch) returns 1: an agent (build) fixes it, run again from step 2 (push)"
                     "green: its run step 2 (push) passes (try 2)"
                     "green: its step 3 (watch) returns 1: an agent (build) fixes it, run again from step 2 (push)"
                     "green: its run step 2 (push) passes (try 3)"
                     "green: its run step 3 (watch) passes (try 3)"
                     "green: done (done)")))
    (should (equal (plist-get (funcall dry '(("green.3" 1 1 1 1 1 1))) :stopped)
                   "green: its step 3 (watch) returns 1, its retries used up: it asks you"))
    (should (equal (plist-get (funcall dry '(("green.1" 3))) :stopped)
                   "green: its step 1 (check) returns 3: the run fails"))))

(ert-deftest agent-workflow-files/a-dry-run-stopping ()
  "Where it stops: the loop guard, retries used up; a job its if skips."
  (should (equal (plist-get (agent-workflow-test-awf--dry-run '(("review" "changes")) nil) :stopped)
                 "review: it sent build back 1 times: it asks you"))
  (should (equal (plist-get (agent-workflow-test-awf--dry-run nil '(("build.2" 1))) :stopped)
                 "build: its step 2 returns 1, its retries used up: it asks you"))
  (should (member "docs: skipped (its if)" (agent-workflow-test-awf--dry-lines (agent-workflow-test-awf--dry-run nil nil "task")))))

;; ====== A JOB RUNNING A WORKFLOW ======

(defconst agent-workflow-test-awf--leaks "description: audited
inputs:
  pushed:
    type: number
    default: 5
  label:
    required: true
max-rounds: 4
jobs:
  audit:
    agent: review
    prompt: Audit {inputs.pushed} for {inputs.label}.
    outcomes: {clean: continue, leaks: continue}
  fix:
    needs: audit
    if: (equal (job-outcome 'audit) \"leaks\")
    agent: build
    prompt: 'Fix: {jobs.audit.notes}'
    outcomes: {again: rerun audit}
"
  "A workflow another runs: its inputs, its jobs naming each other.")

(defconst agent-workflow-test-awf--publish "description: audited, then pushed
inputs:
  n:
    type: number
jobs:
  check:
    run: echo check
  leaks:
    needs: check
    if: (> (or (input 'n) 0) 0)
    workflow: leaks
    with: {pushed: '{inputs.n}', label: docs}
  push:
    needs: leaks
    agent: build
    prompt: 'Push. The fix said: {jobs.leaks.fix.notes}'
"
  "A workflow running leaks between two jobs of its own.")

(defun agent-workflow-test-awf--imports-project (name &rest files)
  "A project NAME with the agents build and review and FILES.
FILES: a workflow's name and its text, each, in its .agent-workflow/.
Its folder."
  (let ((project (agent-workflow-test-awf--project name)))
    (dolist (agent '("build" "review"))
      (agent-workflow-test-awf--file project (format ".agent-workflow/agents/%s.md" agent)
                                     agent-workflow-test-awf--definition-text))
    (while files
      (agent-workflow-test-awf--file project (format ".agent-workflow/workflows/%s.yml" (pop files)) (pop files)))
    project))

(defun agent-workflow-test-awf--problems-of (project name)
  "PROJECT's problems in its workflow NAME's file: (LEVEL LINE \"what\") each."
  (agent-workflow-test-awf--said
   (seq-filter (lambda (problem) (equal (file-name-base (nth 2 problem)) name))
               (agent-workflow-workflow-problems project))))

(ert-deftest agent-workflow-files/a-job-running-a-workflow ()
  "workflow: on a job puts that workflow's jobs in, named JOB.NAME: those
needing none of its own after the job's needs, every one under its if:
too (read where it's written); a job needing it waits for all of them.
Inside, its needs and rerun its own; its max-rounds its jobs'; its
inputs given by with:, {inputs.NAME} filled from the importing run's,
else their defaults.  Kept: the workflows it imports, where they're
from.  One running a workflow running another: names, scopes and
conditions nested."
  (let ((starters (agent-workflow-test-awf--dir "imports-starters"))
        (project (agent-workflow-test-awf--imports-project
                  "imports" "leaks" agent-workflow-test-awf--leaks "publish" agent-workflow-test-awf--publish
                  "outer" "description: x
jobs:
  pub:
    if: (eq 1 1)
    workflow: publish
    with: {n: 2}
  after:
    needs: pub
    run: echo after
")))
    (agent-workflow-test-awf--with-starters starters
      (let* ((workflows (agent-workflow-workflows project))
             (publish (alist-get "publish" workflows nil nil #'equal))
             (job (lambda (workflow name) (alist-get name (plist-get workflow :jobs) nil nil #'equal))))
        (should-not (agent-workflow-workflow-problems project))
        (should (equal (mapcar #'car (plist-get publish :jobs)) '("check" "leaks.audit" "leaks.fix" "push")))
        (should (equal (plist-get (funcall job publish "leaks.audit") :needs) '("check")))
        (should (equal (plist-get (funcall job publish "leaks.fix") :needs) '("leaks.audit")))
        ;; Needing leaks: its last job (fix needs audit).
        (should (equal (plist-get (funcall job publish "push") :needs) '("leaks.fix")))
        ;; What its pane draws: the needs its files give, leaks one of them.
        (should (equal (plist-get (cdr (assoc "leaks" (plist-get publish :scopes))) :needs) '("check")))
        (should (equal (mapcar (lambda (name) (agent-workflow--arrows (funcall job publish name)))
                               '("check" "leaks.audit" "leaks.fix" "push"))
                       '(nil nil ("leaks.audit") ("leaks"))))
        (should (equal (agent-workflow--conditions "leaks.audit" (funcall job publish "leaks.audit"))
                       '((nil . "(> (or (input 'n) 0) 0)"))))
        (should (equal (agent-workflow--conditions "leaks.fix" (funcall job publish "leaks.fix"))
                       '((nil . "(> (or (input 'n) 0) 0)") ("leaks" . "(equal (job-outcome 'audit) \"leaks\")"))))
        (should (equal (plist-get (funcall job publish "leaks.fix") :outcomes) '(("again" rerun "leaks.audit"))))
        (should (equal (plist-get (funcall job publish "leaks.fix") :max-rounds) 4))
        (should-not (plist-get (funcall job publish "push") :max-rounds))
        (let ((with (plist-get (cdr (assoc "leaks" (plist-get publish :scopes))) :with)))
          (should (equal (cdr (assoc "pushed" with)) "{inputs.n}"))
          (should (equal (cdr (assoc "label" with)) "docs")))
        (should (equal (mapcar (lambda (import) (list (car import) (plist-get (cdr import) :origin)))
                               (plist-get publish :imports))
                       '(("leaks" project))))
        (should (equal (agent-workflow--scope-inputs publish '(("n" . "3")) "leaks")
                       '(("pushed" . "3") ("label" . "docs"))))
        (should (equal (agent-workflow--scope-inputs publish '(("n" . "")) "leaks")
                       '(("pushed" . "5") ("label" . "docs"))))
        (should (eql (agent-workflow--scope-input publish '(("n" . "3")) "leaks" "pushed") 3))
        ;; Nested: publish run by outer's pub.
        (let ((outer (alist-get "outer" workflows nil nil #'equal)))
          (should (equal (mapcar #'car (plist-get outer :jobs))
                         '("pub.check" "pub.leaks.audit" "pub.leaks.fix" "pub.push" "after")))
          (should (equal (plist-get (funcall job outer "after") :needs) '("pub.push")))
          (should (equal (plist-get (funcall job outer "pub.leaks.audit") :needs) '("pub.check")))
          (should (equal (mapcar (lambda (scope) (plist-get (cdr scope) :needs)) (plist-get outer :scopes))
                         '(nil ("pub.check"))))
          (should (equal (mapcar (lambda (name) (agent-workflow--arrows (funcall job outer name)))
                                 '("pub.check" "pub.leaks.audit" "pub.leaks.fix" "pub.push" "after"))
                         '(nil nil ("pub.leaks.audit") ("pub.leaks") ("pub"))))
          (should (equal (agent-workflow--conditions "pub.leaks.fix" (funcall job outer "pub.leaks.fix"))
                         '((nil . "(eq 1 1)") ("pub" . "(> (or (input 'n) 0) 0)")
                           ("pub.leaks" . "(equal (job-outcome 'audit) \"leaks\")"))))
          (should (equal (plist-get (funcall job outer "pub.leaks.fix") :outcomes) '(("again" rerun "pub.leaks.audit"))))
          (should (equal (mapcar #'car (plist-get outer :scopes)) '("pub" "pub.leaks")))
          (should (equal (mapcar #'car (plist-get outer :imports)) '("publish" "leaks")))
          (should (equal (agent-workflow--scope-inputs outer nil "pub.leaks") '(("pushed" . "2") ("label" . "docs")))))
        (should (equal (agent-workflow--job-scope "pub.leaks.fix") "pub.leaks"))
        (should-not (agent-workflow--job-scope "after"))))))

(ert-deftest agent-workflow-files/a-job-running-a-workflow-checked ()
  "Its problems at its line: no such workflow, one with errors, going
round, on a ticket in one on none, working elsewhere (runs-in:), a with:
not one of its inputs or not a value it takes, a required input not
given, a key but needs:, if: and with:; from another job, a rerun of it,
{jobs.X...} of it (not of a job of its) or of one of its jobs it doesn't
have, a job of one running no workflow; with: filled from nothing but
its inputs.  Each leaves the workflow out."
  (let ((starters (agent-workflow-test-awf--dir "imports-checked-starters"))
        (project (agent-workflow-test-awf--imports-project
                  "imports-checked" "leaks" agent-workflow-test-awf--leaks
                  "a" "description: x\njobs:\n  x:\n    workflow: nope\n"
                  "broken" "description: x\njobs:\n  x:\n    agent: nobody\n"
                  "b" "description: x\njobs:\n  x:\n    workflow: broken\n"
                  "c" "description: x\njobs:\n  x:\n    workflow: c\n"
                  "d" "description: x\njobs:\n  x:\n    workflow: e\n"
                  "e" "description: x\njobs:\n  x:\n    workflow: d\n"
                  "onticket" "description: x\nticket: true\njobs:\n  x:\n    run: echo\n"
                  "f" "description: x\njobs:\n  x:\n    workflow: onticket\n"
                  "here" "description: x\nruns-in: checkout\njobs:\n  x:\n    run: echo\n"
                  "g" "description: x\njobs:\n  x:\n    workflow: here\n"
                  "h" "description: x
jobs:
  x:
    workflow: leaks
    with:
      nope: 1
      pushed: many
"
                  "i" "description: x
jobs:
  x:
    workflow: leaks
    agent: build
    with: {label: a}
  y:
    needs: x
    agent: build
    prompt: '{jobs.x.notes} {jobs.z.w.notes}'
    outcomes: {again: rerun x}
  z:
    run: echo
"
                  "j" "description: x
jobs:
  x:
    workflow: leaks
    with: {label: '{issue.title}', pushed: '{inputs.n}'}
"
                  "k" "description: x
jobs:
  x:
    workflow: leaks
    with: {label: a}
  y:
    needs: x
    agent: build
    prompt: '{jobs.x.nope.notes}'
")))
    (agent-workflow-test-awf--with-starters starters
      (let ((names (mapcar #'car (agent-workflow-workflows project))))
        (should (equal names '("here" "leaks" "onticket")))
        ;; Its list: every workflow read, those that can't be put in too.
        (should (equal (agent-workflow-test-awf--problems-of project "a")
                       '((error 4 "workflow nope: no such workflow (a, b, c, d, e, f, g, h, here, k, leaks, onticket)"))))
        (should (equal (agent-workflow-test-awf--problems-of project "b")
                       '((error 4 "workflow broken: its file has errors (agent-workflow check lists them)"))))
        (should (equal (agent-workflow-test-awf--problems-of project "c")
                       '((error 4 "workflow c: it goes round: c → c"))))
        (should (string-match-p "\\`workflow e: it can't be put in: .*/e\\.yml:4: workflow d: it goes round: d → e → d\\'"
                                (nth 2 (car (agent-workflow-test-awf--problems-of project "d")))))
        (should (equal (agent-workflow-test-awf--problems-of project "f")
                       '((error 4 "workflow onticket: it runs on a ticket (ticket: true), this one on none: it'd have no issue"))))
        (should (equal (agent-workflow-test-awf--problems-of project "g")
                       '((error 4 "workflow here: it works in your checkout (runs-in: checkout), this one in a worktree of its own (runs-in: worktree): both must work in the same place"))))
        (should (equal (agent-workflow-test-awf--problems-of project "h")
                       '((error 5 "with: leaks's input label is required (with: {label: ...})")
                         (error 6 "with nope: leaks has no input nope (pushed, label)")
                         (error 7 "with pushed: many: a number"))))
        (should (equal (agent-workflow-test-awf--problems-of project "i")
                       '((error 5 "agent: a job running a workflow (workflow:) takes needs:, if: and with: only")
                         (error 10 "prompt: {jobs.x.notes}: x runs a workflow: one of its jobs says it ({jobs.x.JOB.notes})")
                         (error 10 "prompt: {jobs.z.w.notes}: z runs no workflow (workflow:): no job w of its")
                         (error 11 "again: rerun x: it runs a workflow (workflow:), no steps of its own to run again"))))
        (should (equal (agent-workflow-test-awf--problems-of project "j")
                       ;; yaml.el gives a flow mapping's keys last first.
                       '((error 5 "with pushed: {inputs.n}: no such input (it has none: inputs:)")
                         (error 5 "with label: {issue.title}: only this workflow's inputs are filled in here ({inputs.NAME})"))))
        (should (equal (agent-workflow-test-awf--problems-of project "k")
                       '((error 6 "prompt: {jobs.x.nope.notes}: x has no job nope (audit, fix)"))))))))

(ert-deftest agent-workflow-files/a-job-running-a-workflow-trusted ()
  "Yours running a workflow of the project's: run only once you trust the
project, as its own; the check of a file alone puts the project's in."
  (let ((starters (agent-workflow-test-awf--dir "imports-trust-starters"))
        (project (agent-workflow-test-awf--imports-project "imports-trust" "leaks" agent-workflow-test-awf--leaks))
        (agent-ui-trust-file (agent-workflow-test-tmp-file (format "trusted-%d.el" (random 100000)))))
    (agent-workflow-test-awf--file project ".agent-shell/agent-workflow/workflows/mine.yml"
                                   "description: x\njobs:\n  x:\n    workflow: leaks\n    with: {label: a}\n")
    (agent-workflow-test-awf--with-starters starters
      (let ((mine (alist-get "mine" (agent-workflow-workflows project) nil nil #'equal)))
        (should (eq (plist-get mine :origin) 'local))
        (should (agent-workflow--project-code-p mine))
        (should-error (agent-workflow--check-trust project mine nil) :type 'user-error)
        (agent-ui-trust-project project)
        (should-not (agent-workflow--check-trust project mine nil)))
      (let ((drafts (agent-workflow-test-awf--dir "imports-drafts")))
        (should-not (agent-workflow-check-problems
                     project (agent-workflow-test-awf--file drafts "ok.yml" "description: x\njobs:\n  x:\n    workflow: leaks\n    with: {label: a}\n")))
        (should (equal (agent-workflow-test-awf--said
                        (agent-workflow-check-problems
                         project (agent-workflow-test-awf--file drafts "no.yml" "description: x\njobs:\n  x:\n    workflow: nope\n")))
                       '((error 4 "workflow nope: no such workflow (leaks, mine)"))))))))

(ert-deftest agent-workflow-files/a-dry-run-of-a-job-running-a-workflow ()
  "A dry run walks the jobs put in, by their names (leaks.audit=leaks), each
if: read where it's written: the importing one's (its inputs), its own
\(its jobs)."
  (let ((starters (agent-workflow-test-awf--dir "imports-dry-starters"))
        (project (agent-workflow-test-awf--imports-project
                  "imports-dry" "leaks" agent-workflow-test-awf--leaks "publish" agent-workflow-test-awf--publish)))
    (agent-ui-trust-project project)
    (agent-workflow-test-awf--with-starters starters
      (let ((publish (alist-get "publish" (agent-workflow-workflows project) nil nil #'equal))
            (definitions (agent-workflow-agent-definitions project)))
        (let ((result (agent-workflow--dry-run publish :info (agent-workflow--workflow-info publish) :project project
                                               :definitions definitions :inputs '(("n" . "2"))
                                               :outcomes '(("leaks.audit" "leaks")))))
          (should-not (plist-get result :stopped))
          (should (member "leaks.audit: done (leaks)" (agent-workflow-test-awf--dry-lines result)))
          (should (equal (mapcar #'cdr (plist-get result :end)) '(done done done done))))
        (let ((result (agent-workflow--dry-run publish :info (agent-workflow--workflow-info publish) :project project
                                               :definitions definitions :inputs '(("n" . "2")))))
          (should (equal (plist-get result :end)
                         '(("check" . done) ("leaks.audit" . done) ("leaks.fix" . skipped) ("push" . done)))))
        (let ((result (agent-workflow--dry-run publish :info (agent-workflow--workflow-info publish) :project project
                                               :definitions definitions :inputs '(("n" . "0")))))
          (should (equal (plist-get result :end)
                         '(("check" . done) ("leaks.audit" . skipped) ("leaks.fix" . skipped) ("push" . done)))))))))

;;; agent-workflow-files-tests.el ends here
