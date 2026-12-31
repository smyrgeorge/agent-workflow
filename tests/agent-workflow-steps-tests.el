;;; agent-workflow-steps-tests.el --- Tests for Agent workflow: steps  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-steps.el: run steps (their exit codes: next, fixed by
;; the job's agent or an on-fail one, broke; timeouts; retries used up, asked;
;; their environment; your checkout's copy of a script), elisp steps, and the
;; built-in merge (into your checkout, waiting for your changes, moving a
;; branch not checked out, a conflict). Runs on a throwaway project (its
;; issues the test tracker's), with stand-in agents (tests/stand-in.el).

;;; Code:

(require 'agent-workflow-test-helper)

;; ====== HELPERS ======

(defun agent-workflow-test-aws--workflow (project text)
  "PROJECT's workflow feature: TEXT."
  (write-region text nil (expand-file-name ".agent-workflow/workflows/feature.yml" project)))

(defun agent-workflow-test-aws--log (run pattern)
  "Non-nil if a log of RUN has PATTERN."
  (seq-some (lambda (file) (with-temp-buffer (insert-file-contents file) (re-search-forward pattern nil t)))
            (directory-files (expand-file-name "logs" (agent-workflow-run-dir run)) t "\\.log\\'")))

(defun agent-workflow-test-aws--end (run)
  "RUN's branch's end, its last commit (:head, a commit) checked and left out."
  (let ((end (agent-workflow-run-branch-end run)))
    (should (string-match-p "\\`[0-9a-f]\\{40\\}\\'" (plist-get end :head)))
    (cl-loop for (key value) on end by #'cddr unless (eq key :head) append (list key value))))

(defun agent-workflow-test-aws--asks (run why)
  "Wait for RUN to ask WHY."
  (should (agent-workflow-test-awr--wait (lambda () (and (agent-workflow-asking run) (equal (agent-workflow-run-why run) why))))))

;; ====== RUN STEPS ======

(ert-deftest agent-workflow-steps/exit-1-fixed-by-the-job-s-agent ()
  "Exit 1: the output to the job's agent, which fixes it and says done; the
step runs again, passes; its output logged and journaled."
  (agent-workflow-test-awr "fixed"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  build:
    steps:
      - agent: build
      - run: test -f fixed.txt || { echo \"not fixed yet\"; exit 1; }
        retries: 2
")
    (let* ((issue (agent-workflow-test-awr--issue project "Fixed"))
           (run (agent-workflow-start-run project issue))
           (worktree (agent-workflow-worktree-directory project issue))
           (agent (agent-workflow-test-awr--agent run "build")))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'waiting))))
      (agent-workflow-done agent nil "built")
      ;; The script fails: its output sent to the same agent.
      (should (agent-workflow-test-awr--wait
               (lambda () (seq-some (lambda (prompt) (and (string-prefix-p (format "its step 2 (%s) returned 1 (try 1 of 3)"
                                                                                   (agent-workflow--short "test -f fixed.txt || { echo \"not fixed yet\"; exit 1; }"))
                                                                           prompt)
                                                          (string-match-p "not fixed yet" prompt)))
                                    (agent-workflow-test-awr--prompts "fixed")))))
      (should (agent-workflow-test-aws--log run "not fixed yet"))
      (should (eq (plist-get (agent-workflow--job run "build") :agent) agent))
      ;; Fixed, said done: run again, it passes.
      (write-region "x" nil (expand-file-name "fixed.txt" worktree))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'waiting))))
      (agent-workflow-done agent nil "fixed")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should (equal (seq-filter (lambda (ev) (member ev '("script-ended" "fixing"))) (agent-workflow-test-awr--journal run))
                     '("script-ended" "fixing" "script-ended"))))))

(ert-deftest agent-workflow-steps/retry-from-an-earlier-step ()
  "A step with retry-from: its exit 1, fixed by the job's agent (told so),
runs its job again from that step: both run again, the second passes; its
tries counted on it; journaled, logged, the steps' names with them."
  (let ((pushes (make-temp-file "pushes")))
    (agent-workflow-test-awr "retryfrom"
      (agent-workflow-test-aws--workflow project (format "description: x
ticket: true
for: [feature]
jobs:
  green:
    steps:
      - agent: build
      - run: echo pushed >> %s
        name: push
      - run: test -f fixed.txt || { echo \"red\"; exit 1; }
        name: watch
        retries: 2
        retry-from: push
" pushes))
      (let* ((issue (agent-workflow-test-awr--issue project "Retry from"))
             (run (agent-workflow-start-run project issue))
             (worktree (agent-workflow-worktree-directory project issue))
             (agent (agent-workflow-test-awr--agent run "green")))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "green") 'waiting))))
        (agent-workflow-done agent nil "built")
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt)
                                        (and (string-prefix-p "its step 3, watch (" prompt)
                                             (string-match-p "returned 1 (try 1 of 3)" prompt)
                                             (string-match-p "its job runs again from its step 2 (push), then this one" prompt)))
                                      (agent-workflow-test-awr--prompts "retryfrom")))))
        (should (equal (with-temp-buffer (insert-file-contents pushes) (buffer-string)) "pushed\n"))
        (write-region "x" nil (expand-file-name "fixed.txt" worktree))
        (agent-workflow-done agent nil "fixed")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        ;; The push ran again, then the watch passed.
        (should (equal (with-temp-buffer (insert-file-contents pushes) (buffer-string)) "pushed\npushed\n"))
        (let ((tries (plist-get (agent-workflow--job run "green") :tries)))
          (should (equal (alist-get 1 tries) 2))
          (should (equal (alist-get 2 tries) 2)))
        (should (equal (seq-filter (lambda (ev) (member ev '("script-ended" "fixing" "retry-from"))) (agent-workflow-test-awr--journal run))
                       '("script-ended" "script-ended" "fixing" "retry-from" "script-ended" "script-ended")))
        (with-temp-buffer
          (insert-file-contents (expand-file-name "log.txt" (agent-workflow-run-dir run)))
          (should (search-forward "step 3 (watch) fixed: run again from step 2 (push)" nil t))
          (goto-char (point-min))
          (should (search-forward "step 2 (push) started (run)" nil t)))))
    (delete-file pushes)))

(ert-deftest agent-workflow-steps/exit-3-fails-the-run ()
  "Exit 3: the run failed at once (no agent sent, nothing asked), its job
failed, the jobs after it never started, its issue open again; said as a
run needing you is; logged; read back failed, not restored; not sent back.
An elisp: step's agent-workflow-abort: the same."
  (agent-workflow-test-awr "fails"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    steps:
      - run: echo checking
      - run: echo \"gh isn't installed\" >&2; exit 3
        name: gh
  after:
    needs: check
    run: echo after > after.txt
")
    (let* ((issue (agent-workflow-test-awr--issue project "Fails"))
           (said nil)
           (agent-workflow-needs-you-functions (list (lambda (_run why) (push why said))))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'failed))))
      (should (equal (agent-workflow-run-why run) "check: its step 2, gh (echo \"gh isn't installed\" >&2; exit 3): gh isn't installed"))
      (should (eq (agent-workflow-test-awr--job run "check") 'failed))
      (should (eq (agent-workflow-test-awr--job run "after") 'pending))
      (should-not (agent-workflow-asking run))
      (should-not (agent-workflow-agents project))
      (should (member (concat "failed: " (agent-workflow-run-why run)) said))
      (should (equal (plist-get (agent-workflow-test-awr--shown project issue) :status) "open"))
      (should (member "failed" (agent-workflow-test-awr--journal run)))
      (with-temp-buffer
        (insert-file-contents (expand-file-name "log.txt" (agent-workflow-run-dir run)))
        (should (search-forward "run failed: check: its step 2, gh" nil t)))
      (should-error (agent-workflow--back run "check") :type 'user-error)
      ;; Read back (Emacs started again): failed, its job too; not restored.
      (let ((back (agent-workflow--read-run (agent-workflow-run-dir run))))
        (should (eq (agent-workflow-run-state back) 'failed))
        (should (eq (plist-get (cdr (assoc "check" (agent-workflow-run-jobs back))) :status) 'failed)))
      (should (memq 'failed agent-workflow--ended))))
  (agent-workflow-test-awr "aborts"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    elisp: (signal 'agent-workflow-abort '(\"no gh here\"))
")
    (let ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Aborts"))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'failed))))
      (should (string-match-p "no gh here" (agent-workflow-run-why run)))))
  ;; Another job startable beside it: the run failed stays failed, the
  ;; other not started after (it never came back to life, running).
  (agent-workflow-test-awr "aborts-beside"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  a:
    elisp: (signal 'agent-workflow-abort '(\"no gh here\"))
  b:
    run: echo b
")
    (let ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Aborts beside"))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'failed))))
      (agent-workflow-test-awr--wait (lambda () nil) 1)
      (should (eq (agent-workflow-run-state run) 'failed))
      (should (eq (agent-workflow-test-awr--job run "a") 'failed))
      (should (eq (agent-workflow-test-awr--job run "b") 'pending))
      (should-not (member "job-started" (cdr (member "failed" (agent-workflow-test-awr--journal run)))))
      ;; Set running again: refused, it's over.
      (agent-workflow--set-state run 'running)
      (should (eq (agent-workflow-run-state run) 'failed)))))

(ert-deftest agent-workflow-steps/broke-timeout-skip ()
  "Another exit code: it broke, asked (no agent sent); skip goes on. A
timeout: broke too; stop waits, skip after."
  (agent-workflow-test-awr "broke"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    steps:
      - run: exit 4
      - run: sleep 5
        timeout: 1s
      - run: echo fine
")
    (let ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Broke"))))
      (agent-workflow-test-aws--asks run "check: its step 1 (exit 4) broke (it returned 4): run it again, skip it, or stop?")
      (should-not (agent-workflow-agents project))
      (should-error (agent-workflow--confirm run "accept") :type 'user-error)
      (agent-workflow--confirm run "skip")
      (agent-workflow-test-aws--asks run "check: its step 2 (sleep 5) ran out of time: run it again, skip it, or stop?")
      (agent-workflow--confirm run "stop")
      (should (equal (agent-workflow-run-why run) "check: stopped by you"))
      (agent-workflow--confirm run "skip")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should (agent-workflow-test-aws--log run "fine")))))

(ert-deftest agent-workflow-steps/retries-used-up-then-an-on-fail-agent ()
  "A script-only job, no retries: its first failure asked; go, with a note:
an agent with its on-fail agent started, told the output and your note;
fixed, run again."
  (agent-workflow-test-awr "onfail"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    run: test -f ok.txt || { echo missing ok.txt; exit 1; }
    on-fail: build
")
    (let* ((issue (agent-workflow-test-awr--issue project "On fail"))
           (run (agent-workflow-start-run project issue)))
      (agent-workflow-test-aws--asks run (format "check: its step 1 (%s) returned 1, its retries used up: go on, skip it, or stop?"
                                   (agent-workflow--short "test -f ok.txt || { echo missing ok.txt; exit 1; }")))
      (should-not (agent-workflow-agents project))
      (agent-workflow--confirm run "go" :notes '(("check" . "write ok.txt")))
      (let ((agent (agent-workflow-test-awr--agent run "check")))
        (should (equal (agent-workflow-agent-definition agent) "build"))
        (should (agent-workflow-test-awr--wait
                 (lambda () (seq-some (lambda (prompt) (and (string-match-p "missing ok.txt" prompt)
                                                            (string-match-p "The user adds: write ok.txt" prompt)))
                                      (agent-workflow-test-awr--prompts "onfail")))))
        (write-region "x" nil (expand-file-name "ok.txt" (agent-workflow-worktree-directory project issue)))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "check") 'waiting))))
        (agent-workflow-done agent nil "wrote it"))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))))

(ert-deftest agent-workflow-steps/sent-back-while-its-on-fail-script-runs ()
  "Sent back while its on-fail script runs: the script stopped, the job
not left waiting on it (its agent heard again), nor an OK to a protected
merge kept for its next round (doom-38o.72)."
  (agent-workflow-test-awr "onfail-back"
    ;; Its first round fails, its next passes: a file outside its
    ;; worktree (a job's own, made again for its next round).
    (agent-workflow-test-aws--workflow project (format "description: x
ticket: true
for: [feature]
jobs:
  check:
    run: test -f %s || { touch %s; exit 1; }
    retries: 1
    on-fail:
      run: sleep 30
" (agent-workflow-test-tmp-file "onfail-back-ok") (agent-workflow-test-tmp-file "onfail-back-ok")))
    (let* ((issue (agent-workflow-test-awr--issue project "On fail back"))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (plist-get (agent-workflow--job run "check") :fix-script))))
      (agent-workflow--job-set run "check" :protected-ok t)
      (agent-workflow--back run "check")
      (should-not (plist-get (agent-workflow--job run "check") :fix-script))
      (should-not (plist-get (agent-workflow--job run "check") :protected-ok))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should-not (plist-get (agent-workflow--job run "check") :fix-script)))))

(ert-deftest agent-workflow-steps/a-script-printing-what-isnt-utf-8 ()
  "A script printing what isn't UTF-8: its step ends all the same, its
journal and state written, the bytes as U+FFFD (doom-38o.71)."
  (agent-workflow-test-awr "raw-bytes"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    run: printf 'bad \\377\\376 bytes\\n'
  later:
    needs: check
    run: printf 'cut \\342\\234'; exit 1
")
    (let* ((issue (agent-workflow-test-awr--issue project "Raw bytes"))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "check") 'done))))
      (should (agent-workflow-test-awr--wait (lambda () (plist-get (agent-workflow--job run "later") :ask))))
      (let ((journal (with-temp-buffer
                       (insert-file-contents (expand-file-name "journal.jsonl" (agent-workflow-run-dir run)))
                       (buffer-string)))
            (state (with-temp-buffer
                     (insert-file-contents (expand-file-name "state.json" (agent-workflow-run-dir run)))
                     (json-parse-buffer :object-type 'plist :null-object nil))))
        (should (string-search "bad \uFFFD\uFFFD bytes" journal))
        (should (string-search "cut \uFFFD"
                               (plist-get (plist-get (aref (plist-get state :jobs) 1) :ask) :output)))))))

(ert-deftest agent-workflow-steps/a-discard-refused-changes-nothing ()
  "Sent back discarding its work, its worktree gone (a done run's): refused
before anything changes, the run as it was; sent back after, without
discarding, it runs again (doom-38o.81)."
  (agent-workflow-test-awr "discard-refused"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    run: echo ok
")
    (let* ((issue (agent-workflow-test-awr--issue project "Discard refused"))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (when (file-directory-p (agent-workflow--work-directory run))
        (agent-workflow-worktree-remove project issue t))
      (should-error (agent-workflow--back run "check" :discard t) :type 'user-error)
      (should (eq (agent-workflow-run-state run) 'done))
      (should (eq (agent-workflow-test-awr--job run "check") 'done))
      (should-not (plist-get (agent-workflow--job run "check") :back))
      (should (equal (agent-workflow--back run "check") '("check")))
      ;; Running again, its time counted again, said (doom-38o.76).
      (should (agent-workflow-run-active-since run))
      (should (member "state" (seq-drop-while (lambda (e) (not (equal e "went-back"))) (agent-workflow-test-awr--journal run))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))))

(ert-deftest agent-workflow-steps/its-variables-filled ()
  "{output} the failing step's output, {try} its tries, {diff.stat} the
branch's changes against the main branch: filled for the agent fixing it
\(doom-38o.80)."
  (agent-workflow-test-awr "variables"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    run: test -f ok.txt || { echo missing ok.txt; exit 1; }
    retries: 1
    on-fail: build
")
    (let* ((issue (agent-workflow-test-awr--issue project "Variables"))
           (run (agent-workflow-start-run project issue))
           (agent (agent-workflow-test-awr--agent run "check"))
           (values (agent-workflow--agent-values agent)))
      (should (string-match-p "missing ok.txt" (cdr (assoc "output" values))))
      (should (equal (cdr (assoc "try" values)) "1"))
      (should (equal (cdr (assoc "diff.stat" values)) ""))
      (agent-workflow-test-awr--commit (agent-workflow-worktree-directory project issue) "lexer.el" "Lexer")
      (should (string-match-p "lexer.el | 1 +" (agent-workflow--diff-stat run))))))

(ert-deftest agent-workflow-steps/done-refused-during-a-script ()
  "Its agent saying done while its job's step is a script (a command it
left running, ending): refused, the script's step going on to its end
\(doom-38o.78)."
  (agent-workflow-test-awr "done-during-script"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  build:
    steps:
      - agent: build
      - run: sleep 2
")
    (let* ((issue (agent-workflow-test-awr--issue project "Done during a script"))
           (run (agent-workflow-start-run project issue))
           (agent (agent-workflow-test-awr--agent run "build")))
      (agent-workflow-test-awr--finish-step run "build")
      (should (agent-workflow-test-awr--wait (lambda () (eql (plist-get (agent-workflow--job run "build") :step) 1))))
      (should (string-match-p "isn't yours now"
                              (cadr (should-error (agent-workflow-done agent nil "again") :type 'user-error))))
      (should (eql (plist-get (agent-workflow--job run "build") :step) 1))
      (should (eq (agent-workflow-test-awr--job run "build") 'running))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))))

(ert-deftest agent-workflow-steps/a-skipped-job-read-again-when-sent-back ()
  "A job its if: skipped, then the job it needs sent back: pending again, its
if: read anew, its round kept; the dry run the same (doom-38o.84)."
  (let ((marker (agent-workflow-test-tmp-file (format "skipped-marker-%d" (random 100000)))))
    (agent-workflow-test-awr "skipped-back"
      (agent-workflow-test-aws--workflow project (format "description: x
ticket: true
for: [feature]
jobs:
  build:
    run: echo build
  docs:
    needs: build
    if: (file-exists-p %S)
    run: echo docs
" marker))
      (let* ((issue (agent-workflow-test-awr--issue project "Skipped back"))
             (run (agent-workflow-start-run project issue)))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (eq (agent-workflow-test-awr--job run "docs") 'skipped))
        (write-region "" nil marker)
        (should (equal (agent-workflow--back run "build") '("build" "docs")))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (eq (agent-workflow-test-awr--job run "docs") 'done))
        (should (eql (plist-get (agent-workflow--job run "docs") :round) 1))))))

(ert-deftest agent-workflow-steps/an-on-fail-script ()
  "on-fail: {run: ...}: a failed step's script first, FAILED_STEP and
FAILED_OUTPUT in its environment, its output a log of its own. Exit 0 it
fixed it: the step runs again, no agent. 1 it couldn't: to its on-fail
agent, told the step's output and the script's; with no agent, the run
asks you. Other, it broke: the run asks you."
  ;; It fixes it: no agent; the step run again, passing.
  (agent-workflow-test-awr "onfail-run"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    name: check
    run: test -f ok.txt || { echo missing ok.txt; exit 1; }
    retries: 2
    on-fail:
      run: 'echo \"fixing $FAILED_STEP: $FAILED_OUTPUT\"; touch ok.txt'
")
    (let* ((issue (agent-workflow-test-awr--issue project "On fail run"))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should-not (agent-workflow-agents project))
      (should (member "fix-script" (agent-workflow-test-awr--journal run)))
      (should (member "fix-script-ended" (agent-workflow-test-awr--journal run)))
      (should (agent-workflow-test-aws--log run "fixing check: missing ok.txt"))
      (should (seq-some (lambda (file) (string-suffix-p ".on-fail.log" file))
                        (directory-files (expand-file-name "logs" (agent-workflow-run-dir run)))))
      (should (eql (alist-get 0 (plist-get (agent-workflow--job run "check") :tries)) 2))))
  ;; It can't: its agent, told both.
  (agent-workflow-test-awr "onfail-both"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    run: test -f ok.txt || { echo missing ok.txt; exit 1; }
    retries: 1
    on-fail:
      run: echo cannot fix it; exit 1
      agent: build
")
    (let* ((issue (agent-workflow-test-awr--issue project "On fail both"))
           (run (agent-workflow-start-run project issue))
           (agent (agent-workflow-test-awr--agent run "check")))
      (should (equal (agent-workflow-agent-definition agent) "build"))
      (should (agent-workflow-test-awr--wait
               (lambda () (seq-some (lambda (prompt) (and (string-match-p "missing ok.txt" prompt)
                                                          (string-match-p "on-fail script ran first and couldn't fix it" prompt)
                                                          (string-match-p "cannot fix it" prompt)))
                                    (agent-workflow-test-awr--prompts "onfail-both")))))
      (write-region "x" nil (expand-file-name "ok.txt" (agent-workflow-worktree-directory project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "check") 'waiting))))
      (agent-workflow-done agent nil "wrote it")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))))
  ;; It can't, no agent: it asks you; it broke: it asks you.
  (agent-workflow-test-awr "onfail-alone"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    run: echo nope; exit 1
    retries: 1
    on-fail:
      run: exit 1
  other:
    run: echo nope; exit 1
    retries: 1
    on-fail:
      run: exit 7
")
    (let* ((issue (agent-workflow-test-awr--issue project "On fail alone"))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "check") 'waiting))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "other") 'waiting))))
      (should (string-match-p "its on-fail script couldn't fix it"
                              (plist-get (agent-workflow--job run "check") :why)))
      (should (string-match-p "its on-fail script broke (it returned 7)"
                              (plist-get (agent-workflow--job run "other") :why)))
      (should-not (agent-workflow-agents project))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-steps/a-cancelled-run-s-worktree-removed ()
  "A run cancelled keeps its worktree; removed (M-x
agent-workflow-remove-worktree, asked first, saying what goes): its changes
not committed lost, its branch deleted with no commit of its own, else
kept; journaled. Not over, or nothing left: refused."
  (agent-workflow-test-awr "remove-worktree"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  build:
    run: sleep 30
")
    (let* ((one (agent-workflow-test-awr--issue project "No commit"))
           (run (agent-workflow-start-run project one))
           (asked nil))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awr--at-work-p run "build"))))
      (should-error (agent-workflow--remove-worktree run) :type 'user-error)
      (agent-workflow--cancel run)
      (should (agent-workflow--worktree-left-p run))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (question) (setq asked question) t)))
        (should (agent-workflow-remove-worktree run)))
      (should (string-match-p "deleted (no commit of its own)" asked))
      (should-not (file-exists-p (agent-workflow-worktree-directory project one)))
      (should (plist-get (agent-workflow-run-branch-end run) :deleted))
      (should (member "worktree-removed" (agent-workflow-test-awr--journal run)))
      (should-not (agent-workflow--worktree-left-p run)))
    ;; A commit of its own and a file not committed: the file lost, said;
    ;; its branch kept.
    (let* ((two (agent-workflow-test-awr--issue project "A commit"))
           (run (agent-workflow-start-run project two))
           (worktree (agent-workflow-worktree-directory project two))
           (asked nil))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awr--at-work-p run "build"))))
      (let ((default-directory worktree))
        (write-region "a" nil "a.txt")
        (call-process "git" nil nil nil "add" "a.txt")
        (call-process "git" nil nil nil "-c" "user.name=T" "-c" "user.email=t@t" "commit" "-qm" "a")
        (write-region "b" nil "b.txt"))
      (agent-workflow--cancel run)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (question) (setq asked question) t)))
        (agent-workflow-remove-worktree run))
      (should (string-match-p "Its 1 file not committed is lost" asked))
      (should (string-match-p "is kept (1 commit of its own)" asked))
      (should-not (file-exists-p worktree))
      (should (plist-get (agent-workflow-run-branch-end run) :why))
      (should (agent-workflow-issue-branch-made project two)))))

(ert-deftest agent-workflow-steps/a-cancelled-run-s-worktree-removed-by-itself ()
  "A run cancelled: its worktree removed by itself after
`agent-workflow-worktree-removal-delay' seconds, its pane counting down
(Keep worktree); its branch deleted (no commit of its own); its git line's
buttons gone with it. Keep worktree: it stays. Changes not committed: never
by itself."
  (agent-workflow-test-awr "auto-remove"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  build:
    run: sleep 30
")
    (let* ((agent-workflow-worktree-removal-delay 1)
           (one (agent-workflow-test-awr--issue project "Removed"))
           (run (agent-workflow-start-run project one)))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awr--at-work-p run "build"))))
      (agent-workflow--cancel run)
      (should (agent-workflow-worktree-removal-time run))
      (let ((removal (nth 3 (agent-workflow--pane-git run (agent-workflow-run-where run t)))))
        (should (equal (plist-get removal :type) "countdown"))
        (should (equal (mapcar (lambda (a) (plist-get a :label)) (plist-get removal :actions)) '("Keep worktree"))))
      (should (agent-workflow-test-awr--wait (lambda () (not (agent-workflow--worktree-left-p run)))))
      (should (plist-get (agent-workflow-run-branch-end run) :deleted))
      (should (agent-workflow-test-aws--log-line run "its worktree removed, by itself, 1s after it ended\\'"))
      (let ((elements (agent-workflow--pane-git run (agent-workflow-run-where run t))))
        (should-not (plist-get (car elements) :actions))
        (should-not (nth 3 elements))))
    ;; Kept: it stays.
    (let* ((agent-workflow-worktree-removal-delay 1)
           (two (agent-workflow-test-awr--issue project "Kept"))
           (run (agent-workflow-start-run project two)))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awr--at-work-p run "build"))))
      (agent-workflow--cancel run)
      (agent-workflow-keep-worktree run)
      (should-not (agent-workflow-worktree-removal-time run))
      (sleep-for 1.5)
      (should (agent-workflow--worktree-left-p run))
      (should (member "worktree-kept" (agent-workflow-test-awr--journal run))))
    ;; A change not committed: never by itself.
    (let* ((agent-workflow-worktree-removal-delay 1)
           (three (agent-workflow-test-awr--issue project "Changed"))
           (run (agent-workflow-start-run project three)))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awr--at-work-p run "build"))))
      (write-region "x" nil (expand-file-name "new.txt" (agent-workflow-worktree-directory project three)))
      (agent-workflow--cancel run)
      (should-not (agent-workflow-worktree-removal-time run))
      (should (agent-workflow--worktree-left-p run)))
    ;; A new run on its issue before its time: its removal called off, the
    ;; worktree the new run's (doom-38o.70).
    (let* ((agent-workflow-worktree-removal-delay 1)
           (four (agent-workflow-test-awr--issue project "Again"))
           (run (agent-workflow-start-run project four)))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awr--at-work-p run "build"))))
      (agent-workflow--cancel run)
      (should (agent-workflow-worktree-removal-time run))
      (let ((again (agent-workflow-start-run project four)))
        (should-not (agent-workflow-worktree-removal-time run))
        (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awr--at-work-p again "build"))))
        (sleep-for 1.5)
        (should (file-exists-p (expand-file-name ".git" (agent-workflow-worktree-directory project four))))
        (should (eq (agent-workflow-test-awr--job again "build") 'running))
        (should-not (agent-workflow-run-branch-end again))
        ;; Nor the old run's to remove, even once the new one's over.
        (should-not (agent-workflow--worktree-left-p run))
        (agent-workflow--cancel again)
        (should-not (agent-workflow--worktree-left-p run))))))

(ert-deftest agent-workflow-steps/sent-back-to-a-step-once ()
  "A job sent back to its step 2: that round starts there; a later round of
it (its job before rerun, it with it) from its first step again."
  (agent-workflow-test-awr "back-step"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  build:
    run: echo build
  check:
    needs: build
    steps:
      - name: lint
        run: echo lint
      - name: test
        run: test -f ok.txt || exit 1
")
    (let* ((issue (agent-workflow-test-awr--issue project "Back to a step"))
           (run (agent-workflow-start-run project issue)))
      (cl-flet ((waits () (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "check") 'waiting)))))
                (starts ()
                  ;; Each round of check: the step it started from.
                  (let ((events (agent-workflow--journal-events (agent-workflow-run-dir run)))
                        (from nil) (started nil))
                    (dolist (event events)
                      (when (equal (plist-get event :job) "check")
                        (pcase (plist-get event :ev)
                          ("job-started" (setq started t))
                          ("step-starting" (when started (push (plist-get event :step) from) (setq started nil))))))
                    (nreverse from))))
        (waits)
        (agent-workflow--back run "check" :step 1)
        (should (agent-workflow-test-awr--wait (lambda () (equal (starts) '(0 1)))))
        (waits)
        (agent-workflow--back run "build" :step 0)
        (should (agent-workflow-test-awr--wait (lambda () (equal (starts) '(0 1 0)))))
        (waits)
        (should-not (plist-get (plist-get (agent-workflow--job run "check") :back) :step))))))

(ert-deftest agent-workflow-steps/rerun-of-a-job-skipped ()
  "An outcome rerunning a job its if: skipped: nothing to send back to; the
job waits for you, saying so (not left running); skipped, on as if done.
A rerun of a job it needs, directly or not, passes the check."
  (should (equal (sort (agent-workflow--before '(("review" "security") ("security" "build") ("build")) "review") #'string<)
                 '("build" "security")))
  (agent-workflow-test-awr "rerun-skipped"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  security:
    if: (member \"security\" (issue-labels))
    run: echo security
  review:
    needs: security
    agent: review
    outcomes:
      insecure: rerun security
")
    (let* ((issue (agent-workflow-test-awr--issue project "Rerun skipped"))
           (run (agent-workflow-start-run project issue))
           (agent (agent-workflow-test-awr--agent run "review")))
      (should (eq (agent-workflow-test-awr--job run "security") 'skipped))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "review") 'waiting))))
      (agent-workflow-done agent "insecure" "not safe")
      (agent-workflow-test-aws--asks run "review: its outcome insecure reruns security, which hasn't run (skipped): run its step again, skip it (on as if done), or stop?")
      (agent-workflow--confirm run "skip")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))))

(ert-deftest agent-workflow-steps/a-script-that-can-t-start ()
  "A run: step whose interpreter isn't there: its step broke, the run
asking (not its job left running)."
  (agent-workflow-test-awr "cant-start"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    shell: no-such-interpreter-here
    run: print('x')
")
    (let ((run (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Can't start"))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'broke))))
      (should (string-match-p "\\`check: its step 1 can't start: .*no-such-interpreter-here" (agent-workflow-run-why run)))
      (should (eq (agent-workflow-test-awr--job run "check") 'waiting))
      (should-not (plist-get (agent-workflow--job run "check") :process))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-steps/a-fix-interrupted ()
  "A failed step's agent fixing it, interrupted (budget, pause now):
continued, the step runs afresh, once, then the next; skipped, the next at
once (not the step again)."
  (dolist (answer '(continue skip))
    (agent-workflow-test-awr (format "fix-interrupted-%s" answer)
      (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    steps:
      - name: test
        run: test -f ok.txt || { echo missing; exit 1; }
        retries: 1
        on-fail: build
      - name: next
        run: echo next
")
      (let* ((issue (agent-workflow-test-awr--issue project "Fix interrupted"))
             (run (agent-workflow-start-run project issue)))
        (agent-workflow-test-awr--agent run "check")
        (agent-workflow--interrupt run "check")
        (should-not (plist-get (agent-workflow--job run "check") :retry))
        (write-region "x" nil (expand-file-name "ok.txt" (agent-workflow-worktree-directory project issue)))
        (pcase answer
          ('continue (agent-workflow--continue run))
          ('skip (agent-workflow--confirm run "skip")))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        ;; After the interrupt: test run once (continued) or not (skipped).
        (let ((after (cdr (member "interrupted" (mapcar (lambda (event)
                                                          (if (equal (plist-get event :ev) "step-started")
                                                              (format "started %s" (plist-get event :step))
                                                            (plist-get event :ev)))
                                                        (agent-workflow--journal-events (agent-workflow-run-dir run)))))))
          (should (equal (seq-filter (lambda (ev) (string-prefix-p "started" ev)) after)
                         (if (eq answer 'continue) '("started 0" "started 1") '("started 1")))))))))

(ert-deftest agent-workflow-steps/environment-shell-and-your-copy ()
  "A script's environment; shell: its interpreter; a script of
.agent-workflow/ run from your checkout, not the branch."
  (agent-workflow-test-awr "env"
    (make-directory (expand-file-name ".agent-workflow/scripts" project) t)
    (write-region "echo from your checkout\n" nil (expand-file-name ".agent-workflow/scripts/check.sh" project))
    (set-file-modes (expand-file-name ".agent-workflow/scripts/check.sh" project) #o755)
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  check:
    steps:
      - shell: python3
        run: |
          import os
          print(\"env\", os.environ[\"ISSUE\"], os.environ[\"JOB\"], os.environ[\"BRANCH\"], os.environ[\"MAIN_BRANCH\"], os.environ[\"TRY\"])
      - run: .agent-workflow/scripts/check.sh
")
    (let* ((issue (agent-workflow-test-awr--issue project "Env"))
           (run (agent-workflow-start-run project issue)))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should (agent-workflow-test-aws--log run (format "^env %s check feat/%s-env %s 1$" (regexp-quote issue) (regexp-quote issue)
                                          (agent-workflow-main-branch project))))
      (should (agent-workflow-test-aws--log run "^from your checkout$")))))

;; ====== LISP ======

(ert-deftest agent-workflow-steps/elisp ()
  "Lisp in your Emacs, the run's helpers bound: returning goes on;
agent-workflow-fail is exit 1 (asked, no retries); another error broke."
  (agent-workflow-test-awr "elisp"
    (agent-workflow-test-aws--workflow project "description: x
ticket: true
for: [feature]
jobs:
  lisp:
    steps:
      - elisp: (setq agent-workflow-test-aws--seen (list (issue-id) (issue-type) default-directory))
      - elisp: (signal 'agent-workflow-fail '(\"not good\"))
      - elisp: (car 1)
")
    (defvar agent-workflow-test-aws--seen nil)
    (let* ((issue (agent-workflow-test-awr--issue project "Lisp"))
           (run (agent-workflow-start-run project issue)))
      (agent-workflow-test-aws--asks run "lisp: its step 2 (elisp) returned 1, its retries used up: go on, skip it, or stop?")
      (should (equal (butlast agent-workflow-test-aws--seen) (list issue 'feature)))
      (should (string-prefix-p (agent-workflow-snapshot-directory project issue "lisp") (nth 2 agent-workflow-test-aws--seen)))
      (agent-workflow--confirm run "skip")
      (agent-workflow-test-aws--asks run "lisp: its step 3 (elisp) broke (it returned 2): run it again, skip it, or stop?")
      (agent-workflow--confirm run "skip")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))))

;; ====== MERGE ======

(defconst agent-workflow-test-aws--merge "description: x
ticket: true
for: [feature]
jobs:
  build:
    agent: build
  merge:
    needs: build
    uses: merge
    with:
      suite: test -f lexer.el
    on-fail: build
")

(defun agent-workflow-test-aws--build (run project issue file text)
  "RUN's build: its agent commits FILE with TEXT, says done."
  (let ((agent (agent-workflow-test-awr--agent run "build"))
        (worktree (agent-workflow-worktree-directory project issue)))
    (let ((default-directory worktree))
      (write-region text nil file)
      (call-process "git" nil nil nil "add" file)
      (call-process "git" nil nil nil "-c" "user.name=A" "-c" "user.email=a@a" "commit" "-q" "-m" (concat "Add " file)))
    (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'waiting))))
    (agent-workflow-done agent nil "built")))

(ert-deftest agent-workflow-steps/merge-into-your-checkout ()
  "Tried with its suite, then merged into your checkout's main branch;
waiting first for your change to a file it changes; the issue closed."
  (agent-workflow-test-awr "merge"
    (agent-workflow-test-aws--workflow project agent-workflow-test-aws--merge)
    (let* ((issue (agent-workflow-test-awr--issue project "Merged"))
           (run (agent-workflow-start-run project issue))
           (main (agent-workflow-main-branch project)))
      ;; A change of yours to the file it adds.
      (write-region "mine\n" nil (expand-file-name "lexer.el" project))
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      (agent-workflow-test-aws--asks run "merge: its merge waits: your checkout has changes in lexer.el: commit or stash them, then go")
      (delete-file (expand-file-name "lexer.el" project))
      (agent-workflow--confirm run "go")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (let ((default-directory project))
        (should (equal (string-trim (shell-command-to-string "git branch --show-current")) main))
        (should (file-exists-p (expand-file-name "lexer.el" project)))
        (should (string-match-p (concat "Merge feat/" (regexp-quote issue)) (shell-command-to-string "git log -1 --format=%s"))))
      (should (equal (plist-get (agent-workflow-test-awr--shown project issue) :status) "closed"))
      (should-not (file-exists-p (agent-workflow-snapshot-directory project issue "merge-try"))))))

(ert-deftest agent-workflow-steps/your-commit-while-its-suite-ran ()
  "Main checked out in your checkout, your commit there while the merge's
suite ran: never merged blind there: tried again on it (here a conflict:
its agent asked to rebase); your checkout never left mid-merge."
  (agent-workflow-test-awr "checkout-moved"
    (agent-workflow-test-aws--workflow project (replace-regexp-in-string "suite: test -f lexer.el" "suite: sleep 2; test -f lexer.el"
                                                           agent-workflow-test-aws--merge))
    (let* ((issue (agent-workflow-test-awr--issue project "Yours meanwhile"))
           (run (agent-workflow-start-run project issue))
           (default-directory project))
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      (should (agent-workflow-test-awr--wait (lambda () (process-live-p (plist-get (agent-workflow--job run "merge") :process)))))
      (agent-workflow-test-awr--commit project "lexer.el" "your lexer")
      (should (agent-workflow-test-awr--wait (lambda () (seq-some (lambda (prompt) (string-match-p "Rebase it onto" prompt))
                                                    (agent-workflow-test-awr--prompts "checkout-moved")))
                               30))
      (should (member "main-moved" (agent-workflow-test-awr--journal run)))
      (should-not (file-exists-p (expand-file-name (agent-workflow--git "rev-parse" "--git-path" "MERGE_HEAD"))))
      ;; Nothing of a merge left there (the project's own workflow files
      ;; aside, never committed here).
      (should-not (seq-remove (lambda (line) (string-prefix-p "?? " line)) (agent-workflow--git-lines "status" "--porcelain")))
      (should (equal (agent-workflow--git "log" "-1" "--format=%s") "your lexer"))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-steps/merge-a-branch-not-checked-out ()
  "The main branch checked out nowhere: moved to the merge, no tree
touched."
  (agent-workflow-test-awr "moved"
    (agent-workflow-test-aws--workflow project agent-workflow-test-aws--merge)
    (let* ((issue (agent-workflow-test-awr--issue project "Moved"))
           (main (agent-workflow-main-branch project))
           (run (agent-workflow-start-run project issue)))
      (let ((default-directory project)) (call-process "git" nil nil nil "checkout" "-q" "-b" "elsewhere"))
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (let ((default-directory project))
        (should-not (file-exists-p (expand-file-name "lexer.el" project)))
        (should (equal (shell-command-to-string (format "git show %s:lexer.el" main)) "theirs\n"))))))

(defun agent-workflow-test-aws--log-line (run pattern)
  "Non-nil if a line of RUN's log has PATTERN."
  (seq-some (lambda (line) (string-match-p pattern line)) (agent-workflow-log-lines run)))

(ert-deftest agent-workflow-steps/main-moved-while-its-suite-ran ()
  "Main checked out nowhere, moved while the merge's suite ran (another run
merged): not overwritten, the merge tried again on it; both on main."
  (agent-workflow-test-awr "main-moved"
    (agent-workflow-test-aws--workflow project (replace-regexp-in-string "suite: test -f lexer.el" "suite: sleep 2; test -f lexer.el"
                                                           agent-workflow-test-aws--merge))
    (let* ((issue (agent-workflow-test-awr--issue project "Moved"))
           (main (agent-workflow-main-branch project))
           (run (agent-workflow-start-run project issue))
           (default-directory project))
      (call-process "git" nil nil nil "checkout" "-q" "-b" "elsewhere")
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      ;; Its suite running: main moves.
      (should (agent-workflow-test-awr--wait (lambda () (process-live-p (plist-get (agent-workflow--job run "merge") :process)))))
      (let ((other (agent-workflow--git "commit-tree" "-p" main "-m" "Another run's merge"
                                        (agent-workflow--git "rev-parse" (concat main "^{tree}")))))
        (agent-workflow--git "update-ref" (concat "refs/heads/" main) other)
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)) 30))
        (should (eql 0 (call-process "git" nil nil nil "merge-base" "--is-ancestor" other main)))
        (should (equal (agent-workflow--git "show" (concat main ":lexer.el")) "theirs"))
        (should (agent-workflow-test-aws--log-line run "moved while its merge was tried: tried again on it"))))))

(ert-deftest agent-workflow-steps/a-merge-interrupted ()
  "Interrupted while its merge's suite runs: the suite killed, its worktree
gone, nothing more of it said to the run; gone on with, merged once."
  (agent-workflow-test-awr "merge-interrupted"
    (let ((go (agent-workflow-test-tmp-file "awr/merge-interrupted-go")))
      (agent-workflow-test-aws--workflow
       project (string-replace "suite: test -f lexer.el" (format "suite: test -f %s || exec sleep 60" go)
                               agent-workflow-test-aws--merge))
      (let* ((issue (agent-workflow-test-awr--issue project "Interrupted"))
             (run (agent-workflow-start-run project issue))
             (process nil))
        (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
        (should (agent-workflow-test-awr--wait
                 (lambda () (setq process (plist-get (agent-workflow--job run "merge") :process)))))
        (agent-workflow--interrupt run "merge")
        (should (agent-workflow-test-awr--wait (lambda () (not agent-workflow--merges))))
        (should-not (process-live-p process))
        (should-not (file-exists-p (agent-workflow-snapshot-directory project issue "merge-try")))
        (should (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'interrupted))
        (should-not (member "script-ended" (agent-workflow-test-awr--journal run)))
        (write-region "" nil go nil 'silent)
        (agent-workflow--confirm run "go")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (length= (seq-filter (lambda (event) (equal event "merged")) (agent-workflow-test-awr--journal run))
                         1))))))

(ert-deftest agent-workflow-steps/its-branch-deleted-once-merged ()
  "A run done, merged (your checkout on another branch): its branch
deleted, its log saying so; its pane's where and status's too."
  (agent-workflow-test-awr "branch-deleted"
    (agent-workflow-test-aws--workflow project agent-workflow-test-aws--merge)
    (let* ((issue (agent-workflow-test-awr--issue project "Deleted"))
           (main (agent-workflow-main-branch project))
           (run (agent-workflow-start-run project issue))
           (branch (agent-workflow-issue-branch issue "feature" "Deleted")))
      (let ((default-directory project)) (call-process "git" nil nil nil "checkout" "-q" "-b" "elsewhere"))
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should-not (agent-workflow-issue-branch-made project issue))
      (should (equal (agent-workflow-test-aws--end run) (list :branch branch :deleted t :into main)))
      (should (agent-workflow-test-aws--log-line run (format "its branch %s deleted, merged into %s\\'" (regexp-quote branch) main)))
      (let ((where (agent-workflow-run-where run t)))
        (should (equal (plist-get where :branch) branch))
        (should (plist-get where :deleted))
        (should (equal (agent-workflow--pane-git-title where) (format "⎇ %s" branch)))
        (should (equal (agent-workflow--pane-git-route where) (format "deleted, merged into %s" main)))
        ;; Its files and commits still: read up to its last commit, kept.
        (should (equal (mapcar (lambda (file) (plist-get file :path)) (plist-get where :files)) '("lexer.el")))
        (should (plist-get where :commits)))
      ;; A run before its last commit was kept: found from its merge (Merge
      ;; BRANCH ...: its second parent); a branch with no such merge, none.
      (let ((default-directory project)
            (head (plist-get (agent-workflow-run-branch-end run) :head)))
        (should (equal (agent-workflow--deleted-head (list :branch branch :into main)) head))
        (should-not (agent-workflow--deleted-head (list :branch "feat/never-merged" :into main)))))))

(ert-deftest agent-workflow-steps/a-run-without-a-ticket ()
  "A workflow with ticket: false, run on no ticket (M-x agent-workflow-run):
named by its workflow and number, {issue} that name; its worktree on
run/NAME-N from your HEAD; merged, its branch deleted; its project's
tracker never called. Refused: a second run of it at once, a workflow on
tickets, it on a ticket; the next run on a branch of its own. Another
tool's agents on the project's issues stop it not."
  (agent-workflow-test-awr "noticket"
    (write-region "description: x
ticket: false
jobs:
  build:
    agent: build
    prompt: Build {issue}, on {branch}.
  merge:
    needs: build
    uses: merge
" nil (expand-file-name ".agent-workflow/workflows/solo.yml" project))
    (let* ((called nil)
           (main (agent-workflow-main-branch project))
           (agent-workflow-from-shell t)
           ;; Another tool's agents on the project's issues: no matter, a
           ;; run on no ticket takes none.
           (agent-workflow-project-busy-functions (list (lambda (_) "A crew runs here")))
           ;; Its tracker: neither read nor written.
           (agent-workflow-trackers
            (list (list :name "Recording" :detect #'always
                        :issue (lambda (&rest args) (push (cons 'issue args) called) nil)
                        :issues (lambda (&rest args) (push (cons 'issues args) called) nil)
                        :update (lambda (&rest args) (push (cons 'update args) called))
                        :close (lambda (&rest args) (push (cons 'close args) called))))))
      (progn
        (pcase-let* ((`(,started . ,refused) (agent-workflow-run "solo" project))
                     (run (car started)))
          (should-not refused)
          (should (equal (agent-workflow-run-name run) "solo · run 1"))
          (should-not (agent-workflow-run-ticket-p run))
          ;; One at a time; not on a ticket; a workflow on tickets not here.
          (should (equal (cdr (car (cdr (agent-workflow-run "solo" project))))
                         "solo has a run already (solo · run 1)"))
          (should (string-prefix-p "feature runs on a ticket"
                                   (cdr (car (cdr (agent-workflow-run "feature" project))))))
          (should (string-prefix-p "solo runs without a ticket"
                                   (cdr (car (cdr (agent-workflow-run-ticket '("demo-x1") "solo" project))))))
          (let ((agent (agent-workflow-test-awr--agent run "build")))
            (should (agent-workflow-test-awr--wait
                     (lambda () (member "Build solo · run 1, on run/solo-1." (agent-workflow-test-awr--prompts "noticket")))))
            (should (equal (agent-workflow-agent-branch agent) "run/solo-1"))
            (agent-workflow-test-awr--commit (agent-workflow-worktree-directory project "solo") "solo.txt" "solo")
            (agent-workflow-test-awr--finish run "build"))
          (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
          (should (file-exists-p (expand-file-name "solo.txt" project)))
          (should (equal (agent-workflow-test-aws--end run) (list :branch "run/solo-1" :deleted t :into main)))
          (should (member "merged" (agent-workflow-test-awr--journal run)))
          (should-not (plist-get (agent-workflow--pane-header run) :title))
          ;; The next run, from the shell (no issue, --workflow): a branch of
          ;; its own.
          (let* ((reply (agent-workflow--request-run project (list :issues [] :workflow "solo") nil))
                 (next (car (last (agent-workflow-runs-of project)))))
            (should (eq (plist-get reply :ok) t))
            (should (equal (plist-get (aref (plist-get reply :started) 0) :issue) "solo"))
            (should (equal (agent-workflow-run-name next) "solo · run 2"))
            (should (equal (agent-workflow-agent-branch (agent-workflow-test-awr--agent next "build")) "run/solo-2"))
            (agent-workflow--cancel next)))
        (should-not called)))))

(ert-deftest agent-workflow-steps/a-run-with-inputs ()
  "A workflow with no ticket given its inputs: refused, nothing started,
when one is missing, wrong or not its own; checked, their defaults filled
in: {inputs.NAME} in its prompts, INPUT_NAME in its scripts, (input
\\='NAME) in its if: and elisp:; said in its pane's header, journaled, kept
in state.json, read back; in status. From the shell: --input (the last
of a name), refused on issues; a dry run's if: reading them."
  (agent-workflow-test-awr "inputs"
    (let ((env (agent-workflow-test-tmp-file "awr-inputs-env.txt")))
      (ignore-errors (delete-file env))
      (write-region (format "description: x
inputs:
  version:
    required: true
    pattern: '^[0-9]+\\.[0-9]+\\.[0-9]+$'
  kind:
    options: [patch, minor, major]
    default: patch
  dry:
    type: boolean
  notes:
    type: text
jobs:
  check:
    run: printf '%%s|%%s|%%s' \"$INPUT_VERSION\" \"$INPUT_KIND\" \"$INPUT_DRY\" > %s
  build:
    needs: check
    agent: build
    prompt: \"Release {inputs.version} ({inputs.kind}).{inputs.notes}\"
  skip:
    needs: check
    if: (input 'dry)
    run: echo skipped
  minor:
    needs: check
    if: (equal (input 'kind) \"minor\")
    elisp: (unless (equal (input 'version) \"1.4.0\") (signal 'agent-workflow-fail '(\"wrong\")))
" (shell-quote-argument env))
                    nil (expand-file-name ".agent-workflow/workflows/rel.yml" project))
      (let ((agent-workflow-from-shell t))
        ;; Refused before anything starts.
        (dolist (case '((nil "rel: version not given (required)")
                        ((("version" . "1.4") ("kind" . "huge"))
                         "rel: version 1.4: doesn't match its pattern, ^[0-9]+\\.[0-9]+\\.[0-9]+$; kind huge: one of patch, minor, major")
                        ((("version" . "1.4.0") ("nope" . "1")) "rel: no input nope (version, kind, dry, notes)")))
          (should (equal (cdr (car (cdr (agent-workflow-run "rel" project (car case))))) (cadr case))))
        (should-not (agent-workflow-runs-of project))
        (let ((run (car (car (agent-workflow-run "rel" project '(("version" . "1.4.0") ("kind" . "MINOR")))))))
          (should (equal (agent-workflow-run-inputs run)
                         '(("version" . "1.4.0") ("kind" . "minor") ("dry" . "false") ("notes" . ""))))
          (should (agent-workflow-test-awr--wait (lambda () (file-exists-p env))))
          (should (equal (with-temp-buffer (insert-file-contents env) (buffer-string)) "1.4.0|minor|false"))
          (should (agent-workflow-test-awr--wait
                   (lambda () (member "Release 1.4.0 (minor)." (agent-workflow-test-awr--prompts "inputs")))))
          (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "skip") 'skipped))))
          (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "minor") 'done))))
          ;; Its pane: its inputs a list over its tiles, an input a line.
          (should-not (plist-get (agent-workflow--pane-header run) :title))
          (should (equal (plist-get (agent-workflow--pane-inputs run) :rows)
                         '(("version" "1.4.0") ("kind" "minor") ("dry" "false") ("notes" "(empty)"))))
          (should (seq-some (lambda (line)
                              (string-suffix-p "started, with rel, by you, given version 1.4.0 · kind minor · dry false · notes (empty)"
                                               line))
                            (agent-workflow-log-lines run)))
          ;; Journaled as it started; kept, and read back.
          (let ((started (with-temp-buffer
                           (insert-file-contents (expand-file-name "journal.jsonl" (agent-workflow-run-dir run)))
                           (json-parse-string (car (split-string (buffer-string) "\n" t))
                                              :object-type 'plist :array-type 'list))))
            (should (equal (plist-get started :ev) "run-started"))
            (should (equal (car (plist-get started :inputs)) '(:name "version" :value "1.4.0"))))
          (should (equal (agent-workflow-run-inputs (agent-workflow--read-run (agent-workflow-run-dir run)))
                         (agent-workflow-run-inputs run)))
          (should (equal (plist-get (aref (plist-get (agent-workflow--request-status project (list :issue "rel")) :runs) 0)
                                    :inputs)
                         [(:name "version" :value "1.4.0") (:name "kind" :value "minor") (:name "dry" :value "false")
                          (:name "notes" :value "")]))
          (agent-workflow-test-awr--finish run "build")
          (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))
        ;; From the shell: a name given twice, its last; not on issues.
        (let* ((reply (agent-workflow--request-run
                       project (list :issues [] :workflow "rel"
                                     :inputs (vector (list :name "version" :value "2.0.0")
                                                     (list :name "dry" :value "yes")
                                                     (list :name "version" :value "2.0.1")))
                       nil))
               (next (car (last (agent-workflow-runs-of project)))))
          (should (eq (plist-get reply :ok) t))
          (should (equal (aref (plist-get (aref (plist-get reply :started) 0) :inputs) 0)
                         '(:name "version" :value "2.0.1")))
          (should (equal (cdr (assoc "dry" (agent-workflow-run-inputs next))) "true"))
          (agent-workflow--cancel next))
        (should (string-match-p "--input only for a workflow with no ticket"
                                (cadr (should-error (agent-workflow--request-run
                                                     project (list :issues ["demo-1"] :workflow ""
                                                                   :inputs (vector (list :name "a" :value "b")))
                                                     nil)
                                                    :type 'user-error))))
        ;; A dry run: its if: reads them; one not given, its default (a
        ;; required one, empty).
        (let ((reply (agent-workflow--request-dry-run
                      project (list :workflow "rel" :inputs (vector (list :name "dry" :value "true"))))))
          (should (equal (plist-get (plist-get reply :end) :skip) "done"))
          (should (equal (plist-get reply :inputs)
                         [(:name "version" :value "") (:name "kind" :value "patch") (:name "dry" :value "true")
                          (:name "notes" :value "")])))))))

(ert-deftest agent-workflow-steps/a-job-running-a-workflow ()
  "A job running a workflow (workflow:): its jobs the run's, named
JOB.NAME; its inputs given by with: ({inputs.NAME} of the run's filled
in), as INPUT_NAME, (input \='NAME) and {inputs.NAME}; its if: and
{jobs.NAME...} naming its own jobs; a job needing it waiting for all of
them, reading one ({jobs.inner.ask.notes}); one under an if: that fails,
every job of it skipped.  A with: its input doesn't take: refused,
nothing started.  The workflows it runs kept in its folder, read back
from there."
  (agent-workflow-test-awr "imports"
    (let ((env (agent-workflow-test-tmp-file "awr-imports-env.txt")))
      (ignore-errors (delete-file env))
      (write-region (format "description: inner
inputs:
  pushed:
    type: number
    default: 5
  label:
    required: true
    options: [docs, code]
jobs:
  first:
    run: printf '%%s|%%s|%%s' \"$INPUT_PUSHED\" \"$INPUT_LABEL\" \"$JOB\" > %s
  second:
    needs: first
    if: (eq (job-status 'first) 'done)
    elisp: (unless (and (eql (input 'pushed) 3) (equal (input 'label) \"docs\")) (signal 'agent-workflow-fail '(\"wrong\")))
  ask:
    needs: second
    agent: review
    prompt: 'Inner {inputs.pushed} {inputs.label}, second {jobs.second.outcome}.'
" (shell-quote-argument env))
                    nil (expand-file-name ".agent-workflow/workflows/inner.yml" project))
      (write-region "description: outer
inputs:
  n:
    type: number
  l:
    default: docs
jobs:
  inner:
    workflow: inner
    with: {pushed: '{inputs.n}', label: '{inputs.l}'}
  skipped:
    if: (eq 1 2)
    workflow: inner
    with: {label: code}
  after:
    needs: [inner, skipped]
    agent: build
    prompt: 'After: {jobs.inner.ask.notes}'
" nil (expand-file-name ".agent-workflow/workflows/outer.yml" project))
      (let ((agent-workflow-from-shell t))
        (should (equal (cdr (car (cdr (agent-workflow-run "outer" project '(("n" . "3") ("l" . "nope"))))))
                       "inner (workflow inner): label nope: one of docs, code"))
        (should-not (agent-workflow-runs-of project))
        (let ((run (car (car (agent-workflow-run "outer" project '(("n" . "3")))))))
          (should (equal (mapcar #'car (agent-workflow-run-jobs run))
                         '("inner.first" "inner.second" "inner.ask" "skipped.first" "skipped.second" "skipped.ask"
                           "after")))
          (should (agent-workflow-test-awr--wait (lambda () (file-exists-p env))))
          (should (equal (with-temp-buffer (insert-file-contents env) (buffer-string)) "3|docs|inner.first"))
          (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "inner.second") 'done))))
          (should (agent-workflow-test-awr--wait
                   (lambda () (member "Inner 3 docs, second ." (agent-workflow-test-awr--prompts "imports")))))
          (dolist (job '("skipped.first" "skipped.second" "skipped.ask"))
            (should (eq (agent-workflow-test-awr--job run job) 'skipped)))
          ;; Its log says every if: it ran under.
          (should (seq-some (lambda (line)
                              (string-match-p "skipped\\.second.*skipped (if: (eq 1 2) and (eq (job-status 'first) 'done))"
                                              line))
                            (agent-workflow-log-lines run)))
          (should (eq (agent-workflow-test-awr--job run "after") 'pending))
          ;; Kept beside its copy, and read back from there.
          (should (file-exists-p (expand-file-name "workflows/inner.yml" (agent-workflow-run-dir run))))
          (should (equal (mapcar #'car (plist-get (agent-workflow-run-workflow
                                                   (agent-workflow--read-run (agent-workflow-run-dir run)))
                                                  :jobs))
                         (mapcar #'car (agent-workflow-run-jobs run))))
          (agent-workflow-test-awr--finish run "inner.ask" nil "all clear")
          (should (agent-workflow-test-awr--wait
                   (lambda () (member "After: all clear" (agent-workflow-test-awr--prompts "imports")))))
          (agent-workflow-test-awr--finish run "after")
          (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)))))))))

(ert-deftest agent-workflow-steps/a-run-in-your-checkout ()
  "runs-in: checkout: its job that edits waits while your checkout has
changes not committed, then starts; its agent works in your checkout, its
commit on your branch; no worktree, no branch of its own. Refused: a
second run there, going back with discard. On a ticket: the issue closed
once it's done."
  (agent-workflow-test-awr "checkout"
    (dolist (name '("here" "there"))
      (write-region "description: x\nticket: false\nruns-in: checkout\njobs:\n  build:\n    agent: build\n    prompt: Build {issue}.\n"
                    nil (expand-file-name (format ".agent-workflow/workflows/%s.yml" name) project)))
    (write-region "description: x\nticket: true\nfor: [task]\nruns-in: checkout\njobs:\n  build:\n    agent: build\n    prompt: Build {issue}.\n"
                  nil (expand-file-name ".agent-workflow/workflows/fix.yml" project))
    ;; Its files committed: your checkout clean but for what the test adds.
    (let ((default-directory project))
      (call-process "git" nil nil nil "add" "-A")
      (call-process "git" nil nil nil "commit" "-q" "-m" "workflows"))
    (let* ((agent-workflow-from-shell t)
           (branch (agent-workflow--checkout-branch project))
           (wip (expand-file-name "wip.txt" project)))
      (write-region "mine\n" nil wip)
      (let ((run (car (car (agent-workflow-run "here" project)))))
        (should (equal (agent-workflow-run-name run) "here · run 1"))
        (should (agent-workflow-test-awr--wait
                 (lambda () (equal (plist-get (agent-workflow--job run "build") :why)
                                   "build: waiting: your checkout has changes not committed (commit or stash them)"))))
        (should (eq (agent-workflow-test-awr--job run "build") 'pending))
        (should (string-prefix-p "here · run 1 works in your checkout already"
                                 (cdr (car (cdr (agent-workflow-run "there" project))))))
        ;; Your changes gone: it starts, its agent in your checkout.
        (delete-file wip)
        (agent-workflow-tick)
        (let ((agent (agent-workflow-test-awr--agent run "build")))
          (should (equal (agent-workflow-agent-worktree agent) project))
          (should (equal (agent-workflow-agent-branch agent) branch))
          (should-error (agent-workflow--back run "build" :discard t) :type 'user-error)
          (agent-workflow-test-awr--commit project "here.txt" "here")
          (agent-workflow-test-awr--finish run "build"))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should-not (file-exists-p (agent-workflow-worktree-directory project "here")))
        (should-not (let ((default-directory project)) (agent-workflow--git-lines "branch" "--list" "run/*")))
        (should (equal (agent-workflow--checkout-branch project) branch))
        (let ((where (agent-workflow-run-where run t)))
          (should (plist-get where :checkout))
          (should (equal (plist-get where :own) 1))
          (should (equal (agent-workflow--pane-git-title where) (format "⎇ %s · your checkout" branch)))
          (should (string-prefix-p "from " (agent-workflow--pane-git-route where)))
          (should (string-suffix-p " · 1 commit of its" (agent-workflow--pane-git-route where)))
          (should (equal (mapcar (lambda (file) (plist-get file :path)) (plist-get where :files)) '("here.txt")))
          (should (equal (mapcar #'cadr (plist-get where :commits)) '("here")))))
      ;; On a ticket: closed once done.
      (let* ((issue (agent-workflow-test-awr--issue project "In place" "--type" "task"))
             (run (agent-workflow-start-run project issue :workflow "fix")))
        (agent-workflow-test-awr--commit project "fix.txt" "fix")
        (agent-workflow-test-awr--finish run "build")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (equal (plist-get (agent-workflow-test-awr--shown project issue) :status) "closed"))
        (should-not (agent-workflow-issue-branch-made project issue))))))

(ert-deftest agent-workflow-steps/its-own-commits-in-your-checkout ()
  "A run in your checkout: its commits are those made while its agents that
edit worked (from a step's start, or a fix's, to its done, or the run's
end); yours before, between and after aren't its, nor are their files, nor
those made while a job that only reads worked (its agent can't edit: on a
snapshot); a change not committed, counted, not listed. Kept in its
state.json."
  (let* ((project (file-name-as-directory (make-temp-file "awf-own" t)))
         (default-directory project)
         (agent-workflow--definitions-cache (make-hash-table :test #'equal))
         (run (agent-workflow-run--make :project project :issue "github" :n 1 :dir (file-name-as-directory (make-temp-file "awf-run" t))
                                        :state 'running :spent '(:cost 0 :tokens 0)
                                        :workflow '(:name "github" :checkout t
                                                    :jobs (("green" :name "green" :steps ((:kind run :run "watch.sh" :on-fail "ci")))
                                                           ("audit" :name "audit" :steps ((:kind agent :agent "reader")))))
                                        :jobs (list (cons "green" (list :status 'running :step 0))
                                                    (cons "audit" (list :status 'running :step 0))))))
    (unwind-protect
        (cl-flet ((commit (file)
                    (write-region file nil (expand-file-name file project))
                    (call-process "git" nil nil nil "add" file)
                    (call-process "git" nil nil nil "commit" "-q" "-m" file))
                  (event (name &rest data) (agent-workflow--checkout-track run name data)))
          (call-process "git" nil nil nil "init" "-q")
          (call-process "git" nil nil nil "config" "user.email" "t@t")
          (call-process "git" nil nil nil "config" "user.name" "t")
          (commit "base.txt")
          (setf (agent-workflow-run-base run) (list :branch "main" :commit (car (agent-workflow--git-lines "rev-parse" "HEAD"))))
          (commit "mine-before.txt")
          ;; A job that only reads: yours while its agent works aren't its.
          (make-directory (expand-file-name ".agent-workflow/agents" project) t)
          (write-region "---\ndescription: reads\ndeny: Edit, Write\n---\nRead it.\n" nil
                        (expand-file-name ".agent-workflow/agents/reader.md" project))
          (call-process "git" nil nil nil "add" ".agent-workflow")
          (call-process "git" nil nil nil "commit" "-q" "-m" "reader")
          (event "step-started" :job "audit" :step 0 :agent "reader-1")
          (should-not (plist-get (agent-workflow--job run "audit") :head))
          (commit "mine-while-it-reads.txt")
          (event "step-ended" :job "audit" :step 0 :outcome "clean")
          (should-not (plist-get (agent-workflow--job run "audit") :own))
          ;; The script fails: its agent fixes it, commits; done.
          (event "step-started" :job "green" :step 0 :kind "run")
          (should-not (plist-get (agent-workflow--job run "green") :head))
          (event "fixing" :job "green" :step 0 :agent "ci-1")
          (commit "fix-1.txt")
          (event "step-ended" :job "green" :step 0 :outcome "done")
          (commit "mine-between.txt")
          ;; Again: a fix, the run over before it says done.
          (event "fixing" :job "green" :step 0 :agent "ci-1")
          (commit "fix-2.txt")
          (event "run-done")
          (commit "mine-after.txt")
          (write-region "loose" nil (expand-file-name "loose.txt" project))
          (let ((where (agent-workflow--where-checkout run)))
            (should (equal (plist-get where :own) 2))
            (should-not (plist-get where :empty))
            (should (equal (mapcar (lambda (file) (plist-get file :path)) (plist-get where :files)) '("fix-1.txt" "fix-2.txt")))
            (should (equal (plist-get (car (plist-get where :files)) :status) 'added))
            (should (equal (mapcar #'cadr (plist-get where :commits)) '("fix-2.txt" "fix-1.txt")))
            (should (equal (plist-get where :uncommitted) 1))
            (should (string-suffix-p " · 2 commits of its · 1 not committed" (agent-workflow--pane-git-route where))))
          ;; Saved with its job, and read back.
          (agent-workflow--save-state run)
          (let* ((json (json-parse-string (with-temp-buffer
                                            (insert-file-contents (expand-file-name "state.json" (agent-workflow-run-dir run)))
                                            (buffer-string))
                                          :object-type 'plist :array-type 'list :null-object nil :false-object nil))
                 (job (agent-workflow--job-from-json (car (plist-get json :jobs)))))
            (should (equal (plist-get job :own) (plist-get (agent-workflow--job run "green") :own)))
            (should (= (length (plist-get job :own)) 2))))
      (delete-directory project t)
      (delete-directory (agent-workflow-run-dir run) t))))

(ert-deftest agent-workflow-steps/its-branch-kept ()
  "A run done, its branch not merged (no merge in its workflow): kept,
saying why. branch: keep: kept, merged or not."
  (agent-workflow-test-awr "branch-kept"
    (agent-workflow-test-aws--workflow project "description: x\nticket: true\nfor: [feature]\njobs:\n  build:\n    agent: build\n")
    (let* ((issue (agent-workflow-test-awr--issue project "Not merged"))
           (main (agent-workflow-main-branch project))
           (run (agent-workflow-start-run project issue))
           (branch (agent-workflow-issue-branch issue "feature" "Not merged")))
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should (equal (agent-workflow-issue-branch-made project issue) branch))
      (should (equal (agent-workflow-test-aws--end run) (list :branch branch :why (format "not merged into %s" main))))
      (should (agent-workflow-test-aws--log-line run (format "its branch %s kept: not merged into %s" (regexp-quote branch) main)))))
  (agent-workflow-test-awr "branch-keep"
    (agent-workflow-test-aws--workflow project (concat "branch: keep\n" agent-workflow-test-aws--merge))
    (let* ((issue (agent-workflow-test-awr--issue project "Kept"))
           (run (agent-workflow-start-run project issue))
           (branch (agent-workflow-issue-branch issue "feature" "Kept")))
      (let ((default-directory project)) (call-process "git" nil nil nil "checkout" "-q" "-b" "elsewhere"))
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should (equal (agent-workflow-issue-branch-made project issue) branch))
      (should (equal (agent-workflow-test-aws--end run)
                     (list :branch branch :why "its workflow keeps it (branch: keep)"))))))

(ert-deftest agent-workflow-steps/merge-a-conflict ()
  "A conflict no rebase gets past: the on-fail agent told to rebase,
resolving; once it says done, the run goes back to its first job that
edits."
  (agent-workflow-test-awr "conflict"
    (agent-workflow-test-aws--workflow project agent-workflow-test-aws--merge)
    (let* ((issue (agent-workflow-test-awr--issue project "Conflict"))
           (run (agent-workflow-start-run project issue)))
      (agent-workflow-test-awr--agent run "build")
      ;; The main branch gets its own lexer.el meanwhile.
      (let ((default-directory project))
        (write-region "main's\n" nil "lexer.el")
        (call-process "git" nil nil nil "add" "lexer.el")
        (call-process "git" nil nil nil "-c" "user.name=Y" "-c" "user.email=y@y" "commit" "-q" "-m" "main's lexer"))
      (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
      (should (agent-workflow-test-awr--wait
               (lambda () (seq-some (lambda (prompt) (string-match-p "Rebase it onto" prompt))
                                    (agent-workflow-test-awr--prompts "conflict")))))
      (let ((fixer (plist-get (agent-workflow--job run "merge") :agent))
            (worktree (agent-workflow-worktree-directory project issue)))
        (should fixer)
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "merge") 'waiting))))
        ;; Its agent rebases, mid-way, then resolved: the watch takes it for
        ;; no commits gone (build's end commit not an ancestor any more).
        (let ((default-directory worktree))
          (should-not (eql 0 (call-process "git" nil nil nil "-c" "user.name=A" "-c" "user.email=a@a"
                                           "rebase" (agent-workflow-main-branch project))))
          (agent-workflow-watch-run run)
          (write-region "both\n" nil "lexer.el")
          (call-process "git" nil nil nil "add" "lexer.el")
          (should (eql 0 (call-process "git" nil nil nil "-c" "user.name=A" "-c" "user.email=a@a" "-c" "core.editor=true"
                                       "rebase" "--continue")))
          (agent-workflow-watch-run run))
        (should-not (member "branch-moved" (agent-workflow-test-awr--journal run)))
        (agent-workflow-done fixer nil "rebased")
        ;; Its end commits moved with the rebase: still none gone.
        (should-not (agent-workflow--commits-gone run))
        (agent-workflow-watch-run run)
        (should-not (member "branch-moved" (agent-workflow-test-awr--journal run))))
      ;; Back to build, round 2, told why.
      (should (agent-workflow-test-awr--wait (lambda () (eql (plist-get (agent-workflow--job run "build") :round) 2))))
      (should (agent-workflow-test-awr--wait
               (lambda () (seq-some (lambda (prompt) (string-match-p "\\`merge sent the work back to you, build (round 2), with this note: The branch was rebased onto the main branch" prompt))
                                    (agent-workflow-test-awr--prompts "conflict"))))))))

;; ====== A MERGE'S REBASE ======

(defmacro agent-workflow-test-aws--rebase (name &rest body)
  "BODY with a run of project NAME whose merge conflicts, its rebase clean.
Main has the branch's first commit and one that changes it, the branch a
second commit: git rebase leaves the first out.  In that rebase, and only
there, git's post-checkout hook makes the file `started', then waits for
the file `go' (20 s at most).  Bound: `run', `issue', `worktree', `main'."
  (declare (indent 1))
  `(agent-workflow-test-awr ,name
     (agent-workflow-test-aws--workflow project agent-workflow-test-aws--merge)
     (let* ((started (agent-workflow-test-tmp-file (concat "awr/" ,name "-started")))
            (go (agent-workflow-test-tmp-file (concat "awr/" ,name "-go")))
            (issue (agent-workflow-test-awr--issue project "Rebased"))
            (main (agent-workflow-main-branch project))
            (worktree (agent-workflow-worktree-directory project issue))
            (run (agent-workflow-start-run project issue))
            (hook (expand-file-name ".git/hooks/post-checkout" project)))
       ;; Not every test reads each.
       (ignore started go main)
       (agent-workflow-test-awr--agent run "build")
       (dolist (text '("theirs\n" "main's\n"))
         (write-region text nil "lexer.el" nil 'silent)
         (agent-workflow--git "add" "lexer.el")
         (agent-workflow--git "-c" "user.name=Y" "-c" "user.email=y@y" "commit" "-q" "-m" text))
       (let ((default-directory worktree))
         (write-region "theirs\n" nil "lexer.el" nil 'silent)
         (agent-workflow--git "add" "lexer.el")
         (agent-workflow--git "-c" "user.name=A" "-c" "user.email=a@a" "commit" "-q" "-m" "Add lexer.el"))
       (make-directory (file-name-directory hook) t)
       (write-region (format "#!/bin/sh
test -d \"$(git rev-parse --git-path rebase-merge)\" || exit 0
echo \"$GIT_TERMINAL_PROMPT ${GPG_TTY-none}\" > %s
n=0
while ! test -f %s && test $n -lt 400; do sleep 0.05; n=$((n + 1)); done
" (shell-quote-argument started) (shell-quote-argument go))
                     nil hook nil 'silent)
       (set-file-modes hook #o755)
       (agent-workflow-test-aws--build run project issue "other.el" "other\n")
       ,@body)))

(defun agent-workflow-test-aws--on-its-branch (run)
  "RUN's worktree is on its branch, clean, no rebase under way; its HEAD."
  (let ((default-directory (agent-workflow--work-directory run)))
    (should-not (agent-workflow--rebasing-p default-directory))
    (should (string-prefix-p "feat/" (agent-workflow--git "branch" "--show-current")))
    (should-not (agent-workflow--git-lines "status" "--porcelain"))
    (agent-workflow--git "rev-parse" "HEAD")))

(ert-deftest agent-workflow-steps/merge-rebases-in-the-background ()
  "A conflict a rebase gets past: Emacs waits on no command of the merge's,
and goes on while a hook of the rebase does; nothing asked can wait; the
watch reports no commits gone, during it nor after; no job starts on the
branch meanwhile; its jobs' commits moved, the merge tried again, merged."
  (let ((merging nil) (waited nil) (before nil) (moved nil)
        (process-environment (cons "GPG_TTY=/dev/tty" process-environment)))
    (cl-letf* ((step (symbol-function 'agent-workflow--merge-step))
               ((symbol-function 'agent-workflow--merge-step)
                (lambda (&rest args) (setq merging t) (apply step args)))
               (merged (symbol-function 'agent-workflow--merged))
               ((symbol-function 'agent-workflow--merged)
                (lambda (run &rest args)
                  (setq merging nil
                        moved (plist-get (agent-workflow--job run "build") :end-commit))
                  (apply merged run args)))
               (process-file-real (symbol-function 'process-file))
               ((symbol-function 'process-file)
                (lambda (&rest args)
                  (when merging (push args waited))
                  (apply process-file-real args)))
               (call-process-real (symbol-function 'call-process))
               ((symbol-function 'call-process)
                (lambda (&rest args)
                  (when merging (push args waited))
                  (apply call-process-real args)))
               (rebased (symbol-function 'agent-workflow--rebased))
               ((symbol-function 'agent-workflow--rebased)
                (lambda (run &optional head)
                  ;; Git is done, the commits not moved yet: the watch looks.
                  (should-not (equal head before))
                  (should-not (agent-workflow--commits-gone run))
                  (funcall rebased run head))))
      (agent-workflow-test-aws--rebase "rebased"
        (should (agent-workflow-test-awr--wait (lambda () (file-exists-p started))))
        (should-not waited)
        (setq before (plist-get (agent-workflow--job run "build") :end-commit))
        (should before)
        (let ((ticks 0) (timer nil))
          (setq timer (run-at-time 0 0.05 (lambda () (cl-incf ticks))))
          (unwind-protect (should (agent-workflow-test-awr--wait (lambda () (> ticks 3)) 5))
            (cancel-timer timer)))
        (should (process-live-p (agent-workflow--rebase-process (agent-workflow--rebase-in run))))
        (with-temp-buffer
          (insert-file-contents started)
          (should (equal (buffer-string) "0 none\n")))
        (agent-workflow--watch-look run nil)
        (should-not (member "branch-moved" (agent-workflow-test-awr--journal run)))
        ;; Another job, ready: it waits for the branch.
        (setf (alist-get "late" (agent-workflow-run-jobs run) nil nil #'equal) (list :status 'pending :step 0))
        (agent-workflow--advance run)
        (should (equal (plist-get (agent-workflow--job run "late") :why)
                       "late: waiting: its branch is being rebased"))
        (setf (alist-get "late" (agent-workflow-run-jobs run) nil t #'equal) nil)
        (write-region "" nil go nil 'silent)
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)) 30))
        (should-not waited)
        (should-not agent-workflow--rebases)
        (should-not (equal moved before))
        (let ((events (agent-workflow-test-awr--journal run)))
          (should (member "rebased" events))
          (should (member "merged" events))
          (should-not (member "branch-moved" events)))
        (should (equal (agent-workflow--git "show" (concat main ":lexer.el")) "main's"))
        (should (equal (agent-workflow--git "show" (concat main ":other.el")) "other"))
        (should (eql 0 (call-process "git" nil nil nil "merge-base" "--is-ancestor" moved main)))))))

(ert-deftest agent-workflow-steps/merge-s-rebase-cancelled ()
  "Cancelled during its rebase: git stopped, the rebase undone, nothing of
it left in its worktree; nothing more merged, no agent sent."
  (agent-workflow-test-aws--rebase "rebase-cancelled"
    (should (agent-workflow-test-awr--wait (lambda () (file-exists-p started))))
    (let ((process (agent-workflow--rebase-process (agent-workflow--rebase-in run)))
          (head (plist-get (agent-workflow--job run "build") :end-commit)))
      (agent-workflow--cancel run)
      (should (agent-workflow-test-awr--wait (lambda () (not agent-workflow--rebases))))
      (should-not (process-live-p process))
      (should (equal (agent-workflow-test-aws--on-its-branch run) head))
      (agent-workflow-test-timers-run)
      ;; Looked at only once it's undone: its worktree goes by itself.
      (should (agent-workflow-worktree-removal-time run))
      (should (eq (agent-workflow-run-state run) 'cancelled))
      (should-not agent-workflow--merges)
      (dolist (event '("rebased" "merged" "fixing"))
        (should-not (member event (agent-workflow-test-awr--journal run)))))))

(ert-deftest agent-workflow-steps/merge-s-rebase-paused ()
  "Paused now during its rebase, and gone on with at once: the merge waits
for it to be undone, then conflicts, rebases and merges, once."
  (agent-workflow-test-aws--rebase "rebase-paused"
    (should (agent-workflow-test-awr--wait (lambda () (file-exists-p started))))
    (agent-workflow--interrupt run "merge")
    (should agent-workflow--rebases)
    (write-region "" nil go nil 'silent)
    (agent-workflow--confirm run "go")
    (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done)) 30))
    (let ((events (agent-workflow-test-awr--journal run)))
      (should (length= (seq-filter (lambda (event) (equal event "rebased")) events) 1))
      (should (length= (seq-filter (lambda (event) (equal event "merged")) events) 1))
      (should-not (member "branch-moved" events)))))

(ert-deftest agent-workflow-steps/merge-s-rebase-before-a-place ()
  "A job's place asked for during a rebase (continued, it's not looked at by
the queue): made once it's undone, on the branch, at its commit."
  (agent-workflow-test-aws--rebase "rebase-place"
    (should (agent-workflow-test-awr--wait (lambda () (file-exists-p started))))
    (let ((head (plist-get (agent-workflow--job run "build") :end-commit))
          (placed nil))
      (cl-letf (((symbol-function 'agent-workflow--job-placed)
                 (lambda (_run _job where &rest _) (setq placed where))))
        (agent-workflow--place-make run "build" 0)
        (should-not (agent-workflow-test-awr--wait (lambda () placed) 1))
        (agent-workflow--interrupt run "merge")
        (should (agent-workflow-test-awr--wait (lambda () placed)))
        (should-not agent-workflow--rebases)
        (should (string-prefix-p "feat/" (nth 1 placed)))
        (should (equal (nth 2 placed) head))
        (should (equal (agent-workflow-test-aws--on-its-branch run) head))))))

(ert-deftest agent-workflow-steps/merge-s-rebase-discarded ()
  "Sent back during its rebase, the work since discarded: undone first, its
worktree on its branch, at the commit the job started from."
  (agent-workflow-test-aws--rebase "rebase-discarded"
    (should (agent-workflow-test-awr--wait (lambda () (file-exists-p started))))
    (let ((start (plist-get (agent-workflow--job run "build") :start-commit)))
      (agent-workflow--back run "build" :discard t)
      (should-not agent-workflow--rebases)
      (should (equal (agent-workflow-test-aws--on-its-branch run) start)))
    (agent-workflow--cancel run)))

(ert-deftest agent-workflow-steps/merge-s-rebase-as-emacs-quits ()
  "Emacs quitting during its rebase: undone before it does."
  (agent-workflow-test-aws--rebase "rebase-quit"
    (should (agent-workflow-test-awr--wait (lambda () (file-exists-p started))))
    (should (eq (car agent-workflow--quit-handlers) 'agent-workflow--rebases-quit-h))
    (agent-workflow--rebases-quit-h)
    (should-not agent-workflow--rebases)
    (agent-workflow-test-aws--on-its-branch run)
    (agent-workflow--cancel run)))

(ert-deftest agent-workflow-steps/merge-s-rebase-out-of-time ()
  "A hook of its rebase that hangs: stopped at the step's timeout, the
rebase undone, its on-fail agent told to rebase."
  (let ((agent-workflow-script-timeout 1))
    (agent-workflow-test-aws--rebase "rebase-hangs"
      (should (agent-workflow-test-awr--wait
               (lambda () (seq-some (lambda (prompt) (string-match-p "Rebase it onto" prompt))
                                    (agent-workflow-test-awr--prompts "rebase-hangs")))))
      (should (file-exists-p started))
      (should-not agent-workflow--rebases)
      (should (plist-get (agent-workflow--job run "merge") :resolving))
      (agent-workflow-test-aws--on-its-branch run)
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-steps/merge-s-rebase-never-an-agent-s ()
  "A rebase under way in its worktree, its agent's: never aborted, the
conflict its agent's; stopped as it's looked at, left too."
  (agent-workflow-test-awr "rebase-agents-own"
    (agent-workflow-test-aws--workflow project agent-workflow-test-aws--merge)
    (let* ((issue (agent-workflow-test-awr--issue project "Its own"))
           (run (agent-workflow-start-run project issue))
           (worktree (agent-workflow-worktree-directory project issue)))
      (agent-workflow-test-awr--agent run "build")
      (let ((theirs (expand-file-name "rebase-merge" (let ((default-directory worktree))
                                                       (agent-workflow--git "rev-parse" "--absolute-git-dir"))))
            (sent nil))
        (make-directory theirs)
        (cl-letf (((symbol-function 'agent-workflow--fix) (lambda (&rest args) (push args sent))))
          (agent-workflow--merge-conflict run "merge" 0 "feat/x" "main")
          (agent-workflow--stop-process run "merge")
          (should-not agent-workflow--rebases)
          (agent-workflow-test-timers-run 0.5)
          (should-not sent)
          (agent-workflow--merge-conflict run "merge" 0 "feat/x" "main")
          (should (agent-workflow-test-awr--wait (lambda () sent)))
          (should-not agent-workflow--rebases)
          (should (file-directory-p theirs)))
        (delete-directory theirs t)
        (agent-workflow--cancel run)))))

(ert-deftest agent-workflow-steps/a-step-rewriting-the-branch-s-history ()
  "A run: step amending the commit of the job before it, with
rewrites-history: true: its job edits; the watch leaves the run alone
while it runs, and the job's end commit follows it (the run done, never
asking).  Without it, the same amend is taken for a reset: the run stops,
asking."
  (dolist (declared '(t nil))
    (agent-workflow-test-awr (if declared "rewrites" "rewrites-undeclared")
      (let* ((issue (agent-workflow-test-awr--issue project "Rewritten"))
             (worktree (agent-workflow-worktree-directory project issue))
             (started (agent-workflow-test-tmp-file (format "awr/rewrites-%s-started" declared)))
             (go (agent-workflow-test-tmp-file (format "awr/rewrites-%s-go" declared))))
        (dolist (file (list started go)) (when (file-exists-p file) (delete-file file)))
        ;; In its worktree (a step not editing runs in a snapshot):
        ;; amended, then held until the test says go.
        (agent-workflow-test-aws--workflow project (format "description: x
ticket: true
for: [feature]
jobs:
  build:
    agent: build
  rewrite:
    needs: build
    steps:
      - run: |
          cd %s && git -c user.name=R -c user.email=r@r commit -q --amend -m Rewritten
          touch %s
          while [ ! -f %s ]; do sleep 0.05; done
%s"
                                                           (shell-quote-argument (directory-file-name worktree))
                                                           (shell-quote-argument started) (shell-quote-argument go)
                                                           (if declared "        rewrites-history: true\n" "")))
        (let ((run (agent-workflow-start-run project issue)))
          (unwind-protect
              (progn
                (agent-workflow-test-aws--build run project issue "lexer.el" "theirs\n")
                (should (agent-workflow-test-awr--wait (lambda () (file-exists-p started))))
                (should (eq (and (agent-workflow--job-edits-p run "rewrite") t) declared))
                (agent-workflow-watch-run run)
                (if (not declared)
                    (should (member "branch-moved" (agent-workflow-test-awr--journal run)))
                  (should-not (member "branch-moved" (agent-workflow-test-awr--journal run)))
                  (write-region "" nil go)
                  (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
                  (should-not (member "branch-moved" (agent-workflow-test-awr--journal run)))
                  ;; build's end commit: the amended one.
                  (let ((default-directory project)
                        (branch (agent-workflow-issue-branch issue "feature" "Rewritten")))
                    (should (equal (agent-workflow--git "log" "-1" "--format=%s" branch) "Rewritten"))
                    (should (equal (plist-get (agent-workflow--job run "build") :end-commit)
                                   (agent-workflow--git "rev-parse" branch))))))
            (write-region "" nil go)))))))

(ert-deftest agent-workflow-steps/merge-changing-what-runs-the-workflows ()
  "A branch that changes .agent-workflow/ waits for your go before it's
merged, whatever approve says; agents are denied editing it."
  (agent-workflow-test-awr "protected"
    (agent-workflow-test-aws--workflow project agent-workflow-test-aws--merge)
    (let* ((issue (agent-workflow-test-awr--issue project "Protected"))
           (run (agent-workflow-start-run project issue))
           (agent (agent-workflow-test-awr--agent run "build")))
      (should (member "Edit(.agent-workflow/**)"
                      (let ((meta (alist-get :session-meta (agent-workflow--config agent))))
                        (append (alist-get 'disallowedTools (alist-get 'options (alist-get 'claudeCode meta))) nil))))
      (let ((worktree (agent-workflow-worktree-directory project issue)))
        (make-directory (expand-file-name ".agent-workflow/scripts" worktree) t)
        (agent-workflow-test-aws--build run project issue ".agent-workflow/scripts/check.sh" "exit 0\n")
        (let ((default-directory worktree))
          (write-region "x" nil "lexer.el")
          (call-process "git" nil nil nil "add" "lexer.el")
          (call-process "git" nil nil nil "-c" "user.name=A" "-c" "user.email=a@a" "commit" "-q" "-m" "lexer")))
      (agent-workflow-test-aws--asks run "merge: its branch changes what runs the workflows (.agent-workflow/scripts/check.sh): merge it anyway (go), or stop?")
      (agent-workflow--confirm run "go")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should (file-exists-p (expand-file-name ".agent-workflow/scripts/check.sh" project))))))

;; ====== THE STARTERS ======

(defmacro agent-workflow-test-aws--with-starters (&rest body)
  "BODY with the starters as they ship, the project's own workflows and
agents gone."
  (declare (indent 0))
  `(progn
     (delete-directory (expand-file-name ".agent-workflow" project) t)
     (let ((agent-workflow-starters-directory (expand-file-name "starters/" agent-workflow-test-root))
           (agent-workflow--definitions-cache (make-hash-table :test #'equal))
           (agent-workflow--workflows-cache (make-hash-table :test #'equal)))
       ,@body)))

(defun agent-workflow-test-aws--through (run jobs)
  "RUN's JOBS, in order, each one's agent saying done (review: approved)."
  (dolist (job jobs)
    (let ((agent (agent-workflow-test-awr--agent run job)))
      (should agent)
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run job) 'waiting))))
      (agent-workflow-done agent (and (equal job "review") "approved") (format "%s done" job))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run job) 'done)))))))

(ert-deftest agent-workflow-steps/the-starters ()
  "The starters check with no problem; feature and bugfix run through, to
the merge, the issue closed."
  (agent-workflow-test-awr "starters"
    (agent-workflow-test-aws--with-starters
      (should-not (agent-workflow-check-problems project))
      (should (equal (mapcar #'car (agent-workflow-workflows project)) '("bugfix" "feature" "quick")))
      (should (equal (mapcar #'car (agent-workflow-agent-definitions project))
                     '("build" "docs" "investigate" "review" "security" "test")))
      (let* ((feature (agent-workflow-test-awr--issue project "A feature"))
             (run (agent-workflow-start-run project feature)))
        (should (equal (plist-get (agent-workflow-run-workflow run) :name) "feature"))
        (agent-workflow-test-aws--through run '("build" "docs" "review"))
        (should (eq (agent-workflow-test-awr--job run "security") 'skipped))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (equal (plist-get (agent-workflow-test-awr--shown project feature) :status) "closed")))
      (let* ((bug (agent-workflow-test-awr--issue project "A bug" "--type" "bug"))
             (run (agent-workflow-start-run project bug)))
        (should (equal (plist-get (agent-workflow-run-workflow run) :name) "bugfix"))
        (agent-workflow-test-aws--through run '("reproduce" "fix" "review"))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should (equal (plist-get (agent-workflow-test-awr--shown project bug) :status) "closed"))))))

;;; agent-workflow-steps-tests.el ends here
