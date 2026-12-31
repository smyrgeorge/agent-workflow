;;; agent-workflow-flows-tests.el --- Tests for Agent workflow: flows read and checked  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-flows.el: a folder's flows read (tests/flows/, those of a
;; crew: its jobs roles' steps, its outcomes going on, back, forward or to
;; another flow), the workflows they name the project's; their problems, at
;; their file and line; the steps that code does (a merge, a command), and the
;; repositories they hold or merge; what only a flow has refused in a workflow; a flow
;; asked to run refused, saying what it is.

;;; Code:

(require 'agent-workflow-test-helper)

;; ====== HELPERS ======

(defconst agent-workflow-test-flows (expand-file-name "tests/flows/" agent-workflow-test-root)
  "The flows of a crew, and the workflows (workflows/) two of them name.")

(defconst agent-workflow-test-flows-roles '("builder" "reviewer" "tester" "investigator")
  "The roles they name, but user.")

(defun agent-workflow-test-flows--project (name)
  "A new git project NAME, its workflows those of tests/flows/workflows/."
  (let* ((dir (file-name-as-directory (make-temp-file (agent-workflow-test-tmp-file (concat "flows-" name)) t)))
         (project (file-name-as-directory (file-truename dir)))
         (workflows (expand-file-name ".agent-workflow/workflows/" project)))
    (let ((default-directory project))
      (should (eql 0 (process-file "git" nil nil nil "init" "-q" "-b" "main"))))
    (make-directory workflows t)
    (dolist (file (directory-files (expand-file-name "workflows" agent-workflow-test-flows) t "\\.yml\\'"))
      (copy-file file workflows))
    project))

(defun agent-workflow-test-flows--write (project &rest files)
  "FILES (a name, its text...) written in PROJECT's flows/: that folder."
  (let ((dir (expand-file-name "flows/" project)))
    (make-directory dir t)
    (cl-loop for (name text) on files by #'cddr
             do (with-temp-file (expand-file-name name dir) (insert text)))
    dir))

(defun agent-workflow-test-flows--said (text)
  "What's said of the flow a.yml, TEXT, beside another, b: (FLOW . PROBLEMS).
PROBLEMS (LEVEL LINE \"what\") each, those of a only."
  (let* ((project (agent-workflow-test-flows--project "said"))
         (read (agent-workflow-flows
                (agent-workflow-test-flows--write project "a.yml" text
                                                  "b.yml" "description: b\njobs:\n  one:\n    role: user\n")
                :roles '("builder" "reviewer") :code-steps t)))
    (cons (cdr (assoc "a" (car read)))
          (cl-loop for (level _ file line what) in (cdr read)
                   when (equal (file-name-nondirectory file) "a.yml") collect (list level line what)))))

(defun agent-workflow-test-flows--jobs (flow)
  "The jobs of FLOW: (NAME NEEDS ROLE-OR-WORKFLOW OUTCOMES) each."
  (mapcar (pcase-lambda (`(,name . ,job))
            (list name (plist-get job :needs) (or (plist-get job :role) (list (plist-get job :workflow)))
                  (plist-get job :outcomes)))
          (plist-get flow :jobs)))

;; ====== READ ======

(ert-deftest agent-workflow-flows/a-crew-s ()
  "Six flows, with no problem: their descriptions, jobs, needs, outcomes,
and the workflows they name, the project's."
  (pcase-let* ((project (agent-workflow-test-flows--project "crew"))
               (`(,flows . ,problems) (agent-workflow-flows agent-workflow-test-flows :project project
                                                            :roles agent-workflow-test-flows-roles)))
    (should-not problems)
    (should (equal (mapcar #'car flows) '("alert" "renovate" "review" "ticket" "verify" "workspace-change")))
    (cl-flet ((flow (name) (cdr (assoc name flows))))
      (should (equal (plist-get (flow "ticket") :description)
                     "A ticket's work in the code repositories, up to its merge request."))
      (should (equal (plist-get (flow "ticket") :file) (expand-file-name "ticket.yml" agent-workflow-test-flows)))
      (should (equal (agent-workflow-test-flows--jobs (flow "alert"))
                     '(("investigate" nil "investigator"
                        (("fix" flow ("ticket" "open")) ("verify" flow ("verify" "reproduce"))
                         ("both" flow ("ticket" "open") ("verify" "reproduce")) ("nothing" . end))))))
      (should (equal (agent-workflow-test-flows--jobs (flow "verify"))
                     '(("reproduce" nil "tester" (("done" . continue))))))
      (should (equal (agent-workflow-test-flows--jobs (flow "ticket"))
                     '(("open" nil "user" (("done" . continue)))
                       ("build" ("open") "builder" (("done" . continue)))
                       ("review" ("build") "reviewer" (("done" . continue)))
                       ("approve" ("review") "user" (("approved" . continue) ("changes" rerun "build")))
                       ("publish" ("approve") "reviewer"
                        (("published" flow ("ticket" "check")) ("conflict" rerun "build") ("red" rerun "build")))
                       ("check" nil "user" (("checked" flow ("ticket" "ready"))))
                       ("ready" nil "reviewer" (("done" . continue))))))
      (should (equal (agent-workflow-test-flows--jobs (flow "workspace-change"))
                     '(("build" nil "builder" (("done" . continue)))
                       ("review" ("build") "reviewer" (("ok" goto "merge") ("ask" . continue)))
                       ("decide" ("review") "user" (("approved" . continue) ("changes" rerun "build")))
                       ("merge" ("decide") "reviewer" (("done" . continue))))))
      (dolist (name '("review" "renovate"))
        (should (equal (agent-workflow-test-flows--jobs (flow name)) `((,name nil (,name) (("done" . continue))))))
        (should (equal (plist-get (flow name) :workflows)
                       (list (assoc name (agent-workflow-workflows project))))))
      (should (equal (mapcar #'car (plist-get (cdar (plist-get (flow "review") :workflows)) :jobs))
                     '("gather" "correctness" "security" "tests" "docs" "report" "talk" "publish"))))))

(ert-deftest agent-workflow-flows/no-folder-no-roles ()
  "No such folder: nothing.  No roles given: none checked; an empty list of
them: every one unknown, but user."
  (should-not (agent-workflow-flows "/nowhere/at/all/"))
  (let ((dir (agent-workflow-test-flows--write (agent-workflow-test-flows--project "roles")
                                               "a.yml" "description: a\njobs:\n  x:\n    role: whoever\n  y:\n    role: user\n")))
    (should-not (cdr (agent-workflow-flows dir)))
    (should (equal (mapcar (lambda (problem) (nth 4 problem)) (cdr (agent-workflow-flows dir :roles nil)))
                   '("role whoever: no such role (user)")))))

(ert-deftest agent-workflow-flows/its-parts ()
  "The parts of an agent's step, in their file's order, their regexps as the
file says them; none for a job without."
  (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said "description: a
jobs:
  x:
    role: builder
    parts:
      suite: \"tests/run\\\\.sh all\"
      merge: '^git merge '
  y:
    needs: x
    role: user
")))
    (should-not said)
    (should (equal (mapcar (lambda (job) (plist-get (cdr job) :parts)) (plist-get flow :jobs))
                   '((("suite" . "tests/run\\.sh all") ("merge" . "^git merge ")) nil)))))

;; ====== CHECKED ======

(ert-deftest agent-workflow-flows/errors-leave-it-out ()
  "Each error names its line, and leaves the flow out."
  (dolist (case
           '(("    role: nobody\n" (4 "role nobody: no such role (builder, reviewer, user)"))
             ("    role: [builder]\n" (4 "role (\"builder\"): a role's name, or user"))
             ("    role: builder\n    needs: z\n" (5 "needs z: no such job (x)"))
             ("    role: builder\n    needs: x\n" (5 "needs x: its own job"))
             ("    role: builder\n    needs: y\n  y:\n    role: user\n    needs: x\n" (5 "needs go round: x → y → x"))
             ("    role: builder\n    outcomes:\n      no: rerun z\n" (6 "no: rerun z: no such job (x)"))
             ("    role: builder\n    outcomes:\n      no: rerun y\n  y:\n    role: user\n"
              (6 "no: rerun y: not a job x needs (directly or not): it isn't before it"))
             ("    role: builder\n    outcomes:\n      ok: goto z\n" (6 "ok: goto z: no such job (x)"))
             ("    role: builder\n    outcomes:\n      ok: goto x\n"
              (6 "ok: goto x: it doesn't need x (directly or not): it isn't after it"))
             ("    role: builder\n  y:\n    role: user\n    needs: x\n    outcomes:\n      ok: goto x\n"
              (9 "ok: goto x: it doesn't need y (directly or not): it isn't after it"))
             ("    role: builder\n    outcomes:\n      ok: flow c\n" (6 "ok: flow c: no such flow (a, b)"))
             ("    role: builder\n    outcomes:\n      ok: flow b two\n" (6 "ok: flow b two: b has no job two (one)"))
             ("    role: builder\n    outcomes:\n      ok:\n        - flow b\n        - flow c\n"
              (8 "ok: flow c: no such flow (a, b)"))
             ("    role: builder\n    outcomes:\n      ok: [flow b, end]\n"
              (6 "ok (\"flow b\" \"end\"): a list only of flow NAME, or flow NAME JOB"))
             ("    role: builder\n    outcomes:\n      ok: later\n"
              (6 "ok later: continue, rerun JOB, goto JOB, flow NAME, flow NAME JOB, or end"))
             ("    role: builder\n    outcomes:\n      OK: end\n"
              (6 "outcome OK: a lowercase letter, then lowercase letters, digits or -"))
             ("    role: builder\n    outcomes: end\n"
              (5 "outcomes: each an outcome, then what it does (continue, rerun JOB, goto JOB, flow NAME, flow NAME JOB, or end)"))
             ("    role: builder\n    approve: true\n"
              (5 "approve: not in a flow: a job takes one of role:, workflow:, uses: and run:, and needs:, outcomes:, parts:, with:, holds:, runs-on: and batch:"))
             ("    role: builder\n    if: (always)\n"
              (5 "if: not in a flow: a job takes one of role:, workflow:, uses: and run:, and needs:, outcomes:, parts:, with:, holds:, runs-on: and batch:"))
             ("    role: builder\n    steps:\n      - run: x\n"
              (5 "steps: not in a flow: a job takes one of role:, workflow:, uses: and run:, and needs:, outcomes:, parts:, with:, holds:, runs-on: and batch:"))
             ("    role: builder\n    parts:\n      suite: \"make test\"\n      merge: \"git \\\\(merge\"\n"
              (7 "part merge: git \\(merge: not a regexp: Unmatched ( or \\("))
             ("    role: builder\n    parts:\n      suite: \"x*\"\n" (6 "part suite: x*: it matches any command"))
             ("    role: builder\n    parts:\n      suite: 3\n" (6 "part suite: 3: a regexp, in quotes"))
             ("    role: builder\n    parts:\n      The suite: x\n"
              (6 "part The suite: a lowercase letter, then lowercase letters, digits or -"))
             ("    role: builder\n    parts:\n      x: make\n"
              (6 "part x: its step's own name: that's what it's called before its first part"))
             ("    role: builder\n    parts: [make]\n"
              (5 "parts: each a name, then the regexp of the commands that are it"))
             ("    role: user\n    parts:\n      suite: make\n"
              (5 "parts: only of an agent's step (role: NAME): its commands say them"))
             ("    workflow: review\n    parts:\n      suite: make\n"
              (5 "parts: only of an agent's step (role: NAME): its commands say them"))
             ("    needs: y\n  y:\n    role: user\n"
              (3 "job x: whose step it is (role: NAME, role: user), its workflow (workflow: NAME), or what code does (uses: merge, run: COMMAND)"))
             ("    role: builder\n    workflow: review\n" (3 "job x: role: and workflow:: only one of role:, workflow:, uses: and run:"))
             ("    workflow: broken\n" (4 "workflow broken: no such workflow (bugfix, feature, quick, renovate, review)"))))
    (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said (concat "description: a\njobs:\n  x:\n" (car case)))))
      (ert-info ((car case) :prefix "job x: ")
        (should-not flow)
        (should (member (cons 'error (cadr case)) said)))))
  (dolist (case '(("description: a\n" (1 "no jobs: a flow's steps are its jobs (jobs: ...)"))
                  ("- a list\n" (1 "not a flow: its keys (name, description, jobs) and their values"))
                  ("name: other\ndescription: a\njobs:\n  x:\n    role: user\n"
                   (1 "its name is other, its file's a: they must agree"))))
    (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said (car case))))
      (should-not flow)
      (should (equal said (list (cons 'error (cadr case))))))))

(ert-deftest agent-workflow-flows/warnings-keep-it ()
  "No description, an unknown key, a step continue leads to several from:
warned about, the flow kept."
  (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said "budget: 3
jobs:
  x:
    role: builder
    colour: red
  y:
    needs: x
    role: user
  z:
    needs: [x, y]
    role: reviewer
")))
    (should flow)
    (should (equal said '((warning 1 "unknown key budget: ignored (name, description, jobs)")
                          (warning 1 "no description: say which issues it's for (description: ...)")
                          (warning 3 "done: continue: several jobs need x (y, z): say which (goto JOB)")
                          (warning 5 "unknown key colour: ignored (role, workflow, uses, run, with, holds, runs-on, batch, needs, outcomes, parts)"))))))

(ert-deftest agent-workflow-flows/another-s-errors-its-own ()
  "A flow that isn't YAML, and a workflow with errors, are said once where
they are: a flow leading to that flow is kept, one naming that workflow
left out."
  (let* ((project (agent-workflow-test-flows--project "broken"))
         (dir (agent-workflow-test-flows--write
               project "a.yml" "description: a\njobs:\n  x:\n    role: user\n    outcomes:\n      ok: flow bad there\n"
               "bad.yml" "jobs:\n  a:\n    role: x\n  bad\n"
               "c.yml" "description: c\njobs:\n  x:\n    workflow: broken\n")))
    (with-temp-file (expand-file-name ".agent-workflow/workflows/broken.yml" project)
      (insert "description: x\njobs:\n  x:\n    agent: nobody\n"))
    (pcase-let ((`(,flows . ,problems) (agent-workflow-flows dir)))
      (should (equal (mapcar #'car flows) '("a")))
      (should (equal (mapcar (lambda (problem) (file-name-nondirectory (nth 2 problem))) problems) '("bad.yml" "c.yml")))
      (should (string-prefix-p "not YAML: " (nth 4 (car problems))))
      (should (equal (nthcdr 3 (cadr problems))
                     '(4 "workflow broken: its file has errors (agent-workflow check lists them)"))))))

;; ====== STEPS THAT CODE DOES ======

(defconst agent-workflow-test-flows--code "description: a
jobs:
  build:
    role: builder
  review:
    needs: build
    role: reviewer
    outcomes:
      approved: continue
      changes: rerun build
  publish:
    needs: review
    run: scripts/publish.sh
    outcomes:
      done: continue
      failed: rerun build
  merge:
    needs: publish
    uses: merge
    with:
      suite: tests/run.sh all
    outcomes:
      done: end
      failed: rerun build
"
  "A flow whose last two steps, a command and a merge, code does.")

(ert-deftest agent-workflow-flows/what-code-does ()
  "A command's job and a merge's: their kind, command, suite and outcomes;
an agent's has none of them."
  (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said agent-workflow-test-flows--code)))
    (should-not said)
    (should (equal (mapcar (pcase-lambda (`(,name . ,job))
                             (cons name (mapcar (lambda (key) (plist-get job key)) '(:role :kind :command :suite :outcomes))))
                           (plist-get flow :jobs))
                   '(("build" "builder" nil nil nil (("done" . continue)))
                     ("review" "reviewer" nil nil nil (("approved" . continue) ("changes" rerun "build")))
                     ("publish" nil run "scripts/publish.sh" nil (("done" . continue) ("failed" rerun "build")))
                     ("merge" nil merge nil "tests/run.sh all" (("done" . end) ("failed" rerun "build"))))))))

(ert-deftest agent-workflow-flows/what-code-does-unsaid ()
  "No suite: none; no outcomes: done goes on, failed isn't there (yours);
done unsaid goes on all the same.  A command keeps no line's end."
  (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said "description: a
jobs:
  build:
    role: builder
  publish:
    needs: build
    run: |
      scripts/publish.sh --all
    outcomes:
      failed: rerun build
  merge:
    needs: publish
    uses: merge
")))
    (should-not said)
    (should (equal (mapcar (lambda (job) (mapcar (lambda (key) (plist-get (cdr job) key)) '(:kind :command :suite :outcomes)))
                           (cdr (plist-get flow :jobs)))
                   '((run "scripts/publish.sh --all" nil (("done" . continue) ("failed" rerun "build")))
                     (merge nil nil (("done" . continue))))))))

(ert-deftest agent-workflow-flows/what-code-does-wrong ()
  "Each mistake in such a job names it and its line, says what's allowed,
and leaves the flow out."
  (dolist (case
           '(("    role: builder\n    uses: merge\n"
              (6 "job x: role: and uses:: only one of role:, workflow:, uses: and run:"))
             ("    workflow: review\n    run: make\n"
              (6 "job x: workflow: and run:: only one of role:, workflow:, uses: and run:"))
             ("    uses: merge\n    run: make\n"
              (6 "job x: uses: and run:: only one of role:, workflow:, uses: and run:"))
             ("    outcomes:\n      done: end\n"
              (6 "job x: whose step it is (role: NAME, role: user), its workflow (workflow: NAME), or what code does (uses: merge, run: COMMAND)"))
             ("    uses: push\n" (8 "job x: uses push: only merge"))
             ("    uses: [merge]\n" (8 "job x: uses (\"merge\"): only merge"))
             ("    uses: merge\n    with:\n      suit: make test\n" (10 "job x: with: unknown key suit: only suite and repositories"))
             ("    uses: merge\n    with: make test\n" (9 "job x: with: its suite (suite: make test), its repositories, or both"))
             ("    uses: merge\n    with:\n      suite: ''\n"
              (10 "job x: suite: one command, on one line (make test); several go in a script"))
             ("    run: make\n    with:\n      suite: make test\n" (9 "job x: with: only for uses: merge"))
             ("    role: builder\n    with:\n      suite: make test\n" (9 "job x: with: only for uses: merge"))
             ("    run: ''\n" (8 "job x: run: one command, on one line (make test); several go in a script"))
             ("    run:\n" (8 "job x: run: one command, on one line (make test); several go in a script"))
             ("    run: |\n      make\n      make test\n"
              (8 "job x: run: one command, on one line (make test); several go in a script"))
             ("    run: make\n    outcomes:\n      done: end\n      red: rerun build\n"
              (11 "job x: outcome red: only done and failed (uses: and run: have no other)"))
             ("    uses: merge\n    outcomes:\n      merged: end\n"
              (10 "job x: outcome merged: only done and failed (uses: and run: have no other)"))
             ("    run: make\n    parts:\n      suite: make\n"
              (9 "parts: only of an agent's step (role: NAME): its commands say them"))
             ("    run: make\n    steps:\n      - run: x\n"
              (9 "steps: not in a flow: a job takes one of role:, workflow:, uses: and run:, and needs:, outcomes:, parts:, with:, holds:, runs-on: and batch:"))
             ("    run: make\n    outcomes:\n      done: flow a x\n"
              (10 "done: flow a x: a's x is a step that code does: no issue starts there"))))
    (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said
                                   (concat "description: a\njobs:\n  build:\n    role: builder\n    outcomes: {done: goto x}\n  x:\n"
                                           "    needs: build\n" (car case)))))
      (ert-info ((car case) :prefix "job x: ")
        (should-not flow)
        (should (equal said (list (cons 'error (cadr case))))))))
  (pcase-let ((`(,flow . ,said) (agent-workflow-test-flows--said "description: a\njobs:\n  x:\n    uses: merge\n")))
    (should-not flow)
    (should (equal said '((error 3 "job x: uses: it needs a job before it (needs: JOB): no issue starts at a step that code does"))))))

(ert-deftest agent-workflow-flows/what-code-does-not-known ()
  "To a reader that doesn't say it knows such steps, one from before them,
each is an error, and the flow is left out; its other flows read as ever."
  (let ((dir (agent-workflow-test-flows--write
              (agent-workflow-test-flows--project "older") "a.yml" agent-workflow-test-flows--code
              "b.yml" "description: b\njobs:\n  one:\n    role: user\n")))
    (pcase-let ((`(,flows . ,problems) (agent-workflow-flows dir :roles '("builder" "reviewer"))))
      (should (equal (mapcar #'car flows) '("b")))
      (should (equal (mapcar (lambda (problem) (list (nth 0 problem) (nth 3 problem) (nth 4 problem))) problems)
                     (cl-loop for (line job key) in '((13 "publish" "run") (19 "merge" "uses"))
                              collect (list 'error line (format "job %s: %s: a step that code does: the package that reads this flow (agent-workspace, say) is too old to follow it; update it"
                                                                job key))))))))

;; ====== WHAT A STEP HOLDS ======

(defun agent-workflow-test-flows--holding (keys &rest options)
  "The flow a, its job x after build, KEYS its other lines: (JOB . PROBLEMS).
JOB is x as read, nil if its flow is left out; PROBLEMS (LEVEL LINE
\"what\") each.  OPTIONS: `agent-workflow-flows'' own."
  (pcase-let ((`(,flows . ,problems)
               (apply #'agent-workflow-flows
                      (agent-workflow-test-flows--write
                       (agent-workflow-test-flows--project "holds") "a.yml"
                       (concat "description: a\njobs:\n  build:\n    role: builder\n  x:\n    needs: build\n" keys))
                      (append options '(:code-steps t)))))
    (cons (cdr (assoc "x" (plist-get (cdr (assoc "a" flows)) :jobs)))
          (mapcar (lambda (problem) (list (nth 0 problem) (nth 3 problem) (nth 4 problem))) problems))))

(ert-deftest agent-workflow-flows/holds ()
  "The repositories a merge or a command holds, however they're written, each
once; a job without holds: has no :holds."
  (dolist (does '("    uses: merge\n" "    run: make\n"))
    (pcase-dolist (`(,holds . ,names)
                   '(("    holds: [project, lib]\n" "project" "lib")
                     ("    holds:\n      - lib\n      - project\n" "lib" "project")
                     ("    holds: lib\n" "lib")
                     ("    holds: project\n" "project")
                     ("    holds: [lib, My_lib.el, lib]\n" "lib" "My_lib.el")))
      (ert-info ((concat does holds) :prefix "job x: ")
        (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding
                                      (concat does holds) :repositories '("lib" "My_lib.el"))))
          (should-not said)
          (should (equal (plist-get job :holds) names)))))
    (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding does :repositories '("lib"))))
      (should-not said)
      (should job)
      (should-not (plist-member job :holds)))))

(ert-deftest agent-workflow-flows/holds-one-there-is ()
  "Told the repositories there are, another is an error at its line, that
lists them, project always one; not told, none is checked."
  (let ((listed "    run: make\n    holds:\n      - project\n      - lib\n      - other\n"))
    (should (equal (agent-workflow-test-flows--holding listed :repositories '("lib" "ui"))
                   '(nil (error 11 "job x: holds other: no such repository (project, lib, ui)"))))
    (should (equal (agent-workflow-test-flows--holding "    uses: merge\n    holds: [project, other]\n" :repositories nil)
                   '(nil (error 8 "job x: holds other: no such repository (project)"))))
    (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding listed)))
      (should-not said)
      (should (equal (plist-get job :holds) '("project" "lib" "other"))))))

(ert-deftest agent-workflow-flows/holds-wrong ()
  "Each mistake in holds: is an error at its line, and leaves the flow out,
whether the repositories are known or not."
  (dolist (case
           '(("    role: builder\n    holds: project\n"
              (8 "holds: only of a step that code does (uses: merge, run: COMMAND)"))
             ("    role: user\n    holds: [project]\n"
              (8 "holds: only of a step that code does (uses: merge, run: COMMAND)"))
             ("    workflow: review\n    holds: project\n"
              (8 "holds: only of a step that code does (uses: merge, run: COMMAND)"))
             ("    run: make\n    holds: []\n"
              (8 "job x: holds: empty: project, or a repository's name, or a list of them"))
             ("    run: make\n    holds:\n"
              (8 "job x: holds: empty: project, or a repository's name, or a list of them"))
             ("    uses: merge\n    holds: 3\n"
              (8 "job x: holds 3: project, or a repository's name (its folder's, no path)"))
             ("    uses: merge\n    holds: ''\n"
              (8 "job x: holds : project, or a repository's name (its folder's, no path)"))
             ("    run: make\n    holds:\n      - project\n      - ~/dev/lib\n"
              (10 "job x: holds ~/dev/lib: project, or a repository's name (its folder's, no path)"))
             ("    run: make\n    holds:\n      - project\n      - true\n"
              (10 "job x: holds true: project, or a repository's name (its folder's, no path)"))
             ("    run: make\n    holds:\n      lib: project\n"
              (8 "job x: holds (\"lib\" . \"project\"): project, or a repository's name (its folder's, no path)"))))
    (dolist (options '(nil (:repositories ("lib"))))
      (ert-info ((car case) :prefix "job x: ")
        (should (equal (apply #'agent-workflow-test-flows--holding (car case) options)
                       (list nil (cons 'error (cadr case)))))))))

(ert-deftest agent-workflow-flows/holds-changed ()
  "A command may hold what the issue changed, alone or beside names: the word
passed on, whatever repositories there are, even one of that name."
  (pcase-dolist (`(,holds . ,names)
                 '(("changed" "changed")
                   ("[project, changed, lib, changed]" "project" "changed" "lib")))
    (dolist (options '(nil (:repositories ("lib")) (:repositories ("lib" "changed"))))
      (ert-info ((format "%s, %S" holds options))
        (pcase-let ((`(,job . ,said) (apply #'agent-workflow-test-flows--holding
                                            (format "    run: make\n    holds: %s\n" holds) :holds-changed t options)))
          (should-not said)
          (should (equal (plist-get job :holds) names)))))))

(ert-deftest agent-workflow-flows/holds-changed-wrong ()
  "On a merge, on a step no code does, and to a reader that doesn't say it
knows it, an error at its line: never taken for a repository of that name.
Said once to one from before the steps that code does."
  (pcase-dolist (`(,keys ,options . ,error)
                 '(("    uses: merge\n    holds: changed\n" (:holds-changed t)
                    8 "job x: holds changed: only of a command (run: COMMAND): a merge finds the repositories it changes itself")
                   ("    uses: merge\n    holds:\n      - project\n      - changed\n" (:holds-changed t)
                    10 "job x: holds changed: only of a command (run: COMMAND): a merge finds the repositories it changes itself")
                   ("    role: builder\n    holds: changed\n" (:holds-changed t)
                    8 "holds: only of a step that code does (uses: merge, run: COMMAND)")
                   ("    run: make\n    holds: [project, changed]\n" (:repositories ("changed"))
                    8 "job x: holds changed: the package that reads this flow (agent-workspace, say) is too old to find them; update it")))
    (ert-info (keys)
      (should (equal (apply #'agent-workflow-test-flows--holding keys options) (list nil (cons 'error error))))))
  (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding "    run: make\n    holds: changed\n" :code-steps nil)))
    (should-not job)
    (should (length= said 1))
    (should (string-prefix-p "job x: run: a step that code does" (nth 2 (car said))))))

;; ====== WHAT A MERGE MERGES TOO ======

(defun agent-workflow-test-flows--merging (repositories &rest options)
  "What x, a merge with REPOSITORIES (its lines), reads: (JOB . PROBLEMS).
Its reader merges them, and has lib and docs.  OPTIONS come first."
  (apply #'agent-workflow-test-flows--holding
         (concat "    uses: merge\n    with:\n      suite: make all\n      repositories:" repositories)
         (append options '(:merge-repositories t :repositories ("lib" "docs")))))

(ert-deftest agent-workflow-flows/merges-repositories ()
  "The repositories a merge merges too, in order, each its command or none,
its own suite beside them; a merge that names none has none."
  (pcase-dolist (`(,repositories . ,read)
                 '(("\n        lib: make test\n        docs:\n" ("lib" . "make test") ("docs"))
                   ("\n        docs: ~\n" ("docs"))
                   (" {lib: ' make test '}\n" ("lib" . "make test"))))
    (ert-info (repositories)
      (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--merging repositories)))
        (should-not said)
        (should (equal (plist-get job :suite) "make all"))
        (should (equal (plist-get job :repositories) read)))))
  (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding "    uses: merge\n" :merge-repositories t)))
    (should-not said)
    (should (eq (plist-get job :kind) 'merge))
    (should-not (plist-get job :repositories)))
  ;; No list of those there are: any name.
  (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--merging "\n        other:\n" :repositories 'any)))
    (should-not said)
    (should (equal (plist-get job :repositories) '(("other"))))))

(ert-deftest agent-workflow-flows/merges-repositories-wrong ()
  "Each mistake in them is an error at its line, and leaves the flow out."
  (pcase-dolist (`(,repositories . ,error)
                 '(("\n        lib:\n        other: make\n"
                    12 "job x: repositories other: no such repository (lib, docs)")
                   ("\n        project: make\n"
                    11 "job x: repositories project: it's merged already, its tests are suite: (suite: make test)")
                   ("\n        ~/dev/lib: make\n"
                    11 "job x: repositories ~/dev/lib: a repository's name (its folder's, no path)")
                   ("\n        lib: ''\n"
                    11 "job x: repositories lib: one command, on one line (make test); several go in a script")
                   ("\n        lib: [make, test]\n"
                    11 "job x: repositories lib: one command, on one line (make test); several go in a script")
                   ("\n"
                    10 "job x: repositories: each a repository's name, then the command that tests it, or nothing (lib: make test)")
                   (" [lib, docs]\n"
                    10 "job x: repositories: each a repository's name, then the command that tests it, or nothing (lib: make test)")))
    (ert-info (repositories)
      (should (equal (agent-workflow-test-flows--merging repositories) (list nil (cons 'error error)))))))

(ert-deftest agent-workflow-flows/merges-repositories-not-known ()
  "To a reader that doesn't say it merges them, they're an error, said once
to one from before the steps that code does."
  (should (equal (agent-workflow-test-flows--merging "\n        lib: make test\n" :merge-repositories nil)
                 '(nil (error 10 "job x: repositories: the package that reads this flow (agent-workspace, say) is too old to merge them; update it"))))
  (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--merging "\n        lib:\n" :code-steps nil :merge-repositories nil)))
    (should-not job)
    (should (length= said 1))
    (should (string-prefix-p "job x: uses: a step that code does" (nth 2 (car said))))))

;; ====== ON WHICH MACHINE ======

(ert-deftest agent-workflow-flows/runs-on ()
  "The label a command, or a merge's suite, runs on; none without runs-on:.
A merge with no command to run there is warned about."
  (pcase-dolist (`(,keys . ,label)
                 '(("    run: make\n    runs-on: heavy\n" . "heavy")
                   ("    runs-on: 'Linux_6.1-x'\n    uses: merge\n    with:\n      suite: make\n" . "Linux_6.1-x")
                   ("    uses: merge\n    runs-on: heavy\n    with:\n      repositories:\n        lib: make\n" . "heavy")
                   ("    run: make\n")))
    (ert-info (keys)
      (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding keys :runs-on t :merge-repositories t)))
        (should-not said)
        (should job)
        (should (equal (plist-get job :runs-on) label)))))
  (dolist (with '("" "    with:\n      repositories:\n        lib:\n"))
    (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding
                                  (concat "    uses: merge\n    runs-on: heavy\n" with) :runs-on t :merge-repositories t)))
      (should (equal (plist-get job :runs-on) "heavy"))
      (should (equal said '((warning 8 "job x: runs-on: this merge has no command to run there (with: its suite)")))))))

(ert-deftest agent-workflow-flows/runs-on-wrong ()
  "Of another step, or not one label: an error at its line, its flow left out."
  (let ((only "runs-on: only of a step that code does (uses: merge, run: COMMAND)")
        (label "job x: runs-on %s: one machine's label (heavy): letters, digits, ., _ and -"))
    (pcase-dolist (`(,keys . ,error)
                   `(("    role: builder\n    runs-on: heavy\n" . ,only)
                     ("    role: user\n    runs-on: heavy\n" . ,only)
                     ("    workflow: review\n    runs-on: heavy\n" . ,only)
                     ("    run: make\n    runs-on: [heavy, linux]\n" . ,(format label "(\"heavy\" \"linux\")"))
                     ("    run: make\n    runs-on: 3\n" . ,(format label "3"))
                     ("    run: make\n    runs-on: ''\n" . ,(format label ""))
                     ("    run: make\n    runs-on: a b\n" . ,(format label "a b"))
                     ("    run: make\n    runs-on: --on\n" . ,(format label "--on"))))
      (ert-info (keys)
        (should (equal (agent-workflow-test-flows--holding keys :runs-on t) (list nil (list 'error 8 error))))))))

(ert-deftest agent-workflow-flows/runs-on-not-known ()
  "To a reader that doesn't say it knows it, it's an error: never ignored.
Said once to one from before the steps that code does."
  (let ((keys "    run: make\n    runs-on: heavy\n"))
    (should (equal (agent-workflow-test-flows--holding keys)
                   '(nil (error 8 "job x: runs-on: the package that reads this flow (agent-workspace, say) is too old to run it on another machine; update it"))))
    (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding keys :code-steps nil)))
      (should-not job)
      (should (length= said 1))
      (should (string-prefix-p "job x: run: a step that code does" (nth 2 (car said)))))))

;; ====== FOR HOW MANY ISSUES ======

(ert-deftest agent-workflow-flows/batch ()
  "How many issues a command runs once for, or a merge's suite, on any machine;
none without it."
  (pcase-dolist (`(,keys . ,batch)
                 '(("    run: make\n    batch: 4\n" . 4)
                   ("    batch: 1\n    run: make\n" . 1)
                   ("    run: make\n    holds: lib\n    runs-on: heavy\n    batch: 12\n" . 12)
                   ("    uses: merge\n    batch: 4\n    with:\n      suite: make\n" . 4)
                   ("    uses: merge\n    batch: 2\n" . 2)
                   ("    run: make\n")))
    (ert-info (keys)
      (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding keys :batch t :runs-on t)))
        (should-not said)
        (should job)
        (should (equal (plist-get job :batch) batch))
        (should (eq (and (plist-member job :batch) t) (and batch t)))))))

(ert-deftest agent-workflow-flows/batch-wrong ()
  "Of an agent's step, a merge in several repositories, or no whole number
above 0: an error at its line, its flow left out."
  (let ((only "batch: only of a step that code does (uses: merge, run: COMMAND)")
        (number "job x: batch %s: how many issues it runs for at once, at most: a whole number above 0"))
    (pcase-dolist (`(,keys . ,error)
                   `(("    role: builder\n    batch: 4\n" . ,only)
                     ("    role: user\n    batch: 4\n" . ,only)
                     ("    workflow: review\n    batch: 4\n" . ,only)
                     ("    uses: merge\n    batch: 4\n    with:\n      repositories:\n        lib: make\n"
                      . "job x: batch: not of a merge with repositories: it merges one issue's branches at a time")
                     ("    uses: merge\n    batch: 0\n" . ,(format number "0"))
                     ("    run: make\n    batch: 0\n" . ,(format number "0"))
                     ("    run: make\n    batch: -2\n" . ,(format number "-2"))
                     ("    run: make\n    batch: 2.5\n" . ,(format number "2.5"))
                     ("    run: make\n    batch: '4'\n" . ,(format number "4"))
                     ("    run: make\n    batch: true\n" . ,(format number "true"))
                     ("    run: make\n    batch: [4]\n" . ,(format number "(4)"))))
      (ert-info (keys)
        (should (equal (agent-workflow-test-flows--holding keys :batch t :merge-repositories t) (list nil (list 'error 8 error))))))
    (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding "    run: make\n    batch:\n" :batch t)))
      (should-not job)
      (should (length= said 1))
      (should (string-search "a whole number above 0" (nth 2 (car said)))))))

(ert-deftest agent-workflow-flows/batch-not-known ()
  "To a reader that doesn't say it knows it, it's an error: never ignored.
Said once to one from before the steps that code does."
  (let ((keys "    run: make\n    batch: 4\n"))
    (should (equal (agent-workflow-test-flows--holding keys)
                   '(nil (error 8 "job x: batch: the package that reads this flow (agent-workspace, say) is too old to do a step for several issues at once; update it"))))
    (pcase-let ((`(,job . ,said) (agent-workflow-test-flows--holding keys :code-steps nil)))
      (should-not job)
      (should (length= said 1))
      (should (string-prefix-p "job x: run: a step that code does" (nth 2 (car said)))))))

;; ====== NOT A WORKFLOW ======

(ert-deftest agent-workflow-flows/only-in-a-flow ()
  "role:, goto, flow and end in a workflow: errors saying they're a flow's,
at their line, nothing else said of them."
  (cl-flet ((said (text)
              (pcase-let ((`(,workflow . ,problems)
                           (agent-workflow-workflow-read (agent-workflow-test-file "flows/w.yml" text))))
                (should-not workflow)
                (mapcar (lambda (problem) (list (nth 0 problem) (nth 3 problem) (nth 4 problem))) problems))))
    (let ((role "role builder: only in a flow, which nothing runs; a workflow's step is agent:, run:, elisp:, uses: or ask:"))
      (should (equal (said "description: x\njobs:\n  a:\n    role: builder\n") `((error 4 ,role))))
      (should (equal (said "description: x\njobs:\n  a:\n    steps:\n      - role: builder\n") `((error 5 ,role)))))
    (should (equal (said "description: x
jobs:
  a:
    run: echo
    outcomes:
      one: goto b
      two: flow ticket check
      three: [flow ticket, flow verify]
      four: end
  b:
    needs: a
    run: echo
")
                   (cl-loop for (line . what) in '((6 . "one goto b") (7 . "two flow ticket check")
                                                   (8 . "three flow ticket, flow verify") (9 . "four end"))
                            collect (list 'error line
                                          (concat what ": only in a flow, which nothing runs; in a workflow: continue, or rerun JOB")))))))

(ert-deftest agent-workflow-flows/none-runs ()
  "A flow asked to run is refused, saying it's one: on an issue, by its
label, on a task, on no ticket, a dry run; one read from a folder of its
own, or put among the project's workflows.  It isn't among the workflows."
  (agent-workflow-test-awr "flows"
    (let ((said "\\`%s is a flow, not a workflow (.*%s\\.yml): .*nothing runs it\\'")
          (one (agent-workflow-test-awr--issue project "One")))
      (agent-workflow-flows (agent-workflow-test-flows--write project "ticket.yml" "description: x\njobs:\n  a:\n    role: user\n"))
      (let ((file (expand-file-name ".agent-workflow/workflows/stray.yml" project)))
        (make-directory (file-name-directory file) t)
        (with-temp-file file (insert "description: x\njobs:\n  a:\n    role: user\n")))
      (dolist (name '("ticket" "stray"))
        (should-not (assoc name (agent-workflow-workflows project)))
        (let ((said (format said name name))
              (labelled (agent-workflow-test-awr--issue project name)))
          (agent-workflow-test--issue-set project labelled :labels (list (concat "workflow:" name)))
          (dolist (run (list (lambda () (agent-workflow-start-run project one :workflow name))
                             (lambda () (agent-workflow-start-run project labelled))
                             (lambda () (agent-workflow-start-task-run project "Do it" :workflow name))
                             (lambda () (agent-workflow-start-workflow-run project name))
                             (lambda () (let ((default-directory project)) (agent-workflow-dry-run name nil "" "")))
                             (lambda () (agent-workflow--request-dry-run project (list :workflow name)))))
            (should (string-match-p said (cadr (should-error (funcall run) :type 'user-error)))))))
      (should-not (agent-workflow-runs-of project))
      ;; Its file gone, there's no such flow.
      (delete-file (expand-file-name "flows/ticket.yml" project))
      (should (string-prefix-p "No workflow ticket" (cadr (should-error (agent-workflow-start-workflow-run project "ticket")
                                                                        :type 'user-error)))))))

(provide 'agent-workflow-flows-tests)

;;; agent-workflow-flows-tests.el ends here
