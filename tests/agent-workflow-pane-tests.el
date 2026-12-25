;;; agent-workflow-pane-tests.el --- Tests for Agent workflow: a run's pane  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-log.el, pane.el, list.el, and the shell's run,
;; logs and status: a run's log (its journal's events as lines, log.txt made
;; again from it); its pane (an Agent UI canvas in sections: the run, what
;; needs you, its agents' own canvases, the log), opened when it's started
;; from Emacs, made when you look when it's from the shell; its questions
;; answered there; closed once it's done; every run listed; the shell
;; following a run's log to its end. Runs on issues of a throwaway
;; project (the test tracker's), with stand-in agents.

;;; Code:

(require 'agent-workflow-test-helper)

;; ====== HELPERS ======

(defconst agent-workflow-test-awp--gate "description: build, its result approved by you
ticket: true
for: [task]
jobs:
  build:
    agent: build
    approve: true
")

(defmacro agent-workflow-test-awp (name &rest body)
  "BODY as `agent-workflow-test-awr''s, panes recorded in `shown' as they open (no
window), questions not taking the focus; the workflow gate there too."
  (declare (indent 1))
  `(agent-workflow-test-awr ,name
     (let* ((shown nil)
            (agent-ui-display-function (lambda (buffer) (push buffer shown)))
            (agent-ui-focus-questions nil)
            (agent-ui-close-answered t))
       (write-region agent-workflow-test-awp--gate nil (expand-file-name ".agent-workflow/workflows/gate.yml" project))
       (unwind-protect (progn ,@body)
         (dolist (buffer (agent-ui-canvases)) (kill-buffer buffer))))))

(defun agent-workflow-test-awp--box-lines (box)
  "BOX's lines' texts (a line text, or {level, text, mark}), each its mark
first."
  (mapcar (lambda (line)
            (if (stringp line) line (concat (if (plist-get line :mark) (concat (plist-get line :mark) " ") "")
                                            (plist-get line :text))))
          (plist-get box :lines)))

(defun agent-workflow-test-awp--sections (pane &optional all)
  "PANE's sections' names; but Needs you, unless ALL (a stand-in's turn
ending without its done makes it wait for you, a moment)."
  (let ((names (mapcar (lambda (s) (plist-get s :name)) (agent-ui-sections pane))))
    (if all names (remove "needs-you" names))))

(defun agent-workflow-test-awp--settle ()
  "Timers due now run (an answer's given after its command), 0.3 s at
least: `agent-workflow-test-timers-run'."
  (agent-workflow-test-timers-run 0.3))

(defun agent-workflow-test-awp--press (pane label)
  "The button LABEL (⏵ LABEL, the first) in PANE pressed, as a click or RET
on it does (`agent-ui-button-press': its component's key Agent UI's)."
  (with-current-buffer pane
    (agent-ui--flush)
    (goto-char (point-min))
    (search-forward (concat "⏵ " label))
    (goto-char (match-beginning 0))
    (agent-ui-button-press)))

(defun agent-workflow-test-awp--answer (pane label &optional note id)
  "PANE's question answered: its button LABEL pressed, NOTE the note it asks
\(a label ending in …); ID its element's (default ask: ask-2, the second
of several)."
  (with-current-buffer pane
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (or note ""))))
      (let ((agent-ui-pressed (concat "run/" (or id "ask"))))
        (funcall agent-ui-action-function label t)))))

(defun agent-workflow-test-awp--line (line)
  "LINE of a run's Log as words: MARK JOB TEXT (RIGHT), its job · if it has
none; a pause, ┊ and how long."
  (if (plist-get line :gap)
      (concat "┊ " (plist-get line :gap))
    (let ((text (plist-get line :text)))
      (concat (plist-get line :mark) " " (or (plist-get line :source) "·") " "
              (if (stringp text) text (mapconcat (lambda (piece) (if (stringp piece) piece (plist-get piece :text))) text ""))
              (if (plist-get line :right) (format " (%s)" (plist-get line :right)) "")))))

(defun agent-workflow-test-awp--log (pane)
  "PANE's Log's lines as words (`agent-workflow-test-awp--line')."
  (mapcar #'agent-workflow-test-awp--line (plist-get (agent-ui-get "log" :canvas pane :section "log") :lines)))

(defun agent-workflow-test-awp--item (run job state)
  "JOB of RUN in STATE, as its checklist has it."
  (car (plist-get (car (agent-workflow-jobs-components (list (agent-workflow--pane-job run job state)))) :steps)))

(defun agent-workflow-test-awp--node (run)
  "RUN's first job, as its graph has it."
  (with-temp-buffer
    (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
    (car (plist-get (cadr (agent-workflow--pane-jobs run)) :nodes))))

(defun agent-workflow-test-awp--figure (header label)
  "HEADER's (a run pane's \"run\" element) tile LABEL: (VALUE CHANGE FACE)."
  (let ((figure (seq-find (lambda (f) (equal (plist-get f :label) label)) (plist-get header :figures))))
    (and figure (list (plist-get figure :value) (plist-get figure :change) (plist-get figure :face)))))

(defun agent-workflow-test-awp--labels (element)
  "ELEMENT's buttons' labels."
  (mapcar (lambda (action) (plist-get action :label)) (plist-get element :actions)))

(defun agent-workflow-test-awp--git-asked (thunk &optional ended)
  "THUNK called, the reads of where runs' work is it started in the
background waited for: the git commands run meanwhile, each (WAITED .
ARGS), WAITED non-nil for one Emacs waited on (`process-file'), nil for
one in the background (`make-process').  ENDED called with each one's
ARGS once it ended, before what it said is read.  Runs' events drawing
their panes left out meanwhile (`agent-workflow--pane-changed'), and the
watch's look every `agent-workflow-queue-check' seconds
\(`agent-workflow-watch', due meanwhile on a busy machine), both reading
git too: what's asked and drawn, the look's alone."
  (let ((calls nil)
        (process-file-real (symbol-function 'process-file))
        (make-process-real (symbol-function 'make-process)))
    (cl-letf (((symbol-function 'agent-workflow--pane-changed) #'ignore)
              ((symbol-function 'agent-workflow-watch) #'ignore)
              ((symbol-function 'process-file)
               (lambda (program &rest args)
                 (prog1 (apply process-file-real program args)
                   (when (equal program "git")
                     (push (cons t (nthcdr 3 args)) calls)
                     (when ended (funcall ended (nthcdr 3 args)))))))
              ((symbol-function 'make-process)
               (lambda (&rest args)
                 (let ((command (plist-get args :command))
                       (sentinel (plist-get args :sentinel)))
                   (when (equal (car command) "git")
                     (push (cons nil (cdr command)) calls)
                     (setq args (plist-put (copy-sequence args) :sentinel
                                           (lambda (process event)
                                             (when (and ended (not (process-live-p process)))
                                               (funcall ended (cdr command)))
                                             (funcall sentinel process event)))))
                   (apply make-process-real args)))))
      (funcall thunk)
      (should (agent-workflow-test-awr--wait (lambda () (zerop (hash-table-count agent-workflow--where-reading))))))
    (nreverse calls)))

(defun agent-workflow-test-awp--tick ()
  "The panes' look at where runs' work is, its reads in the background
waited for."
  (agent-workflow-test-awp--git-asked #'agent-workflow--pane-where-tick))

;; ====== ITS LOG ======

(ert-deftest agent-workflow-pane/log-lines ()
  "An event, a line: its time, its issue, its job, what happened; a wait
says how to answer from the shell; what says nothing left out. Its journal
read back, the same lines, a wait's hint from its question."
  (let ((time (encode-time '(7 42 10 23 11 2026 nil -1 nil))))
    (should (equal (agent-workflow--log-line "demo-1" "job-started" '(:job "build") time)
                   "10:42:07  demo-1  build  started"))
    (should (equal (agent-workflow--log-line "demo-1" "run-started" '(:workflow "feature" :by "you") time)
                   "10:42:07  demo-1  ·  started, with feature, by you"))
    (should (equal (agent-workflow--log-line "demo-1" "waiting" '(:job "build" :why "build: its result waits for your OK")
                                             time 'approve)
                   "10:42:07  demo-1  build  waits for you: build: its result waits for your OK → agent-workflow approve demo-1, or reject demo-1 NOTE"))
    (should (string-suffix-p "→ agent-workflow confirm demo-1 go|accept|stop [--note-to JOB NOTE]"
                             (agent-workflow--log-line "demo-1" "waiting" '(:job "review" :why "x") time nil)))
    ;; A wait with no question: its job's step again (from 1), or cancel.
    (should (string-suffix-p "→ agent-workflow back demo-1 review NOTE (its step again), or cancel demo-1"
                             (agent-workflow--log-line "demo-1" "waiting" '(:job "review" :step 0 :why "x") time 'none)))
    (should (string-suffix-p "→ agent-workflow back demo-1 review.3 NOTE (its step again), or cancel demo-1"
                             (agent-workflow--log-line "demo-1" "waiting" '(:job "review" :step 2 :why "x") time 'none)))
    (should (equal (agent-workflow--log-line "demo-1" "answered"
                                             (list :job "review" :choice "go" :by "you"
                                                   :notes (vector '(:job "build" :note "shorter")))
                                             time)
                   "10:42:07  demo-1  review  go, by you; for build: shorter"))
    (should (equal (agent-workflow--log-line "demo-1" "job-done" '(:job "review" :outcome "changes") time)
                   "10:42:07  demo-1  review  done: changes"))
    (should (equal (agent-workflow--log-line "demo-1" "merged" '(:job "merge" :branch "feat/x" :into "main" :already :false)
                                             time)
                   "10:42:07  demo-1  merge  feat/x merged into main"))
    (should (equal (agent-workflow--log-line "demo-1" "merged" '(:job "merge" :branch "feat/x" :into "main" :already t
                                                                  :empty t)
                                             time)
                   "10:42:07  demo-1  merge  nothing to merge: feat/x has no commit"))
    (should (equal (agent-workflow--log-line "demo-1" "branch-deleted" '(:branch "feat/x" :into "main" :empty t) time)
                   "10:42:07  demo-1  ·  its branch feat/x deleted: no commit"))
    (should-not (agent-workflow--log-line "demo-1" "step-starting" '(:job "build") time))
    (should-not (agent-workflow--log-line "demo-1" "state" '(:state "running") time))
    ;; Read back: a wait's hint from its question.
    (let ((lines (agent-workflow--log-replay
                  "demo-1"
                  '((:t "2026-11-23T09:42:07+0000" :ev "asked" :job "build" :kind "approve")
                    (:t "2026-11-23T09:42:07+0000" :ev "waiting" :job "build" :why "OK?")
                    (:t "2026-11-23T09:42:09+0000" :ev "answered" :job "build" :choice "approve" :by "you")
                    (:t "2026-11-23T09:43:00+0000" :ev "waiting" :job "build" :step 1 :why "again")))))
      (should (= (length lines) 3))
      (should (string-suffix-p "→ agent-workflow approve demo-1, or reject demo-1 NOTE" (nth 0 lines)))
      (should (string-match-p "  demo-1  build  approve, by you\\'" (nth 1 lines)))
      (should (string-suffix-p "→ agent-workflow back demo-1 build.2 NOTE (its step again), or cancel demo-1"
                               (nth 2 lines)))
      (should (string-prefix-p (format-time-string "%H:%M:%S" (date-to-time "2026-11-23T09:42:07+0000"))
                               (car lines))))))

;; ====== A RUN IN ITS PANE ======

(ert-deftest agent-workflow-pane/a-run-in-its-pane ()
  "Started from Emacs: its pane opens where you are, ISSUE · WORKFLOW, the
run above its sections Run and Log; each job running its live box in Run
\(its agent at work, Show session showing its session); what its agent
shows on its canvas stays with its session (no pane, nor in the run's);
its job over, its box gone. Its log, log.txt and the pane's. Done: it
stays, nothing counting down, until closed (q)."
  (agent-workflow-test-awp "pane"
    (let* ((issue (agent-workflow-test-awr--issue project "A pane"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run)))
      (should (buffer-live-p pane))
      (should (equal (buffer-name pane) (format "Agent UI: %s · feature" issue)))
      ;; In the window you're in (opened-where-you-are), not as Agent UI shows.
      (should (eq (window-buffer (selected-window)) pane))
      (should-not shown)
      (should (equal (agent-workflow-test-awp--sections pane) '("run" "log")))
      ;; Build's agent: its live box at Run's bottom, under its jobs' box; no
      ;; section.
      (let* ((agent (agent-workflow-test-awr--agent run "build"))
             (name (agent-ui-session-name (agent-workflow-agent-buffer agent))))
        (should (agent-workflow-test-awr--wait (lambda () (ignore-errors (agent-ui-get "now-build" :canvas pane :section "run")))))
        (should (equal (agent-workflow-test-awp--sections pane) '("run" "log")))
        (let ((box (agent-ui-get "now-build" :canvas pane :section "run")))
          (should (equal (plist-get box :type) "activity"))
          (should (equal (plist-get box :owner) "build"))
          (should (equal (agent-workflow-test-awp--labels box) '("Show session"))))
        ;; Its live box in its jobs' box, last (what it asks you under it,
        ;; its stand-in's turn ended without done: asking-build, both).
        (should (equal (agent-workflow--pane-ids pane "run") '("jobs-box")))
        (let ((last (car (last (plist-get (agent-ui-get "jobs-box" :canvas pane :section "run") :children)))))
          (should (equal (if (equal (plist-get last :id) "asking-build") (car (plist-get last :children)) last)
                         (agent-ui-get "now-build" :canvas pane :section "run"))))
        ;; What it shows on its canvas: there, no pane of its own, not in the run's.
        (agent-ui-show '(:id "plan" :type "steps" :steps ("Read" "Write")) :canvas name)
        (should (get-buffer (agent-ui-canvas-buffer-name name)))
        (should-not (memq (get-buffer (agent-ui-canvas-buffer-name name)) shown))
        (should-not (ignore-errors (agent-ui-get "plan" :canvas pane :section "run")))
        ;; Show session, pressed in its jobs' box: its session.
        (cl-letf (((symbol-function 'pop-to-buffer) (lambda (buffer &rest _) (push buffer shown))))
          (agent-workflow-test-awp--press pane "Show session"))
        (should (eq (car shown) (agent-workflow-agent-buffer agent))))
      ;; What it shows: its state as tiles; a graph of its jobs, its
      ;; checklist (a job unfolding to its rounds); its log without its
      ;; issue.
      (let ((header (agent-ui-get "run" :canvas pane))
            (jobs (agent-ui-get "jobs" :canvas pane :section "run"))
            (graph (agent-ui-get "graph" :canvas pane :section "run")))
        (should (equal (plist-get header :title) "A pane"))
        (should (equal (plist-get header :type) "stats"))
        (should (member (car (agent-workflow-test-awp--figure header "State")) '("● running" "◆ needs you")))
        (should (string-match-p "\\`[0-9]+s\\'" (car (agent-workflow-test-awp--figure header "Time"))))
        (should (equal (agent-workflow-test-awp--figure header "Cost") '("$0" nil nil)))
        (should (equal (car (agent-workflow-test-awp--figure header "Jobs")) "0 / 3"))
        (should-not (agent-workflow-test-awp--figure header "Tokens"))
        (should (equal (mapcar (lambda (s) (plist-get s :name)) (plist-get jobs :steps)) '("build" "docs" "review")))
        (should (member (plist-get (car (plist-get jobs :steps)) :status) '("running" "waiting" "pending")))
        (should (equal (mapcar (lambda (node) (plist-get node :id)) (plist-get graph :nodes)) '("build" "docs" "review")))
        (should (equal (plist-get graph :edges) '(("build" "docs") ("build" "review"))))
        (should (string-match-p "\\`build [●◆]\\'" (plist-get (car (plist-get graph :nodes)) :label)))
        ;; Build started: it unfolds to its round, running; the others,
        ;; not started, to nothing.
        (should (string-match-p "\\`[0-9][0-9]:[0-9][0-9]:[0-9][0-9] – … · running\\'"
                                (plist-get (car (plist-get jobs :steps)) :body)))
        (should-not (plist-get (cadr (plist-get jobs :steps)) :body))
        ;; In one box, Jobs · how many its title: its checklist and its
        ;; graph side by side (no caption: the box says it); no timeline.
        (let ((box (agent-ui-get "jobs-box" :canvas pane :section "run")))
          ;; Its stand-in's turn may have ended without done: waiting for you.
          (should (string-prefix-p "Jobs · 3" (plist-get box :title)))
          (should (eq (plist-get box :dividers) t))
          (let ((ids (mapcar (lambda (c) (plist-get c :id)) (plist-get box :children))))
            (should-not (member "rounds" ids))
            (should (equal (car ids) "jobs-row")))
          (let ((row (seq-find (lambda (c) (equal (plist-get c :id) "jobs-row")) (plist-get box :children))))
            (should (equal (plist-get row :layout) "row"))
            (should (equal (mapcar (lambda (c) (plist-get c :id)) (plist-get row :children)) '("jobs" "graph")))))
        (should-not (plist-get jobs :caption))
        (should-not (plist-get graph :caption))
        ;; Its sections draw no dividers: its boxes say what they are.
        (should-not (seq-some (lambda (s) (plist-get s :divider)) (agent-ui-sections pane))))
      (should (member "▸ build started" (agent-workflow-test-awp--log pane)))
      ;; Build done: its box gone. Its notes in Notes; no commit of its, said.
      (agent-workflow-test-awr--finish run "build" nil "Built it, with its tests.")
      (should (agent-workflow-test-awr--wait (lambda () (member "notes" (agent-workflow-test-awp--sections pane)))))
      (should (string-match-p "\\`[0-9:]+ · Built it, with its tests\\.\\'"
                              (plist-get (car (plist-get (agent-ui-get "notes" :canvas pane :section "notes") :steps))
                                         :detail)))
      (should (equal (plist-get (car (plist-get (agent-ui-get "notes" :canvas pane :section "notes") :steps)) :body)
                     "Built it, with its tests."))
      (should (string-search "no commit" (plist-get (car (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :steps))
                                                    :detail)))
      (should (equal (plist-get (agent-ui-get "jobs-box" :canvas pane :section "run") :title) "Jobs · 1 of 3 done"))
      (should (equal (plist-get (agent-ui-get "notes-box" :canvas pane :section "notes") :title) "Notes · 1"))
      (should (equal (plist-get (agent-ui-get "log-box" :canvas pane :section "log") :title) "Log"))
      (with-current-buffer pane (agent-workflow--pane-show-boxes run pane))
      (should-not (ignore-errors (agent-ui-get "now-build" :canvas pane :section "run")))
      ;; Review's: its box.
      (agent-workflow-test-awr--agent run "review")
      (should (agent-workflow-test-awr--wait (lambda () (ignore-errors (agent-ui-get "now-review" :canvas pane :section "run")))))
      (should (equal (agent-workflow-test-awp--sections pane) '("run" "notes" "log")))
      (agent-workflow-test-awr--finish run "review" "approved")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      ;; Its log: every event a line; the pane's shorter: no issue, a job's
      ;; agent step's start and end left out, a job done how long it took
      ;; at its end.
      (let ((lines (agent-workflow-log-lines run))
            (pane-lines (agent-workflow-test-awp--log pane)))
        (should (string-match-p "  ·  run done\\'" (car (last lines))))
        (should (seq-some (lambda (line) (string-match-p "  docs  skipped" line)) lines))
        (should (seq-some (lambda (line) (string-match-p "step 1 started" line)) lines))
        (should (string-match-p "\\`★ · run done ([0-9]+s)\\'" (car (last pane-lines))))
        (should (seq-some (lambda (line) (string-match-p "\\`✓ review done · approved ([0-9]+s)\\'" line)) pane-lines))
        (should (member "– docs skipped · if: (eq (issue-type) 'bug)" pane-lines))
        (should-not (seq-some (lambda (line) (string-match-p "step 1" line)) pane-lines))
        ;; log.txt gone: made again from the journal, the same.
        (delete-file (agent-workflow--log-path run))
        (should (equal (mapcar (lambda (line) (substring line 10)) (agent-workflow-log-lines run))
                       (mapcar (lambda (line) (substring line 10)) lines))))
      ;; Done: it stays, its checklist finished, nothing counting down; you
      ;; close it (q).
      (with-current-buffer pane
        (agent-ui--flush)
        (should-not agent-ui-closes-with)
        (should-not (and agent-ui--closing (gethash "run/jobs" agent-ui--closing)))
        (should-not (string-search "closing in" (buffer-string)))
        (should (equal (agent-workflow-test-awp--figure (agent-ui-get "run" :canvas pane) "State") '("✓ done" nil "success"))))
      (kill-buffer pane)
      (should-not (agent-workflow-run-pane run)))))

;; ====== WHAT NEEDS YOU ======

(ert-deftest agent-workflow-pane/needs-you-answered-there ()
  "Started from the shell: no pane, made when you look (not shown). Its
result waiting for your OK: in its jobs' box, under its job's live box (its
agent's, still there), the question (needs you · its job) and what to look
at, its title saying who, said once; rejected with a note (none: refused),
back to its agent; asked again, approved (its button pressed): the run
done, the question gone."
  (agent-workflow-test-awp "needs"
    (let* ((issue (agent-workflow-test-awr--issue project "A gate" "--type" "task"))
           (said nil)
           (agent-workflow-needs-you-functions (list (lambda (run why) (push (cons run why) said))))
           (run (car (car (let ((agent-workflow-from-shell t)) (agent-workflow-run-ticket (list issue) nil project))))))
      (should-not (agent-workflow-run-pane run))
      (let ((pane (agent-workflow-pane run)))
        (should (buffer-live-p pane))
        (should-not shown)
        (agent-workflow-test-awr--finish-step run "build" "built it")
        (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'approve))))
        (should (equal (agent-workflow-test-awp--sections pane t) '("run" "notes" "log")))
        (let ((box (agent-ui-get "jobs-box" :canvas pane :section "run")))
          (should (string-suffix-p " · ◆ build needs you" (plist-get box :title)))
          (should (equal (mapcar (lambda (c) (plist-get c :id)) (plist-get box :children))
                         '("jobs-row" "asking-build")))
          ;; Right under build's box, no line between them.
          (let ((asking (car (last (plist-get box :children)))))
            (should (eq (plist-get asking :border) :false))
            (should-not (plist-get asking :dividers))
            (should (equal (mapcar (lambda (c) (plist-get c :id)) (plist-get asking :children))
                           '("now-build" "ask" "look")))))
        (let ((ask (agent-ui-get "ask" :canvas pane :section "run")))
          (should (equal (plist-get ask :type) "text"))
          (should (equal (plist-get ask :caption) "needs you · build"))
          (should (string-prefix-p "◆ build: its result waits for your OK" (plist-get ask :text)))
          (should (equal (agent-workflow-test-awp--labels ask) '("Approve" "Reject…"))))
        (should (string-match-p "Notes: built it" (plist-get (agent-ui-get "look" :canvas pane :section "run") :text)))
        ;; Said once a wait: its turn's end without done before, then this.
        (should (string-match-p "its result waits for your OK" (cdar said)))
        (should (= (seq-count (lambda (s) (string-match-p "your OK" (cdr s))) said) 1))
        (agent-workflow--changed run)
        (should (= (seq-count (lambda (s) (string-match-p "your OK" (cdr s))) said) 1))
        ;; Waiting for you, it opens by itself only once you looked.
        (should-not shown)
        ;; Rejected without a note: refused, still asked.
        (should (string-match-p "No note"
                                (cadr (should-error (agent-workflow-test-awp--answer pane "Reject…") :type 'user-error))))
        (agent-workflow-test-awp--answer pane "Reject…" "shorter, please")
        (agent-workflow-test-awp--settle)
        ;; Its agent told (it runs, its turn ends without done: waiting).
        (should (agent-workflow-test-awr--wait (lambda () (seq-some (lambda (p) (string-search "shorter, please" p))
                                                      (agent-workflow-test-awr--prompts "needs")))))
        ;; Asked again: approved, done.
        (agent-workflow-test-awr--finish-step run "build" "shorter now")
        (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'approve))))
        (should (equal (agent-workflow-test-awp--labels (agent-ui-get "ask" :canvas pane :section "run")) '("Approve" "Reject…")))
        (should (= (seq-count (lambda (s) (string-match-p "your OK" (cdr s))) said) 2))
        ;; Its button pressed, under build's box: its key the question's own.
        (agent-workflow-test-awp--press pane "Approve")
        (agent-workflow-test-awp--settle)
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
        (should-not (agent-workflow-test-awp--ask pane))
        (should-not (string-search "needs you" (plist-get (agent-ui-get "jobs-box" :canvas pane :section "run") :title)))
        (should (member "approve, by you, in its pane"
                        (mapcar (lambda (line) (car (last (split-string line "  ")))) (agent-workflow-log-lines run))))))))

(ert-deftest agent-workflow-pane/an-ask-step-answered-there ()
  "An ask: step's question in the pane: a choice under its caption (needs
you · its job), last in its jobs' box (no box at work), its options with
their details, a note; its job's line saying ask. Nothing chosen: refused;
answered there: the run goes on, its line saying what you picked."
  (agent-workflow-test-awp "ask-step"
    (write-region "description: x
ticket: true
for: [feature]
jobs:
  scope:
    ask: Which part?
    options:
      - The lexer
      - label: Everything
        detail: and the parser
    note: true
  build:
    needs: scope
    agent: build
" nil (expand-file-name ".agent-workflow/workflows/feature.yml" project))
    (let* ((issue (agent-workflow-test-awr--issue project "Ask step"))
           (run (agent-workflow-start-run project issue))
           (pane (agent-workflow-pane run)))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awp--ask pane))))
      (let ((box (agent-ui-get "jobs-box" :canvas pane :section "run"))
            (ask (agent-workflow-test-awp--ask pane)))
        (should (equal (plist-get box :title) "Jobs · 2 · ◆ scope needs you"))
        (should (equal (mapcar (lambda (c) (plist-get c :id)) (plist-get box :children)) '("jobs-row" "ask")))
        (should (equal (plist-get ask :type) "choice"))
        (should (equal (plist-get ask :caption) "needs you · scope"))
        (should (equal (plist-get ask :title) "Scope"))
        (should (equal (plist-get ask :question) "Which part?"))
        (should (equal (plist-get ask :options) '((:label "The lexer") (:label "Everything" :detail "and the parser"))))
        (should (eq (plist-get ask :multiple) :false))
        (should (eq (plist-get ask :note) t)))
      (should (equal (plist-get (car (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :steps)) :detail)
                     "ask · needs you"))
      (should (string-match-p "Choose one" (cadr (should-error (agent-workflow-test-awp--answer pane "answer")
                                                               :type 'user-error))))
      (agent-ui-update "ask" '(:selected ("Everything") :note-text "all of it") :canvas pane :section "run")
      (agent-workflow-test-awp--answer pane "answer")
      (agent-workflow-test-awp--settle)
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "scope") 'done))))
      (should (equal (plist-get (agent-workflow--job run "scope") :answer) '("Everything")))
      (should (equal (plist-get (agent-workflow--job run "scope") :notes) "all of it"))
      (should (agent-workflow-test-awr--wait
               (lambda () (equal (plist-get (car (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :steps)) :detail)
                                 "ask · Everything"))))
      (should (member "✎ scope Everything, by you, in its pane: all of it" (agent-workflow-test-awp--log pane)))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-pane/cancelled-from-its-pane ()
  "Its header's Cancel, while the run isn't over: pressed, asked first (what
it stops, what it keeps); no: nothing; yes: the run cancelled, by you in its
pane, its header saying so, Cancel gone, Close in its place: pressed, its
pane closed (as q), the run as it was."
  (agent-workflow-test-awp "cancel"
    (let* ((issue (agent-workflow-test-awr--issue project "Cancel me"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run))
           (asked nil)
           (yes nil))
      (agent-workflow-test-awr--agent run "build")
      (should (equal (agent-workflow-test-awp--labels (agent-ui-get "run" :canvas pane)) '("Cancel")))
      (cl-flet ((press ()
                  (with-current-buffer pane
                    (agent-ui--flush)
                    (goto-char (point-min))
                    (search-forward "⏵ Cancel")
                    (should (equal (get-text-property (match-beginning 0) 'help-echo) "RET: cancel the run (asked first)"))
                    (goto-char (match-beginning 0))
                    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (push prompt asked) yes)))
                      (agent-ui-button-press)))))
        (press)
        (should (string-match-p "\\`Cancel .*· feature (its agents and scripts stop.*its branch and worktree are kept)\\? "
                                (car asked)))
        (should (eq (agent-workflow-run-state run) 'running))
        (setq yes t)
        (press)
        (should (eq (agent-workflow-run-state run) 'cancelled))
        (should (eq (agent-workflow-test-awr--job run "build") 'cancelled))
        (let ((header (agent-ui-get "run" :canvas pane)))
          (should (equal (car (agent-workflow-test-awp--figure header "State")) "✗ cancelled"))
          (should (equal (agent-workflow-test-awp--labels header) '("Close"))))
        (should (member "run cancelled, by you, in its pane"
                        (mapcar (lambda (line) (car (last (split-string line "  ")))) (agent-workflow-log-lines run))))
        (with-current-buffer pane
          (agent-ui--flush)
          (should-not (string-search "⏵ Cancel" (buffer-string)))
          ;; Close: its pane gone, once its button's command is done; the run
          ;; as it was.
          (goto-char (point-min))
          (search-forward "⏵ Close")
          (should (equal (get-text-property (match-beginning 0) 'help-echo)
                         "RET: close this pane, as q: the run's over, nothing stops"))
          (goto-char (match-beginning 0))
          (agent-ui-button-press))
        (should (agent-workflow-test-awr--wait (lambda () (not (buffer-live-p pane)))))
        (should-not (agent-workflow-run-pane run))
        (should (eq (agent-workflow-run-state run) 'cancelled))
        ;; Not over: refused, said.
        (should (string-match-p "is not over"
                                (cadr (should-error (agent-workflow--pane-close
                                                     (agent-workflow-run--make :issue "x" :state 'running
                                                                               :workflow '(:name "w"))
                                                     nil)
                                                    :type 'user-error))))))))

(ert-deftest agent-workflow-pane/redrawn-as-its-steps-go ()
  "Its checklist redrawn as its job goes on, nothing else happening: the
next step running once the one before ends; a failed step, its agent
fixing it (failed, who fixes it), at once. Its header's time drawn again
on its tick."
  (agent-workflow-test-awp "steps"
    (write-region "description: x
ticket: true
for: [chore]
jobs:
  check:
    steps:
      - name: one
        run: echo one
      - name: two
        run: sleep 1; test -f ok.txt || exit 1
        retries: 1
        on-fail: build
" nil (expand-file-name ".agent-workflow/workflows/chores.yml" project))
    (let* ((issue (agent-workflow-test-awr--issue project "Steps" "--type" "chore"))
           (run (agent-workflow-start-run project issue))
           (pane (agent-workflow-pane run 'here))
           (agent-workflow-pane-where-every 3600))
      (cl-flet ((job () (car (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :steps)))
                (step (name) (seq-find (lambda (step) (equal (plist-get step :name) name))
                                       (plist-get (car (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :steps))
                                                  :steps))))
        (should (agent-workflow-test-awr--wait (lambda () (equal (plist-get (step "two") :status) "running"))))
        (should (equal (plist-get (step "one") :status) "done"))
        (should (agent-workflow-test-awr--wait (lambda () (equal (plist-get (step "two") :status) "failed"))))
        (should (equal (plist-get (job) :detail) "fixing"))
        (should (string-match-p "build fixing it · try 1 of 2" (plist-get (step "two") :detail)))
        ;; Its header: drawn again on its tick, nothing else drawing it (its
        ;; fix going on as its tick reads git: running, or its agent's turn
        ;; over, waiting).
        (with-current-buffer pane
          (agent-ui-show '(:id "run" :type "text" :text "stale") :canvas pane))
        (agent-workflow-test-awp--tick)
        (should (member (car (agent-workflow-test-awp--figure (agent-ui-get "run" :canvas pane) "State"))
                        '("● running" "◆ needs you")))
        (agent-workflow--cancel run)))))

(ert-deftest agent-workflow-pane/a-cancelled-run-asks-nothing ()
  "A run waiting for your OK, cancelled: it asks nothing more; approve,
reject and confirm refuse it; M-x agent-workflow-approve and confirm don't
pick it; it stays cancelled, no agent started."
  (agent-workflow-test-awp "cancelled-asks"
    (let* ((issue (agent-workflow-test-awr--issue project "A gate" "--type" "task"))
           (run (car (car (let ((agent-workflow-from-shell t)) (agent-workflow-run-ticket (list issue) nil project))))))
      (agent-workflow-test-awr--finish-step run "build" "built it")
      (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'approve))))
      (agent-workflow--cancel run)
      (should-not (agent-workflow-asking run))
      (should-not (plist-get (agent-workflow--job run "build") :ask))
      (should (string-match-p "is over (cancelled)"
                              (cadr (should-error (agent-workflow--approve run) :type 'user-error))))
      (should-error (agent-workflow--reject run "no") :type 'user-error)
      (should-error (agent-workflow--confirm run "go") :type 'user-error)
      (should (equal (cadr (should-error (agent-workflow--read-approval "Approve: ") :type 'user-error))
                     "No run waits for your OK"))
      (should-error (call-interactively #'agent-workflow-confirm) :type 'user-error)
      (should (eq (agent-workflow-run-state run) 'cancelled))
      (should-not (seq-some (lambda (agent) (buffer-live-p (agent-workflow-agent-buffer agent)))
                            (agent-workflow-agents project))))))

(ert-deftest agent-workflow-pane/git-left-alone-while-it-waits ()
  "Its tick, while its run waits for you: git asked once, then not again
until something's committed or staged in its worktree. Its files changed:
one ls-files --others."
  (agent-workflow-test-awp "git-quiet"
    (let* ((issue (agent-workflow-test-awr--issue project "A gate" "--type" "task"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (agent-workflow--where-age 0)
           (calls nil))
      (agent-workflow-test-awr--finish-step run "build" "built it")
      ;; Waiting for your OK (not its agent's turn): its events over.
      (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'approve))))
      (cl-flet ((git-calls (thunk)
                  (setq calls (agent-workflow-test-awp--git-asked thunk))
                  (length calls)))
        (git-calls #'agent-workflow--pane-where-tick)
        (should (= (git-calls #'agent-workflow--pane-where-tick) 0))
        (should (= (git-calls #'agent-workflow--pane-where-tick) 0))
        ;; A commit there: looked at again.
        (let ((worktree (agent-workflow-worktree-directory project issue)))
          (agent-workflow-test-awr--commit worktree "c.txt" "a commit")
          (should (> (git-calls #'agent-workflow--pane-where-tick) 0))
          (git-calls (lambda () (agent-workflow--where-files worktree "HEAD")))
          (should (= (seq-count (lambda (call) (equal (cadr call) "ls-files")) calls) 1))))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-pane/git-left-alone-its-index-rewritten-by-reading ()
  "Its tick reading git rewrites the worktree's index, as git status and
diff do when its files are racily clean (changed in the second the index
was last written, on a git without nanosecond times: Debian's, each read
in that second): its next tick still asks git nothing. A commit while it
reads: git asked again at the next."
  (agent-workflow-test-awp "git-index-rewritten"
    (let* ((issue (agent-workflow-test-awr--issue project "A gate" "--type" "task"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (agent-workflow--where-age 0)
           (worktree (agent-workflow-worktree-directory project issue))
           (index nil)
           (during nil))
      (agent-workflow-test-awr--finish-step run "build" "built it")
      ;; Waiting for your OK (not its agent's turn): its events over.
      (should (agent-workflow-test-awr--wait (lambda () (eq (plist-get (cdr (agent-workflow-asking run)) :kind) 'approve))))
      (setq index (expand-file-name "index" (let ((default-directory worktree))
                                              (car (process-lines "git" "rev-parse" "--absolute-git-dir")))))
      (cl-flet ((git-calls ()
                  (length (agent-workflow-test-awp--git-asked #'agent-workflow--pane-where-tick
                                                              (lambda (args)
                                                                (when (and during (equal (car args) "status"))
                                                                  (funcall during))))))
                (rewrite () (set-file-times index (time-add nil (random 1000)))))
        ;; Each read rewrites the index: read once, then left alone.
        (setq during #'rewrite)
        (rewrite)
        (should (> (git-calls) 0))
        (should (= (git-calls) 0))
        (should (= (git-calls) 0))
        ;; A commit as it reads: read again.
        (rewrite)
        (setq during (lambda ()
                       (setq during nil)
                       (agent-workflow-test-awr--commit worktree "c.txt" "a commit")))
        (should (> (git-calls) 0))
        (should-not during)
        (should (> (git-calls) 0))
        (should (= (git-calls) 0)))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-pane/its-look-waits-on-no-git ()
  "A running run's tick, its pane shown: git run in the background, Emacs
waiting on none of it (it waited on ten or so commands, every 15 s); its
agent's commit and file changed drawn once read, as git says them waited
on."
  (agent-workflow-test-awp "look-in-background"
    (let* ((issue (agent-workflow-test-awr--issue project "Looked at"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run))
           (dir (progn (agent-workflow-test-awr--agent run "build") (agent-workflow-worktree-directory project issue)))
           (calls nil))
      ;; Its agent's turn over: nothing of the run's own drawing it meanwhile.
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'waiting))))
      (should (get-buffer-window pane 'visible))
      (agent-workflow-test-awr--commit dir "a.txt" "a commit of its own")
      (write-region "x" nil (expand-file-name "b.txt" dir))
      (setq calls (agent-workflow-test-awp--tick))
      (should calls)
      (should-not (seq-filter #'car calls))
      (should (equal (plist-get (agent-ui-get "changes" :canvas pane) :files)
                     '((:path "a.txt" :status "added" :added 1 :removed 0)
                       (:path "b.txt" :status "added" :note "not committed"))))
      (should (equal (cadr (car (plist-get (agent-ui-get "commits" :canvas pane) :rows))) "a commit of its own"))
      (should (equal (cdr (gethash run agent-workflow--where-cache)) (agent-workflow-run-where run t)))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-pane/a-checkout-runs-look-waits-on-no-git ()
  "A run in your checkout (runs-in: checkout), its pane shown: its tick
runs git in the background too, Emacs waiting on none of it; a file
changed there counted once read, as git says it waited on."
  (agent-workflow-test-awp "look-in-checkout"
    (write-region "description: x\nticket: true\nfor: [task]\nruns-in: checkout\njobs:\n  build:\n    agent: build\n"
                  nil (expand-file-name ".agent-workflow/workflows/here.yml" project))
    ;; Its files committed: your checkout clean, its job that edits starts.
    (let ((default-directory project))
      (call-process "git" nil nil nil "add" "-A")
      (call-process "git" nil nil nil "commit" "-q" "-m" "workflows"))
    (let* ((issue (agent-workflow-test-awr--issue project "Looked at in place" "--type" "task"))
           (run (car (car (agent-workflow-run-ticket (list issue) "here" project))))
           (pane (agent-workflow-run-pane run))
           (calls nil)
           (uncommitted nil))
      (should (agent-workflow-run-checkout-p run))
      (agent-workflow-test-awr--agent run "build")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'waiting))))
      (should (get-buffer-window pane 'visible))
      (setq uncommitted (plist-get (agent-workflow-run-where run t) :uncommitted))
      (write-region "x" nil (expand-file-name "b.txt" project))
      (setq calls (agent-workflow-test-awp--tick))
      (should calls)
      (should-not (seq-filter #'car calls))
      (should (equal (plist-get (cdr (gethash run agent-workflow--where-cache)) :uncommitted) (1+ uncommitted)))
      (should (equal (cdr (gethash run agent-workflow--where-cache)) (agent-workflow-run-where run t)))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-pane/in-no-window-looked-at-once-shown ()
  "A running run's pane in no window: its tick asks git nothing (it read it
all the same, shown or not). Shown again: looked at then, in the
background, what changed meanwhile drawn; once."
  (agent-workflow-test-awp "look-once-shown"
    (let* ((issue (agent-workflow-test-awr--issue project "Looked at once shown"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run))
           (dir (progn (agent-workflow-test-awr--agent run "build") (agent-workflow-worktree-directory project issue)))
           (calls nil))
      (cl-flet ((changed () (member "b.txt" (mapcar (lambda (file) (plist-get file :path))
                                                    ;; None before its first file changed.
                                                    (plist-get (ignore-errors (agent-ui-get "changes" :canvas pane))
                                                               :files))))
                ;; As redisplay does, a window showing it anew.
                (shown () (set-window-buffer (selected-window) pane)
                       (with-current-buffer pane
                         (run-hook-with-args 'window-buffer-change-functions (selected-window)))))
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "build") 'waiting))))
        (set-window-buffer (selected-window) (get-buffer-create "*scratch*"))
        (should-not (get-buffer-window pane t))
        (write-region "x" nil (expand-file-name "b.txt" dir))
        (should-not (agent-workflow-test-awp--tick))
        (should-not (changed))
        (setq calls (agent-workflow-test-awp--git-asked (lambda ()
                                                          (shown)
                                                          (should (agent-workflow-test-awr--wait #'changed)))))
        (should calls)
        (should-not (seq-filter #'car calls))
        ;; Looked at already: shown again, not again.
        (set-window-buffer (selected-window) (get-buffer-create "*scratch*"))
        (should-not (agent-workflow-test-awp--git-asked (lambda () (shown) (accept-process-output nil 0.2)))))
      (agent-workflow--cancel run))))

(ert-deftest agent-workflow-pane/where-asked-as-it-is-read ()
  "Where a run's work is, asked for again as it's read in the background:
read again once that read ends, given to those who asked meanwhile (the
read under way may have begun before what they ask about changed); the
first given the first read."
  (agent-workflow-test-awr "where-asked-again"
    (let ((run (agent-workflow-run--make :issue "x" :state 'running :workflow '(:name "w")))
          (reads 0)
          (got nil))
      (cl-letf (((symbol-function 'agent-workflow--where-read)
                 ;; Each read: git asked, then its count (called again as
                 ;; git answers; counted once it's read through).
                 (lambda (_run)
                   (agent-workflow--git-lines "rev-parse" "HEAD")
                   (list :read (cl-incf reads)))))
        (agent-workflow--where-read-later run (lambda (where) (push (cons 'first where) got)))
        (agent-workflow--where-read-later run (lambda (where) (push (cons 'second where) got)))
        (agent-workflow--where-read-later run (lambda (where) (push (cons 'third where) got)))
        (should (agent-workflow-test-awr--wait (lambda () (zerop (hash-table-count agent-workflow--where-reading)))))
        (should (equal (reverse got) '((first :read 1) (second :read 2) (third :read 2))))
        (should (equal (cdr (gethash run agent-workflow--where-cache)) '(:read 2)))))))

(ert-deftest agent-workflow-pane/git-read-in-the-background ()
  "Git read in the background says what it would say waited on: its
lines, whether it succeeded; a folder gone refused as `process-file'
refuses it (its reader's to handle); an error of its reader's said, nil
given, the debugger not entered with `debug-on-error' (Emacs 29's ERT
sets it, its debugger failing the test; the debugger left THEN never
called)."
  (agent-workflow-test-awr "git-later"
    (let ((got nil)
          (gone (expand-file-name "git-later-gone/" agent-workflow-test-tmp)))
      (cl-flet ((later (read)
                  (setq got nil)
                  (agent-workflow--git-later read (lambda (value) (setq got (list value))))
                  (should (agent-workflow-test-awr--wait (lambda () got)))
                  (car got)))
        (should (equal (later (lambda () (list (agent-workflow--git-lines "rev-parse" "--abbrev-ref" "HEAD")
                                               (agent-workflow--git-p "rev-parse" "--verify" "--quiet" "HEAD")
                                               (agent-workflow--git-p "rev-parse" "--verify" "--quiet" "nope"))))
                       (list (agent-workflow--git-lines "rev-parse" "--abbrev-ref" "HEAD") t nil)))
        ;; Asked from elsewhere: its every answer from there, though read
        ;; again from git's sentinel, in whatever buffer's current.
        (let ((elsewhere (agent-workflow-test-awr--project "git-later-elsewhere"))
              (ask (lambda () (list (agent-workflow--git-lines "rev-parse" "--show-toplevel")
                                    (agent-workflow--git-lines "rev-parse" "--absolute-git-dir")))))
          (setq got nil)
          (let ((default-directory elsewhere))
            (agent-workflow--git-later ask (lambda (value) (setq got (list value)))))
          (should (agent-workflow-test-awr--wait (lambda () got)))
          (should (equal (car got) (let ((default-directory elsewhere)) (funcall ask))))
          (should-not (equal (car got) (funcall ask))))
        (should (eq (later (lambda () (let ((default-directory gone))
                                        (condition-case nil
                                            (agent-workflow--git-lines "status")
                                          (file-error 'refused)))))
                    'refused))
        (should (eq (let ((default-directory gone))
                      (condition-case nil
                          (agent-workflow--git-lines "status")
                        (file-error 'refused)))
                    'refused))
        (let* ((inhibit-message t)
               (entered nil)
               (debug-on-error t)
               (debugger (lambda (&rest _) (setq entered t) nil)))
          (should-not (later (lambda () (agent-workflow--git-lines "status") (error "Its reader broke"))))
          (should-not entered)
          (should (string-match-p "reading git: (error \"Its reader broke\")"
                                  (with-current-buffer (messages-buffer) (buffer-string)))))))))

(ert-deftest agent-workflow-pane/opens-before-any-session ()
  "Started from Emacs before any agent-shell session: its pane opens all
the same. Agent UI's parts (its canvas) come with agent-shell, or with the
pane itself (`agent-workflow--pane-make'): the run doesn't wait for them
to open it (doom-4h4.2: M-x agent-workflow-run as Emacs started, no
pane). From the shell: made when you look."
  (should (memq 'agent-workflow--pane-started agent-workflow--started-handlers))
  (let ((opened nil))
    (cl-letf (((symbol-function 'agent-workflow-pane) (lambda (run show) (push (cons run show) opened)))
              ;; Agent UI's parts not loaded yet: its canvas not defined.
              ((symbol-function 'agent-ui-canvas) nil))
      (agent-workflow--pane-started 'a-run nil)
      (should (equal opened '((a-run . here))))
      (setq opened nil)
      (agent-workflow--pane-started 'a-run t)
      (should-not opened))))

(ert-deftest agent-workflow-pane/each-run-its-own-pane ()
  "Two runs of an issue with one workflow (the first failed, its pane kept):
each its own pane, the second's named with its number; the first's still
its own."
  (agent-workflow-test-awp "two-panes"
    (let* ((issue (agent-workflow-test-awr--issue project "Twice"))
           (one (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (one-pane (agent-workflow-run-pane one)))
      (agent-workflow--cancel one)
      (let* ((two (car (car (agent-workflow-run-ticket (list issue) nil project))))
             (two-pane (agent-workflow-run-pane two)))
        (should (= (agent-workflow-run-n two) 2))
        (should-not (eq one-pane two-pane))
        (should (equal (buffer-name two-pane) (format "Agent UI: %s · feature · run 2" issue)))
        (should (eq (buffer-local-value 'agent-workflow--pane-run one-pane) one))
        (should (eq (buffer-local-value 'agent-workflow--pane-run two-pane) two))
        (agent-workflow--cancel two)))))

(defun agent-workflow-test-awp--ask (pane)
  "The question in PANE's jobs' box, if there's one."
  (ignore-errors (agent-ui-get "ask" :canvas pane :section "run")))

(ert-deftest agent-workflow-pane/its-agent-asks ()
  "Its agent asking for a permission in its session: its run waits for you,
saying what (its why, status, its log, said once); Needs you shows
agent-shell's own buttons and Go to it; confirm refused, it's its agent's;
Allow pressed there: its agent goes on (its turn ending without done, the
usual wait). A question (agent-shell's form): Go to it shows its session,
the question asked here again; answered there: running, Needs you gone."
  (agent-workflow-test-awp "agent-asks"
    (let* ((issue (agent-workflow-test-awr--issue project "Ask for a permission"))
           (said nil)
           (agent-workflow-needs-you-functions (list (lambda (_run why) (push why said))))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run))
           (agent (agent-workflow-test-awr--agent run "build"))
           (why "build: its agent asks for your permission: npm install"))
      ;; It asks: the run waits for you, saying what.
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-agent-asking run))))
      (should (eq (agent-workflow-run-state run) 'waiting))
      (should (equal (agent-workflow-run-why run) why))
      (should (equal (agent-workflow-agent-asking run)
                     (list "build" :kind 'permission :what "npm install" :why why)))
      (should (equal said (list why)))
      (should (equal (plist-get (aref (plist-get (agent-workflow--request-status project nil) :runs) 0) :asking)
                     (list :job "build" :kind "agent" :question "npm install"
                           :session (agent-workflow-agent-name agent))))
      (should (string-suffix-p (concat "waits for you: " why " → answer it in its agent's session, or in the run's pane")
                               (car (last (agent-workflow-log-lines run)))))
      (should (string-match-p "asks you in its session"
                              (cadr (should-error (agent-workflow--confirm run "go") :type 'user-error))))
      ;; Needs you: agent-shell's buttons, and Go to it.
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awp--ask pane))))
      (let ((ask (agent-workflow-test-awp--ask pane)))
        (should (equal (plist-get ask :text) "◆ build asks for your permission: npm install"))
        (should (string-prefix-p "Allow" (car (agent-workflow-test-awp--labels ask))))
        (should (equal (car (last (agent-workflow-test-awp--labels ask))) agent-workflow--pane-go-to-it))
        ;; Allow, from the pane: its agent goes on; its turn over without
        ;; done, the usual wait.
        (agent-workflow-test-awp--answer pane (car (agent-workflow-test-awp--labels ask))))
      (agent-workflow-test-awp--settle)
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-run-why run)
                                                 "build: its agent ended its turn without saying it's done"))))
      (should-not (agent-workflow-agent-asking run))
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-test-awp--labels (agent-workflow-test-awp--ask pane))
                                                 '("Run its step again" "Run it again, with a note…" "Cancel the run")))))
      (should (member "answered its agent, by you"
                      (mapcar (lambda (line) (car (last (split-string line "  ")))) (agent-workflow-log-lines run))))
      (should (equal (seq-filter (lambda (event) (member event '("asked" "answered"))) (agent-workflow-test-awr--journal run))
                     '("asked" "answered")))
      ;; A question, its form in its session (its job running again).
      (agent-workflow--job-set run "build" :status 'running :why nil)
      (agent-workflow--agent-event agent '((:event . elicitation-request)
                                           (:data (:message . "Retina or 1x?\nThe screen is 1x."))))
      (should (equal (agent-workflow-run-why run) "build: its agent asks you: Retina or 1x?"))
      (should (agent-workflow-test-awr--wait (lambda () (equal (agent-workflow-test-awp--labels (agent-workflow-test-awp--ask pane))
                                                 (list agent-workflow--pane-go-to-it)))))
      (should (equal (plist-get (agent-workflow-test-awp--ask pane) :text) "◆ build asks you: Retina or 1x?"))
      ;; Go to it, pressed in its jobs' box (its question's own key, not
      ;; the box's): its session shown; asked here again, it still is.
      (agent-workflow-test-awp--press pane agent-workflow--pane-go-to-it)
      (agent-workflow-test-awp--settle)
      (should (get-buffer-window (agent-workflow-agent-buffer agent)))
      (should (agent-workflow-agent-asking run))
      (should (agent-workflow-test-awp--ask pane))
      ;; Answered there: running, Needs you gone.
      (agent-workflow--agent-event agent '((:event . elicitation-response)))
      (should (eq (agent-workflow-run-state run) 'running))
      (should (agent-workflow-test-awr--wait (lambda () (not (agent-workflow-test-awp--ask pane))))))))

(defun agent-workflow-test-awp--form (agent id schema)
  "AGENT's session asks its form ID (agent-shell's elicitation/create, its
SCHEMA's properties and required ones: alists), as Claude Code's
AskUserQuestion does: drawn there, said."
  (with-current-buffer (agent-workflow-agent-buffer agent)
    (agent-shell-elicitation--on-create-request
     :state (agent-shell--state)
     :acp-request `((id . ,id) (method . "elicitation/create")
                    (params . ((mode . "form") (message . "Should the escape table cover Unicode escapes?")
                               (requestedSchema . ((type . "object") ,@schema))))))))

(defun agent-workflow-test-awp--form-answered (agent id)
  "AGENT's form ID: its status and values, as agent-shell has them."
  (with-current-buffer (agent-workflow-agent-buffer agent)
    (let ((form (agent-shell-elicitation--get (agent-shell--state) id)))
      (list (map-elt form :status) (map-elt form :values)))))

(ert-deftest agent-workflow-pane/its-agent-s-other-unmarked ()
  "Claude Code's AskUserQuestion, one multi-select and its free answer sent
as a field of its own (question_0_custom, without agent-shell's mark): one
question all the same, a choice of several picks and a note; the picks
its select's answer, a note its free answer's."
  (let* ((field (lambda (&rest pairs) (cl-loop for (k v) on pairs by #'cddr collect (cons k v))))
         (elicitation
          (list (cons :status 'pending) (cons :message "Which fruits are your favourites?")
                (cons :fields
                      (list (funcall field :key "question_0" :type 'multi-select :title "Fruits"
                                     :options (list (funcall field :value "Apple" :title "Apple")
                                                    (funcall field :value "Mango" :title "Mango")))
                            (funcall field :key "question_0_custom" :type 'string :title "Other"))))))
    (cl-letf (((symbol-function 'agent-workflow--pane-elicitation) (lambda (&rest _) (list nil nil elicitation))))
      (should (equal (mapcar (lambda (f) (list (map-elt f :key) (map-elt f :custom-key)))
                             (agent-workflow--pane-elicitation-fields elicitation))
                     '(("question_0" "question_0_custom"))))
      (let ((ask (car (agent-workflow--pane-elicitation-question nil "ask" '(:request 0)))))
        (should (equal (plist-get ask :type) "choice"))
        (should (eq (plist-get ask :multiple) t))
        (should (eq (plist-get ask :note) t))
        (should (equal (mapcar (lambda (o) (plist-get o :label)) (plist-get ask :options)) '("Apple" "Mango")))
        (should (equal (agent-workflow--pane-elicitation-answer elicitation (append ask '(:selected ("Apple" "Mango"))))
                       '(("question_0" "Apple" "Mango"))))
        (should (equal (agent-workflow--pane-elicitation-answer elicitation (append ask '(:note-text "Kiwi")))
                       '(("question_0_custom" . "Kiwi"))))))
    ;; Marked by agent-shell already: as it says.
    (let ((marked (list (cons :fields (list (list (cons :key "q") (cons :type 'single-select) (cons :custom-key "q_other"))
                                            (list (cons :key "q_other") (cons :type 'string) (cons :folded-into "q")))))))
      (should (equal (mapcar (lambda (f) (map-elt f :key)) (agent-workflow--pane-elicitation-fields marked)) '("q"))))))

(ert-deftest agent-workflow-pane/its-agent-s-form-answered-there ()
  "Its agent's question, its form in its session (AskUserQuestion's), in
the pane as Agent UI's own: one with options a choice (its free answer the
note); several, each with options or a yes or no, a choice each, the first
answered kept until the last is, then all sent together; a text among
them, a form; answered there as its Submit does, the run goes on; Go to
it, beside."
  (agent-workflow-test-awp "agent-form"
    (let* ((issue (agent-workflow-test-awr--issue project "Ask a question"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run))
           (agent (agent-workflow-test-awr--agent run "build"))
           (custom agent-shell-elicitation--custom-answer-meta-key)
           (select `((type . "string") (title . "Unicode")
                     (oneOf . [((const . "both") (title . "Both forms") (description . "and their tests"))
                               ((const . "braced") (title . "Only braced"))]))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'waiting))))
      ;; One question with options: a choice, its note the free answer.
      (agent-workflow--job-set run "build" :status 'running :why nil)
      (agent-workflow-test-awp--form agent 41 `((properties . ((question_0 . ,select)
                                                 (question_0_custom . ((type . "string")
                                                                       (_meta . ((,custom . ((questionId . "question_0")))))))))
                                  (required . ["question_0"])))
      (should (equal (plist-get (cdr (agent-workflow-agent-asking run)) :request) 41))
      (should (agent-workflow-test-awr--wait (lambda () (equal (plist-get (agent-workflow-test-awp--ask pane) :type) "choice"))))
      (let ((ask (agent-workflow-test-awp--ask pane)))
        (should (equal (plist-get ask :question) "build asks: Should the escape table cover Unicode escapes?"))
        (should (equal (plist-get ask :title) "Unicode"))
        (should (equal (plist-get ask :options) '((:label "Both forms" :detail "and their tests") (:label "Only braced"))))
        (should (eq (plist-get ask :note) t))
        (should (equal (agent-workflow-test-awp--labels ask) (list agent-workflow--pane-go-to-it))))
      (should (string-match-p "Choose one" (cadr (should-error (agent-workflow-test-awp--answer pane "the answer") :type 'user-error))))
      (agent-ui-update "ask" '(:selected ("Only braced")) :canvas pane :section "run")
      (agent-workflow-test-awp--answer pane "the answer")
      (agent-workflow-test-awp--settle)
      (should (equal (agent-workflow-test-awp--form-answered agent 41) '(answered (("question_0" . "braced")))))
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'running))))
      (should (agent-workflow-test-awr--wait (lambda () (not (agent-workflow-test-awp--ask pane)))))
      ;; Its free answer, the note.
      (agent-workflow-test-awp--form agent 42 `((properties . ((question_0 . ,select)
                                                 (question_0_custom . ((type . "string")
                                                                       (_meta . ((,custom . ((questionId . "question_0")))))))))))
      (should (agent-workflow-test-awr--wait (lambda () (equal (plist-get (agent-workflow-test-awp--ask pane) :type) "choice"))))
      (agent-ui-update "ask" '(:note-text "only \\x, for now") :canvas pane :section "run")
      (agent-workflow-test-awp--answer pane "the answer")
      (agent-workflow-test-awp--settle)
      (should (equal (agent-workflow-test-awp--form-answered agent 42) '(answered (("question_0_custom" . "only \\x, for now")))))
      ;; Two questions, its select and its yes or no: a choice each, in
      ;; order (1 of 2, 2 of 2), Go to it beside the first.
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'running))))
      (agent-workflow-test-awp--form agent 43 `((properties . ((question_0 . ,select)
                                                 (tests . ((type . "boolean") (title . "With tests?")))))
                                  (required . ["question_0" "tests"])))
      (should (agent-workflow-test-awr--wait (lambda () (equal (plist-get (agent-workflow-test-awp--ask pane) :type) "choice"))))
      (let ((first (agent-workflow-test-awp--ask pane))
            (second (agent-ui-get "ask-2" :canvas pane :section "run")))
        (should (equal (plist-get first :caption) "needs you · build · 1 of 2"))
        (should (equal (plist-get second :caption) "2 of 2"))
        (should (equal (plist-get second :options) '((:label "Yes") (:label "No"))))
        (should (equal (agent-workflow-test-awp--labels first) (list agent-workflow--pane-go-to-it)))
        (should-not (plist-get second :actions)))
      ;; The first answered: kept, nothing sent, the second still asked.
      (agent-ui-update "ask" '(:selected ("Both forms")) :canvas pane :section "run")
      (agent-workflow-test-awp--answer pane "the answer")
      (agent-workflow-test-awp--settle)
      (should (equal (car (agent-workflow-test-awp--form-answered agent 43)) 'pending))
      (should (agent-ui-get "ask-2" :canvas pane :section "run"))
      ;; The second: both sent, as its Submit does.
      (agent-ui-update "ask-2" '(:selected ("Yes")) :canvas pane :section "run")
      (agent-workflow-test-awp--answer pane "the answer" nil "ask-2")
      (agent-workflow-test-awp--settle)
      (should (equal (car (agent-workflow-test-awp--form-answered agent 43)) 'answered))
      (should (equal (sort (copy-sequence (cadr (agent-workflow-test-awp--form-answered agent 43)))
                           (lambda (a b) (string< (car a) (car b))))
                     '(("question_0" . "both") ("tests" . t))))
      ;; A text among them: a form, its select and its text.
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'running))))
      (agent-workflow-test-awp--form agent 45 `((properties . ((question_0 . ,select)
                                                 (why . ((type . "string") (title . "Why?")))))
                                  (required . ["question_0"])))
      (should (agent-workflow-test-awr--wait (lambda () (equal (plist-get (agent-workflow-test-awp--ask pane) :type) "form"))))
      (should (equal (mapcar (lambda (field) (list (plist-get field :name) (plist-get field :type)))
                             (plist-get (agent-workflow-test-awp--ask pane) :fields))
                     '(("question_0" "select") ("why" "text"))))
      (agent-ui-update "ask" '(:values (:question_0 "Only braced" :why "simpler")) :canvas pane :section "run")
      (agent-workflow-test-awp--answer pane "the answer")
      (agent-workflow-test-awp--settle)
      (should (equal (car (agent-workflow-test-awp--form-answered agent 45)) 'answered))
      (should (equal (sort (copy-sequence (cadr (agent-workflow-test-awp--form-answered agent 45)))
                           (lambda (a b) (string< (car a) (car b))))
                     '(("question_0" . "braced") ("why" . "simpler"))))
      ;; Go to it, beside it: its session shown, the form still asked.
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'running))))
      (agent-workflow-test-awp--form agent 44 `((properties . ((question_0 . ,select)))))
      (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-awp--ask pane))))
      (agent-workflow-test-awp--answer pane agent-workflow--pane-go-to-it)
      (agent-workflow-test-awp--settle)
      (should (get-buffer-window (agent-workflow-agent-buffer agent)))
      (should (eq (car (agent-workflow-test-awp--form-answered agent 44)) 'pending)))))

;; ====== WHERE ITS WORK IS ======

(ert-deftest agent-workflow-pane/notes ()
  "Its agents' notes, a feed of verdicts: a line each, its job (its round
past 1), its time, its outcome (not done), its verdict (its first line,
else its first sentence, 80 characters at most); whole in its agent's
section, several rounds' each under its own; none yet, none shown."
  (should (equal (agent-workflow--pane-verdict "No commit: none changed in look.\n- all 13 taken")
                 "No commit: none changed in look."))
  (should (equal (agent-workflow--pane-verdict "**Approved**: `a.el` reads well.") "Approved: a.el reads well."))
  (should (equal (agent-workflow--pane-verdict (concat "First sentence, short. " (make-string 90 ?x)))
                 "First sentence, short."))
  (should (= (length (agent-workflow--pane-verdict (make-string 120 ?x))) 80))
  (with-temp-buffer
    (should-not (agent-workflow--pane-notes-element))
    (let ((time (float-time (encode-time '(0 16 14 23 11 2026 nil -1 nil)))))
      (setq-local agent-workflow--pane-notes
                  (list (list :job "capture" :round 1 :outcome "done" :time time
                              :text "No commit: none changed in look.\n- all 13 taken")
                        (list :job "review" :round 1 :outcome "changes" :time (+ time 60) :text "Name it better.")
                        (list :job "review" :round 2 :outcome "approved" :time (+ time 240) :text "Reads well now.")
                        (list :job "review" :round 3 :outcome "approved" :time (+ time 300) :text "Approved: it reads well.")))
      (should (equal (mapcar (lambda (step) (list (plist-get step :name) (plist-get step :detail)))
                             (plist-get (agent-workflow--pane-notes-element) :steps))
                     '(("capture" "14:16 · No commit: none changed in look.")
                       ("review" "14:17 · changes · Name it better.")
                       ("review · round 2" "14:20 · approved · Reads well now.")
                       ("review · round 3" "14:21 · Approved: it reads well."))))
      ;; Each unfolding to its whole; those unfolded given.
      (should (equal (mapcar (lambda (step) (plist-get step :body)) (plist-get (agent-workflow--pane-notes-element) :steps))
                     '("No commit: none changed in look.\n- all 13 taken" "Name it better." "Reads well now."
                       "Approved: it reads well.")))
      (should (equal (plist-get (agent-workflow--pane-notes-element '("capture")) :open) '("capture"))))))

(ert-deftest agent-workflow-pane/notes-of-fixes ()
  "A failed step's agent's notes, from its journal: each fix said (fixing
its step · the try that failed), in its section's headings (its round too
once its job's notes are of several) and in the feed; its agent step's,
its step's name in its section only."
  (with-temp-buffer
    (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
    (let ((time (float-time (encode-time '(0 41 20 23 11 2026 nil -1 nil)))))
      (pcase-dolist (`(,event ,at ,data)
                     `(("job-started" 0 (:job "green" :round 1))
                       ("step-started" 0 (:job "green" :step 2 :kind "run" :try 1 :name "watch"))
                       ("fixing" 10 (:job "green" :step 2 :name "watch"))
                       ("step-ended" 360 (:job "green" :step 2 :outcome "done" :notes "Not fixed: it logs why."))
                       ("step-started" 370 (:job "green" :step 2 :kind "run" :try 2 :name "watch"))
                       ("fixing" 2000 (:job "green" :step 2 :name "watch"))
                       ("step-ended" 2500 (:job "green" :step 2 :outcome "done" :notes "Fixed: the frame."))
                       ("went-back" 2600 (:job "green" :step 2 :name "watch"))
                       ("job-started" 2600 (:job "green" :round 2))
                       ("step-started" 2600 (:job "green" :step 2 :kind "run" :try 1 :name "watch"))
                       ("fixing" 2700 (:job "green" :step 2 :name "watch"))
                       ("step-ended" 2800 (:job "green" :step 2 :outcome "done" :notes "Fixed: again."))
                       ("job-started" 0 (:job "docs" :round 1))
                       ("step-started" 0 (:job "docs" :step 0 :agent "github · docs" :name "write"))
                       ("step-ended" 60 (:job "docs" :step 0 :outcome "done" :notes "Wrote it."))))
        (agent-workflow--pane-time event data (+ time at)))
      (should (equal (mapcar (lambda (note) (plist-get note :what)) agent-workflow--pane-notes)
                     '("fixing watch · try 1" "fixing watch · try 2" "fixing watch · try 1" "write")))
      (should (equal (mapcar (lambda (step) (plist-get step :name)) (plist-get (agent-workflow--pane-notes-element) :steps))
                     '("green · fixing watch · try 1" "green · fixing watch · try 2"
                       "green · round 2 · fixing watch · try 1" "docs")))
      (should (equal (mapcar (lambda (step) (plist-get step :detail)) (plist-get (agent-workflow--pane-notes-element) :steps))
                     '("20:47 · Not fixed: it logs why." "21:22 · Fixed: the frame." "21:27 · Fixed: again."
                       "20:42 · Wrote it."))))))

(ert-deftest agent-workflow-pane/notes-of-agents-gone ()
  "A pane drawn from its run's journal, its agents gone (Emacs started
again, its pane closed and opened again): its agents' notes in Notes, each
unfolding to its whole (no section of its agent's made for them); one
unfolded stays so as it's drawn again."
  (let* ((dir (file-name-as-directory (make-temp-file "awp-notes-" t)))
         (run (agent-workflow-run--make
               :project dir :issue "demo-9" :n 1 :dir dir :info '(:title "Gone") :state 'done
               :workflow '(:name "quick" :jobs (("build" :steps ((:kind agent :agent "build")))
                                                ("review" :needs ("build") :steps ((:kind agent :agent "review")))))
               :jobs '(("build" :status done :round 1) ("review" :status done :round 1 :outcome "approved"))))
         (agent-ui-display-function #'ignore)
         (pane nil))
    (with-temp-file (expand-file-name "journal.jsonl" dir)
      (dolist (event '((:ev "job-started" :job "build" :round 1)
                       (:ev "step-ended" :job "build" :step 0 :outcome "done" :notes "Built it.\n- a.el:3")
                       (:ev "job-done" :job "build" :outcome "done")
                       (:ev "job-started" :job "review" :round 1)
                       (:ev "step-ended" :job "review" :step 0 :outcome "approved" :notes "Fine.")
                       (:ev "job-done" :job "review" :outcome "approved")
                       (:ev "run-done")))
        (insert (json-serialize (append (list :t "2026-11-23T13:00:00+0000") event)) "\n")))
    (unwind-protect
        (progn
          (setq pane (agent-workflow--pane-make run))
          (should (equal (agent-workflow-test-awp--sections pane t) '("run" "notes" "log")))
          (should (equal (mapcar (lambda (step) (plist-get step :name))
                                 (plist-get (agent-ui-get "notes" :canvas pane :section "notes") :steps))
                         '("build" "review")))
          (should (equal (plist-get (car (plist-get (agent-ui-get "notes" :canvas pane :section "notes") :steps)) :body)
                         "Built it.\n- a.el:3"))
          ;; Folded: its line, ▸; unfolded (RET on it), its whole under it,
          ;; kept so as the pane's drawn again.
          (with-current-buffer pane
            (agent-ui--flush)
            (should (string-match-p "▸ [0-9:]+ · Built it\\." (buffer-string)))
            (should-not (string-search "a.el:3" (buffer-string)))
            (goto-char (point-min))
            (search-forward "Built it.")
            (funcall (get-text-property (match-beginning 0) 'agent-ui-action))
            (agent-ui--flush)
            (should (string-match-p "▾ [0-9:]+ · Built it\\." (buffer-string)))
            (should (string-search "a.el:3" (buffer-string))))
          (agent-workflow--pane-draw run)
          (with-current-buffer pane
            (agent-ui--flush)
            (should (string-search "a.el:3" (buffer-string)))))
      (when (buffer-live-p pane) (kill-buffer pane))
      (delete-directory dir t))))

(defun agent-workflow-test-awp--clock (time)
  "TIME (seconds) as a job's rounds say it: its clock's, to the second."
  (format-time-string "%H:%M:%S" time))

(ert-deftest agent-workflow-pane/rounds ()
  "A job unfolds to its rounds (no timeline): one, its line alone; several,
a list, each named.  Each: when it started and ended, how long, how it
ended other than done (changes, replaced, failed), a running one so; a job
not started, nothing."
  (with-temp-buffer
    (setq-local agent-workflow--pane-rounds
                (list (list :job "build" :round 1 :start 100.0 :end 160.0 :outcome "done")
                      (list :job "review" :round 1 :start 160.0 :end 200.0 :outcome "changes")
                      (list :job "docs" :round 1 :start 160.0 :end 170.0 :outcome "replaced")
                      (list :job "build" :round 2 :start 200.0 :end 230.0 :outcome "done")
                      (list :job "review" :round 2 :start 230.0 :end 260.0 :outcome "approved")
                      (list :job "merge" :round 1 :start 260.0 :end nil)))
    (cl-flet ((clock (time) (agent-workflow-test-awp--clock time)))
      (should (equal (agent-workflow--pane-job-rounds "build")
                     (format "- Round 1: %s – %s · 1m 00s\n- Round 2: %s – %s · 30s"
                             (clock 100.0) (clock 160.0) (clock 200.0) (clock 230.0))))
      (should (equal (agent-workflow--pane-job-rounds "review")
                     (format "- Round 1: %s – %s · 40s · changes\n- Round 2: %s – %s · 30s · approved"
                             (clock 160.0) (clock 200.0) (clock 230.0) (clock 260.0))))
      (should (equal (agent-workflow--pane-job-rounds "docs")
                     (format "%s – %s · 10s · replaced" (clock 160.0) (clock 170.0))))
      (should (equal (agent-workflow--pane-job-rounds "merge") (format "%s – … · running" (clock 260.0))))
      (should-not (agent-workflow--pane-job-rounds "publish"))))
  ;; The run failed: its round failed, said.
  (with-temp-buffer
    (setq-local agent-workflow--pane-rounds
                (list (list :job "green" :round 1 :start 100.0 :end 110.0 :outcome "failed")))
    (should (string-suffix-p " · 10s · failed" (agent-workflow--pane-job-rounds "green")))))

(ert-deftest agent-workflow-pane/rounds-to-the-millisecond ()
  "A job's rounds timed to the millisecond, as the job list times them: a
check of 690 ms took 690 ms, not 1 s (its start and end cut to the
second)."
  (with-temp-buffer
    (setq-local agent-workflow--pane-rounds
                (list (list :job "check" :round 1 :start 1795641469.46142 :end 1795641470.151197 :outcome "done")))
    (should (string-match-p " · 690ms\\'" (agent-workflow--pane-job-rounds "check")))))

(ert-deftest agent-workflow-pane/rounds-unfolded-kept ()
  "A job unfolded (RET on it: the checklist's :open) stays so as the pane is
drawn again."
  (let* ((run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running
                                        :workflow '(:name "github" :jobs (("build" :name "build" :steps ((:kind run :run "true")))
                                                                          ("review" :name "review" :steps ((:kind run :run "true")))))
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "build" (list :status 'done))
                                                    (cons "review" (list :status 'running :step 0)))))
         (agent-ui-display-function #'ignore)
         (agent-workflow--pane-boxes-timer nil)
         (pane (agent-ui-canvas (make-temp-name "rounds-open-"))))
    (unwind-protect
        (with-current-buffer pane
          (setq-local agent-workflow--pane-run run
                      agent-workflow--pane-times (make-hash-table :test #'equal)
                      agent-workflow--pane-rounds
                      (list (list :job "build" :round 1 :start 100.0 :end 160.0 :outcome "done")
                            (list :job "review" :round 1 :start 160.0 :end nil)))
          (agent-ui-section pane "run" :title "Run" :divider nil)
          (agent-workflow--pane-show-jobs-box run pane nil)
          (should (plist-get (car (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :steps)) :body))
          (should-not (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :open))
          (agent-ui-update "jobs" (list :open '("build")) :canvas pane :section "run")
          (agent-workflow--pane-show-jobs-box run pane nil)
          (should (equal (plist-get (agent-ui-get "jobs" :canvas pane :section "run") :open) '("build"))))
      (when (timerp agent-workflow--pane-boxes-timer) (cancel-timer agent-workflow--pane-boxes-timer))
      (kill-buffer pane))))

(ert-deftest agent-workflow-pane/imported-workflows-grouped ()
  "Each workflow a run imports a group of its graph and a line of its
checklist, an arrow between them; one folded, and a job unfolded, stay so as
the pane is drawn again, its mark following its jobs. The run's names whole."
  (let* ((step '((:kind run :run "true")))
         (run (agent-workflow-run--make
               :project "/p/" :issue "publish" :n 1 :state 'running :spent '(:cost 0 :tokens 0)
               :workflow `(:name "publish"
                           :scopes (("leaks" :workflow "leaks") ("github" :workflow "github" :needs ("leaks")))
                           :jobs (("leaks.audit" :name "leaks.audit" :arrows nil :steps ,step)
                                  ("leaks.fix" :name "leaks.fix" :needs ("leaks.audit") :arrows ("leaks.audit")
                                   :steps ,step)
                                  ("github.check" :name "github.check" :needs ("leaks.fix") :arrows nil :steps ,step)))
               :jobs (list (list "leaks.audit" :status 'done) (list "leaks.fix" :status 'running :step 0)
                           (list "github.check" :status 'pending))))
         (agent-ui-display-function #'ignore)
         (agent-workflow--pane-boxes-timer nil)
         (pane (agent-ui-canvas (make-temp-name "imported-"))))
    (cl-flet ((shown (id) (agent-ui-get id :canvas pane :section "run"))
              (has (text) (string-search text (buffer-string))))
      (unwind-protect
          (with-current-buffer pane
            (setq-local agent-workflow--pane-run run
                        agent-workflow--pane-times (make-hash-table :test #'equal)
                        agent-workflow--pane-rounds
                        (list (list :job "leaks.audit" :round 1 :start 100.0 :end 160.0 :outcome "done")))
            (agent-ui-section pane "run" :title "Run" :divider nil)
            (agent-workflow--pane-show-jobs-box run pane nil)
            (should (equal (plist-get (shown "graph") :edges) '(("leaks.audit" "leaks.fix") ("leaks" "github"))))
            (should (equal (mapcar (lambda (group) (plist-get group :label)) (plist-get (shown "graph") :groups))
                           '("leaks ●" "github ○")))
            (should (equal (mapcar (lambda (line) (list (plist-get line :name) (plist-get line :detail)
                                                        (mapcar (lambda (job) (plist-get job :name)) (plist-get line :steps))))
                                   (plist-get (shown "jobs") :steps))
                           '(("leaks" "1 of 2 done" ("audit" "fix")) ("github" "0 of 1 done" ("check")))))
            (should-not (plist-get (shown "graph") :folded))
            (agent-ui-update "graph" (list :folded '("leaks")) :canvas pane :section "run")
            (agent-ui-update "jobs" (list :open '("audit")) :canvas pane :section "run")
            (setf (plist-get (cdr (assoc "leaks.fix" (agent-workflow-run-jobs run))) :status) 'waiting)
            (agent-workflow--pane-show-jobs-box run pane nil)
            (should (equal (plist-get (shown "graph") :folded) '("leaks")))
            (should (equal (plist-get (shown "jobs") :open) '("audit")))
            (agent-ui-canvas-redraw pane)
            (should (has "▸ leaks ◆  2"))
            ;; Its title, as every command: the whole name.
            (should (equal (agent-workflow--pane-jobs-title run "leaks.fix") "Jobs · 1 of 3 done · ◆ leaks.fix needs you")))
        (when (timerp agent-workflow--pane-boxes-timer) (cancel-timer agent-workflow--pane-boxes-timer))
        (kill-buffer pane)))))

(ert-deftest agent-workflow-pane/journal-to-the-millisecond ()
  "The journal's times to the millisecond, read back so: a pane opened later
times its steps as one open all along (690 ms, not 1 s or 0 s). A journal
written before: whole seconds; a time that doesn't read: now."
  (should (string-match-p "\\`[0-9-]+T[0-9:]+\\.[0-9]\\{3\\}\\+0000\\'" (agent-workflow--now)))
  (let ((now (agent-workflow--journal-time (list :t (agent-workflow--now)))))
    (should (< (abs (- now (float-time))) 1)))
  (should (< (abs (- (- (agent-workflow--journal-time '(:t "2026-11-25T21:17:50.151+0000"))
                        (agent-workflow--journal-time '(:t "2026-11-25T21:17:49.461+0000")))
                     0.69))
             0.001))
  (should (= (agent-workflow--journal-time '(:t "2026-11-23T09:42:07+0000"))
             (float-time (date-to-time "2026-11-23T09:42:07+0000"))))
  (should (< (abs (- (agent-workflow--journal-time '(:t "not a time")) (float-time))) 1))
  (should (< (abs (- (agent-workflow--journal-time '(:ev "no time")) (float-time))) 1)))

(ert-deftest agent-workflow-pane/rounds-sent-back ()
  "A job sending the work back (review: changes, rerun build): its round
closed as it does, with its outcome (review → changes), not running through
build's round 2 then replaced; the others it replaced, replaced; their
times not counting on."
  (with-temp-buffer
    (setq-local agent-workflow--pane-rounds nil)
    (setq-local agent-workflow--pane-notes nil)
    (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
    (pcase-dolist (`(,event ,time ,data)
                   '(("job-started" 100.0 (:job "build" :round 1))
                     ("job-done" 160.0 (:job "build"))
                     ("job-started" 160.0 (:job "review" :round 1))
                     ("job-started" 160.0 (:job "docs" :round 1))
                     ("step-ended" 200.0 (:job "review" :step 0 :outcome "changes"))
                     ("went-back" 201.0 (:job "build" :step 0 :by "review" :replaced ["build" "docs" "review"]))
                     ("job-started" 202.0 (:job "build" :round 2))))
      (agent-workflow--pane-time event data time))
    (should (equal (mapcar (lambda (round) (list (plist-get round :job) (plist-get round :round)
                                                 (plist-get round :outcome)))
                           agent-workflow--pane-rounds)
                   '(("build" 1 "done") ("review" 1 "changes") ("docs" 1 "replaced") ("build" 2 nil))))
    (should (string-suffix-p " · changes" (agent-workflow--pane-job-rounds "review")))
    (should (string-suffix-p " · replaced" (agent-workflow--pane-job-rounds "docs")))
    (should (string-suffix-p "– … · running" (agent-workflow--pane-job-rounds "build")))
    (should-not (gethash "review" agent-workflow--pane-times))
    (should-not (gethash "docs" agent-workflow--pane-times))
    (should (gethash "build" agent-workflow--pane-times))))

(ert-deftest agent-workflow-pane/waiting-for-an-agent ()
  "A running job whose next agent step waits for a free agent (the pool
full): not drawn running (no spinner, no time), saying why; its run's State
tile its state alone."
  (let* ((workflow '(:name "w" :jobs (("a" :name "a" :steps ((:kind agent :agent "build")
                                                             (:kind run :run "make")
                                                             (:kind agent :agent "review"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "demo-1" :state 'running :workflow workflow
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "a" (list :status 'running :step 2 :pool 2
                                                                    :why "a: waiting for an agent: 3 of 3 work"))))))
    (let ((item (with-temp-buffer
                  (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
                  (puthash "a" (list :started 100.0 :steps '((2 :started 150.0))) agent-workflow--pane-times)
                  (agent-workflow-test-awp--item run "a" (cdr (assoc "a" (agent-workflow-run-jobs run)))))))
      (should (equal (plist-get item :status) "pending"))
      (should-not (plist-get item :started))
      (should (string-match-p "waits: a: waiting for an agent: 3 of 3 work" (plist-get item :detail)))
      (should (equal (mapcar (lambda (step) (plist-get step :status)) (plist-get item :steps)) '("done" "done" "pending")))
      (should-not (plist-get (nth 2 (plist-get item :steps)) :started)))
    (should (equal (agent-workflow--pane-state run) '("● running" "accent")))))

(ert-deftest agent-workflow-pane/a-step-s-try ()
  "A running job's line: its step's first try says no try; its second, try
2 (its tries count the one running)."
  (let* ((workflow '(:name "github" :jobs (("green" :name "green" :steps ((:kind run :run "watch.sh" :name "watch"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running :workflow workflow
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "green" (list :status 'running :step 0 :tries '((0 . 1))))))))
    (cl-flet ((detail () (with-temp-buffer
                           (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
                           (plist-get (agent-workflow-test-awp--item run "green" (cdr (assoc "green" (agent-workflow-run-jobs run))))
                                      :detail))))
      (should-not (detail))
      (setf (cdr (assoc "green" (agent-workflow-run-jobs run))) (list :status 'running :step 0 :tries '((0 . 2))))
      (should (equal (detail) "try 2")))))

(ert-deftest agent-workflow-pane/a-step-being-fixed ()
  "A step that failed, its agent fixing it (its job's :retry): failed, its
detail who fixes it (the agent's agent, else its on-fail) and the try that
failed, of all it may have; its job's line says fixing. A job of one step:
all on its line. A merge's conflicts: resolving them."
  (let* ((workflow '(:name "github"
                     :jobs (("green" :name "green"
                             :steps ((:kind run :run "push.sh" :name "push")
                                     (:kind run :run "watch.sh" :name "watch" :retries 5 :on-fail "ci")))
                            ("lint" :name "lint" :steps ((:kind run :run "lint.sh" :retries 2 :on-fail "build"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running :workflow workflow
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "green" (list :status 'running :step 1 :retry 1
                                                                        :tries '((0 . 1) (1 . 1))))
                                                    (cons "lint" (list :status 'running :step 0 :retry 0
                                                                       :tries '((0 . 2))))))))
    (with-temp-buffer
      (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
      (cl-flet ((item (job) (agent-workflow-test-awp--item run job (cdr (assoc job (agent-workflow-run-jobs run))))))
        (let* ((green (item "green"))
               (watch (nth 1 (plist-get green :steps))))
          (should (equal (plist-get green :status) "running"))
          (should (equal (plist-get green :detail) "fixing"))
          (should (equal (plist-get (car (plist-get green :steps)) :status) "done"))
          (should (equal (plist-get watch :status) "failed"))
          (should (equal (plist-get watch :detail) "run: watch.sh · ci fixing it · try 1 of 6")))
        ;; The agent fixing it known: its agent.
        (setf (plist-get (cdr (assoc "green" (agent-workflow-run-jobs run))) :agent)
              (agent-workflow-agent--make :issue "github" :job "green" :definition "fixer")
              (plist-get (cdr (assoc "green" (agent-workflow-run-jobs run))) :tries) '((0 . 1) (1 . 3)))
        (should (equal (plist-get (nth 1 (plist-get (item "green") :steps)) :detail)
                       "run: watch.sh · fixer fixing it · try 3 of 6"))
        ;; One step: all on its job's line, no try said twice.
        (should (equal (plist-get (item "lint") :detail) "build fixing it · try 2 of 3"))
        ;; A merge's conflicts.
        (setf (plist-get (cdr (assoc "lint" (agent-workflow-run-jobs run))) :resolving) t)
        (should (equal (plist-get (item "lint") :detail) "build resolving its conflicts"))
        ;; Fixed, the step running again: running, no fixing.
        (setf (cdr (assoc "green" (agent-workflow-run-jobs run))) (list :status 'running :step 1 :tries '((1 . 4))))
        (let ((green (item "green")))
          (should (equal (plist-get green :detail) "try 4"))
          (should (equal (plist-get (nth 1 (plist-get green :steps)) :status) "running"))
          (should (equal (plist-get (nth 1 (plist-get green :steps)) :detail) "run: watch.sh")))))))

(ert-deftest agent-workflow-pane/live-boxes ()
  "A job running, its live box (Agent UI's activity, its job its owner): its
agent at work (fixing a failed step, its agent step), what on and its
turn's time in its header, its actions as they come (the latest last and
bright, the box's lines at most, a tool call's line where it came, its text
as it's known better, each marked by its kind), counted; Show session (Go
to it while it asks, ◆, its question its last line); else its script
running, named, its step of all, its try and its time in its header, its
command first, its output's last lines (colour codes gone, a line redrawn
in place its last state), its lines counted; Show output; neither (its
agent kept, stopped; nothing running), none. Show session and Show output
pressed: shown."
  (let* ((workflow '(:name "github"
                     :jobs (("green" :name "green"
                             :steps ((:kind run :run "push.sh" :name "push")
                                     (:kind run :run "watch.sh" :name "watch" :retries 5 :on-fail "ci"
                                      :on-fail-run "rerun.sh")))
                            ("docs" :name "docs" :steps ((:kind agent :agent "docs" :name "write"))))))
         (session (generate-new-buffer " *test agent session*"))
         (agent (agent-workflow-agent--make :issue "github" :job "green" :definition "ci" :buffer session))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running :workflow workflow
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "green" (list :status 'running :step 1 :retry 1 :agent agent
                                                                        :tries '((0 . 1) (1 . 1))))
                                                    (cons "docs" (list :status 'pending)))))
         (agent-workflow--pane-activity (make-hash-table :test #'eq :weakness 'key))
         (agent-workflow-pane-box-lines 3)
         (state (lambda (job) (cdr (assoc job (agent-workflow-run-jobs run)))))
         (box (lambda (job) (agent-workflow--pane-box job (funcall state job))))
         (event (lambda (name &optional id kind title)
                  (agent-workflow--pane-agent-event
                   agent (list (cons :event name)
                               (cons :data (and id (list (cons :tool-call-id id)
                                                         (cons :tool-call (list (cons :kind kind) (cons :title title)))))))))))
    (unwind-protect
        (with-temp-buffer
          (setq-local agent-workflow--pane-run run
                      agent-workflow--pane-times (make-hash-table :test #'equal))
          (let ((element (funcall box "green")))
            (should (equal (plist-get element :id) "now-green"))
            (should (equal (plist-get element :type) "activity"))
            (should (equal (plist-get element :owner) "green"))
            (should (equal (plist-get element :sources) '("green" "docs")))
            (should (equal (plist-get element :label) "agent ci"))
            (should (equal (plist-get element :detail) "fixing step 2 (watch) · try 1 of 6"))
            (should (equal (plist-get element :mark) "●"))
            ;; Nothing yet: said.
            (should-not (plist-get element :lines))
            (should-not (plist-get element :footer))
            (should (equal (plist-get element :empty) "Nothing done yet in this turn."))
            (should (agent-ui-check 'activity element)))
          (funcall event 'tool-call-update "t0" "read" "Read a.el")
          (let ((element (funcall box "green")))
            (should (equal (agent-workflow-test-awp--box-lines element) '("≡ Read a.el")))
            (should (equal (plist-get element :footer) "1 action in this turn"))
            (should (equal (agent-workflow-test-awp--labels element) '("Show session"))))
          ;; Its turn, its actions as they come.
          (funcall event 'input-submitted)
          (funcall event 'tool-call-update "t1" "execute" "gh run view 1")
          (funcall event 'tool-call-update "t2" "read" "Read `config/stripe/gui.el`")
          (funcall event 'tool-call-update "t1" "execute" "gh run view 1 --log-failed")
          (let ((element (funcall box "green")))
            (should (string-match-p "\\`its turn [0-9]+s\\'" (plist-get element :right)))
            (should (equal (agent-workflow-test-awp--box-lines element) '("❯ gh run view 1 --log-failed" "≡ Read config/stripe/gui.el"))))
          (funcall event 'tool-call-update "t3" "edit" "Edit tests.yml")
          (funcall event 'tool-call-update "t4" "other" "Thinking")
          (let ((element (funcall box "green")))
            (should (equal (agent-workflow-test-awp--box-lines element)
                           '("≡ Read config/stripe/gui.el" "± Edit tests.yml" "• Thinking")))
            ;; Counted: all its turn's, more than shown.
            (should (equal (plist-get element :footer) "4 actions in this turn"))
            ;; The latest bright, those before muted; their words no level
            ;; (no error found in them).
            (should (equal (mapcar (lambda (line) (list (plist-get line :mark-face) (plist-get line :level)))
                                   (plist-get element :lines))
                           '(("muted" "debug") ("muted" "debug") ("accent" nil)))))
          ;; It asks you: said, its button at the question.
          (setf (alist-get "green" (agent-workflow-run-jobs run) nil nil #'equal)
                (append (list :status 'waiting :agent-asks '(:kind permission :what "Bash")) (funcall state "green")))
          (let ((element (funcall box "green")))
            (should (equal (list (plist-get element :mark) (plist-get element :mark-face)) '("◆" "warning")))
            (should (equal (list (plist-get element :right) (plist-get element :right-face)) '("asks you" "warning")))
            (should (equal (car (last (agent-workflow-test-awp--box-lines element))) "? may it: Bash"))
            (should (equal (plist-get element :footer) "4 actions in this turn · waiting for your answer"))
            (should (equal (agent-workflow-test-awp--labels element) '("Go to it"))))
          ;; Fixed, its script running again, its agent kept: its script's box.
          (let* ((output (generate-new-buffer " *test script*"))
                 (process (make-process :name "test-script" :buffer output :command '("sleep" "30") :noquery t)))
            (unwind-protect
                (progn
                  (puthash "green" (list :steps (list (cons 1 (list :started (- (float-time) 75))))) agent-workflow--pane-times)
                  (setf (alist-get "green" (agent-workflow-run-jobs run) nil nil #'equal)
                        (list :status 'running :step 1 :agent agent :process process :tries '((1 . 2))))
                  ;; No output yet: its command alone.
                  (let ((element (funcall box "green")))
                    (should (equal (agent-workflow-test-awp--box-lines element) '("❯ watch.sh")))
                    (should-not (plist-get element :footer)))
                  (with-current-buffer output
                    (insert "\e[32mstep one\e[0m\n\nprogress 10%\rprogress 90%\nstep two\nstep three\n"))
                  (puthash "green" (list :steps (list (cons 1 (list :started (- (float-time) 75))))) agent-workflow--pane-times)
                  (setf (alist-get "green" (agent-workflow-run-jobs run) nil nil #'equal)
                        (list :status 'running :step 1 :agent agent :process process :tries '((1 . 2))))
                  (let ((element (funcall box "green")))
                    (should (equal (mapcar (lambda (key) (plist-get element key)) '(:owner :label :detail :right))
                                   '("green" "watch" "step 2 of 2 · try 2" "1m 15s")))
                    (should (equal (agent-workflow-test-awp--box-lines element) '("❯ watch.sh" "progress 90%" "step two" "step three")))
                    ;; Its lines counted, all (not blank), more than shown.
                    (should (equal (plist-get element :footer) '("the last 3 of 4 lines")))
                    (should (equal (agent-workflow-test-awp--labels element) '("Show output")))
                    (should (agent-ui-check 'activity element)))
                  ;; More, an error: counted, those read before not again.
                  (with-current-buffer output (insert "error: refused\nhalf a li"))
                  (should (equal (plist-get (funcall box "green") :footer)
                                 '("the last 3 of 5 lines" " · " (:text "1 error" :face "error"))))
                  (let (shown)
                    (cl-letf (((symbol-function 'pop-to-buffer) (lambda (buffer &rest _) (setq shown buffer))))
                      (agent-workflow--pane-answer "output green" nil "run/now-green"))
                    (should (eq shown output)))
                  ;; Its on-fail script fixing it (its agent kept): the script's
                  ;; box, said so, its time from the script's start.
                  (puthash "green" (list :fix-started (- (float-time) 20)
                                         :steps (list (cons 1 (list :started (- (float-time) 75)))))
                           agent-workflow--pane-times)
                  (setf (alist-get "green" (agent-workflow-run-jobs run) nil nil #'equal)
                        (list :status 'running :step 1 :retry 1 :fix-script t :agent agent :process process
                              :tries '((1 . 2))))
                  (let ((element (funcall box "green")))
                    (should (equal (mapcar (lambda (key) (plist-get element key)) '(:label :detail :right))
                                   '("on-fail script" "fixing watch · try 2 of 6" "20s")))
                    (should (equal (car (agent-workflow-test-awp--box-lines element)) "❯ rerun.sh"))))
              (delete-process process)
              (kill-buffer output)))
          ;; Nothing running: none.
          (setf (alist-get "green" (agent-workflow-run-jobs run) nil nil #'equal)
                (list :status 'running :step 1 :agent agent :tries '((1 . 2))))
          (should-not (funcall box "green"))
          ;; An agent step: its name; Show session pressed, its session.
          (setf (alist-get "docs" (agent-workflow-run-jobs run) nil nil #'equal)
                (list :status 'running :step 0 :agent agent))
          (should (equal (mapcar (lambda (key) (plist-get (funcall box "docs") key)) '(:owner :label :detail))
                         '("docs" "agent ci" "step 1 (write)")))
          (let (opened)
            (cl-letf (((symbol-function 'agent-workflow--pane-open-session) (lambda (_run job) (setq opened job))))
              (agent-workflow--pane-answer "session docs" nil "run/now-docs"))
            (should (equal opened "docs")))
          ;; Stopped, its session gone: none.
          (setf (agent-workflow-agent-stopping agent) t)
          (should-not (funcall box "docs"))
          (setf (agent-workflow-agent-stopping agent) nil)
          (kill-buffer session)
          (should-not (funcall box "docs")))
      (when (buffer-live-p session) (kill-buffer session)))))

(ert-deftest agent-workflow-pane/an-agent-s-model-and-effort ()
  "An agent's box says what its session runs, after its agent: its model
(its default by what it is) and its effort, as its session says them; until
it does, what it was asked for; neither known, nothing."
  (let* ((session (generate-new-buffer " *test agent session*"))
         (agent (agent-workflow-agent--make :issue "github" :job "docs" :definition "docs" :buffer session))
         (options (lambda (model effort)
                    ;; Its config options, as agent-shell keeps claude-agent-acp's.
                    (delq nil
                          (list (list (cons :id "model") (cons :category "model") (cons :current-value model)
                                      (cons :options (list (list (cons :value "default") (cons :name "Default (recommended)")
                                                                 (cons :description "Opus 5.5"))
                                                           (list (cons :value "sonnet") (cons :name "Sonnet 5.5")
                                                                 (cons :description "Most efficient")))))
                                (and effort
                                     (list (cons :id "effort") (cons :category "thought_level")
                                           (cons :current-value effort)
                                           (cons :options (mapcar (lambda (level) (list (cons :value level)))
                                                                  '("default" "low" "high")))))))))
         (state (lambda (state) (with-current-buffer session (setq-local agent-shell--state state))))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running
                                        :workflow '(:name "github" :jobs (("docs" :name "docs" :steps ((:kind agent :agent "docs" :name "write")))))
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "docs" (list :status 'running :step 0 :agent agent)))))
         (agent-workflow--pane-activity (make-hash-table :test #'eq :weakness 'key)))
    (unwind-protect
        (progn
          ;; Nothing known: nothing said.
          (should-not (agent-workflow--pane-agent-model agent))
          ;; Asked (its step's), its session not saying yet.
          (setf (agent-workflow-agent-model agent) "sonnet"
                (agent-workflow-agent-effort agent) "low")
          (should (equal (agent-workflow--pane-agent-model agent) "sonnet · low effort"))
          ;; Its session's: its default by what it is, its effort.
          (funcall state (list (cons :config-options (funcall options "default" "high"))))
          (should (equal (agent-workflow--pane-agent-model agent) "Opus 5.5 · high effort"))
          (funcall state (list (cons :config-options (funcall options "sonnet" "default"))))
          (should (equal (agent-workflow--pane-agent-model agent) "Sonnet 5.5 · default effort"))
          ;; Its model offering no effort: none said (what was asked, skipped).
          (funcall state (list (cons :config-options (funcall options "sonnet" nil))))
          (should (equal (agent-workflow--pane-agent-model agent) "Sonnet 5.5"))
          ;; No config options: its session's model, the effort asked.
          (funcall state (list (cons :session (list (cons :model-id "haiku")
                                                    (cons :models (list (list (cons :model-id "haiku") (cons :name "Haiku 5.5"))))))))
          (should (equal (agent-workflow--pane-agent-model agent) "Haiku 5.5 · low effort"))
          ;; In its box's header, after its agent, before what it's on.
          (funcall state (list (cons :config-options (funcall options "default" "high"))))
          (with-temp-buffer
            (setq-local agent-workflow--pane-run run
                        agent-workflow--pane-times (make-hash-table :test #'equal))
            (let ((element (agent-workflow--pane-box "docs" (cdr (assoc "docs" (agent-workflow-run-jobs run))))))
              (should (equal (mapcar (lambda (key) (plist-get element key)) '(:label :detail))
                             '("agent docs" "Opus 5.5 · high effort · step 1 (write)")))
              (should (agent-ui-check 'activity element)))))
      (kill-buffer session))))

(ert-deftest agent-workflow-pane/a-job-s-agent-and-its-model ()
  "A job's line in the checklist: its agent and the model it runs on, as its
session says it while it's there; its session gone, as its journal last
said it (its step started or ended); neither known, its agent alone."
  (let* ((session (generate-new-buffer " *test agent session*"))
         (agent (agent-workflow-agent--make :issue "github" :job "docs" :definition "docs" :buffer session))
         (state (list :status 'running :step 0 :agent agent))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running
                                        :workflow '(:name "github" :jobs (("docs" :name "docs" :steps ((:kind agent :agent "docs")))))
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "docs" state)))))
    (unwind-protect
        (with-temp-buffer
          (setq-local agent-workflow--pane-run run
                      agent-workflow--pane-times (make-hash-table :test #'equal)
                      agent-workflow--pane-models nil)
          (cl-flet ((detail () (plist-get (agent-workflow-test-awp--item run "docs" state) :detail)))
            ;; Nothing known: its agent alone.
            (should (equal (detail) "agent docs"))
            ;; Its session says it.
            (with-current-buffer session
              (setq-local agent-shell--state
                          (list (cons :session (list (cons :model-id "opus")
                                                     (cons :models (list (list (cons :model-id "opus")
                                                                               (cons :name "Opus 5.5")))))))))
            (should (equal (detail) "agent docs (Opus 5.5)"))
            ;; Its journal: its step started and ended, saying it.
            (agent-workflow--pane-time "step-started" '(:job "docs" :step 0 :agent "docs-1" :model "Opus 5.5") 100.0)
            (agent-workflow--pane-time "step-ended" '(:job "docs" :step 0 :outcome "done" :model "Sonnet 5.5") 160.0)
            (should (equal (alist-get "docs" agent-workflow--pane-models nil nil #'equal) "Sonnet 5.5"))
            ;; Its session gone (its job done): as its journal said.
            (kill-buffer session)
            (plist-put state :status 'done)
            (should (string-prefix-p "agent docs (Sonnet 5.5)" (detail)))))
      (when (buffer-live-p session) (kill-buffer session)))))

(ert-deftest agent-workflow-pane/an-agent-s-model-journaled ()
  "An agent step's start and end journal the model it runs on, as its
session says it, else as it was asked: (:model MODEL); neither, nothing."
  (let ((agent (agent-workflow-agent--make :issue "github" :job "docs" :definition "docs")))
    (should-not (agent-workflow--model-said agent))
    (setf (agent-workflow-agent-model agent) "opus")
    (should (equal (agent-workflow--model-said agent) '(:model "opus")))))

(ert-deftest agent-workflow-pane/its-inputs-a-list ()
  "A workflow's own run given inputs: a list over its tiles, an input a
line, each value whole (one too long for a line not cut: wrapped in its
column), empty (empty); none, no list; its header no title of them."
  (let* ((url "https://git.example.com/group/project/-/merge_requests/351/diffs?commit_id=0123456789abcdef0123456789abcdef")
         (run (agent-workflow-run--make :project "/p/" :issue "review" :n 3 :state 'done
                                        :workflow '(:name "review" :jobs nil) :jobs nil
                                        :spent '(:cost 0 :tokens 0)
                                        :inputs (list (cons "mr" url) (cons "focus" "")))))
    (should (equal (agent-workflow--pane-inputs run)
                   (list :id "inputs" :type "table" :caption "inputs" :columns '("" "")
                         :rows (list (list "mr" url) (list "focus" "(empty)")))))
    (should (agent-ui-check 'table (agent-workflow--pane-inputs run)))
    (should-not (plist-get (agent-workflow--pane-header run) :title))
    ;; Drawn 60 columns wide: its value whole, wrapped in its column (its
    ;; lines read back, its name's beside the first).
    (let* ((text (substring-no-properties
                  (agent-ui-render (agent-workflow--pane-inputs run) (list :width 60))))
           (lines (seq-filter (lambda (line) (string-search "│" line)) (split-string text "\n")))
           (value (lambda (line) (string-trim (cadr (split-string line "│"))))))
      (should (> (length lines) 2))
      (should (string-prefix-p " mr " (car lines)))
      (should (equal (mapconcat value (butlast lines) "") url))
      (should (equal (funcall value (car (last lines))) "(empty)"))
      (should-not (string-search "…" text)))
    (setf (agent-workflow-run-inputs run) nil)
    (should-not (agent-workflow--pane-inputs run))))

(ert-deftest agent-workflow-pane/an-agent-s-cost-not-known ()
  "A run with an agent whose cost isn't known (another agent reporting
none): its Cost tile says so (+), its budget's words too."
  (let ((run (agent-workflow-run--make :project "/p/" :issue "demo-1" :n 1 :state 'running
                                       :workflow '(:name "feature" :jobs nil) :jobs nil
                                       :spent '(:cost 1.5 :tokens 10 :cost-unknown t))))
    (cl-letf (((symbol-function 'agent-workflow-run-budget) (lambda (_) '(:cost 10))))
      (should (equal (plist-get (seq-find (lambda (tile) (equal (plist-get tile :label) "Cost"))
                                          (agent-workflow--pane-figures run))
                                :value)
                     "$1.50+"))
      (should (string-prefix-p "$1.50 (an agent's not known) of $10"
                               (agent-workflow--budget-words (agent-workflow-run-spent-now run) '(:cost 10)))))))

(ert-deftest agent-workflow-pane/live-boxes-in-the-jobs-box ()
  "The live boxes at the jobs' box's end: one changed, drawn again in its
place (the box as it was); one more at work, the box drawn again with it;
a pane drawn before (a box on its own): gone, in the box."
  (let* ((session (generate-new-buffer " *test agent session*"))
         (agent (agent-workflow-agent--make :issue "github" :job "docs" :definition "docs" :buffer session))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running
                                        :workflow '(:name "github" :jobs (("docs" :name "docs" :steps ((:kind agent :agent "docs")))))
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "docs" (list :status 'running :step 0 :agent agent)))))
         (agent-ui-display-function #'ignore)
         (agent-workflow--pane-activity (make-hash-table :test #'eq :weakness 'key))
         (agent-workflow--pane-boxes-timer nil)
         (pane (agent-ui-canvas (make-temp-name "boxes-"))))
    (unwind-protect
        (with-current-buffer pane
          (setq-local agent-workflow--pane-run run
                      agent-workflow--pane-times (make-hash-table :test #'equal))
          (agent-ui-section pane "run" :title "Run" :divider nil)
          ;; Drawn before: its box on its own.
          (agent-ui-show '(:id "now-docs" :type "text" :text "old") :canvas pane :section "run")
          (agent-workflow--pane-show-boxes run pane)
          (should (equal (agent-workflow--pane-ids pane "run") '("jobs-box")))
          (let ((box (agent-ui-get "jobs-box" :canvas pane :section "run")))
            (should (equal (mapcar (lambda (c) (plist-get c :id)) (plist-get box :children)) '("jobs-row" "now-docs"))))
          ;; Changed: drawn again in its place, the box's children as they were.
          (puthash agent (list :turn (float-time) :count 1 :actions (list '("t1" "read" "Read docs/strings.md")))
                   agent-workflow--pane-activity)
          (agent-workflow--pane-show-boxes run pane)
          (should (member "Read docs/strings.md"
                          (mapcar (lambda (line) (if (stringp line) line (plist-get line :text)))
                                  (plist-get (agent-ui-get "now-docs" :canvas pane :section "run") :lines))))
          ;; One more at work: the box drawn again, both at its end.
          (setf (agent-workflow-run-jobs run)
                (append (agent-workflow-run-jobs run)
                        (list (cons "review" (list :status 'running :step 0 :agent agent)))))
          (setf (agent-workflow-run-workflow run)
                '(:name "github" :jobs (("docs" :name "docs" :steps ((:kind agent :agent "docs")))
                                        ("review" :name "review" :steps ((:kind agent :agent "review"))))))
          (agent-workflow--pane-show-boxes run pane)
          (let ((box (agent-ui-get "jobs-box" :canvas pane :section "run")))
            (should (equal (mapcar (lambda (c) (plist-get c :id)) (plist-get box :children))
                           '("jobs-row" "now-docs" "now-review")))))
      (when (timerp agent-workflow--pane-boxes-timer) (cancel-timer agent-workflow--pane-boxes-timer))
      (kill-buffer pane)
      (kill-buffer session))))

(ert-deftest agent-workflow-pane/live-boxes-drawn-while-shown ()
  "The boxes' tick draws a pane's live boxes while a window shows it; in
none (another tab, another workspace), not at all, its timer kept; shown
again, drawn at once, what its agent did meanwhile in them. An ended
run's pane, showing no box, passed by."
  (let* ((session (generate-new-buffer " *test agent session*"))
         (agent (agent-workflow-agent--make :issue "github" :job "docs" :definition "docs" :buffer session))
         (workflow '(:name "github" :jobs (("docs" :name "docs" :steps ((:kind agent :agent "docs"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'running :workflow workflow
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "docs" (list :status 'running :step 0 :agent agent)))))
         (ended (agent-workflow-run--make :project "/p/" :issue "over" :n 1 :state 'done :workflow workflow
                                          :spent '(:cost 0 :tokens 0)
                                          :jobs (list (cons "docs" (list :status 'done)))))
         (agent-ui-display-function #'ignore)
         (agent-workflow--pane-activity (make-hash-table :test #'eq :weakness 'key))
         (agent-workflow--pane-boxes-timer nil)
         (agent-workflow--runs (list run ended))
         (pane (agent-ui-canvas (make-temp-name "boxes-")))
         (over (agent-ui-canvas (make-temp-name "over-")))
         (show-boxes (symbol-function 'agent-workflow--pane-show-boxes)))
    (cl-flet ((lines () (mapcar (lambda (line) (if (stringp line) line (plist-get line :text)))
                                (plist-get (agent-ui-get "now-docs" :canvas pane :section "run") :lines)))
              (did (text) (puthash agent (list :turn (float-time) :count 1 :actions (list (list "t1" "read" text)))
                                   agent-workflow--pane-activity))
              ;; The runs whose panes the tick drew.
              (tick () (let ((drawn nil))
                         (cl-letf (((symbol-function 'agent-workflow--pane-show-boxes)
                                    (lambda (run pane) (push run drawn) (funcall show-boxes run pane))))
                           (agent-workflow--pane-boxes-tick))
                         drawn))
              ;; As redisplay does, a window showing it anew.
              (shown () (set-window-buffer (selected-window) pane)
                     (with-current-buffer pane
                       (run-hook-with-args 'window-buffer-change-functions (selected-window)))))
      (unwind-protect
          (progn
            (dolist (each (list (cons run pane) (cons ended over)))
              (setf (agent-workflow-run-pane (car each)) (cdr each))
              (with-current-buffer (cdr each)
                (setq-local agent-workflow--pane-run (car each)
                            agent-workflow--pane-times (make-hash-table :test #'equal))
                (add-hook 'window-buffer-change-functions #'agent-workflow--pane-shown-h nil t)
                (agent-ui-section (cdr each) "run" :title "Run" :divider nil)
                (funcall show-boxes (car each) (cdr each))))
            ;; Shown: what changed drawn; the ended run's pane passed by.
            (set-window-buffer (selected-window) pane)
            (did "Read a.md")
            (should (equal (tick) (list run)))
            (should (member "Read a.md" (lines)))
            (should-not (buffer-local-value 'agent-workflow--pane-boxes-stale over))
            ;; In no window: not drawn, its timer kept.
            (set-window-buffer (selected-window) (get-buffer-create "*scratch*"))
            (should-not (get-buffer-window pane t))
            (did "Read b.md")
            (should-not (tick))
            (should-not (member "Read b.md" (lines)))
            (should (timerp agent-workflow--pane-boxes-timer))
            ;; Shown again: drawn at once, not at the next tick (none now).
            (cancel-timer agent-workflow--pane-boxes-timer)
            (setq agent-workflow--pane-boxes-timer nil)
            (shown)
            (agent-workflow-test-timers-run)
            (should (member "Read b.md" (lines)))
            (should-not (buffer-local-value 'agent-workflow--pane-boxes-stale pane)))
        (when (timerp agent-workflow--pane-boxes-timer) (cancel-timer agent-workflow--pane-boxes-timer))
        (set-window-buffer (selected-window) (get-buffer-create "*scratch*"))
        (kill-buffer pane)
        (kill-buffer over)
        (kill-buffer session)))))

(ert-deftest agent-workflow-pane/what-it-asks-under-its-job-s-box ()
  "What a run asks you, right under the live box of the job it's about: a
panel of both, no line between them; its box drawn again in its place, the
question under it as it was; a button of the question's, its key its own.
The job asking at work on nothing (no box): the question last."
  (let* ((session (generate-new-buffer " *test agent session*"))
         (agent (agent-workflow-agent--make :issue "github" :job "docs" :definition "docs" :buffer session))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'waiting
                                        :workflow '(:name "github" :jobs (("docs" :name "docs" :steps ((:kind agent :agent "docs")))
                                                                          ("merge" :name "merge" :steps ((:kind run :run "true")))))
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "docs" (list :status 'waiting :step 0 :agent agent))
                                                    (cons "merge" (list :status 'pending)))))
         (asks '((:id "ask" :type "text" :caption "needs you · docs" :text "◆ docs asks you"
                      :actions ((:label "Go to it" :prompt "Go to it")))))
         (agent-ui-display-function #'ignore)
         (agent-workflow--pane-activity (make-hash-table :test #'eq :weakness 'key))
         (agent-workflow--pane-boxes-timer nil)
         (pane (agent-ui-canvas (make-temp-name "asking-"))))
    (cl-flet ((ids (component) (mapcar (lambda (c) (plist-get c :id)) (plist-get component :children))))
      (unwind-protect
          (with-current-buffer pane
            (setq-local agent-workflow--pane-run run
                        agent-workflow--pane-times (make-hash-table :test #'equal)
                        agent-workflow--pane-asked '("docs" agent "docs asks you")
                        agent-workflow--pane-asks asks)
            (agent-ui-section pane "run" :title "Run" :divider nil)
            (agent-workflow--pane-show-jobs-box run pane asks)
            (let ((box (agent-ui-get "jobs-box" :canvas pane :section "run"))
                  (asking (agent-ui-get "asking-docs" :canvas pane :section "run")))
              (should (equal (plist-get box :title) "Jobs · 2 · ◆ docs needs you"))
              (should (equal (ids box) '("jobs-row" "asking-docs")))
              (should (eq (plist-get asking :border) :false))
              (should-not (plist-get asking :dividers))
              (should (equal (ids asking) '("now-docs" "ask"))))
            ;; Its box changed: drawn again in its place, the question under it.
            (puthash agent (list :turn (float-time) :count 1 :actions (list '("t1" "read" "Read docs/strings.md")))
                     agent-workflow--pane-activity)
            (agent-workflow--pane-show-boxes run pane)
            (should (member "Read docs/strings.md"
                            (mapcar (lambda (line) (if (stringp line) line (plist-get line :text)))
                                    (plist-get (agent-ui-get "now-docs" :canvas pane :section "run") :lines))))
            (should (equal (ids (agent-ui-get "asking-docs" :canvas pane :section "run")) '("now-docs" "ask")))
            ;; The question's Go to it: its own key, not its panel's.
            (agent-ui--flush)
            (goto-char (point-min))
            (search-forward "◆ docs asks you")
            (search-forward "⏵ Go to it")
            (should (equal (agent-ui--key-at (match-beginning 0)) "run/ask"))
            ;; Docs done, merge asking (no box at work): the question last.
            (setf (alist-get "docs" (agent-workflow-run-jobs run) nil nil #'equal) (list :status 'done)
                  (alist-get "merge" (agent-workflow-run-jobs run) nil nil #'equal) (list :status 'waiting))
            (setq agent-workflow--pane-asked '("merge" confirm "merge waits"))
            (agent-workflow--pane-show-jobs-box run pane asks)
            (should (equal (ids (agent-ui-get "jobs-box" :canvas pane :section "run")) '("jobs-row" "ask")))
            (should-not (ignore-errors (agent-ui-get "asking-docs" :canvas pane :section "run"))))
        (when (timerp agent-workflow--pane-boxes-timer) (cancel-timer agent-workflow--pane-boxes-timer))
        (kill-buffer pane)
        (kill-buffer session)))))

(ert-deftest agent-workflow-pane/its-branch-in-a-box ()
  "Under its header, a box titled with its branch: its way and buttons,
then its files changed; once it has commits, its commits and its files
side by side, the commits first. A pane drawn before (its git's elements
on their own): replaced by the box. No branch yet: none."
  (let* ((agent-ui-display-function #'ignore)
         (pane (agent-ui-canvas (make-temp-name "where-")))
         (where '(:branch "feature/x" :worktree "/w/" :into "main"
                  :files ((:path "a.el" :status changed :added 1 :removed 0 :uncommitted t))))
         (children (lambda (component) (mapcar (lambda (c) (plist-get c :id)) (plist-get component :children)))))
    (unwind-protect
        (cl-letf (((symbol-function 'agent-workflow-run-where) (lambda (&rest _) where)))
          (with-current-buffer pane
            ;; Drawn before: git and its commits on their own.
            (agent-ui-show '(:id "git" :type "text" :text "old") :canvas pane)
            (agent-ui-show '(:id "commits" :type "text" :text "old") :canvas pane)
            (agent-workflow--pane-show-where nil pane)
            (should (equal (agent-workflow--pane-ids pane) '("branch")))
            (let ((box (agent-ui-get "branch" :canvas pane)))
              (should (equal (plist-get box :title) "⎇ feature/x"))
              (should (equal (funcall children box) '("git" "changes")))
              (should (equal (plist-get (car (plist-get box :children)) :text) "→ into main")))
            ;; Its first commit: its commits and files side by side.
            (setq where (append where '(:commits (("abc1234" "A commit")))))
            (agent-workflow--pane-show-where nil pane)
            (let ((box (agent-ui-get "branch" :canvas pane)))
              (should (equal (funcall children box) '("git" "branch-row")))
              (should (equal (funcall children (agent-ui-get "branch-row" :canvas pane)) '("commits" "changes"))))
            ;; No branch: no box.
            (setq where '(:into "main"))
            (agent-workflow--pane-show-where nil pane)
            (should-not (agent-workflow--pane-ids pane))))
      (kill-buffer pane))))

(ert-deftest agent-workflow-pane/its-log-in-columns ()
  "Its Log, an event a line in columns: its time, a mark (an error's or a
warning's making its line one), its job (none for the run's), a step's
named (else its script's file), its words in the same column as its job's
(indented, they read as out of line), an agent's left out; how
long a script, a fix, a job and the run took at its end; a pause of 5
minutes or more between two lines said; its span, its first line to its
last."
  (let* ((workflow '(:name "github"
                     :jobs (("green" :name "green"
                             :steps ((:kind run :run "scripts/check.sh --all")
                                     (:kind run :run "push.sh" :name "push")
                                     (:kind agent :agent "docs"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "demo-1" :state 'running :workflow workflow
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "green" (list :status 'running :step 0)))))
         (t0 1795000000.0)
         (events `((0 "run-started" :workflow "github" :by "you")
                   (0 "job-started" :job "green" :round 1)
                   (0 "step-started" :job "green" :step 0 :kind "run" :try 1)
                   (1 "script-ended" :job "green" :step 0 :exit 0)
                   (1 "step-started" :job "green" :step 1 :kind "run" :name "push" :try 1)
                   (600 "script-ended" :job "green" :step 1 :exit 1 :name "push")
                   (600 "fixing" :job "green" :step 1 :name "push")
                   (700 "step-ended" :job "green" :step 1 :outcome "done" :name "push")
                   (700 "step-started" :job "green" :step 2 :kind "agent")
                   (790 "step-ended" :job "green" :step 2 :outcome "done")
                   (800 "job-done" :job "green")
                   (900 "cancelled" :by "you"))))
    (with-temp-buffer
      (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
      (setq-local agent-workflow--pane-rounds nil)
      (setq-local agent-workflow--pane-notes nil)
      (setq-local agent-workflow--pane-doing nil)
      (setq-local agent-workflow--pane-log-span nil)
      (let ((lines (cl-loop for (at event . data) in events
                            do (agent-workflow--pane-time event data (+ t0 at))
                            append (agent-workflow--pane-log-lines run event data (+ t0 at)))))
        (should (equal (mapcar #'agent-workflow-test-awp--line lines)
                       '("▸ · started with github · by you"
                         "▸ green started"
                         "› green check.sh started"
                         "✓ green check.sh exited 0 (1s)"
                         "› green push started"
                         "┊ 10m 00s"
                         "✗ green push exited 1 (9m 59s)"
                         "↻ green push failed · its agent fixes it"
                         "✓ green push fixed (1m 40s)"
                         "✓ green done (13m 20s)"
                         "⊘ · run cancelled, by you (15m 00s)")))
        (let ((real (seq-remove (lambda (line) (plist-get line :gap)) lines)))
          (should (equal (mapcar (lambda (line) (plist-get line :level)) real)
                         '(nil nil nil nil nil "error" "warning" nil nil "error")))
          ;; Every one's words in one column: none indented.
          (should-not (seq-some (lambda (line) (plist-get line :indent)) real))
          (should (equal (plist-get (car real) :time) (format-time-string "%H:%M" t0)))
          ;; Drawn: its time once a minute, its job in its column.
          (should (string-match-p "\n +▸  green  started\n +›  green  check\\.sh started\n"
                                  (substring-no-properties
                                   (agent-ui-render (list :type "log" :sources '("green") :lines lines)
                                                    (agent-ui-context :width 70))))))
        (should (equal (agent-workflow--pane-log-span)
                       (format "%s – %s · 15m 00s" (format-time-string "%H:%M" t0) (format-time-string "%H:%M" (+ t0 900)))))))))

(ert-deftest agent-workflow-pane/what-it-is-at ()
  "Running, its State tile says its state alone: not what it's at (each
running job's step: its checklist says it), nor near its budget (its Log):
a line more grew its tile."
  (let* ((workflow '(:name "github"
                     :jobs (("green" :name "green"
                             :steps ((:kind run :run "check.sh" :name "check")
                                     (:kind run :run "push.sh" :name "push")
                                     (:kind run :run "watch.sh" :name "watch")))
                            ("docs" :name "docs" :steps ((:kind agent :agent "docs"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "demo-1" :state 'running
                                        :workflow workflow :spent '(:cost 0 :tokens 0) :active 60
                                        :jobs (list (cons "green" (list :status 'running :step 2))
                                                    (cons "docs" (list :status 'pending))))))
    (should (equal (agent-workflow-test-awp--figure (agent-workflow--pane-header run) "State") '("● running" nil "accent")))
    (setf (alist-get "docs" (agent-workflow-run-jobs run) nil nil #'equal) (list :status 'running :step 0))
    (setf (agent-workflow-run-warned run) t)
    (should (equal (agent-workflow-test-awp--figure (agent-workflow--pane-header run) "State") '("● running" nil "accent")))
    (should (equal (agent-workflow-test-awp--figure (agent-workflow--pane-header run) "Jobs") '("0 / 2" "done" nil)))
    ;; Its header without its name (its tab's, its buffer's); a ticket's
    ;; run, its issue's title.
    (setf (agent-workflow-run-workflow run) (plist-put (copy-sequence workflow) :ticketless t))
    (should-not (plist-member (agent-workflow--pane-header run) :title))
    (setf (agent-workflow-run-workflow run) workflow
          (agent-workflow-run-info run) '(:title "Lexer escapes"))
    (should (equal (plist-get (agent-workflow--pane-header run) :title) "Lexer escapes"))))

(ert-deftest agent-workflow-pane/a-failed-run ()
  "A run that failed: its State tile says it, red (why: its Log); its job failed (✗, an
error in the graph), its steps done up to the one that failed, named, what
each does after its name."
  (let* ((workflow '(:name "github"
                     :jobs (("green" :name "green"
                             :steps ((:kind run :run "check.sh" :name "check")
                                     (:kind run :run "push.sh" :name "push")
                                     (:kind run :run "watch.sh"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "demo-1" :state 'failed
                                        :why "green: its step 2, push (push.sh): refused"
                                        :workflow workflow :spent '(:cost 0 :tokens 0) :active 60
                                        :jobs (list (cons "green" (list :status 'failed :step 1))))))
    (should (equal (agent-workflow-test-awp--figure (agent-workflow--pane-header run) "State")
                   '("✗ failed" nil "error")))
    (let ((node (agent-workflow-test-awp--node run)))
      (should (equal (plist-get node :label) "green ✗"))
      (should (equal (plist-get node :status) "error")))
    (let ((item (with-temp-buffer
                  (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
                  (agent-workflow-test-awp--item run "green" (cdr (assoc "green" (agent-workflow-run-jobs run)))))))
      (should (equal (plist-get item :status) "failed"))
      (should (equal (mapcar (lambda (step) (list (plist-get step :name) (plist-get step :status) (plist-get step :detail)))
                             (plist-get item :steps))
                     '(("check" "done" "run: check.sh") ("push" "failed" "run: push.sh") ("run: watch.sh" "pending" nil)))))))

(ert-deftest agent-workflow-pane/a-cancelled-run ()
  "A cancelled run's job (its own status cancelled): no spinner, grey
\(skipped), its line saying cancelled; its steps done before the one it was
on, the rest grey; ⊘ in the graph, not coloured."
  (let* ((workflow '(:name "github"
                     :jobs (("green" :name "green"
                             :steps ((:kind run :run "push.sh" :name "push")
                                     (:kind run :run "watch.sh" :name "watch"))))))
         (run (agent-workflow-run--make :project "/p/" :issue "github" :n 1 :state 'cancelled
                                        :workflow workflow :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "green" (list :status 'cancelled :step 1))))))
    (let ((node (agent-workflow-test-awp--node run)))
      (should (equal (plist-get node :label) "green ⊘"))
      (should-not (plist-get node :status)))
    (let ((item (with-temp-buffer
                  (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
                  (agent-workflow-test-awp--item run "green" (cdr (assoc "green" (agent-workflow-run-jobs run)))))))
      (should (equal (plist-get item :status) "skipped"))
      (should (equal (plist-get item :detail) "cancelled"))
      (should (equal (mapcar (lambda (step) (plist-get step :status)) (plist-get item :steps)) '("done" "skipped"))))))

(ert-deftest agent-workflow-pane/where-in-words ()
  "Its state as tiles: its mark, its time, what it spent, its tokens (if it
spent some), each against its budget. Where its work is: ⎇ its branch, where it started →
what it merges into (merged, deleted once it is; its worktree removed,
said; its reading jobs' snapshots); its files changed (not committed,
said), its commits; started from another branch than the main one, said."
  (let ((run (agent-workflow-run--make :project "/p/" :issue "demo-1" :state 'waiting
                                       :workflow '(:name "feature" :budget (:cost 15 :time 10800))
                                       :spent '(:cost 1.24 :tokens 182000) :active 900)))
    (let ((header (agent-workflow--pane-header run)))
      (should (equal (mapcar (lambda (f) (plist-get f :label)) (plist-get header :figures))
                     '("State" "Time" "Cost" "Tokens" "Jobs")))
      (should (equal (agent-workflow-test-awp--figure header "State") '("◆ needs you" nil "warning")))
      (should (equal (agent-workflow-test-awp--figure header "Time") '("15m 00s" "of 3h 00m" nil)))
      (should (equal (agent-workflow-test-awp--figure header "Cost") '("$1.24" "of $15" nil)))
      (should (equal (agent-workflow-test-awp--figure header "Tokens") '("182k" nil nil))))
    (setf (agent-workflow-run-state run) 'running
          (agent-workflow-run-workflow run) '(:name "feature")
          (agent-workflow-run-spent run) '(:cost 0 :tokens 0))
    (let ((header (agent-workflow--pane-header run)))
      (should (equal (mapcar (lambda (f) (plist-get f :label)) (plist-get header :figures))
                     '("State" "Time" "Cost" "Jobs")))
      (should (equal (agent-workflow-test-awp--figure header "State") '("● running" nil "accent")))
      (should (equal (agent-workflow-test-awp--figure header "Time") '("15m 00s" nil nil)))))
  ;; Its branch's box: titled with it, its way under it.
  (should (equal (agent-workflow--pane-git-title '(:branch "feat/demo-1-x" :into "main")) "⎇ feat/demo-1-x"))
  (should (equal (agent-workflow--pane-git-title '(:checkout t :branch "main" :into "main")) "⎇ main · your checkout"))
  (should (equal (agent-workflow--pane-git-route
                  '(:branch "feat/demo-1-x" :into "main" :worktree "/p/w/" :base (:branch "main" :commit "abcdef1234")))
                 "from main@abcdef1 → into main"))
  (should (equal (agent-workflow--pane-git-route '(:branch "feat/demo-1-x" :into "main" :merged t))
                 "merged into main · its worktree removed"))
  (should (equal (agent-workflow--pane-git-route '(:branch "feat/demo-1-x" :into "main" :deleted t :merged t))
                 "deleted, merged into main"))
  (should (equal (agent-workflow--pane-git-route '(:branch "feat/demo-1-x" :into "main" :worktree "/p/w/"
                                                   :snapshots (("review" "/p/w@review/" "1234567890"))))
                 "→ into main\nreview reads its snapshot at 1234567"))
  (should (equal (agent-workflow--pane-git-route '(:checkout t :branch "main" :worktree "/p/" :into "main"
                                                   :base (:branch "main" :commit "06156c2aa")))
                 "from 06156c2 · no commit of its own, nothing changed"))
  (should-not (agent-workflow--pane-git-title '(:into "main")))
  (should-not (agent-workflow--pane-git-route '(:into "main")))
  (let ((run (agent-workflow-run--make :project "/p/" :issue "demo-1")))
    (pcase-let ((`(,git ,commits ,changes ,_removal ,note)
                 (agent-workflow--pane-git
                  run '(:branch "feat/demo-1-x" :into "main" :worktree "/p/w/" :with 0
                        :files ((:path "a.el" :status changed :added 2 :removed 1 :uncommitted t)
                                (:path "b.el" :status added :added 3))
                        :commits (("abc1234" "A commit"))))))
      (should (equal (agent-workflow-test-awp--labels git) '("Worktree" "Magit")))
      (should (equal changes '(:id "changes" :type "files" :caption "2 files changed · 1 not committed"
                               :dir "/p/w/" :tree :false
                               :files ((:path "a.el" :status "changed" :added 2 :removed 1 :note "not committed")
                                       (:path "b.el" :status "added" :added 3)))))
      ;; Its lists each their caption, as a log's counts; its way, none
      ;; (the box's title says its branch), muted.
      (should-not (plist-get git :caption))
      (should (equal (plist-get git :face) "muted"))
      (should (equal (plist-get commits :caption) "1 commit"))
      (should (equal (plist-get (nth 1 (agent-workflow--pane-git
                                       run '(:branch "b" :into "main" :own 9 :commits (("a" "x") ("b" "y")))))
                                :caption)
                     "9 commits, the last 2"))
      (should (equal (plist-get commits :rows) '(("abc1234" "A commit"))))
      (should (eq (plist-get commits :nowrap) t))
      (should (equal (plist-get (plist-get commits :row-open) :prompt) "{0}"))
      (should-not note))
    (should (equal (nth 4 (agent-workflow--pane-git run '(:into "main" :with 3 :base (:branch "side" :commit "abc"))))
                   '(:id "where-note" :type "text" :face "warning"
                     :text "Started from side, not main: its 3 commits not in main are merged too.")))
    (should-not (nth 4 (agent-workflow--pane-git run '(:into "main" :with 3 :merged t :base (:branch "side" :commit "abc")))))))

(ert-deftest agent-workflow-pane/git-s-buttons-say-what-they-do ()
  "Its git line's Worktree and Magit, hovered: what they open (the pane's
own), not a prompt they'd put into a session's."
  (let* ((element (car (agent-workflow--pane-git nil '(:branch "feature/x" :worktree "/w/" :into "main"))))
         ;; Drawn as in a run's pane: its buttons answered by the pane
         ;; (`agent-workflow-run-pane'), elsewhere a hover names the prompt.
         (text (with-temp-buffer
                 (setq-local agent-ui-answer-function #'agent-workflow--pane-answer)
                 (agent-ui-render element (agent-ui-context)))))
    (should (equal (get-text-property (string-search "⏵ Worktree" text) 'help-echo text) "RET: open its worktree"))
    (should (equal (get-text-property (string-search "⏵ Magit" text) 'help-echo text) "RET: magit on its worktree"))))

(ert-deftest agent-workflow-pane/a-checkout-run-has-no-worktree-button ()
  "A run in your checkout (runs-in: checkout): no worktree of its own, so
no Worktree button (it would open your project); Magit, on your checkout."
  (let ((element (car (agent-workflow--pane-git nil '(:checkout t :branch "main" :worktree "/p/" :into "main")))))
    (should (equal (agent-workflow-test-awp--labels element) '("Magit")))
    (should (equal (plist-get (car (plist-get element :actions)) :help) "magit on your checkout"))))

(ert-deftest agent-workflow-pane/where-its-work-is ()
  "Started from a branch other than the main one: its git line says its
branch, where it started and what it merges into, the start branch's
commit merged too, said; a commit and a file changed by its agent, its
files changed (not committed, said) and its commits, once looked at again;
status has the same; kept in its state.json. Done: its worktree removed
\(its branch kept: not merged), said."
  (agent-workflow-test-awp "where"
    (let* ((main (agent-workflow-main-branch project))
           (agent-workflow--where-age 0)
           (base (let ((default-directory project))
                   (call-process "git" nil nil nil "checkout" "-q" "-b" "side")
                   (agent-workflow-test-awr--commit project "side.txt" "a side commit")
                   (agent-workflow--git "rev-parse" "HEAD")))
           (issue (agent-workflow-test-awr--issue project "Where it is"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run))
           (dir (progn (agent-workflow-test-awr--agent run "build") (agent-workflow-worktree-directory project issue)))
           (branch (agent-workflow-issue-branch issue "feature" "Where it is"))
           (git (lambda () (plist-get (agent-ui-get "git" :canvas pane) :text))))
      (should (equal (agent-workflow-run-base run) (list :branch "side" :commit base)))
      (should (equal (plist-get (agent-ui-get "branch" :canvas pane) :title) (format "⎇ %s" branch)))
      (should (equal (funcall git) (format "from side@%s → into %s" (substring base 0 7) main)))
      ;; Worktree, pressed in its branch's box: its worktree in Dired.
      (let ((opened nil))
        (cl-letf (((symbol-function 'pop-to-buffer) (lambda (buffer &rest _) (push buffer opened))))
          (agent-workflow-test-awp--press pane "Worktree"))
        (should (equal (with-current-buffer (car opened) (file-name-as-directory default-directory))
                       (file-name-as-directory dir))))
      (should-not (ignore-errors (agent-ui-get "changes" :canvas pane)))
      (should (equal (plist-get (agent-ui-get "where-note" :canvas pane) :text)
                     (format "Started from side, not %s: its 1 commit not in %s is merged too." main main)))
      ;; Its agent commits, changes a file: said once looked at again.
      (agent-workflow-test-awr--commit dir "a.txt" "a commit of its own")
      (write-region "x" nil (expand-file-name "b.txt" dir))
      (agent-workflow-test-awp--tick)
      (should (equal (plist-get (agent-ui-get "changes" :canvas pane) :files)
                     '((:path "a.txt" :status "added" :added 1 :removed 0)
                       (:path "b.txt" :status "added" :note "not committed"))))
      (should (equal (cadr (car (plist-get (agent-ui-get "commits" :canvas pane) :rows))) "a commit of its own"))
      (should (equal (plist-get (aref (plist-get (agent-workflow--request-status project nil) :runs) 0) :where)
                     (list :worktree dir :branch branch :deleted :false
                           :base (list :branch "side" :commit base) :into main
                           :own 1 :with 1 :uncommitted 1 :merged :false :checkout :false)))
      (should (equal (plist-get (with-temp-buffer
                                  (insert-file-contents (expand-file-name "state.json" (agent-workflow-run-dir run)))
                                  (json-parse-buffer :object-type 'plist :array-type 'list))
                                :base)
                     (list :branch "side" :commit base)))
      ;; Done (nothing left uncommitted): its worktree removed, said.
      (delete-file (expand-file-name "b.txt" dir))
      (agent-workflow-test-awr--finish run "build")
      (agent-workflow-test-awr--finish run "review" "approved")
      (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
      (should-not (file-exists-p dir))
      (should (equal (funcall git) (format "from side@%s → into %s · its worktree removed"
                                           (substring base 0 7) main)))
      (should-not (ignore-errors (agent-ui-get "changes" :canvas pane))))))

;; ====== EVERY RUN ======

(ert-deftest agent-workflow-pane/the-runs-listed ()
  "M-x agent-workflow-list: every run of the project, those over read from
their folders, the latest started first, each with the date and time it
started; RET opens a run's pane in the list's window, no other window
made."
  (agent-workflow-test-awp "list"
    (let* ((one (agent-workflow-test-awr--issue project "One"))
           (two (agent-workflow-test-awr--issue project "Two"))
           (run (car (car (let ((agent-workflow-from-shell t)) (agent-workflow-run-ticket (list one) nil project))))))
      (agent-workflow--cancel run)
      ;; Two started after one: listed first.
      (sleep-for 0.05)
      (agent-workflow--cancel (car (car (let ((agent-workflow-from-shell t))
                                          (agent-workflow-run-ticket (list two) nil project)))))
      ;; Read from its folder, as after Emacs started again.
      (let ((agent-workflow--runs nil))
        (save-window-excursion
          (agent-workflow-list project)
          (with-current-buffer (format "*agent-workflow runs: %s*" (file-name-nondirectory (directory-file-name project)))
            (should (derived-mode-p 'agent-workflow-list-mode))
            (should (equal (car (aref tabulated-list-format 0)) "Started"))
            (should (= (length tabulated-list-entries) 2))
            (should (equal (mapcar (lambda (entry) (aref (cadr entry) 1)) tabulated-list-entries) (list two one)))
            (should (string-match-p "\\`[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]\\'"
                                    (aref (cadr (car tabulated-list-entries)) 0)))
            (should (equal (aref (cadr (car tabulated-list-entries)) 0)
                           (format-time-string "%Y-%m-%d %H:%M" (agent-workflow--run-started (car (car tabulated-list-entries))))))
            (should (equal (substring-no-properties (aref (cadr (car tabulated-list-entries)) 4)) "cancelled"))
            ;; On one's line.
            (goto-char (point-min))
            (forward-line 1)
            (let ((list (selected-window))
                  (windows (length (window-list))))
              (should (eq (window-buffer list) (current-buffer)))
              (agent-workflow-list-open)
              (should (eq (selected-window) list))
              (should (= (length (window-list)) windows)))
            (should (equal (buffer-name (window-buffer (selected-window))) (format "Agent UI: %s · feature" one)))))))))

(ert-deftest agent-workflow-pane/opened-where-you-are ()
  "Started from Emacs, a run's pane opens in the selected window, the
others as they were; opened again while a window shows it: that one
selected, nothing else changed."
  (agent-workflow-test-awp "here"
    (save-window-excursion
      (delete-other-windows)
      (let* ((mine (selected-window))
             (other (split-window))
             (before (window-buffer other))
             (issue (agent-workflow-test-awr--issue project "Here"))
             (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
             (pane (agent-workflow-run-pane run)))
        (should (eq (selected-window) mine))
        (should (eq (window-buffer mine) pane))
        (should (eq (window-buffer other) before))
        (should (= (length (window-list)) 2))
        (should-not shown)
        ;; From elsewhere, opened again: the window showing it selected.
        (select-window other)
        (agent-workflow-pane run 'here)
        (should (eq (selected-window) mine))
        (should (eq (window-buffer mine) pane))
        (should (eq (window-buffer other) before))
        (agent-workflow--cancel run)))))

;; ====== FROM THE SHELL ======

(defmacro agent-workflow-test-awp--with-server (&rest body)
  "BODY with this Emacs a server only the script talks to (EMACS_SOCKET_NAME)."
  (declare (indent 0))
  `(let* ((server-socket-dir (make-temp-file "/tmp/awp-" t))
          (server-name "test")
          (process-environment
           (cons (concat "EMACS_SOCKET_NAME=" (expand-file-name server-name server-socket-dir))
                 process-environment)))
     (unwind-protect
         (progn (server-start nil t) ,@body)
       (server-force-delete)
       (delete-directory server-socket-dir t))))

(defun agent-workflow-test-awp--script (&rest args)
  "bin/agent-workflow ARGS started in `default-directory': its process,
its output in its buffer."
  (make-process :name "agent-workflow" :buffer (generate-new-buffer " *agent-workflow*")
                :command (cons (expand-file-name "bin/agent-workflow" agent-workflow-test-root) args)
                :connection-type 'pipe :noquery t :sentinel #'agent-workflow-test-process-sentinel
                :stderr (get-buffer-create " *agent-workflow-stderr*")))

(defun agent-workflow-test-awp--ended (process &optional timeout)
  "PROCESS waited for (TIMEOUT seconds at most): (STATUS . OUTPUT)."
  (with-timeout ((or timeout 60) (delete-process process) (ert-fail "bin/agent-workflow didn't end"))
    (while (not (agent-workflow-test-process-ended-p process))
      (accept-process-output nil 0.05)))
  (prog1 (cons (process-exit-status process)
               (with-current-buffer (process-buffer process) (string-trim (buffer-string))))
    (kill-buffer (process-buffer process))))

(ert-deftest agent-workflow-pane/followed-from-the-shell ()
  "run: its runs' logs printed as they go, until they end (0: done; what
needs you said with its command); --detach: the reply only; logs: a run's
log, or its journal; status: its state, its jobs."
  (agent-workflow-test-awp "shell"
    (agent-workflow-test-awp--with-server
      (let* ((issue (agent-workflow-test-awr--issue project "From the shell" "--type" "task"))
             (process (agent-workflow-test-awp--script "run" issue)))
        ;; Its result waits for your OK: said, how to answer too; approved.
        (let ((run (agent-workflow-test-awr--wait (lambda () (agent-workflow-run-of project issue)))))
          (should-not (agent-workflow-run-pane run))
          (agent-workflow-test-awr--finish-step run "build")
          (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-asking run))))
          (agent-workflow--approve run))
        (pcase-let ((`(,status . ,output) (agent-workflow-test-awp--ended process)))
          (should (= status 0))
          (let ((lines (split-string output "\n")))
            (should (string-match-p (format "\\`[0-9:]\\{8\\}  %s  ·  started, with gate, by you\\'" (regexp-quote issue))
                                    (car lines)))
            (should (seq-some (lambda (line) (string-search (format "→ agent-workflow approve %s, or reject %s NOTE" issue issue)
                                                            line))
                              lines))
            (should (string-suffix-p "run done" (car (last lines))))))
        ;; logs, --json: the same run.
        (pcase-let ((`(,status . ,output) (agent-workflow-test-awp--ended (agent-workflow-test-awp--script "logs" issue))))
          (should (= status 0))
          (should (string-suffix-p "run done" output)))
        (pcase-let ((`(,status . ,output) (agent-workflow-test-awp--ended (agent-workflow-test-awp--script "logs" issue "--json"))))
          (should (= status 0))
          (should (equal (plist-get (json-parse-string (car (split-string output "\n")) :object-type 'plist) :ev)
                         "run-started")))
        (pcase-let ((`(,status . ,output) (agent-workflow-test-awp--ended (agent-workflow-test-awp--script "logs" issue "-f" "--json"))))
          (should (= status 0))
          (should (equal (plist-get (json-parse-string (car (split-string output "\n")) :object-type 'plist) :issue)
                         issue)))
        ;; status: its jobs.
        (pcase-let* ((`(,status . ,output) (agent-workflow-test-awp--ended (agent-workflow-test-awp--script "status" issue)))
                     (run (car (plist-get (json-parse-string output :object-type 'plist :array-type 'list) :runs))))
          (should (= status 0))
          (should (equal (plist-get run :state) "done"))
          (should (equal (mapcar (lambda (job) (plist-get job :status)) (plist-get run :jobs)) '("done"))))
        ;; --detach: the reply, at once; cancelled: 1, followed.
        (let ((two (agent-workflow-test-awr--issue project "Detached" "--type" "task")))
          (pcase-let ((`(,status . ,output) (agent-workflow-test-awp--ended (agent-workflow-test-awp--script "run" two "--detach"))))
            (should (= status 0))
            (should (string-match-p "log\\.txt" (plist-get (car (plist-get (json-parse-string output :object-type 'plist
                                                                                               :array-type 'list)
                                                                            :started))
                                                          :log))))
          (let ((process (agent-workflow-test-awp--script "logs" two "-f")))
            (agent-workflow--cancel (agent-workflow-run-of project two))
            (pcase-let ((`(,status . ,output) (agent-workflow-test-awp--ended process)))
              (should (= status 1))
              (should (string-suffix-p "run cancelled, by you" output)))))
        (should (equal (agent-workflow-test-awp--ended (agent-workflow-test-awp--script "logs"))
                       '(2 . "{\"ok\":false,\"error\":\"logs: which issue? agent-workflow logs ISSUE [-f] [--json]\"}")))))))

;;; agent-workflow-pane-tests.el ends here
