;;; agent-workflow-runs-tests.el --- Tests for Agent workflow: runs  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-runs.el, with tracker.el and request.el: runs on
;; issues of a throwaway project (the test tracker's), their jobs in
;; order, an agent step ended by its agent's done (stand-in sessions,
;; examples/agent-workspace/stand-in.el), a turn without it waiting for you;
;; an if skipping a job; refused, queued while blocked, the queue's order;
;; the journal, state.json, and what's written on the issue.

;;; Code:

(require 'agent-workflow-test-helper)

;; ====== A RUN ======

(ert-deftest agent-workflow-runs/a-run ()
  "Its jobs in order: build's agent, its first message filled in; its turn
ending without done, the run waits; done, the next job (an if not holding:
skipped), told what build said; every job done, the run is. Its journal,
its state.json, its workflow as it started; on the issue: in progress, its
job running in its summary, its notes (the test tracker's)."
  (agent-workflow-test-awr "run"
    (let* ((issue (agent-workflow-test-awr--issue project "Lexer escapes"))
           (run (agent-workflow-start-run project issue)))
      (should (equal (agent-workflow-run-name run) (concat issue " · feature")))
      (should (eq (agent-workflow-run-state run) 'queued))
      (should (file-exists-p (expand-file-name "workflow.yml" (agent-workflow-run-dir run))))
      (should (string-suffix-p (format ".agent-shell/agent-workflow/runs/%s/1/" issue) (agent-workflow-run-dir run)))
      ;; build: its agent, in progress.
      (let ((build (agent-workflow-test-awr--agent run "build")))
        (should build)
        (should (eq (agent-workflow-run-state run) 'running))
        (should (equal (agent-workflow-agent-name build) (concat issue " · build")))
        (let ((shown (agent-workflow-test-awr--shown project issue)))
          (should (equal (plist-get shown :status) "in_progress"))
          (should (equal (plist-get (plist-get shown :summary) :running) "build")))
        ;; The stand-in answers and ends its turn, without done: it waits.
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'waiting))))
        (should (equal (agent-workflow-run-why run) "build: its agent ended its turn without saying it's done"))
        ;; Its log's hint: what answers it (not continue: nothing was interrupted).
        (should (string-suffix-p (format "waits for you: build: its agent ended its turn without saying it's done → agent-workflow back %s build NOTE (its step again), or cancel %s"
                                         issue issue)
                                 (seq-find (lambda (line) (string-match-p "waits for you" line))
                                           (agent-workflow-log-lines run))))
        ;; Done now: build's over, its agent stopped; docs skipped; review starts.
        (should (equal (cdr (agent-workflow-done build nil "Built it, with its tests."))
                       (list "build" "done")))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'done))))
        (should-not (buffer-live-p (agent-workflow-agent-buffer build)))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "docs") 'skipped)))))
      (let ((review (agent-workflow-test-awr--agent run "review")))
        ;; Its first message, what build said filled in.
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt) (string-match-p (concat "\\`Review " (regexp-quote issue)
                                                                               "\\. The builder said: Built it, with its tests\\.")
                                                                       prompt))
                                      (agent-workflow-test-awr--prompts "run")))))
        (should (equal (cadr (should-error (agent-workflow-done review "maybe" "") :type 'user-error))
                       "Outcome maybe: not one of done, approved, changes"))
        (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'waiting)))
        (agent-workflow-done review "approved" "Fine.")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))
      (should (equal (agent-workflow-test-awr--journal run)
                     '("run-started" "job-started" "state" "step-starting" "step-started" "waiting" "state"
                       "step-ended" "state" "job-done" "job-skipped" "job-started" "step-starting" "step-started"
                       "waiting" "state" "step-ended" "state" "job-done" "branch-deleted" "state" "run-done")))
      (let ((state (with-temp-buffer
                     (insert-file-contents (expand-file-name "state.json" (agent-workflow-run-dir run)))
                     (json-parse-buffer :object-type 'plist :array-type 'list))))
        (should (equal (plist-get state :state) "done"))
        (should (equal (mapcar (lambda (job) (plist-get job :status)) (plist-get state :jobs))
                       '("done" "skipped" "done"))))
      (let ((shown (agent-workflow-test-awr--shown project issue)))
        (should (equal (plist-get shown :summary)
                       (list :workflow "feature" :run 1 :state "done"
                             :jobs '(("build" . "done") ("docs" . "skipped") ("review" . "done"))
                             :running nil)))
        (should (string-match-p "build (done): Built it, with its tests\\." (plist-get shown :notes)))
        (should (string-match-p "review (approved): Fine\\." (plist-get shown :notes))))
      ;; Its worktree removed; its branch deleted (branch: delete, the
      ;; default): nothing in it the main branch hasn't.
      (should-not (file-exists-p (agent-workflow-worktree-directory project issue)))
      (should-not (string-match-p (concat "feat/" (regexp-quote issue) "-lexer-escapes")
                                  (with-output-to-string (call-process "git" nil standard-output nil "branch")))))))

(ert-deftest agent-workflow-runs/refused ()
  "A closed issue, an epic, one with a run already, one no workflow fits or
several do; a workflow named that isn't one."
  (agent-workflow-test-awr "refused"
    (let ((closed (agent-workflow-test-awr--issue project "Closed"))
          (epic (agent-workflow-test-awr--issue project "An epic" "--type" "epic"))
          (chore (agent-workflow-test-awr--issue project "A chore" "--type" "chore"))
          (one (agent-workflow-test-awr--issue project "One")))
      (agent-workflow-test-awr--close project closed)
      (cl-flet ((why (issue &rest args)
                  (cadr (should-error (apply #'agent-workflow-start-run project issue args) :type 'user-error))))
        (should (equal (why closed) (concat closed " is closed")))
        (should (equal (why epic) (concat epic " is an epic: its issues are run, not it")))
        (should (equal (why chore) (format "No workflow for a chore like %s (feature): --workflow NAME" chore)))
        (should (equal (why one :workflow "nope") "No workflow nope (feature)"))
        (agent-workflow-start-run project one)
        (should (equal (why one) (format "%s has a run already (%s · feature)" one one)))
        (write-region "description: x\nticket: true\nfor: [feature]\njobs:\n  a:\n    agent: build\n" nil
                      (expand-file-name ".agent-workflow/workflows/quick.yml" project))
        (let ((two (agent-workflow-test-awr--issue project "Two")))
          (should (equal (why two) (format "Several workflows fit %s, a feature: feature, quick (--workflow NAME)" two)))
          ;; Its label decides.
          (agent-workflow-test-awr--update project two :labels '("workflow:quick"))
          (should (equal (plist-get (agent-workflow-run-workflow (agent-workflow-start-run project two)) :name)
                         "quick")))))))

(ert-deftest agent-workflow-runs/where-another-tool-s-agents-work ()
  "Another tool's agents on the project's issues
\(`agent-workflow-project-busy-functions'): no run on its issues; one of
them on this issue (`agent-workflow-issue-busy-functions', called with
the project and the issue): no run on it, the others run."
  (agent-workflow-test-awr "elsewhere"
    (let ((one (agent-workflow-test-awr--issue project "One"))
          (two (agent-workflow-test-awr--issue project "Two"))
          (asked nil))
      (let ((agent-workflow-project-busy-functions (list (lambda (_) "A crew runs here"))))
        (should (equal (cadr (should-error (agent-workflow-start-run project one) :type 'user-error))
                       "A crew runs here")))
      (let ((agent-workflow-issue-busy-functions
             (list (lambda (dir issue)
                     (push (list dir issue) asked)
                     (and (equal issue one) (format "%s is ada's, in the crew" issue))))))
        (should (equal (cadr (should-error (agent-workflow-start-run project one) :type 'user-error))
                       (format "%s is ada's, in the crew" one)))
        (should (member (list project one) asked))
        (should (agent-workflow-start-run project two))))))

(ert-deftest agent-workflow-runs/blocked-then-the-queue ()
  "A blocked issue's run is queued, saying by what, until its blockers
close; with one agent in the pool, a free agent goes to the highest
priority first, then the one started first."
  (agent-workflow-test-awr "queue"
    (let* ((agent-workflow-pool 1)
           (first (agent-workflow-test-awr--issue project "First" "--type" "feature" "--priority" "2"))
           (blocked (agent-workflow-test-awr--issue project "Blocked" "--type" "feature" "--priority" "1"
                                      "--deps" (concat "blocked-by:" first)))
           (a (agent-workflow-start-run project first))
           (b (agent-workflow-start-run project blocked)))
      (let ((build (agent-workflow-test-awr--agent a "build")))
        (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why b) (concat "blocked by " first)))))
        (let ((c (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Urgent" "--type" "feature"
                                                                     "--priority" "0"))))
          (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why c) "build: waiting for an agent: 1 of 1 work"))))
          ;; first's build done: its review and c's build want the agent; c (P0) gets it.
          (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state a) 'waiting)))
          (agent-workflow-done build nil "built")
          (should (agent-workflow-test-awr--agent c "build"))
          (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why a) "review: waiting for an agent: 1 of 1 work"))))
          (should (eq (agent-workflow-test-awr--job a "review") 'pending))
          ;; Its blocker closed: blocked no more, waiting for the agent.
          (agent-workflow-test-awr--close project first)
          (agent-workflow-tick)
          (should (equal (agent-workflow-run-why b) "build: waiting for an agent: 1 of 1 work")))))))

(ert-deftest agent-workflow-runs/a-session-ending-frees-its-place ()
  "An agent's session ending on its own (its buffer killed): its place in
the pool goes at once to a run waiting for one (doom-38o.77)."
  (agent-workflow-test-awr "freed"
    (let* ((agent-workflow-pool 1)
           (a (agent-workflow-start-run project (agent-workflow-test-awr--issue project "First" "--type" "feature")))
           (build (agent-workflow-test-awr--agent a "build"))
           (c (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Second" "--type" "feature"))))
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why c) "build: waiting for an agent: 1 of 1 work"))))
      (let ((kill-buffer-query-functions nil))
        (kill-buffer (agent-workflow-agent-buffer build)))
      (should (agent-workflow-test-awr--wait (lambda () (plist-get (agent-workflow--job c "build") :agent)) 8)))))

(ert-deftest agent-workflow-runs/from-the-shell ()
  "run: an epic's open issues started, the rest refused; done: only from an
agent's session."
  (agent-workflow-test-awr "shell"
    (let* ((epic (agent-workflow-test-awr--issue project "An epic" "--type" "epic"))
           (one (agent-workflow-test-awr--issue project "One" "--type" "feature" "--parent" epic))
           (two (agent-workflow-test-awr--issue project "Two" "--type" "chore" "--parent" epic))
           (dir (make-temp-file (agent-workflow-test-tmp-file "awr-request-") t)))
      (cl-flet ((request (op payload &optional pid)
                  (with-temp-file (expand-file-name "request" dir)
                    (insert op "\n" project "\n" (if pid (number-to-string pid) "") "\n"))
                  (with-temp-file (expand-file-name "payload" dir) (insert payload))
                  (agent-workflow-request dir)
                  (with-temp-buffer
                    (insert-file-contents (expand-file-name "reply" dir))
                    (json-parse-buffer :object-type 'plist :array-type 'list))))
        (let ((reply (request "run" (json-serialize (list :issues (vector epic))))))
          (should (eq (plist-get reply :ok) t))
          (should (equal (mapcar (lambda (s) (plist-get s :issue)) (plist-get reply :started)) (list one)))
          (should (equal (plist-get (car (plist-get reply :refused)) :issue) two)))
        (should (equal (plist-get (request "done" "{\"notes\":\"x\"}" (emacs-pid)) :error)
                       "done: only an agent of a run ends its step, from its own session"))
        (should (equal (plist-get (request "run" "{\"issues\":[]}") :error)
                       "run: which issues? agent-workflow run ISSUE..., or a workflow with no ticket: agent-workflow run --workflow NAME"))))))

(ert-deftest agent-workflow-runs/done-with-one-argument ()
  "agent-workflow done with one argument: a word is the outcome (done
changes: changes, refused if it isn't one of its job's), text with spaces
the notes."
  (agent-workflow-test-awr "done-one"
    (let* ((issue (agent-workflow-test-awr--issue project "Done with one"))
           (run (agent-workflow-start-run project issue)))
      (agent-workflow-test-awr--finish run "build" nil "built")
      (let ((review (agent-workflow-test-awr--agent run "review")))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "review") 'waiting))))
        (cl-letf (((symbol-function 'agent-workflow--request-caller) (lambda (_pid) review)))
          (should (string-match-p "Outcome nope: not one of done, approved, changes"
                                  (cadr (should-error (agent-workflow--request-done '(:outcome "" :notes "" :one "nope") 1)
                                                      :type 'user-error))))
          (let ((reply (agent-workflow--request-done '(:outcome "" :notes "" :one "changes") 1)))
            (should (equal (plist-get reply :outcome) "changes"))
            (should (equal (plist-get (agent-workflow--job run "review") :outcome) "changes"))))
        ;; Sent back to build: build done again, then review's notes as one argument.
        (agent-workflow-test-awr--finish run "build" nil "again")
        (let ((again (agent-workflow-test-awr--agent run "review")))
          (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "review") 'waiting))))
          (cl-letf (((symbol-function 'agent-workflow--request-caller) (lambda (_pid) again)))
            (should (equal (plist-get (agent-workflow--request-done '(:outcome "" :notes "" :one "looks good to me") 1)
                                      :outcome)
                           "done"))
            (should (equal (plist-get (agent-workflow--job run "review") :notes) "looks good to me"))))))))

(ert-deftest agent-workflow-runs/an-agent-freed-by-a-cancel ()
  "The pool full, a run waiting for an agent: another run cancelled, its
agent freed: the waiting run gets it, nothing else happening."
  (agent-workflow-test-awr "freed"
    (let* ((agent-workflow-pool 1)
           (a (agent-workflow-start-run project (agent-workflow-test-awr--issue project "A")))
           (b (progn (agent-workflow-test-awr--agent a "build")
                     (agent-workflow-start-run project (agent-workflow-test-awr--issue project "B")))))
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why b) "build: waiting for an agent: 1 of 1 work"))))
      (agent-workflow--cancel a)
      (should (agent-workflow-test-awr--agent b "build"))
      (agent-workflow--cancel b))))

(ert-deftest agent-workflow-runs/a-step-s-model-and-effort ()
  "An agent step's model and effort reach the agent it starts, over its
agent's: its session's model set, then its effort."
  (agent-workflow-test-awr "effort"
    (write-region (replace-regexp-in-string "    prompt: 'Build {issue}: {issue.title}'\n"
                                            "\\&    model: haiku\n    effort: low\n" agent-workflow-test-awr--feature)
                  nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Effort")))
           (build (agent-workflow-test-awr--agent run "build"))
           (log (expand-file-name "awr/effort.log" agent-workflow-test-tmp))
           (sets (lambda ()
                   ;; What its session was set to, in order: (METHOD VALUE)...
                   (cl-loop for entry in (agent-workflow-test-json-lines log)
                            for params = (plist-get entry :params)
                            when (member (plist-get entry :method) '("session/set_model" "session/set_config_option"))
                            collect (list (plist-get entry :method)
                                          (or (plist-get params :modelId)
                                              (format "%s=%s" (plist-get params :configId) (plist-get params :value))))))))
      (should (equal (agent-workflow-agent-model build) "haiku"))
      (should (equal (agent-workflow-agent-effort build) "low"))
      (should (equal (agent-workflow-test-awr--wait (lambda () (and (= (length (funcall sets)) 2) (funcall sets))))
                     '(("session/set_model" "haiku") ("session/set_config_option" "effort=low"))))
      (agent-workflow--cancel run))))

;; ====== PARALLEL JOBS ======

(ert-deftest agent-workflow-runs/parallel-jobs ()
  "Jobs whose needs are done start at once: those that only read (their
agent denies Edit and Write) each on a snapshot of the branch, detached at
the commit it's at, removed after; one that edits in the issue's worktree,
the next that edits waiting for it, saying why. Each says the commit it
saw."
  (agent-workflow-test-awr "parallel"
    (write-region "---\ndescription: reads\ndeny: Edit, Write\n---\nRead it.\n" nil
                  (expand-file-name ".agent-workflow/agents/reader.md" project))
    (write-region "description: x
ticket: true
for: [feature]
jobs:
  build:
    agent: build
  review:
    needs: build
    agent: reader
  security:
    needs: build
    agent: reader
  docs:
    needs: build
    agent: build
  tests:
    needs: build
    agent: build
" nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((agent-workflow-pool 5)
           (issue (agent-workflow-test-awr--issue project "Parallel"))
           (run (agent-workflow-start-run project issue))
           (worktree (agent-workflow-worktree-directory project issue)))
      (should (equal (agent-workflow-agent-worktree (agent-workflow-test-awr--agent run "build")) worktree))
      (agent-workflow-test-awr--finish run "build")
      ;; review, security and docs at once; tests waits for docs.
      (let ((review (agent-workflow-test-awr--agent run "review"))
            (security (agent-workflow-test-awr--agent run "security"))
            (docs (agent-workflow-test-awr--agent run "docs"))
            (head (let ((default-directory worktree)) (string-trim (shell-command-to-string "git rev-parse HEAD")))))
        (should (equal (agent-workflow-agent-worktree review) (agent-workflow-snapshot-directory project issue "review")))
        (should (equal (agent-workflow-agent-worktree security) (agent-workflow-snapshot-directory project issue "security")))
        (should (equal (agent-workflow-agent-commit review) head))
        (should (equal (agent-workflow-agent-worktree docs) worktree))
        (should-not (agent-workflow-agent-commit docs))
        ;; A snapshot: detached at the branch's commit.
        (let ((default-directory (agent-workflow-agent-worktree review)))
          (should (equal (string-trim (shell-command-to-string "git rev-parse HEAD")) head))
          (should (equal (string-trim (shell-command-to-string "git branch --show-current")) "")))
        (should (eq (agent-workflow-test-awr--job run "tests") 'pending))
        (should (equal (plist-get (agent-workflow--job run "tests") :why) "tests: waiting for docs, which edits the branch"))
        ;; What a reading agent's told.
        (should (string-match-p "change nothing and commit nothing"
                                (let ((agent-workflow--starting review)) (agent-workflow-agent-context))))
        (agent-workflow-test-awr--finish run "review")
        (should-not (file-exists-p (agent-workflow-snapshot-directory project issue "review")))
        (agent-workflow-test-awr--finish run "docs")
        (should (equal (agent-workflow-agent-worktree (agent-workflow-test-awr--agent run "tests")) worktree))
        (agent-workflow-test-awr--finish run "security")
        (agent-workflow-test-awr--finish run "tests")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        ;; The commit each saw, in its journal.
        (should (seq-some (lambda (line) (and (string-match-p "\"ev\":\"job-started\"" line)
                                              (string-match-p "\"job\":\"review\"" line)
                                              (string-match-p (concat "\"commit\":\"" head "\"") line)))
                          (with-temp-buffer
                            (insert-file-contents (expand-file-name "journal.jsonl" (agent-workflow-run-dir run)))
                            (split-string (buffer-string) "\n" t))))))))

;; ====== GOING BACK ======

(ert-deftest agent-workflow-runs/going-back ()
  "Back to a job that ran, with a note: the branch kept; it and the jobs
that need it run again, a round more, the others keep their results; its
agent's session resumed, told the note and what the branch has; journaled,
said on the issue. Discarding: the branch back to where the job's round
started, what's lost said. Refused: a job that hasn't run, a step it
hasn't, from an agent's session."
  (agent-workflow-test-awr "back"
    (write-region "---\ndescription: reads\ndeny: Edit, Write\n---\nRead it.\n" nil
                  (expand-file-name ".agent-workflow/agents/reader.md" project))
    (write-region "description: x
ticket: true
for: [feature]
jobs:
  build:
    agent: build
  lint:
    agent: reader
  review:
    needs: build
    agent: reader
" nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((agent-workflow-pool 4)
           (issue (agent-workflow-test-awr--issue project "Going back"))
           (run (agent-workflow-start-run project issue))
           (worktree (agent-workflow-worktree-directory project issue)))
      (should (equal (cadr (should-error (agent-workflow--back run "review") :type 'user-error))
                     (format "review hasn't run in %s · feature" issue)))
      (agent-workflow-test-awr--agent run "build")
      (agent-workflow-test-awr--commit worktree "lexer.el" "Lexer: escapes read")
      (agent-workflow-test-awr--finish run "build" nil "built")
      (agent-workflow-test-awr--finish run "lint")
      (agent-workflow-test-awr--agent run "review")
      (should (equal (cadr (should-error (agent-workflow--back run "build" :step 3) :type 'user-error))
                     "build has no step 3 (1 step)"))
      ;; Back to build: build and review replaced, lint kept.
      (should (equal (agent-workflow--back run "build" :note "handle the empty list too") '("build" "review")))
      (should (eq (agent-workflow-test-awr--job run "lint") 'done))
      (should (file-exists-p (expand-file-name "lexer.el" worktree)))
      (let ((build (agent-workflow-test-awr--agent run "build")))
        (should (equal (agent-workflow-agent-resumed build) "mock-session"))
        (should (eql (plist-get (agent-workflow--job run "build") :round) 2))
        (should (eql (plist-get (agent-workflow--job run "review") :round) 2))
        (should (eq (agent-workflow-test-awr--job run "review") 'pending))
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt)
                                        (and (string-match-p "\\`The user sent the work back to you, build (round 2), with this note: handle the empty list too\\." prompt)
                                             (string-match-p "Lexer: escapes read" prompt)))
                                      (agent-workflow-test-awr--prompts "back"))))))
      (should (member "went-back" (agent-workflow-test-awr--journal run)))
      (should (string-match-p "Sent back to build by you: handle the empty list too"
                              (plist-get (agent-workflow-test-awr--shown project issue) :notes)))
      ;; Round 2's work, then back again, discarding it.
      (agent-workflow-test-awr--commit worktree "empty.el" "Lexer: the empty list")
      (should (equal (car (agent-workflow-back-lost run "build")) (list (car (process-lines "git" "-C" worktree "log" "--oneline" "-1")))))
      (agent-workflow--back run "build" :note "start this round over" :discard t)
      (should-not (file-exists-p (expand-file-name "empty.el" worktree)))
      (should (file-exists-p (expand-file-name "lexer.el" worktree)))
      (should (eql (plist-get (agent-workflow--job run "build") :round) 3))
      ;; Not from an agent's session.
      (let ((dir (make-temp-file (agent-workflow-test-tmp-file "awr-back-") t))
            (someone (agent-workflow-test-awr--agent run "build")))
        (with-temp-file (expand-file-name "request" dir) (insert "back\n" project "\n1\n"))
        (with-temp-file (expand-file-name "payload" dir)
          (insert (json-serialize (list :issue issue :job "build"))))
        (cl-letf (((symbol-function 'agent-workflow--request-caller) (lambda (_pid) someone)))
          (agent-workflow-request dir))
        (should (equal (plist-get (with-temp-buffer
                                    (insert-file-contents (expand-file-name "reply" dir))
                                    (json-parse-buffer :object-type 'plist))
                                  :error)
                       "back: yours to do, not an agent's"))
        ;; Nor run: refused before anything starts.
        (let ((dir (make-temp-file (agent-workflow-test-tmp-file "awr-run-") t))
              (other (agent-workflow-test-awr--issue project "Parser numbers"))
              (runs (length agent-workflow--runs)))
          (with-temp-file (expand-file-name "request" dir) (insert "run\n" project "\n1\n"))
          (with-temp-file (expand-file-name "payload" dir)
            (insert (json-serialize (list :issues (vector other)))))
          (cl-letf (((symbol-function 'agent-workflow--request-caller) (lambda (_pid) someone)))
            (agent-workflow-request dir))
          (should (equal (plist-get (with-temp-buffer
                                      (insert-file-contents (expand-file-name "reply" dir))
                                      (json-parse-buffer :object-type 'plist))
                                    :error)
                         "run: yours to do, not an agent's"))
          (should (= (length agent-workflow--runs) runs)))))))

;; ====== LOOPS ======

(ert-deftest agent-workflow-runs/loops-and-their-guard ()
  "review's changes: rerun build, its notes the note: build and review
again, counted; past max-rounds, the run asks you; stop: it waits; go on:
the count starts again, each side told your note; a round that changed
nothing asks at once; accept: the run goes on as if continue."
  (agent-workflow-test-awr "loops"
    (write-region "---\ndescription: reads\ndeny: Edit, Write\n---\nRead it.\n" nil
                  (expand-file-name ".agent-workflow/agents/reader.md" project))
    (write-region "description: x
ticket: true
for: [feature]
jobs:
  build:
    agent: build
  review:
    needs: build
    agent: reader
    max-rounds: 2
    outcomes:
      changes: rerun build
" nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((issue (agent-workflow-test-awr--issue project "Loops"))
           (run (agent-workflow-start-run project issue))
           (worktree (agent-workflow-worktree-directory project issue)))
      (cl-flet ((round (n &optional nothing)
                  ;; build's round N (a commit unless NOTHING), then review asks changes.
                  (agent-workflow-test-awr--wait (lambda () (eql (plist-get (agent-workflow--job run "build") :round) n)))
                  (agent-workflow-test-awr--agent run "build")
                  (unless nothing (agent-workflow-test-awr--commit worktree (format "r%d.el" n) (format "Round %d" n)))
                  (agent-workflow-test-awr--finish run "build" nil (format "round %d" n))
                  (let ((review (agent-workflow-test-awr--agent run "review")))
                    (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "review") 'waiting))))
                    (agent-workflow-done review "changes" (format "fix %d" n)))))
        (round 1)
        (should (agent-workflow-test-awr--wait (lambda () (eql (plist-get (agent-workflow--job run "build") :round) 2))))
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt) (string-match-p "\\`review sent the work back to you, build (round 2), with this note: fix 1\\." prompt))
                                      (agent-workflow-test-awr--prompts "loops")))))
        (round 2)
        (round 3)
        ;; Sent back a third time, past max-rounds 2: asked.
        (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-asking run))))
        (should (equal (agent-workflow-run-why run) "review: it sent build back 2 times: go on, accept it as it is, or stop?"))
        (should (equal (plist-get (cdr (agent-workflow-asking run)) :notes) '("fix 1" "fix 2" "fix 3")))
        (should (eq (agent-workflow-test-awr--job run "build") 'done))
        ;; Stop: it waits.
        (agent-workflow--confirm run "stop")
        (should (equal (agent-workflow-run-why run) "review: stopped by you"))
        ;; Go on, a note for each.
        (agent-workflow--confirm run "go" :notes '(("review" . "only bugs now") ("build" . "use a table")))
        (should (agent-workflow-test-awr--wait (lambda () (eql (plist-get (agent-workflow--job run "build") :round) 4))))
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt) (string-match-p "fix 3\n\nThe user adds: use a table" prompt))
                                      (agent-workflow-test-awr--prompts "loops")))))
        ;; Round 4 changes nothing: asked at once.
        (round 4 t)
        (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-asking run))))
        (should (equal (agent-workflow-run-why run)
                       "review: build's round 4 changed nothing on the branch: go on, accept it as it is, or stop?"))
        (should (seq-some (lambda (prompt) (string-match-p "\\`The user's note for you: only bugs now" prompt))
                          (agent-workflow-test-awr--prompts "loops")))
        ;; Accept: the run goes on, done.
        (agent-workflow--confirm run "accept")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (equal (seq-filter (lambda (ev) (member ev '("rerun" "asked" "answered"))) (agent-workflow-test-awr--journal run))
                       '("rerun" "rerun" "asked" "answered" "answered" "asked" "answered")))))))

;; ====== LIMITS ======

(ert-deftest agent-workflow-runs/limits ()
  "A workflow's concurrency: its agents at once; a job's: its runs at
once across issues, a script's too; waiting, saying why; another
workflow's runs beside them."
  (agent-workflow-test-awr "limits"
    (write-region "description: x
ticket: true
for: [feature]
concurrency: 1
jobs:
  build:
    agent: build
" nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (write-region "description: x
ticket: true
for: [chore]
jobs:
  check:
    run: sleep 2
    concurrency: 1
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (let* ((agent-workflow-pool 5)
           (a (agent-workflow-start-run project (agent-workflow-test-awr--issue project "A")))
           (b (agent-workflow-start-run project (agent-workflow-test-awr--issue project "B")))
           (c (agent-workflow-start-run project (agent-workflow-test-awr--issue project "C" "--type" "chore")))
           (d (agent-workflow-start-run project (agent-workflow-test-awr--issue project "D" "--type" "chore"))))
      (agent-workflow-test-awr--agent a "build")
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why b) "build: waiting: feature at its limit, 1 of 1 agents"))))
      ;; Another workflow beside it: its check runs, one at a time.
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job c "check") 'running))))
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why d) "check: waiting: check at its limit, 1 of 1"))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state c) 'done))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state d) 'done)) 10))
      ;; a's agent done: b's build starts.
      (agent-workflow-test-awr--finish a "build")
      (should (agent-workflow-test-awr--agent b "build")))))

;; ====== APPROVAL ======

(ert-deftest agent-workflow-runs/approval ()
  "A step marked approve waits, once done, for your OK, what to look at
said; rejected with a note: back to its agent, asked again once it's done;
approved: on. A script's result rejected: the run stops for you."
  (agent-workflow-test-awr "approval"
    (write-region "description: x
ticket: true
for: [feature]
jobs:
  build:
    agent: build
    approve: true
  check:
    needs: build
    steps:
      - run: echo checked
        approve: true
      - run: echo after
" nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((issue (agent-workflow-test-awr--issue project "Approval"))
           (run (agent-workflow-start-run project issue))
           (agent (agent-workflow-test-awr--agent run "build")))
      (agent-workflow-test-awr--commit (agent-workflow-worktree-directory project issue) "lexer.el" "Lexer")
      (agent-workflow-test-awr--finish-step run "build" "first try")
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why run)
                                                 "build: its result waits for your OK: approve it, or reject it with a note"))))
      (let ((look (agent-workflow-to-look-at run "build")))
        (should (equal (plist-get look :notes) "first try"))
        (should (string-match-p "lexer.el" (plist-get look :diff))))
      (should-error (agent-workflow--confirm run "go") :type 'user-error)
      ;; Rejected: its agent told, then asked again.
      (agent-workflow--reject run "name it lexer-escapes.el")
      (should (agent-workflow-test-awr--wait
               (lambda () (seq-some (lambda (prompt) (string-match-p "\\`The user rejected your result: name it lexer-escapes\\.el" prompt))
                                    (agent-workflow-test-awr--prompts "approval")))))
      (should (eq (plist-get (agent-workflow--job run "build") :agent) agent))
      (agent-workflow-test-awr--finish-step run "build" "renamed")
      (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'approve))))
      (agent-workflow--approve run)
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'done))))
      ;; A script's: rejected, the run stops; skipped, on.
      (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'approve))))
      (agent-workflow--reject run "not like this")
      (should (equal (agent-workflow-run-why run) "check: its result rejected by you (not like this): run it again, skip it, or stop?"))
      (agent-workflow--confirm run "skip")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should (equal (seq-filter (lambda (ev) (member ev '("asked" "answered"))) (agent-workflow-test-awr--journal run))
                     '("asked" "answered" "asked" "answered" "asked" "answered" "answered"))))))

;; ====== ASK STEPS ======

(ert-deftest agent-workflow-runs/ask-steps ()
  "An ask: step: its run waits for you, saying its question (the shell's
hint naming its job), confirm refused; answered (several picks, a note):
its answer in the next jobs' prompts and their if:, kept in state.json; an
option's outcome routes it (back to build, your note told), asked again,
answered from the shell: the run done."
  (agent-workflow-test-awr "asks"
    (write-region "description: x
ticket: true
for: [feature]
jobs:
  scope:
    ask: Which part?
    options: [The lexer, The parser, Everything]
    multiple: true
    note: true
  build:
    needs: scope
    agent: build
    prompt: \"Build {jobs.scope.answer}. Note: {jobs.scope.notes}\"
  extra:
    needs: scope
    if: (member \"Everything\" (job-answer 'scope))
    run: echo extra
  verdict:
    needs: [build, extra]
    ask: Is it done?
    options:
      - Ship it
      - label: Another round
        outcome: changes
    outcomes:
      changes: rerun build
" nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((issue (agent-workflow-test-awr--issue project "Asks"))
           (run (agent-workflow-start-run project issue))
           (dir (make-temp-file (agent-workflow-test-tmp-file "awr-asks-") t)))
      (cl-flet ((request (op payload)
                  (with-temp-file (expand-file-name "request" dir)
                    (insert op "\n" project "\n\n"))
                  (with-temp-file (expand-file-name "payload" dir) (insert payload))
                  (agent-workflow-request dir)
                  (with-temp-buffer
                    (insert-file-contents (expand-file-name "reply" dir))
                    (json-parse-buffer :object-type 'plist :array-type 'list))))
        (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'ask))))
        (should (eq (agent-workflow-run-state run) 'waiting))
        (should (equal (agent-workflow-run-why run) "scope asks you: Which part?"))
        (should (seq-some (lambda (line) (string-suffix-p (format "→ agent-workflow answer %s scope OPTION... [--note NOTE]" issue)
                                                          line))
                          (agent-workflow-log-lines run)))
        (should (equal (plist-get (plist-get (car (plist-get (request "status" (json-serialize (list :issue issue))) :runs))
                                             :asking)
                                  :options)
                       '("The lexer" "The parser" "Everything")))
        (should (string-match-p "asks you a question of its own" (cadr (should-error (agent-workflow--confirm run "go")
                                                                                     :type 'user-error))))
        (should (string-match-p "Nope: not one of its options"
                                (cadr (should-error (agent-workflow--answer run "scope" '("Nope")) :type 'user-error))))
        (should (equal (agent-workflow--answer run "scope" '("the lexer" "The parser") :note "keep it small")
                       '("scope" "The lexer" "The parser")))
        ;; Its answer: build's prompt, extra's if (skipped).
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt) (string-search "Build The lexer, The parser. Note: keep it small" prompt))
                                      (agent-workflow-test-awr--prompts "asks")))))
        (should (eq (agent-workflow-test-awr--job run "scope") 'done))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "extra") 'skipped))))
        ;; Another round: back to build, your note told.
        (agent-workflow-test-awr--finish run "build" nil "built")
        (should (agent-workflow-test-awr--wait (lambda () (equal (car (agent-workflow-asking run)) "verdict"))))
        (should-error (agent-workflow--answer run "verdict" '("Ship it" "Another round")) :type 'user-error)
        (agent-workflow--answer run "verdict" '("Another round") :note "shorter, please")
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt) (string-search "with this note: shorter, please" prompt))
                                      (agent-workflow-test-awr--prompts "asks")))))
        (agent-workflow-test-awr--finish run "build" nil "shorter")
        ;; Asked again: answered from the shell.
        (should (agent-workflow-test-awr--wait (lambda () (equal (car (agent-workflow-asking run)) "verdict"))))
        (let ((reply (request "answer" (json-serialize (list :issue issue :job "verdict" :choices ["ship it"])))))
          (should (eq (plist-get reply :ok) t))
          (should (equal (plist-get reply :answer) '("Ship it"))))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (equal (plist-get (request "answer" (json-serialize (list :issue issue :choices ["Ship it"]))) :ok) :false))
        ;; Kept: state.json has its answer.
        (let ((saved (with-temp-buffer
                       (insert-file-contents (expand-file-name "state.json" (agent-workflow-run-dir run)))
                       (json-parse-buffer :object-type 'plist :array-type 'list))))
          (should (equal (plist-get (seq-find (lambda (job) (equal (plist-get job :name) "scope")) (plist-get saved :jobs))
                                    :answer)
                         '("The lexer" "The parser"))))
        (should (seq-some (lambda (line) (string-match-p "scope +The lexer, The parser, by you: keep it small\\'" line))
                          (agent-workflow-log-lines run)))))))

;; ====== RESUMING ======

(ert-deftest agent-workflow-runs/back-after-emacs-stopped ()
  "Emacs stops mid-run: read back, its running job interrupted, waiting;
continued, its agent's session resumed and told; its done job never run
again; its project noted; continued with the workflow as it is now."
  (agent-workflow-test-awr "restore"
    (let* ((issue (agent-workflow-test-awr--issue project "Restore"))
           (run (agent-workflow-start-run project issue)))
      ;; Review's prompt has build's notes: hold, its stand-in at work until
      ;; Emacs stops. Answering at once, its turn could end in the wait for
      ;; its session, before Emacs stopped (on Linux's CI).
      (agent-workflow-test-awr--finish run "build" nil "built; hold")
      (let ((review (agent-workflow-test-awr--agent run "review")))
        (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-agent-session review))))
        (should (member project (agent-workflow--known-projects)))
        ;; Emacs stops.
        (agent-workflow--quit-h)
        (setq agent-workflow--runs nil)
        (let ((back (agent-workflow-restore project)))
          (should (= (length back) 1))
          (setq run (car back)))
        (should (eq (agent-workflow-test-awr--job run "build") 'done))
        (should (equal (agent-workflow-run-why run) "review: interrupted (Emacs stopped): continue it, skip its step, or stop?"))
        (should (equal (plist-get (agent-workflow-run-info run) :title) "Restore"))
        ;; The workflow changed meanwhile: continued with it as it is now.
        (write-region (concat agent-workflow-test-awr--feature "  extra:\n    needs: review\n    agent: build\n") nil
                      (expand-file-name ".agent-workflow/workflows/feature.yml" project))
        (agent-workflow--continue run :current t)
        (should (eq (agent-workflow-test-awr--job run "extra") 'pending))
        (let ((again (agent-workflow-test-awr--agent run "review")))
          (should (equal (agent-workflow-agent-resumed again) "mock-session"))
          (should (agent-workflow-test-awr--wait
                   (lambda () (seq-some (lambda (prompt) (string-match-p "\\`Your job, review, was interrupted (Emacs stopped) and goes on now" prompt))
                                        (agent-workflow-test-awr--prompts "restore"))))))
        (should (= (seq-count (lambda (ev) (equal ev "job-started")) (agent-workflow-test-awr--journal run)) 2))))))

(ert-deftest agent-workflow-runs/back-on-its-ticket ()
  "A run read back is on a ticket or not as it started (its state.json's
ticket), whatever its workflow's copy says; one from before it said, on
one unless its workflow's name stood for its issue's id. Continued with
the workflow as it is now: refused if that one changed its ticket."
  (should-not (agent-workflow--saved-ticket-p '(:issue "solo" :workflow "solo")))
  (should (agent-workflow--saved-ticket-p '(:issue "demo-1" :workflow "solo")))
  (should-not (agent-workflow--saved-ticket-p '(:ticket nil :issue "demo-1" :workflow "solo")))
  (should (agent-workflow--saved-ticket-p '(:ticket t :issue "solo" :workflow "solo")))
  (agent-workflow-test-awr "ticketback"
    (let* ((issue (agent-workflow-test-awr--issue project "Ticket"))
           (run (agent-workflow-start-run project issue))
           (state (expand-file-name "state.json" (agent-workflow-run-dir run)))
           (copy (expand-file-name "workflow.yml" (agent-workflow-run-dir run))))
      (agent-workflow--quit-h)
      (setq agent-workflow--runs nil)
      (should (eq (plist-get (with-temp-buffer (insert-file-contents state) (json-parse-buffer :object-type 'plist))
                             :ticket)
                  t))
      ;; As a run from before: its state without ticket, its workflow's
      ;; copy without ticket: true (a ticket's by default then).
      (cl-flet ((drop (file text)
                  (with-temp-file file
                    (insert-file-contents file)
                    (should (search-forward text nil t))
                    (replace-match ""))))
        (drop state "\"ticket\":true,")
        (drop copy "ticket: true\n"))
      (setq run (car (agent-workflow-restore project)))
      (should (agent-workflow-run-ticket-p run))
      (should (equal (agent-workflow-run-name run) (format "%s · feature" issue)))
      ;; The project's workflow, now on no ticket: not taken.
      (write-region (replace-regexp-in-string "^ticket: true\n" "" agent-workflow-test-awr--feature) nil
                    (expand-file-name ".agent-workflow/workflows/feature.yml" project))
      (should (equal (cadr (should-error (agent-workflow--continue run :current t) :type 'user-error))
                     "feature runs on no ticket now, this run on one (ticket: true, to go on with it)"))
      (should (agent-workflow-run-ticket-p run))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-runs/back-after-emacs-stopped-its-agent-asking ()
  "Emacs stops while a job's agent asks for your permission: read back, it's
interrupted as a running one (its agent and question gone with Emacs),
continued then (doom-38o.75)."
  (agent-workflow-test-awr "restore-asking"
    ;; Its title in build's prompt: hold, its stand-in at work (asking) until
    ;; Emacs stops, its turn not over first.
    (let* ((issue (agent-workflow-test-awr--issue project "Restore asking (hold)"))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-agent-session (agent-workflow-test-awr--agent run "build")))))
      (agent-workflow--job-set run "build" :status 'waiting
                               :agent-asks (list :kind 'permission :what "npm install" :why "build: its agent asks"))
      ;; An agent's cost not known: still so, read back (doom-38o.73).
      (setf (agent-workflow-run-spent run) (list :cost 1 :tokens 2 :cost-unknown t))
      (agent-workflow--quit-h)
      (setq agent-workflow--runs nil)
      (let ((back (car (agent-workflow-restore project))))
        (should (plist-get (agent-workflow-run-spent back) :cost-unknown))
        (should (equal (agent-workflow--interrupted back) '("build")))
        (should-not (plist-get (agent-workflow--job back "build") :agent-asks))
        (should (equal (agent-workflow-run-why back)
                       "build: interrupted (Emacs stopped): continue it, skip its step, or stop?"))
        (agent-workflow--cancel back)))))

(ert-deftest agent-workflow-runs/back-after-emacs-stopped-not-interrupted ()
  "Emacs stops while a run is queued (nothing of it running): read back, it
goes on by itself, to its end; one interrupted waits for you, nothing new
of it started."
  (agent-workflow-test-awr "restore-queued"
    (write-region "description: x
ticket: true
for: [chore]
jobs:
  a:
    run: echo a
  b:
    run: echo b
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (unwind-protect
        (let ((run (progn (agent-workflow-pause)
                          (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Queued" "--type" "chore")))))
          (should (agent-workflow-test-awr--wait (lambda () (string-suffix-p "runs are paused" (or (agent-workflow-run-why run) "")))))
          ;; Emacs stops; started again, not paused.
          (setq agent-workflow--runs nil agent-workflow--paused nil)
          (let ((back (car (agent-workflow-restore project))))
            (should back)
            (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state back) 'done)) 10))))
      (setq agent-workflow--paused nil))
    ;; Interrupted: a's script was running; b, which could start, doesn't.
    (write-region "description: x
ticket: true
for: [chore]
jobs:
  a:
    run: sleep 30
  b:
    needs: c
    run: echo b
  c:
    run: sleep 30
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (let ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Interrupted" "--type" "chore"))))
      (should (agent-workflow-test-awr--wait (lambda () (and (eq (agent-workflow-test-awr--job run "a") 'running) (eq (agent-workflow-test-awr--job run "c") 'running)))))
      (agent-workflow--stop-all run)
      (setq agent-workflow--runs nil)
      ;; c ended meanwhile (as Emacs stopped), a still running: a interrupted.
      (let* ((dir (agent-workflow-run-dir run))
             (back (progn (let ((saved (agent-workflow--read-run dir)))
                            (agent-workflow--job-set saved "c" :status 'done)
                            (agent-workflow--save-state saved))
                          (car (agent-workflow-restore project)))))
        (should (equal (agent-workflow--interrupted back) '("a")))
        (agent-workflow-test-awr--wait (lambda () nil) 1)
        (should (eq (agent-workflow-run-state back) 'waiting))
        (should (eq (agent-workflow-test-awr--job back "b") 'pending))
        (agent-workflow--cancel back)))))

(ert-deftest agent-workflow-runs/runs-over-passed-by-as-emacs-starts ()
  "Emacs starting: a run over isn't read back, its workflow not parsed
(~50 ms each: they were, every one, as Emacs started); read on its own,
it still is, whole. The restore waits for Emacs to be idle (the mode's
timer), not done in `emacs-startup-hook' itself, and loads nothing more
meanwhile (doom-djc.35)."
  (should (equal (agent-workflow-test-fresh
                  '(list (featurep 'agent-workflow-parts) (timerp agent-workflow--restore-timer)
                         (and (memq #'agent-workflow-restore-all emacs-startup-hook) t)))
                 '(nil t nil)))
  (agent-workflow-test-awr "over"
    (write-region "description: x
ticket: true
for: [chore]
jobs:
  a:
    run: echo a
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (let ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Over" "--type" "chore")))
          (parsed 0))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)) 10))
      (setq agent-workflow--runs nil)
      (cl-letf* ((read (symbol-function 'agent-workflow-workflow-read))
                 ((symbol-function 'agent-workflow-workflow-read)
                  (lambda (&rest args) (cl-incf parsed) (apply read args))))
        (should-not (agent-workflow-restore project))
        (should (= parsed 0))
        (should (eq (agent-workflow-run-state (agent-workflow--read-run (agent-workflow-run-dir run))) 'done))
        (should (= parsed 1))))))

(ert-deftest agent-workflow-runs/interrupted-waiting-for-an-agent ()
  "A job whose agent step waits for a free agent (the pool full),
interrupted (its budget used up, paused now): it waits for you, not for an
agent; one freed starts nothing for it. Cancelled: the same."
  (agent-workflow-test-awr "pool-interrupted"
    (write-region "description: x
ticket: true
for: [chore]
jobs:
  a:
    steps:
      - run: echo a
      - agent: build
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (let* ((agent-workflow-pool 0)
           (run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Pool" "--type" "chore"))))
      (should (agent-workflow-test-awr--wait (lambda () (plist-get (agent-workflow--job run "a") :pool))))
      (agent-workflow--interrupt run "a")
      (should (eq (agent-workflow-test-awr--job run "a") 'waiting))
      (should-not (plist-get (agent-workflow--job run "a") :pool))
      ;; An agent free now: nothing started for it.
      (setq agent-workflow-pool 3)
      (agent-workflow-tick)
      (should-not (agent-workflow-agents project))
      (should (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'interrupted))
      ;; Waiting for one again (as it was), then cancelled: none for it.
      (agent-workflow--job-set run "a" :pool 1)
      (agent-workflow--cancel run)
      (should-not (plist-get (agent-workflow--job run "a") :pool))
      (agent-workflow-tick)
      (should-not (agent-workflow-agents project)))))

(ert-deftest agent-workflow-runs/its-concurrency-for-every-agent ()
  "A workflow's concurrency counts every agent of its runs, an on-fail one
too: one past it waits for an agent, saying why, and starts once one of its
workflow stops."
  (agent-workflow-test-awr "concurrency-fix"
    (write-region "description: x
ticket: true
for: [chore]
concurrency: 1
jobs:
  a:
    run: test -f ok.txt || { echo missing; exit 1; }
    retries: 1
    on-fail: build
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (let* ((agent-workflow-pool 5)
           (one-issue (agent-workflow-test-awr--issue project "One" "--type" "chore"))
           (one (agent-workflow-start-run project one-issue))
           (fixer (agent-workflow-test-awr--agent one "a"))
           (two (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Two" "--type" "chore"))))
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why two) "a: waiting: chores at its limit, 1 of 1 agents"))))
      (should (= (length (seq-filter (lambda (agent) (buffer-live-p (agent-workflow-agent-buffer agent)))
                                     (agent-workflow-agents project)))
                 1))
      ;; One's fixed, done: two's agent starts.
      (write-region "x" nil (expand-file-name "ok.txt" (agent-workflow-worktree-directory project one-issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job one "a") 'waiting))))
      (agent-workflow-done fixer nil "wrote it")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state one) 'done))))
      (should (agent-workflow-test-awr--agent two "a"))
      (agent-workflow--cancel two))))

(ert-deftest agent-workflow-runs/back-from-m-x ()
  "M-x agent-workflow-back: the run picked (the only one), the job, the
note asked; sent back."
  (agent-workflow-test-awr "back-command"
    (let* ((issue (agent-workflow-test-awr--issue project "Back from M-x"))
           (run (agent-workflow-start-run project issue)))
      (agent-workflow-test-awr--finish run "build" nil "built")
      (agent-workflow-test-awr--agent run "review")
      (should (eq (agent-workflow--pick-run project) run))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "build"))
                ((symbol-function 'read-string) (lambda (&rest _) "again, please")))
        (call-interactively #'agent-workflow-back))
      (should (agent-workflow-test-awr--wait (lambda () (eql (plist-get (agent-workflow--job run "build") :round) 2))))
      (should (agent-workflow-test-awr--wait (lambda () (seq-some (lambda (prompt) (string-search "with this note: again, please" prompt))
                                                    (agent-workflow-test-awr--prompts "back-command")))))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-runs/pause-and-cancel ()
  "Paused: nothing new starts, saying so; with now, a running script stopped,
interrupted, continued after: run again. Cancelled: its agents stopped, the
run over, its issue open again."
  (agent-workflow-test-awr "pause"
    (write-region "description: x
ticket: true
for: [chore]
jobs:
  check:
    run: sleep 1; echo slept
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (unwind-protect
        (progn
          (agent-workflow-pause)
          (let ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Paused" "--type" "chore"))))
            (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why run) "check: waiting: runs are paused"))))
            (agent-workflow-unpause)
            (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "check") 'running))))
            (agent-workflow-pause t)
            (should (equal (agent-workflow-run-why run) "check: interrupted (paused): continue it, skip its step, or stop?"))
            (agent-workflow-unpause)
            (agent-workflow--continue run)
            (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)) 10))
            (should (agent-workflow-test-aws--any-log run "slept"))))
      (setq agent-workflow--paused nil))
    (let* ((issue (agent-workflow-test-awr--issue project "Cancelled"))
           (run (agent-workflow-start-run project issue))
           (agent (agent-workflow-test-awr--agent run "build")))
      (agent-workflow--cancel run)
      (should (eq (agent-workflow-run-state run) 'cancelled))
      (should-not (buffer-live-p (agent-workflow-agent-buffer agent)))
      (should (equal (plist-get (agent-workflow-test-awr--shown project issue) :status) "open"))
      (should-not (agent-workflow-run-of project issue))
      ;; Its job running: cancelled (not left running), journaled, in status,
      ;; read back so after a restart; those that hadn't started, pending.
      (should (eq (agent-workflow-test-awr--job run "build") 'cancelled))
      (should (eq (agent-workflow-test-awr--job run "review") 'pending))
      (should (equal (plist-get (car (last (seq-filter (lambda (event) (equal (plist-get event :ev) "cancelled"))
                                                       (agent-workflow--journal-events (agent-workflow-run-dir run)))))
                                :jobs)
                     '("build")))
      (should (equal (mapcar (lambda (job) (list (plist-get job :name) (plist-get job :status)))
                             (plist-get (aref (plist-get (agent-workflow--request-status project (list :issue issue)) :runs) 0)
                                        :jobs))
                     '(("build" "cancelled") ("docs" "pending") ("review" "pending"))))
      (let ((back (agent-workflow--read-run (agent-workflow-run-dir run))))
        (should (eq (agent-workflow-run-state back) 'cancelled))
        (should (eq (plist-get (cdr (assoc "build" (agent-workflow-run-jobs back))) :status) 'cancelled))))))

;; ====== BUDGET ======

(defun agent-workflow-test-awr--spend (agent cost tokens)
  "AGENT's session as Claude Code says what it spent: COST dollars so far
\(its running total), a turn of TOKENS tokens over (its usage, a turn's)."
  (with-current-buffer (agent-workflow-agent-buffer agent)
    (let ((usage (copy-alist (map-elt agent-shell--state :usage))))
      (setf (alist-get :cost-amount usage) cost)
      (map-put! agent-shell--state :usage usage))
    (agent-shell--save-usage :state agent-shell--state :acp-usage `((totalTokens . ,tokens)))))

(ert-deftest agent-workflow-runs/budget ()
  "What a run spent: its agents' (a session's cost its running total, its
tokens every turn's, added up), kept as they stop, and its time not
waiting for you. Near its budget: said once. At it: its running steps
stopped, asked; go on with more: continued; kept with the run."
  (agent-workflow-test-awr "budget"
    (write-region (concat "budget:\n  cost: 10\n" agent-workflow-test-awr--feature) nil
                  (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((issue (agent-workflow-test-awr--issue project "Budget"))
           (run (agent-workflow-start-run project issue))
           (build (agent-workflow-test-awr--agent run "build")))
      (should (equal (agent-workflow-run-budget run) '(:cost 10 :tokens nil :time nil)))
      (agent-workflow-test-awr--spend build 3.0 1000)
      (should (equal (butlast (agent-workflow-run-spent-now run) 2) '(:cost 3.0 :tokens 1000)))
      ;; Review's prompt has build's notes: hold, its stand-in at work until
      ;; its budget stops it. Answering at once, its turn could end before
      ;; the budget was used up, waiting for you then, not asked (on Linux's
      ;; CI): a waiting job isn't stopped, it spends nothing.
      (agent-workflow-test-awr--finish run "build" nil "built; hold")
      ;; build's agent gone: what it spent kept.
      (should (equal (butlast (agent-workflow-run-spent-now run) 2) '(:cost 3.0 :tokens 1000)))
      (let ((review (agent-workflow-test-awr--agent run "review")))
        (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-agent-session review))))
        (agent-workflow-test-awr--spend review 5.5 2000)
        (should (equal (butlast (agent-workflow-run-spent-now run) 2) '(:cost 8.5 :tokens 3000)))
        (agent-workflow-check-budget run)
        (should (agent-workflow-run-warned run))
        (should (member "budget-near" (agent-workflow-test-awr--journal run)))
        ;; Another turn: its tokens added to the first's (Claude Code says
        ;; a turn's), its cost the session's total so far.
        (agent-workflow-test-awr--spend review 7.5 3000)
        (should (equal (butlast (agent-workflow-run-spent-now run) 2) '(:cost 10.5 :tokens 6000)))
        ;; A turn without its total: nothing more.
        (with-current-buffer (agent-workflow-agent-buffer review)
          (agent-shell--save-usage :state agent-shell--state :acp-usage '((inputTokens . 4))))
        (should (equal (butlast (agent-workflow-run-spent-now run) 2) '(:cost 10.5 :tokens 6000)))
        (agent-workflow-check-budget run)
        (should (equal (agent-workflow-run-why run)
                       "review: its run's budget is used up ($10.50 of $10): go on with more, or stop?"))
        (should-not (buffer-live-p (agent-workflow-agent-buffer review))))
      ;; Said once, as what it is: never "interrupted (paused)" first
      ;; (doom-38o.83).
      (should-not (string-search "interrupted (paused)"
                                 (with-temp-buffer
                                   (insert-file-contents (expand-file-name "journal.jsonl" (agent-workflow-run-dir run)))
                                   (buffer-string))))
      ;; More: on again, its session resumed, told why it stopped.
      (agent-workflow--confirm run "go" :more '(:cost 5))
      (should (equal (agent-workflow-run-budget run) '(:cost 15 :tokens nil :time nil)))
      (should (equal (agent-workflow-agent-resumed (agent-workflow-test-awr--agent run "review")) "mock-session"))
      (should (agent-workflow-test-awr--wait
               (lambda () (seq-some (lambda (prompt) (string-match-p "\\`Your job, review, was interrupted (its run's budget was used up" prompt))
                                    (agent-workflow-test-awr--prompts "budget")))))
      ;; Its time: counted while it ran, not while it waited for you. What
      ;; it spent says it to the second: this run, quick, may have run
      ;; under half of one, 0 there (it failed so on Linux, its tracker's
      ;; writes waited on).
      (should (> (agent-workflow-run-active run) 0))
      (should (natnump (plist-get (agent-workflow-run-spent-now run) :time)))
      ;; Kept with it.
      (let ((saved (with-temp-buffer
                     (insert-file-contents (expand-file-name "state.json" (agent-workflow-run-dir run)))
                     (json-parse-buffer :object-type 'plist))))
        (should (equal (plist-get (plist-get saved :more) :cost) 5))
        (should (>= (plist-get (plist-get saved :spent) :cost) 10.5))
        ;; Every turn's tokens, review's kept as it stopped at its budget.
        (should (equal (plist-get (plist-get saved :spent) :tokens) 6000))))))

(ert-deftest agent-workflow-runs/budget-at-a-turns-end ()
  "Its budget used up by the cost its agent's turn says at its end, after
it said done: its step not run again as it goes on, the job ending, the
next starting (doom-38o.74)."
  (agent-workflow-test-awr "budget-end"
    (write-region (concat "budget:\n  cost: 1\n" agent-workflow-test-awr--feature) nil
                  (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((issue (agent-workflow-test-awr--issue project "Budget at the end"))
           (run (agent-workflow-start-run project issue))
           (build (agent-workflow-test-awr--agent run "build")))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-agent-session build))))
      ;; It said done, its turn not over: then its cost comes.
      (agent-workflow--job-set run "build" :status 'running :finished t :outcome "done")
      (agent-workflow-test-awr--spend build 2.0 1000)
      (agent-workflow-check-budget run)
      (should (equal (agent-workflow--interrupted run) nil))
      (should (equal (plist-get (plist-get (agent-workflow--job run "build") :ask) :kind) 'budget))
      (agent-workflow--confirm run "go" :more '(:cost 5))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'done))))
      (should (agent-workflow-test-awr--agent run "review"))
      (should (= (seq-count (lambda (ev) (equal ev "job-started")) (agent-workflow-test-awr--journal run)) 2)))))

;; ====== CHANGED BY HAND ======

(ert-deftest agent-workflow-runs/changed-by-hand ()
  "Its issue edited: the next steps read it; its type changed: its workflow
kept, said; blocked anew: nothing new starts; closed: its steps stopped,
asked, go on: in progress again; a job's commits gone from the branch:
stopped, asked."
  (agent-workflow-test-awr "byhand"
    (let* ((issue (agent-workflow-test-awr--issue project "By hand"))
           (blocker (agent-workflow-test-awr--issue project "Blocker"))
           (run (agent-workflow-start-run project issue))
           (worktree (agent-workflow-worktree-directory project issue)))
      (agent-workflow-test-awr--agent run "build")
      ;; Its text, its type.
      (agent-workflow-test-awr--update project issue :description "Now with escapes." :type "bug")
      (agent-workflow-watch-run run)
      (should (equal (plist-get (agent-workflow-run-info run) :description) "Now with escapes."))
      (should (equal (plist-get (agent-workflow-run-workflow run) :name) "feature"))
      (should (member "issue-changed" (agent-workflow-test-awr--journal run)))
      ;; Closed by hand: build stopped, asked; go on: in progress, continued.
      (agent-workflow-test-awr--close project issue)
      (agent-workflow-watch-run run)
      (should (equal (agent-workflow-run-why run)
                     "build: its issue was closed by hand: go on (it's in progress again), or cancel the run?"))
      (should-not (plist-get (agent-workflow--job run "build") :agent))
      (agent-workflow--confirm run "go")
      (should (equal (plist-get (agent-workflow-test-awr--shown project issue) :status) "in_progress"))
      (should (agent-workflow-test-awr--agent run "build"))
      ;; Its commit, then build done; a new blocker: nothing new starts (docs
      ;; first: its if holds now that the issue is a bug).
      (agent-workflow-test-awr--commit worktree "lexer.el" "Lexer")
      (agent-workflow-test-awr--block project issue blocker)
      (agent-workflow-watch-run run)
      (agent-workflow-test-awr--finish run "build" nil "built")
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why run)
                                                 (format "docs: waiting: its issue is blocked by %s" blocker)))))
      ;; Its branch reset by hand: build's commit gone.
      (let ((default-directory worktree)) (call-process "git" nil nil nil "reset" "-q" "--hard" "HEAD~1"))
      (agent-workflow-test-awr--close project blocker)
      (agent-workflow-watch-run run)
      (should (string-match-p "the commits of build aren't on the branch any more"
                              (or (agent-workflow-run-why run) ""))))))

(ert-deftest agent-workflow-runs/watch-changing-nothing ()
  "Its issue and branch as they were: the watch neither saves the run nor
tells `agent-workflow-run-functions' (its pane not drawn again, every
30 s); its issue edited: once."
  (agent-workflow-test-awr "watch-same"
    (let* ((issue (agent-workflow-test-awr--issue project "Same"))
           (run (agent-workflow-start-run project issue))
           (told 0)
           (agent-workflow-run-functions (list (lambda (changed) (when (eq changed run) (cl-incf told))))))
      (agent-workflow-test-awr--agent run "build")
      (setq told 0)
      (agent-workflow-watch-run run)
      (should (= told 0))
      (agent-workflow-test-awr--update project issue :description "Edited.")
      (agent-workflow-watch-run run)
      (should (= told 1))
      (should (equal (plist-get (agent-workflow-run-info run) :description) "Edited.")))))

(ert-deftest agent-workflow-runs/watch-reading-later ()
  "A tracker reading later (:issue-later): the watch doesn't wait for its
read, and begins no other of the run's until it's read; the run looked
at once it is (closed by hand: asked).  A read not over after twice
`agent-workflow-queue-check': read again, the first's answer not looked
at."
  (agent-workflow-test-awr "watch-later"
    (let* ((issue (agent-workflow-test-awr--issue project "Later"))
           (run (agent-workflow-start-run project issue))
           (reads nil)
           (agent-workflow--watch-reading nil)
           (agent-workflow-trackers
            (list (append (list :issue-later (lambda (_project id callback) (push (cons id callback) reads)))
                          agent-workflow-test-tracker)))
           ;; Its question: build's, or the next job's once build waits
           ;; (its agent's turn over, asking first: the run's why its).
           (asked (lambda () (seq-find (lambda (job) (eq (plist-get (plist-get (cdr job) :ask) :kind) 'closed))
                                       (agent-workflow-run-jobs run)))))
      (agent-workflow-test-awr--agent run "build")
      (agent-workflow-test-awr--close project issue)
      (agent-workflow-watch-run run)
      (should (equal (mapcar #'car reads) (list issue)))
      (should-not (funcall asked))
      (agent-workflow-watch-run run)
      (should (= (length reads) 1))
      ;; Taken for lost: read again.
      (setcdr (assq run agent-workflow--watch-reading) (- (float-time) (* 3 agent-workflow-queue-check)))
      (agent-workflow-watch-run run)
      (should (= (length reads) 2))
      (let ((read (lambda (callback)
                    (funcall callback (funcall (plist-get agent-workflow-test-tracker :issue) project issue)))))
        ;; The lost one's answer: not looked at.
        (funcall read (cdr (cadr reads)))
        (should-not (agent-workflow-test-awr--wait asked 0.3))
        (funcall read (cdr (car reads)))
        (should (agent-workflow-test-awr--wait asked))
        (should (string-match-p ": its issue was closed by hand: go on" (or (plist-get (cdr (funcall asked)) :why) "")))
        (should-not agent-workflow--watch-reading)
        ;; Asking: not read again.
        (agent-workflow-watch-run run)
        (should (= (length reads) 2))))))

(ert-deftest agent-workflow-runs/runs-folder-removed-by-hand ()
  "An issue's runs' folder removed while its runs are still here: the next
run takes the number after theirs, its own folder; the runs' list shows
each run once."
  (agent-workflow-test-awr "removed"
    (let* ((issue (agent-workflow-test-awr--issue project "Removed"))
           (first (agent-workflow-start-run project issue)))
      (agent-workflow--cancel first)
      (delete-directory (expand-file-name issue (agent-workflow--runs-directory project)) t)
      (let ((second (agent-workflow-start-run project issue)))
        (should (= (agent-workflow-run-n second) 2))
        (should-not (equal (agent-workflow-run-dir second) (agent-workflow-run-dir first)))
        (should (equal (agent-workflow-project-runs project) (list second first)))
        (agent-workflow--cancel second)))))

;; ====== TRUST ======

(ert-deftest agent-workflow-runs/trust ()
  "A project's workflow runs once you trust it (Agent UI's trust: the
project's): refused unasked; asked, run it (this once), trust it
\(confirmed with a yes typed, remembered), or no; a starter's runs without."
  (agent-workflow-test-awr "trust"
    (agent-ui-forget-project project)
    (let ((one (agent-workflow-test-awr--issue project "One"))
          (two (agent-workflow-test-awr--issue project "Two"))
          (three (agent-workflow-test-awr--issue project "Three")))
      (should (equal (cadr (should-error (agent-workflow-start-run project one) :type 'user-error))
                     "trust's workflows run as you, and you don't trust it yet: M-x agent-ui-trust-project in it"))
      (cl-letf (((symbol-function 'read-multiple-choice) (lambda (&rest _) '(?n "no"))))
        (should-error (agent-workflow-start-run project one :ask t) :type 'user-error))
      (cl-letf (((symbol-function 'read-multiple-choice) (lambda (&rest _) '(?y "run it"))))
        (should (agent-workflow-start-run project one :ask t)))
      (should-not (agent-ui-project-trusted-p project))
      ;; Trusted, but not confirmed with a yes: nothing runs, nothing trusted.
      (cl-letf (((symbol-function 'read-multiple-choice) (lambda (&rest _) '(?t "trust the project")))
                ((symbol-function 'yes-or-no-p) (lambda (_) nil)))
        (should-error (agent-workflow-start-run project two :ask t) :type 'user-error))
      (should-not (agent-ui-project-trusted-p project))
      (cl-letf (((symbol-function 'read-multiple-choice) (lambda (&rest _) '(?t "trust the project")))
                ((symbol-function 'yes-or-no-p) (lambda (_) t)))
        (should (agent-workflow-start-run project two :ask t)))
      (should (agent-ui-project-trusted-p project))
      (should (agent-workflow-start-run project three))
      ;; A starter: trusted.
      (agent-ui-forget-project project)
      (let ((starters (agent-workflow-test-tmp-file "awr/trust-starters/")))
        (make-directory (expand-file-name "workflows" starters) t)
        (copy-file (expand-file-name ".agent-workflow/workflows/feature.yml" project)
                   (expand-file-name "workflows/chores.yml" starters) t)
        (with-temp-buffer
          (insert-file-contents (expand-file-name "workflows/chores.yml" starters))
          (goto-char (point-min))
          (while (search-forward "for: [feature]" nil t) (replace-match "for: [chore]"))
          (write-region nil nil (expand-file-name "workflows/chores.yml" starters)))
        (let ((agent-workflow-starters-directory starters)
              (agent-workflow--workflows-cache (make-hash-table :test #'equal)))
          (should (agent-workflow-start-run project (agent-workflow-test-awr--issue project "A chore" "--type" "chore"))))))))

(ert-deftest agent-workflow-runs/a-kept-agent-s-turn ()
  "A failed step fixed, its script steps running again, its agent kept for
its next fix: a turn of its ending (a background command of its done,
waking it), or failing, is none of the run's: it doesn't wait. Fixing, or
its agent step, it does."
  (let* ((workflow '(:name "github"
                     :jobs (("green" :name "green"
                             :steps ((:kind run :run "push.sh" :name "push")
                                     (:kind run :run "watch.sh" :name "watch" :retries 5 :on-fail "ci")))
                            ("docs" :name "docs" :steps ((:kind agent :agent "docs"))))))
         (agent (agent-workflow-agent--make :issue "github" :job "green" :definition "ci"))
         (docs (agent-workflow-agent--make :issue "github" :job "docs" :definition "docs"))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running :workflow workflow
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "green" (list :status 'running :step 1 :agent agent))
                                                    (cons "docs" (list :status 'running :step 0 :agent docs)))))
         (agent-workflow--runs (list run))
         (waits nil))
    (cl-letf (((symbol-function 'agent-workflow--wait) (lambda (_run job why) (push (cons job why) waits))))
      ;; Its script step running: its turn's end, its turn's error, nothing.
      (agent-workflow--turn-over agent)
      (agent-workflow--agent-event agent '((:event . error) (:data . ((:message . "overloaded")))))
      (should-not waits)
      ;; Its on-fail script fixing it first, its agent kept: still nothing.
      (setf (alist-get "green" (agent-workflow-run-jobs run) nil nil #'equal)
            (list :status 'running :step 1 :retry 1 :fix-script t :agent agent))
      (agent-workflow--turn-over agent)
      (should-not waits)
      ;; Fixing it: its turn without done, the run waits.
      (setf (alist-get "green" (agent-workflow-run-jobs run) nil nil #'equal)
            (list :status 'running :step 1 :retry 1 :agent agent))
      (agent-workflow--turn-over agent)
      (should (equal waits '(("green" . "green: its agent ended its turn without saying it's done"))))
      ;; An agent step: it waits too.
      (agent-workflow--turn-over docs)
      (should (equal (car waits) '("docs" . "docs: its agent ended its turn without saying it's done"))))))

;;; agent-workflow-runs-tests.el ends here
