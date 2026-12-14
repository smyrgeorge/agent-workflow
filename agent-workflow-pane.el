;;; agent-workflow-pane.el --- A run's pane, an Agent UI canvas  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yorgos S.

;; Author: Yorgos S.  <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-5
;; URL: https://github.com/smyrgeorge/agent-workflow

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; A run's pane: an Agent UI canvas, ISSUE · WORKFLOW, one per run,
;; drawn by Emacs from the run, its journal and its log (never by an
;; agent).
;;
;; Above its sections, the run: its issue (a workflow's own run: its
;; inputs, a list, an input a line), its state, its time, what it spent
;; of its budget; its branch in a box titled with it (where it
;; started, what it merges into, its buttons; its commits and its files
;; changed side by side).  Then its sections (Agent UI's), each keeping its
;; part in its place, with no divider: their boxes, titled, say what they
;; are.
;;
;; - Run: its jobs in a box, Jobs · how many done (· ◆ JOB needs you while
;;   it waits for you).  First, while it waits for you, what on (needs you ·
;;   JOB), as a question you answer there (an approval: approve, or reject
;;   with a note; the loop guard: go on with notes, accept, stop; retries
;;   used up, a step that broke, its budget used up...; its agent asking in
;;   its session: a permission's own buttons, pressed from there, and Go to
;;   it, its session shown at the question), what you chose or typed in it
;;   kept as the box changes.  Then its checklist (each job's steps under
;;   it: status, agent, round, try, time; each unfolding to its rounds:
;;   when, how long, how they ended) and its graph side by side; last, a
;;   box for each job running, live: its agent at work
;;   (what on, its turn's time, its actions as they come, Show session: at
;;   its question if it asks), or its script (its command, its output's
;;   last lines as it comes, Show output).  A line between each.
;; - Notes, once an agent wrote some, in a box: every job's, a line each,
;;   each unfolding to its whole.
;; - Log, in a box: its last events (log.el).
;;
;; What an agent shows on its own canvas (its plan, its progress) stays with
;; its session: Show session.  Its canvas opens a pane of its own only while
;; it asks you something there (pool.el).
;;
;; Its parts: this file, the pane and what it shows; pane-answer.el, Needs
;; you and its buttons; pane-boxes.el, the live boxes.
;;
;; Started from Emacs (M-x agent-workflow-run-ticket, agent-workflow-run),
;; its pane opens, in the window you're in; from the shell, it's made when
;; you look (M-x agent-workflow-list, RET: there too), and opens by itself
;; only once you did (in another window: you're elsewhere).  Done, failed,
;; cancelled, waiting: it stays, until you close it (q); nothing counts down
;; to close it (what it showed went with it).  Closing it stops nothing.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-workflow)
(require 'agent-workflow-pool)
(require 'agent-workflow-runs)
(require 'agent-workflow-queue)
(require 'agent-workflow-where)
(require 'agent-workflow-resume)
(require 'agent-workflow-budget)
(require 'agent-workflow-log)

;; tab-line's, where a pane may be a tab (`agent-workflow--window-tabs').
(defvar tab-line-mode)
(defvar tab-line-tabs-function)

(declare-function agent-ui-canvas "agent-ui-canvas" (&optional name))
(declare-function agent-ui-display "agent-ui-canvas" (canvas))
(declare-function agent-workflow--sidebar-changed "agent-workflow-sidebar" (run))
(declare-function agent-workflow--pane-boxes-tick "agent-workflow-pane-boxes" ())
(declare-function agent-workflow--pane-boxes-of "agent-workflow-pane-boxes" (run))
(declare-function agent-workflow--pane-box-id "agent-workflow-pane-boxes" (job))
(declare-function agent-workflow--pane-asks-now "agent-workflow-pane-answer" (pane))
(declare-function agent-ui-canvas-asks-p "agent-ui-ask" (canvas))

(declare-function agent-workflow--pane-after-jobs "agent-workflow-pane-boxes")
(declare-function agent-workflow--pane-answer "agent-workflow-pane-answer")
(declare-function agent-workflow--pane-needs "agent-workflow-pane-answer")
(declare-function agent-workflow--pane-show-boxes "agent-workflow-pane-boxes")
(declare-function agent-workflow--uses-merge-p "agent-workflow-dry")

(defvar agent-ui-answer-function)
(defvar agent-ui-display-function)
(declare-function agent-shell-jump-to-latest-permission-button-row "agent-shell")
(declare-function agent-shell-elicitation-jump-to-latest-form "agent-shell-elicitation")
(declare-function agent-shell-elicitation--get "agent-shell-elicitation")
(declare-function agent-shell-elicitation--set-values "agent-shell-elicitation")
(declare-function agent-shell-elicitation--submit "agent-shell-elicitation")
(defvar agent-shell--state)

(defvar-local agent-workflow--pane-run nil "In a run's pane: the run.")

(defvar-local agent-workflow--pane-times nil
  "In a run's pane:
when its jobs and their steps started and ended, from its journal: a
hash table of a job to (:started T :ended T :steps ((INDEX :started T
:ended T)...)), times in seconds.")

(defvar-local agent-workflow--pane-open nil
  "In a run's pane:
non-nil once it may open by itself (started from Emacs, or you opened
it).")

(defvar-local agent-workflow--pane-rounds nil
  "In a run's pane: its jobs' rounds, from its journal, the first first:
plists (:job :round :start :end :outcome), END nil while it runs.")

(defvar-local agent-workflow--pane-models nil
  "In a run's pane, from its journal: the model each job's agent ran on.
As its last step started or ended said it: an alist of a job to it.")

(defvar-local agent-workflow--pane-notes nil
  "In a run's pane: its agents' notes, from its journal, in order:
plists (:job :round :what :outcome :time :text), WHAT what its agent was
at (fixing watch · try 2, its agent step's name), nil if not known.")

(defvar-local agent-workflow--pane-doing nil
  "In a run's pane, from its journal:
what each job's agent is at, for its notes: an alist of a job to WHAT
\(see `agent-workflow--pane-notes'); its steps' tries, (JOB . INDEX) to
the last one started.")

(defvar-local agent-workflow--pane-log-span nil
  "In a run's pane: when its Log's first and last lines came, (FIRST .
LAST) in seconds; nil before its first.")

(defvar-local agent-workflow--pane-asked nil
  "In a run's pane: the question its jobs' box shows, (JOB KIND WHY).")

(defvar-local agent-workflow--pane-answers nil
  "In a run's pane: an agent's questions answered so far, each its choice.
\((ID . VALUES)...), ID the choice's, VALUES its question's answer; sent
all together once the last is answered.")

(defvar-local agent-workflow--pane-asks nil
  "In a run's pane: what it asks you, as its jobs' box shows it.
Agent UI components, the question first; nil while it asks nothing.")

(defvar-local agent-workflow--pane-where-shown nil
  "In a run's pane:
where its work is, as its header shows it (`agent-workflow-run-where').")

(defvar-local agent-workflow--pane-where-stamp nil
  "In a run's pane:
its place's stamp as git left it once last read
\(`agent-workflow--where-stamp-read'), while its run waits for you.")

(defvar-local agent-workflow--pane-where-stale nil
  "In a run's pane: non-nil once a look at where its work is passed it by.
Passed by in no window (`agent-workflow--pane-where-tick'): looked at
once a window shows it (`agent-workflow--pane-shown-h').")

(defvar agent-workflow-pane-where-every 15
  "Seconds between looks at where the work of runs not over is.

Seconds between looks at where the work of runs not over is (a commit,
files changed), while a window shows their panes: their headers drawn again
if it changed.")

(defvar agent-workflow--pane-where-timer nil
  "The timer looking at where runs' work is, while a pane of one not over is open.")

(defvar agent-workflow--pane-showing nil
  "Non-nil while a pane is shown on purpose (`agent-workflow-pane').")

(defvar agent-workflow-pane-box-lines 5
  "How many lines a job's live box shows:
its agent's last actions, its script's last lines of output.")

(defvar agent-workflow--pane-activity (make-hash-table :test #'eq :weakness 'key)
  "Each agent's activity, for its live box:
a plist, :actions its last tool calls ((ID KIND TEXT)...), the latest
first; :turn when its turn began (a `float-time'), nil between turns.
From its session's events, never polled.")

(defvar agent-workflow--pane-boxes-timer nil
  "The timer drawing the panes' live boxes again, each second.

The timer drawing the panes' live boxes again, each second, while one
shows a job running.")

(defvar-local agent-workflow--pane-boxes nil
  "In a run's pane:
its live boxes shown, an alist of a job to the element last shown (drawn
again only once it changed).")

(defvar-local agent-workflow--pane-boxes-stale nil
  "In a run's pane: non-nil once the boxes' tick passed it by.
Passed by in no window (`agent-workflow--pane-boxes-tick'): its live
boxes drawn once a window shows it (`agent-workflow--pane-shown-h').")

(defconst agent-workflow--pane-action-marks
  '(("execute" . "❯") ("read" . "≡") ("search" . "◎") ("fetch" . "↓")
    ("edit" . "±") ("delete" . "⊖") ("move" . "→") ("think" . "∴"))
  "A tool call's kind (ACP's) as its mark before it in its job's box;
others: •.  A column each, in the font itself (📖, an emoji, took two).")

;; ====== THE PANE ======

(defun agent-workflow--pane-live (run)
  "RUN's pane, if it has one."
  (let ((pane (agent-workflow-run-pane run)))
    (and (buffer-live-p pane) pane)))

(defun agent-workflow--pane-p (buffer)
  "Whether BUFFER is a run's pane."
  (and (buffer-live-p buffer) (buffer-local-value 'agent-workflow--pane-run buffer) t))

(defun agent-workflow--pane-quiet-p (canvas)
  "Whether CANVAS, a run's pane, stays out of the windows:
not shown on purpose, and either not one that opens by itself (see the
top of this file) or nothing in it needs you (its run waits for you, a
question waits in it: only that opens it again, its window closed)."
  (and (agent-workflow--pane-p canvas)
       (not agent-workflow--pane-showing)
       (let ((run (buffer-local-value 'agent-workflow--pane-run canvas)))
         (not (and (buffer-local-value 'agent-workflow--pane-open canvas)
                   (or (eq (agent-workflow-run-state run) 'waiting)
                       (agent-workflow--pane-asks-p canvas)))))))

(defun agent-workflow--pane-asks-p (canvas)
  "Whether a question waits in CANVAS (a run's pane, an agent's canvas)."
  (and (fboundp 'agent-ui-canvas-asks-p) (agent-ui-canvas-asks-p canvas)))

(defun agent-workflow--pane-ids (pane &optional section)
  "The ids of PANE's components, in order: its SECTION's (nil: its own)."
  (when (or (null section) (agent-workflow--pane-section-p pane section))
    (delq nil (mapcar (lambda (component) (and (not (plist-get component :panel)) (plist-get component :id)))
                      (agent-ui-components :canvas pane :section section)))))

(defun agent-workflow--pane-has-p (pane id &optional section)
  "Whether PANE shows component ID (in its SECTION; nil: its own)."
  (and (member id (agent-workflow--pane-ids pane section)) t))

(defun agent-workflow--pane-section-p (pane name)
  "Whether PANE has the section NAME."
  (and (seq-some (lambda (section) (equal (plist-get section :name) name)) (agent-ui-sections pane)) t))

(defun agent-workflow-pane (run &optional show)
  "RUN's pane: made (drawn from its state, journal and log) if it has none.
SHOW: shown if it's in no window, in another, opening by itself from now
on; `select': its window selected too; `here': in the selected window
\(you opened it), unless one of its frame shows it already: that one
selected; `reveal': where it is, else in the window of your work you
were in last (`agent-workflow--pane-reveal-window'), selected."
  (let ((pane (or (agent-workflow--pane-live run) (agent-workflow--pane-make run))))
    (when show
      (with-current-buffer pane (setq agent-workflow--pane-open t))
      (if (memq show '(here reveal))
          (let ((agent-workflow--pane-showing t))
            (save-current-buffer
              (if-let* ((window (get-buffer-window pane)))
                  (select-window window)
                ;; Not as display-buffer would (its rules may pick another
                ;; window): where you are, or where it is; a dedicated one,
                ;; as it can.
                (when (eq show 'reveal)
                  (when-let* ((window (agent-workflow--pane-reveal-window pane)))
                    (select-window window)))
                (switch-to-buffer pane))))
        (unless (get-buffer-window pane t)
          (let ((agent-workflow--pane-showing t))
            (agent-ui-display pane)))
        (when-let* (((eq show 'select))
                    (window (get-buffer-window pane t)))
          (select-frame-set-input-focus (window-frame window))
          (select-window window))))
    pane))

(defun agent-workflow--window-tabs (window)
  "The buffers WINDOW's tab line has as tabs (`tab-line-tabs-function').
None if it shows no tab line."
  (when (and (boundp 'tab-line-mode)
             (buffer-local-value 'tab-line-mode (window-buffer window))
             (functionp tab-line-tabs-function))
    (with-selected-window window
      (delq nil (mapcar (lambda (tab) (if (bufferp tab) tab (cdr (assq 'buffer tab))))
                        ;; Its function is the user's: an error of it said,
                        ;; as no tabs.
                        (with-demoted-errors "Agent workflow: tab-line-tabs-function: %S"
                          (funcall tab-line-tabs-function)))))))

(defun agent-workflow--content-window-p (window)
  "Whether WINDOW shows what you work on: a file, a session, a pane.
Not a side window (treemacs's, the runs under it), a dedicated one, one
`other-window' skips, nor the minibuffer."
  (and (window-live-p window)
       (not (window-minibuffer-p window))
       (not (window-parameter window 'window-side))
       (not (window-parameter window 'no-other-window))
       (not (window-dedicated-p window))
       (not (with-current-buffer (window-buffer window) (derived-mode-p 'treemacs-mode)))))

(defun agent-workflow--last-content-window ()
  "The selected frame's window of your work you were in last, or nil.
The one showing what you work on (`agent-workflow--content-window-p')
used last: the selected one, else the one you left for treemacs or the
runs under it; none, the frame's first."
  (or (car (sort (seq-filter #'agent-workflow--content-window-p (window-list nil 'nomini))
                 (lambda (a b) (> (window-use-time a) (window-use-time b)))))
      (seq-find #'agent-workflow--content-window-p (window-list nil 'nomini (frame-first-window)))))

(defun agent-workflow--pane-reveal-window (pane)
  "The window of the selected frame PANE is shown in, revealed.
One with it as a tab (`agent-workflow--window-tabs'); else the window of
your work you were in last (`agent-workflow--last-content-window'); else
nil (the selected one)."
  (or (seq-find (lambda (window)
                  (and (agent-workflow--content-window-p window)
                       (memq pane (agent-workflow--window-tabs window))))
                (window-list nil 'nomini (frame-first-window)))
      (agent-workflow--last-content-window)))

(defun agent-workflow--pane-name (run)
  "RUN's pane's name, its own:
its name (ISSUE · WORKFLOW), its number after it past its issue's first
run (ISSUE · WORKFLOW · run 2): two runs of an issue never share a pane
\(one drawing over the other, its buttons answering the other)."
  (if (and (agent-workflow-run-ticket-p run) (> (or (agent-workflow-run-n run) 1) 1))
      (format "%s · run %d" (agent-workflow-run-name run) (agent-workflow-run-n run))
    (agent-workflow-run-name run)))

(defun agent-workflow--pane-make (run)
  "RUN's pane made, drawn, in no window yet."
  ;; Agent UI's parts, loaded with agent-shell otherwise (a run's pane may
  ;; come first): before binding their option.
  (require 'agent-ui-parts)
  (let* ((agent-ui-display-function #'ignore)
         (pane (agent-ui-canvas (agent-workflow--pane-name run)))
         (lines nil))
    (setf (agent-workflow-run-pane run) pane)
    ;; Over, it's open again: back under treemacs (sidebar.el).
    (agent-workflow--sidebar-changed run)
    (with-current-buffer pane
      (setq agent-workflow--pane-run run
            agent-workflow--pane-times (make-hash-table :test #'equal)
            agent-workflow--pane-rounds nil
            agent-workflow--pane-models nil
            agent-workflow--pane-notes nil
            agent-workflow--pane-doing nil
            agent-workflow--pane-asked nil
            agent-workflow--pane-log-span nil
            agent-workflow--pane-boxes nil
            agent-workflow--pane-boxes-stale nil)
      (setq-local agent-ui-answer-function #'agent-workflow--pane-answer
                  ;; An agent's elements finished (its plan done) stay: no
                  ;; countdown closing them (one giving its own :close, it).
                  agent-ui-close-finished nil)
      (add-hook 'kill-buffer-hook #'agent-workflow--pane-killed nil t)
      (add-hook 'window-buffer-change-functions #'agent-workflow--pane-shown-h nil t)
      ;; Its times, rounds and Log's lines, event by event (a job done: how
      ;; long its round took, its round's start then).
      (dolist (event (agent-workflow--journal-events (agent-workflow-run-dir run)))
        (let ((time (agent-workflow--journal-time event)))
          (agent-workflow--pane-time (plist-get event :ev) event time)
          (dolist (line (agent-workflow--pane-log-lines run (plist-get event :ev) event time))
            (push line lines)))))
    ;; Its sections keep its parts in their order, each part drawing its
    ;; own box: no dividers.
    (agent-ui-section pane "run" :title "Run" :divider nil)
    (agent-ui-section pane "log" :title "Log" :divider nil)
    (agent-ui-show (agent-workflow--pane-boxed
                    "log-box" "Log"
                    (append (list :id "log" :type "log" :show 12 :keep agent-workflow-pane-log-lines :unit "event"
                                  ;; Each job its colour, by its place.
                                  :sources (mapcar #'car (agent-workflow-run-jobs run))
                                  :lines (last (nreverse lines) agent-workflow-pane-log-lines))
                            (when-let* ((span (with-current-buffer pane (agent-workflow--pane-log-span))))
                              (list :right span))))
                   :canvas pane :section "log")
    (agent-workflow--pane-draw run t)
    pane))

(defun agent-workflow--pane-killed ()
  "A run's pane killed (q): its run has none, until you look again.
Over, it's no longer under treemacs (sidebar.el)."
  (when agent-workflow--pane-run
    (when (eq (agent-workflow-run-pane agent-workflow--pane-run) (current-buffer))
      (setf (agent-workflow-run-pane agent-workflow--pane-run) nil))
    (agent-workflow--sidebar-changed agent-workflow--pane-run)))

;; ====== WHEN ======

(defun agent-workflow--pane-time (event data time)
  "EVENT of the pane's run, with DATA, at TIME (seconds):
its jobs' and steps' times noted."
  (let* ((job (plist-get data :job))
         (index (plist-get data :step))
         (times (and job (gethash job agent-workflow--pane-times))))
    (cl-flet ((step-set (key)
                (let ((steps (plist-get times :steps)))
                  (setf (alist-get index steps) (plist-put (alist-get index steps) key time))
                  (when (eq key :started)
                    (setf (alist-get index steps) (plist-put (alist-get index steps) :ended nil)))
                  (setq times (plist-put times :steps steps)))))
      (agent-workflow--pane-round event data time)
      ;; The model its agent runs on, as its step started or ended.
      (when-let* (((member event '("step-started" "step-ended")))
                  (model (plist-get data :model))
                  ((stringp model)))
        (setf (alist-get job agent-workflow--pane-models nil nil #'equal) model))
      ;; What its agent's at: a failed step it fixes (its try), its agent step.
      (pcase event
        ("step-started"
         (when (numberp (plist-get data :try))
           (setf (alist-get (cons job index) agent-workflow--pane-doing nil nil #'equal) (plist-get data :try)))
         (when (plist-get data :agent)
           (setf (alist-get job agent-workflow--pane-doing nil nil #'equal)
                 (or (plist-get data :name) (format "step %d" (1+ (or index 0)))))))
        ("fixing"
         (let ((try (alist-get (cons job index) agent-workflow--pane-doing nil nil #'equal)))
           (setf (alist-get job agent-workflow--pane-doing nil nil #'equal)
                 (concat "fixing " (or (plist-get data :name) (format "step %s" (1+ (or index 0))))
                         (if try (format " · try %d" try) "")))))
        ((or "job-started" "went-back")
         (setf (alist-get job agent-workflow--pane-doing nil t #'equal) nil)))
      ;; An agent's notes, as it ended its step.
      (when-let* (((equal event "step-ended"))
                  (text (plist-get data :notes))
                  ((stringp text))
                  ((not (string-blank-p text))))
        (setq agent-workflow--pane-notes
              (append agent-workflow--pane-notes
                      (list (list :job job :time time :text (string-trim text)
                                  :what (alist-get job agent-workflow--pane-doing nil nil #'equal)
                                  :outcome (plist-get data :outcome)
                                  :round (plist-get (car (last (seq-filter (lambda (round) (equal (plist-get round :job) job))
                                                                           agent-workflow--pane-rounds)))
                                                    :round))))))
      (pcase event
        ("job-started" (setq times (list :started time)))
        ("job-done" (setq times (plist-put times :ended time)))
        ;; Sent back: the jobs replaced not started (their sections' time
        ;; counting from their next start, not the last).
        ("went-back"
         (dolist (name (append (plist-get data :replaced) nil))
           (unless (equal name job)
             (remhash name agent-workflow--pane-times))))
        ;; Its run over: when its jobs running stopped (their section's time).
        ((or "cancelled" "failed")
         (dolist (name (append (plist-get data :jobs) (plist-get data :cancelled) nil))
           (when-let* ((times (gethash name agent-workflow--pane-times)))
             (puthash name (plist-put times :cancelled time) agent-workflow--pane-times))))
        ("step-started" (when (numberp index) (step-set :started)))
        ;; Its agent fixing it: how long it took, its Log's.
        ("fixing" (when (numberp index) (step-set :fixing)))
        ;; Its on-fail script's start: its box's time from it.
        ("fix-script" (setq times (plist-put times :fix-started time)))
        ((or "step-ended" "script-ended" "step-skipped") (when (numberp index) (step-set :ended))))
      (when job
        (puthash job times agent-workflow--pane-times)))))

(defun agent-workflow--pane-journal (run event data)
  "EVENT of RUN with DATA, in its journal:
its pane's times noted, its lines in its Log, its span at its counts'
end.  One of `agent-workflow--journal-handlers'."
  (when-let* ((pane (agent-workflow--pane-live run)))
    (with-current-buffer pane
      (let ((now (float-time)))
        (agent-workflow--pane-time event data now)
        (when-let* ((lines (agent-workflow--pane-log-lines run event data now)))
          (with-demoted-errors "agent workflow's pane: %S"
            (agent-ui-append "log" (list :lines lines :right (agent-workflow--pane-log-span))
                             :canvas pane :section "log")))))))

;; THE LOG: the run's journal as log.el says it (log.txt, the shell's), but
;; in its own pane, each line in columns (Agent UI's log): its time (shown
;; as it changes), a mark (▸ started, ✓ done, ✗ failed, ◆ waits for you...),
;; its job in its colour, its words (a step's its name first, muted but
;; what went wrong), how long it took at its end; a pause of 5 minutes or
;; more said between two lines (┊ 17m).  A job's agent step starting and
;; ending left out (its job's start and end say it); a wait, a warning;
;; what went wrong, an error.
;;
;;   ✗ 1 error · ◆ 1 warning · 9 events            16:22 – 16:41 · 19m
;;   16:22  ▸         started with github · by you
;;          ▸  green  started
;;          ›  green  watch started
;;          ┊  17m
;;   16:39  ✗  green  watch exited 1                              16m 32s
;;          ↻  green  watch failed · its agent fixes it

(defconst agent-workflow--pane-log-errors
  '("cancelled" "failed" "budget-used-up" "interrupted" "branch-moved")
  "The events a run's pane's Log says as errors.")

(defconst agent-workflow--pane-log-warnings
  '("waiting" "budget-near" "branch-kept")
  "The events a run's pane's Log says as warnings.")

(defconst agent-workflow--pane-log-gap (* 5 60)
  "A pause this long or more (seconds) between two lines of a run's Log:
said between them (┊ 17m).")

(defun agent-workflow--pane-log-mark (event data)
  "EVENT's mark in a run's Log, with DATA:
\(GLYPH FACE), FACE a log's (accent, success, warning, error, muted); the
line an error or a warning with it."
  (let ((exit (plist-get data :exit)))
    (cond
     ((member event agent-workflow--pane-log-errors)
      (if (member event '("cancelled" "interrupted")) '("⊘" "error") '("✗" "error")))
     ((member event '("waiting")) '("◆" "warning"))
     (t (pcase event
          ((or "run-started" "job-started" "continued" "restored") '("▸" "accent"))
          ("step-started" '("›" "muted"))
          ("script-ended" (if (memql exit '(0 nil)) '("✓" "success") '("✗" "error")))
          ("fix-script-ended" (if (eql exit 0) '("✓" "success") '("✗" "error")))
          ((or "step-ended" "job-done") '("✓" "success"))
          ((or "step-skipped" "job-skipped") '("–" "muted"))
          ((or "fixing" "fix-script") '("↻" "warning"))
          ("retry-from" '("↺" "accent"))
          ("answered" '("✎" "accent"))
          ((or "went-back" "rerun") '("↶" "warning"))
          ("merged" '("⎇" "success"))
          ("rebased" '("⎇" "accent"))
          ((or "main-moved" "branch-kept") '("⎇" "warning"))
          ("branch-deleted" '("⎇" "muted"))
          ("worktree-removed" '("⌫" "muted"))
          ("run-done" '("★" "success"))
          ("budget-near" '("$" "warning"))
          ("budget-more" '("$" "accent"))
          ("state" '("○" "muted"))
          (_ '("·" "muted")))))))

(defun agent-workflow--pane-log-step (run data)
  "The step DATA (of an event of RUN) is about, as its Log names it:
its name, else what it runs (its script's file, what it uses, its
agent)."
  (let* ((index (or (plist-get data :step) 0))
         (step (nth index (plist-get (agent-workflow--job-spec run (plist-get data :job)) :steps))))
    (or (plist-get data :name)
        (plist-get step :name)
        (pcase (plist-get step :kind)
          ('run (when-let* ((command (car (split-string (string-trim (format "%s" (plist-get step :run)))))))
                  (file-name-nondirectory command)))
          ('uses (format "%s" (plist-get step :uses)))
          ('agent (format "%s" (plist-get step :agent)))
          ('elisp "elisp")
          ('ask "ask"))
        (format "step %d" (1+ index)))))

(defun agent-workflow--pane-log-words (run event data)
  "EVENT of RUN with DATA in its Log:
its text, pieces (text, or (:text TEXT :face FACE)), a step's its name
first, every one's in the same column (a step's indented under its job's
read as out of line); nil if the Log leaves it out."
  (let* ((muted (lambda (text) (list :text text :face "muted")))
         (index (plist-get data :step))
         (spec (and (plist-get data :job) (agent-workflow--job-spec run (plist-get data :job))))
         (kind (and (numberp index) (plist-get (nth index (plist-get spec :steps)) :kind)))
         (name (and (numberp index) (agent-workflow--pane-log-step run data)))
         (by (format "%s" (or (plist-get data :by) "you"))))
    (cl-flet ((step (&rest pieces) (cons name pieces))
              (run-level (&rest pieces) pieces))
      (pcase event
        ;; Its job's start and end say an agent's step.
        ((and (or "step-started" "step-ended") (guard (or (eq kind 'agent) (plist-get data :agent)
                                                          (equal (plist-get data :kind) "agent"))))
         nil)
        ("step-started"
         (let ((what (format "%s" (or (plist-get data :kind) kind "run")))
               (try (plist-get data :try)))
           (step (funcall muted (concat " started"
                                        (if (member what (list "run" name)) "" (format " · %s" what))
                                        (if (and (numberp try) (> try 1)) (format " · try %d" try) ""))))))
        ("script-ended"
         (let ((exit (plist-get data :exit)))
           (if (memql exit '(0 nil))
               (step (funcall muted (if exit " exited 0" " ended")))
             (step (list :text (format " exited %s" exit) :face "error")))))
        ("step-ended"
         (let ((outcome (plist-get data :outcome)))
           (step (funcall muted (if (member outcome '(nil "done")) " fixed" (format " %s" outcome))))))
        ("step-skipped" (step (funcall muted " skipped")))
        ("fixing" (step (list :text " failed · its agent fixes it" :face "warning")))
        ("fix-script" (step (list :text " failed · its on-fail script fixes it" :face "warning")))
        ("fix-script-ended"
         (let ((exit (plist-get data :exit)))
           (if (eql exit 0)
               (step (funcall muted " fixed by its on-fail script"))
             (step (list :text (format " not fixed: its on-fail script exited %s" exit) :face "error")))))
        ("retry-from"
         (step (funcall muted " · again from ")
               (or (plist-get data :from-name) (format "step %d" (1+ (or (plist-get data :from) 0))))))
        ("job-started"
         (let ((round (plist-get data :round)))
           (run-level "started" (if (and (numberp round) (> round 1)) (funcall muted (format " · round %d" round)) ""))))
        ("job-skipped"
         (run-level "skipped" (if (plist-get data :if)
                                  (funcall muted (format " · if: %s" (string-trim (format "%s" (plist-get data :if)))))
                                "")))
        ("job-done"
         (let ((outcome (plist-get data :outcome)))
           (run-level "done"
                      (if (and outcome (not (equal outcome "done"))) (funcall muted " · ") "")
                      (if (and outcome (not (equal outcome "done"))) (format "%s" outcome) "")
                      (if (plist-get data :accepted) (funcall muted " · accepted as it is") ""))))
        ("run-started"
         (run-level "started" (funcall muted " with ") (format "%s" (plist-get data :workflow))
                    (funcall muted (format " · by %s" by))))
        ("run-done" (run-level (list :text "run done" :face "success")))
        ("merged"
         (if (plist-get data :empty)
             (run-level (funcall muted "nothing to merge: no commit"))
           (run-level (funcall muted "merged into ") (format "%s" (plist-get data :into))
                      (if (plist-get data :already) (funcall muted " · it was") ""))))
        ("branch-deleted"
         (run-level (funcall muted (if (plist-get data :empty)
                                       "its branch deleted · no commit"
                                     (format "its branch deleted · merged into %s" (plist-get data :into))))))
        ((or "worktree-removed" "issue-changed")
         (run-level (funcall muted (agent-workflow--log-what (agent-workflow-run-issue run) event data 'none))))
        ("waiting"
         (run-level (concat "waits for you: "
                            (let ((why (or (plist-get data :why) ""))
                                  (job (plist-get data :job)))
                              (if (and job (string-prefix-p (concat job ": ") why))
                                  (substring why (+ (length job) 2))
                                why)))))
        (_ (when-let* ((what (agent-workflow--log-what (agent-workflow-run-issue run) event data 'none)))
             (run-level what)))))))

(defun agent-workflow--pane-log-took (event data time job)
  "How long what EVENT (with DATA, at TIME, of JOB)
ends took, its Log's line says at its end: a script, since its step
started; a fix, since its agent or script began it; a job, since it
started; the run, since its Log's first line.  Nil for one that ends
nothing.  In the pane's buffer."
  (let* ((times (and job (gethash job agent-workflow--pane-times)))
         (step (and (numberp (plist-get data :step)) (alist-get (plist-get data :step) (plist-get times :steps))))
         (since (pcase event
                  ("script-ended" (plist-get step :started))
                  ("step-ended" (plist-get step :fixing))
                  ("fix-script-ended" (plist-get times :fix-started))
                  ("job-done" (plist-get times :started))
                  ((or "run-done" "cancelled" "failed") (car agent-workflow--pane-log-span)))))
    (and since (agent-ui-format-duration (round (max 0 (- time since)))))))

(defun agent-workflow--pane-log-line (run event data time)
  "EVENT of RUN with DATA at TIME (seconds)
as a line of its pane's Log, in columns (see above); nil if it says
nothing there.  In the pane's buffer: its jobs' times
`agent-workflow--pane-times', its span (variable
`agent-workflow--pane-log-span')."
  (when-let* ((words (agent-workflow--pane-log-words run event data)))
    (pcase-let* ((`(,glyph ,face) (agent-workflow--pane-log-mark event data))
                 (job (if (equal event "rerun")
                          ;; Sent back: the job it's sent to, by the one sending it.
                          (or (cadr (split-string (or (plist-get data :edge) "") ">")) (plist-get data :job))
                        (plist-get data :job)))
                 (took (agent-workflow--pane-log-took event data time job))
                 ;; One line, its newlines spaces.
                 (pieces (mapcar (lambda (piece)
                                   (if (stringp piece)
                                       (replace-regexp-in-string "[\n\r]+" " " piece)
                                     (plist-put (copy-sequence piece) :text
                                                (replace-regexp-in-string "[\n\r]+" " " (plist-get piece :text)))))
                                 (seq-remove (lambda (piece) (equal piece "")) words))))
      (append (list :time (format-time-string "%H:%M" time) :mark glyph :mark-face face
                    ;; Text alone: in its level's colour (run cancelled, red).
                    :text (if (and (= (length pieces) 1) (stringp (car pieces))) (car pieces) pieces))
              (and job (list :source (format "%s" job)))
              (and took (list :right took))
              (pcase face ("error" (list :level "error")) ("warning" (list :level "warning")))))))

(defun agent-workflow--pane-log-lines (run event data time)
  "EVENT of RUN with DATA at TIME (seconds) as lines of its pane's Log:
its line (`agent-workflow--pane-log-line'), after a pause if one came
since the last (`agent-workflow--pane-log-gap'); none if it says nothing
there.  Its span noted.  In the pane's buffer."
  (when-let* ((line (agent-workflow--pane-log-line run event data time)))
    (let ((last (cdr agent-workflow--pane-log-span)))
      (setq agent-workflow--pane-log-span (cons (or (car agent-workflow--pane-log-span) time) time))
      (append (and last (>= (- time last) agent-workflow--pane-log-gap)
                   (list (list :gap (agent-ui-format-duration (* 60 (round (- time last) 60))))))
              (list line)))))

(defun agent-workflow--pane-log-span ()
  "The pane's Log's span, at its counts line's end:
16:22 – 17:24 · 1h 2m (16:22 alone within a minute); nil before its
first line.  In the pane's buffer."
  (when-let* ((span agent-workflow--pane-log-span))
    (let ((first (format-time-string "%H:%M" (car span)))
          (last (format-time-string "%H:%M" (cdr span))))
      (if (equal first last)
          first
        (format "%s – %s · %s" first last (agent-ui-format-duration (round (- (cdr span) (car span)))))))))


(defun agent-workflow--pane-round (event data time)
  "EVENT of the pane's run, with DATA, at TIME (seconds):
its jobs' rounds noted (`agent-workflow--pane-rounds').  A round started
again before its end (sent back, replaced): replaced; the run over,
cancelled: every round running ended."
  (let ((job (plist-get data :job)))
    (cl-flet ((close (round outcome)
                (unless (plist-get round :end)
                  (plist-put round :end time)
                  (plist-put round :outcome outcome))))
      (pcase event
        ("job-started"
         (dolist (round agent-workflow--pane-rounds)
           (when (equal (plist-get round :job) job) (close round "replaced")))
         (setq agent-workflow--pane-rounds
               (append agent-workflow--pane-rounds
                       (list (list :job job :round (or (plist-get data :round) 1) :start time :end nil)))))
        ("job-done"
         (when-let* ((round (seq-find (lambda (round) (and (equal (plist-get round :job) job)
                                                           (not (plist-get round :end))))
                                      agent-workflow--pane-rounds)))
           (close round (or (plist-get data :outcome) "done"))))
        ;; Its step ended, saying an outcome: kept on its round, said if
        ;; it's closed by its sending the work back.
        ("step-ended"
         (when-let* ((outcome (plist-get data :outcome))
                     (round (seq-find (lambda (round) (and (equal (plist-get round :job) job)
                                                           (not (plist-get round :end))))
                                      agent-workflow--pane-rounds)))
           (plist-put round :said outcome)))
        ;; Sent back: each job replaced its round closed, the one sending it
        ;; back with its outcome (review → changes), the others replaced.
        ("went-back"
         (let ((by (plist-get data :by)))
           (dolist (name (append (plist-get data :replaced) nil))
             (dolist (round agent-workflow--pane-rounds)
               (when (equal (plist-get round :job) name)
                 (close round (or (and (equal name by) (plist-get round :said)) "replaced")))))))
        ((or "run-done" "cancelled" "failed")
         (dolist (round agent-workflow--pane-rounds)
           (close round (if (equal event "run-done") "done" event))))))))

(defun agent-workflow--pane-job-rounds (job)
  "JOB's rounds as its line unfolds to them (Markdown), nil before its first.

JOB's rounds as its line in the checklist unfolds to them (Markdown, RET
on it), nil before its first: when each started and ended (its clock's,
to the second), how long it took (to the millisecond, as the checklist
times it), how it ended other than done (changes, replaced, cancelled,
failed; running while it runs).  One round, its line alone; several, a
list, each named."
  (let ((rounds (seq-filter (lambda (round) (equal (plist-get round :job) job))
                            agent-workflow--pane-rounds)))
    (cl-flet ((line (round)
                (let* ((start (plist-get round :start))
                       (end (plist-get round :end))
                       (outcome (plist-get round :outcome)))
                  (string-join
                   (delq nil (list (concat (format-time-string "%H:%M:%S" start) " – "
                                           (if end (format-time-string "%H:%M:%S" end) "…"))
                                   (and end (agent-ui-format-time-taken (max 0 (- end start))))
                                   (cond ((null end) "running")
                                         ((and outcome (not (equal outcome "done"))) outcome))))
                   " · "))))
      (cond ((null rounds) nil)
            ((null (cdr rounds)) (line (car rounds)))
            (t (mapconcat (lambda (round)
                            (format "- Round %s: %s" (or (plist-get round :round) "?") (line round)))
                          rounds "\n"))))))

(defun agent-workflow--pane-verdict (text)
  "TEXT's verdict, the line a note is in the feed:
its first line (its bold, a list's dash dropped), else its first
sentence, 80 characters at most."
  (let* ((line (string-trim (replace-regexp-in-string
                             "\\*\\*\\|`" "" (replace-regexp-in-string "\\`[-*] " ""
                                                                     (car (split-string (string-trim text) "\n"))))))
         (line (if (and (> (length line) 80)
                        (string-match "\\`\\(.+?[.!?]\\)\\(?:\\s-\\|\\'\\)" line))
                   (match-string 1 line)
                 line)))
    (agent-ui-truncate line 80)))

(defun agent-workflow--pane-note-name (note)
  "NOTE's job, its round past 1 said, a fix's what (fixing watch · try 2):
its name in the feed."
  (let ((round (plist-get note :round))
        (what (plist-get note :what)))
    (concat (plist-get note :job) (if (and (numberp round) (> round 1)) (format " · round %d" round) "")
            (if (and what (string-prefix-p "fixing " what)) (concat " · " what) ""))))

(defun agent-workflow--pane-notes-element (&optional open)
  "The pane's agents' notes as a feed (nil before the first):
a line each, its job (its round past 1, a fix's try), its time, its
outcome (not done, nor what its verdict starts with), its verdict
\(`agent-workflow--pane-verdict'); RET on it unfolds it whole, folded
until then (OPEN, the names of those unfolded)."
  (when agent-workflow--pane-notes
    (let ((seen nil))
      (list :id "notes" :type "steps" :close :false :open open
            :steps (mapcar (lambda (note)
                             (let* ((name (agent-workflow--pane-note-name note))
                                    (name (if (member name seen)
                                              (format "%s (%d)" name (1+ (seq-count (lambda (s) (string-prefix-p name s)) seen)))
                                            name))
                                    (outcome (plist-get note :outcome))
                                    (verdict (agent-workflow--pane-verdict (plist-get note :text))))
                               (push name seen)
                               (list :name name :status "done" :body (plist-get note :text)
                                     :detail (concat (format-time-string "%H:%M" (plist-get note :time)) " · "
                                                     ;; Its outcome, unless its verdict says it first.
                                                     (if (and outcome (not (equal outcome "done"))
                                                              (not (string-prefix-p (downcase outcome) (downcase verdict))))
                                                         (concat outcome " · ")
                                                       "")
                                                     verdict))))
                           agent-workflow--pane-notes)))))

;; ====== WHAT IT SHOWS ======

(defun agent-workflow--pane-short (commit)
  "COMMIT (a hash) shortened, as git shows it."
  (substring commit 0 (min 7 (length commit))))

(defun agent-workflow--pane-git-title (where)
  "WHERE (`agent-workflow-run-where')'s branch, its box's title.
⎇ BRANCH; in your checkout, ⎇ BRANCH · your checkout; nil if it has
none yet."
  (when-let* ((branch (plist-get where :branch)))
    (concat "⎇ " branch (if (plist-get where :checkout) " · your checkout" ""))))

(defun agent-workflow--pane-git-route (where)
  "WHERE (`agent-workflow-run-where')'s branch's way, under its title.
Where it started → what it merges into (merged, deleted once it is), its
worktree removed; in your checkout, where it started, its commits, what
isn't committed; a reading job's snapshot a line each; nil if it has no
branch yet."
  (when (plist-get where :branch)
    (let ((base (plist-get where :base))
          (into (plist-get where :into)))
      (concat (cond ((plist-get where :checkout)
                     ;; Your checkout: no branch of its own, nothing merged.
                     (let ((own (or (plist-get where :own) 0))
                           ;; Not committed: yours or its agent's at work,
                           ;; not told apart: counted, not listed as its.
                           (loose (or (plist-get where :uncommitted) 0)))
                       (string-join
                        (delq nil (list (and base (format "from %s" (agent-workflow--pane-short (plist-get base :commit))))
                                        (and (> own 0) (format "%d commit%s of its" own (if (= own 1) "" "s")))
                                        (and (> loose 0) (format "%d not committed" loose))
                                        (and (= own 0) (= loose 0) "no commit of its own, nothing changed")))
                        " · ")))
                    ((and (plist-get where :deleted) (plist-get where :empty)) "no commit · deleted")
                    ((plist-get where :deleted) (format "deleted, merged into %s" into))
                    ((plist-get where :merged) (format "merged into %s" into))
                    (base (format "from %s@%s → into %s" (or (plist-get base :branch) "HEAD")
                                  (agent-workflow--pane-short (plist-get base :commit)) into))
                    (t (format "→ into %s" into)))
              (if (or (plist-get where :worktree) (plist-get where :deleted) (plist-get where :checkout))
                  ""
                " · its worktree removed")
              (mapconcat (lambda (snapshot)
                           (format "\n%s reads its snapshot at %s" (nth 0 snapshot)
                                   (agent-workflow--pane-short (or (nth 2 snapshot) ""))))
                         (plist-get where :snapshots) "")))))

(defun agent-workflow--pane-boxed (id title &rest children)
  "A box: a panel ID, TITLE in its border, CHILDREN (nil left out) in it."
  (list :id id :type "panel" :title title :children (delq nil children)))

(defun agent-workflow--pane-git (run where)
  "RUN's WHERE (`agent-workflow-run-where')
as the elements of its branch's box, each nil if it isn't shown, those
listing something with a caption (3 commits, 12 files changed, as a log's
counts), in this order: git (its branch's way, buttons opening its
worktree, magit; in your checkout, magit alone: its worktree is your
project), commits (its latest, a line each: RET shows one), changes (its
files changed since it started: RET opens one), removal (its worktree
removed by itself soon, counted down: Keep worktree), where-note (its base
branch's commits its merge takes too)."
  (let* ((line (agent-workflow--pane-git-route where))
         (worktree (plist-get where :worktree))
         (files (plist-get where :files))
         (commits (plist-get where :commits))
         (base (plist-get where :base))
         (with (or (plist-get where :with) 0)))
    (list (and line
               (append (list :id "git" :type "text" :face "muted" :text line)
                       (when worktree
                         ;; Its own (`agent-workflow--pane-answer'): hovered, what they open.
                         (list :actions (if (plist-get where :checkout)
                                            '((:label "Magit" :prompt "magit" :help "magit on your checkout"))
                                          (append
                                           '((:label "Worktree" :prompt "worktree" :help "open its worktree")
                                             (:label "Magit" :prompt "magit" :help "magit on its worktree"))
                                           ;; Over (cancelled, failed, kept), it left: removed, asked first.
                                           (and run (memq (agent-workflow-run-state run) agent-workflow--ended)
                                                '((:label "Remove worktree" :prompt "remove"
                                                   :help "remove its worktree (asked first: what goes, what's kept)")))))))))
          ;; A line each (its subject cut), RET or a click opening it.
          (and commits
               (list :id "commits" :type "table" :columns '("" "") :nowrap t
                     ;; How many, as a log's counts (its own may be more than shown).
                     :caption (let ((all (max (or (plist-get where :own) 0) (length commits))))
                                (if (> all (length commits))
                                    (format "%d commits, the last %d" all (length commits))
                                  (format "%d commit%s" all (if (= all 1) "" "s"))))
                     :rows (mapcar (lambda (commit) (list (nth 0 commit) (or (nth 1 commit) ""))) commits)
                     ;; Its own (`agent-workflow--pane-answer'): {0} its hash.
                     :row-open '(:prompt "{0}" :help "show this commit")))
          ;; Its worktree gone (merged, deleted): its files from its commits,
          ;; opened in your checkout.
          (and files
               (list :id "changes" :type "files"
                     :caption (let ((uncommitted (cl-count-if (lambda (file) (plist-get file :uncommitted)) files)))
                                (concat (format "%d file%s changed" (length files) (if (= (length files) 1) "" "s"))
                                        (if (> uncommitted 0) (format " · %d not committed" uncommitted) "")))
                     :dir (or worktree (and run (file-name-as-directory (agent-workflow-run-project run))))
                     :tree (if (> (length files) 12) t :false)
                     :files (mapcar (lambda (file)
                                      (append (list :path (plist-get file :path)
                                                    :status (symbol-name (plist-get file :status)))
                                              (and (plist-get file :added) (list :added (plist-get file :added)))
                                              (and (plist-get file :removed) (list :removed (plist-get file :removed)))
                                              (and (plist-get file :uncommitted) (list :note "not committed"))))
                                    files)))
          ;; Its worktree removed by itself soon: counted down, Keep stopping it.
          (when-let* ((when (and run worktree (agent-workflow-worktree-removal-time run))))
            (list :id "removal" :type "countdown" :label "Its worktree removed in" :until when :warn 10
                  :actions '((:label "Keep worktree" :prompt "keep" :help "keep its worktree: not removed by itself"))))
          (and (> with 0) (not (plist-get where :merged))
               (list :id "where-note" :type "text" :face "warning"
                     :text (format "Started from %s, not %s: its %d %s not in %s %s merged too."
                                   (plist-get base :branch) (plist-get where :into) with
                                   (if (= with 1) "commit" "commits") (plist-get where :into)
                                   (if (= with 1) "is" "are")))))))

(defun agent-workflow--pane-money (dollars)
  "DOLLARS as the header says them: $15, $1.24."
  (if (and (numberp dollars) (= dollars (truncate dollars)))
      (format "$%d" (truncate dollars))
    (format "$%.2f" (or dollars 0))))

(defun agent-workflow--pane-state (run)
  "RUN's state as its header's first tile:
\(VALUE FACE), its mark and state alone (what it's at, waits for or ended
by are below: its checklist, Needs you, its Log; a line more grew its
tile), the colour of its state: running accent (blue, as its graph's
running jobs), needs you warning, done success, failed error, queued and
cancelled muted."
  (pcase (agent-workflow-run-state run)
    ('waiting (list "◆ needs you" "warning"))
    ('queued (list "○ queued" "muted"))
    ('done (list "✓ done" "success"))
    ('cancelled (list "✗ cancelled" "muted"))
    ('failed (list "✗ failed" "error"))
    (_ (list "● running" "accent"))))

(defun agent-workflow--pane-figures (run)
  "RUN's header as tiles:
its state, its time, what it spent and its tokens (each against its
budget, if it has one; tokens only if it has a budget of them or spent
some), its jobs done."
  (let* ((spent (agent-workflow-run-spent-now run))
         (budget (agent-workflow-run-budget run))
         (cost (or (plist-get spent :cost) 0))
         (tokens (or (plist-get spent :tokens) 0))
         (jobs (agent-workflow-run-jobs run)))
    (pcase-let ((`(,value ,face) (agent-workflow--pane-state run)))
      (delq nil
            (list (list :label "State" :value value :good "none" :face face)
                  (append (list :label "Time" :value (agent-ui-format-duration (plist-get spent :time)) :good "none")
                          (and (plist-get budget :time)
                               (list :change (concat "of " (agent-ui-format-duration (plist-get budget :time))))))
                  ;; An agent's cost not known (it reports none): +.
                  (append (list :label "Cost" :good "none"
                                :value (concat (agent-workflow--pane-money cost)
                                               (if (plist-get spent :cost-unknown) "+" "")))
                          (and (plist-get budget :cost)
                               (list :change (concat "of " (agent-workflow--pane-money (plist-get budget :cost))))))
                  (and (or (plist-get budget :tokens) (> tokens 0))
                       (append (list :label "Tokens" :value (agent-ui-format-compact tokens) :good "none")
                               (and (plist-get budget :tokens)
                                    (list :change (concat "of " (agent-ui-format-compact (plist-get budget :tokens)))))))
                  (list :label "Jobs" :good "none"
                        :value (format "%d / %d" (cl-count-if (lambda (job) (memq (plist-get (cdr job) :status) '(done skipped)))
                                                              jobs)
                                       (length jobs))
                        :change "done"))))))

(defun agent-workflow--pane-inputs (run)
  "RUN's inputs, over its header's tiles: a list, an input a line, or nil.

RUN's inputs (a workflow's own run given some), over its header's tiles,
nil if it has none: a list under its caption, inputs, an input a line,
its name then its value whole (a long one wrapped in its column, its
lines joined by ⏎), empty (empty)."
  (when-let* ((inputs (agent-workflow-run-inputs run)))
    (list :id "inputs" :type "table" :caption "inputs" :columns '("" "")
          :rows (mapcar (lambda (input)
                          (list (car input) (if (string-empty-p (cdr input)) "(empty)" (cdr input))))
                        inputs))))

(defun agent-workflow--pane-header (run)
  "RUN, above its sections:
its issue's title (a ticket's run; its name, ISSUE · WORKFLOW, not: its
tab and buffer say it; a workflow's own run, its inputs over it:
`agent-workflow--pane-inputs'), then its state, time, spending and
jobs as tiles
\(`agent-workflow--pane-figures'); under them, while it isn't over, Cancel
\(asked first: `agent-workflow-cancel-asked'), once it's over, Close (its
pane closed, as q: `agent-workflow--pane-close')."
  (append
   ;; At the pane's top, under its empty top line.
   (list :id "run" :type "stats")
   ;; Its name (ISSUE · WORKFLOW) its tab's, its buffer's: not again.  A
   ;; ticket's run, its issue's title, said nowhere else.
   (when-let* (((agent-workflow-run-ticket-p run))
               (title (plist-get (agent-workflow-run-info run) :title))
               ((not (string-blank-p title))))
     (list :title title))
   (list :figures (agent-workflow--pane-figures run))
   ;; Its own (`agent-workflow--pane-answer').
   (list :actions (if (memq (agent-workflow-run-state run) agent-workflow--ended)
                      '((:label "Close" :prompt "close" :help "close this pane, as q: the run's over, nothing stops"))
                    '((:label "Cancel" :prompt "cancel" :help "cancel the run (asked first)"))))))

(defun agent-workflow--pane-step-name (step)
  "STEP of a job (a plist), as its checklist names it:
its name, else what it does (`agent-workflow--pane-step-does')."
  (or (plist-get step :name) (agent-workflow--pane-step-does step)))

(defun agent-workflow--pane-step-does (step)
  "What STEP of a job (a plist) does, in a few words."
  (pcase (plist-get step :kind)
    ('agent (format "agent: %s" (plist-get step :agent)))
    ('run (format "run: %s" (agent-ui-truncate
                             (car (split-string (string-trim (format "%s" (plist-get step :run))) "\n"))
                             40)))
    ('elisp "elisp")
    ('uses (format "uses: %s" (plist-get step :uses)))
    ('ask (format "ask: %s" (agent-ui-truncate (format "%s" (plist-get step :ask)) 40)))
    (_ "a step")))

(defun agent-workflow--pane-status (status)
  "A job's STATUS as a checklist's: waiting for you, ◆;
cancelled (its run over), as skipped (–, grey: no spinner), its detail
saying it."
  (pcase status
    ('running "running") ('waiting "waiting") ('done "done") ((or 'skipped 'cancelled) "skipped") ('failed "failed")
    (_ "pending")))

(defun agent-workflow--pane-timed (item times status)
  "ITEM, a checklist's step, with its TIMES (:started :ended)
for STATUS (its checklist's): its start while it runs, how long it took
once done."
  (let ((started (plist-get times :started))
        (ended (plist-get times :ended)))
    (cond ((and started (member status '("running" "waiting"))) (append item (list :started started)))
          ((and started ended (equal status "done")) (append item (list :seconds (max 0 (- ended started)))))
          (t item))))

(defun agent-workflow--pane-job (run job state)
  "JOB of RUN in STATE as a step of its checklist, its steps under it."
  (let* ((spec (agent-workflow--job-spec run job))
         (steps (plist-get spec :steps))
         (status (plist-get state :status))
         (index (or (plist-get state :step) 0))
         (times (gethash job agent-workflow--pane-times))
         (agent (seq-find (lambda (step) (eq (plist-get step :kind) 'agent)) steps))
         ;; Asking you, no agent: ask, and what you picked once you did.
         (asks (and (not agent) (seq-find (lambda (step) (eq (plist-get step :kind) 'ask)) steps)))
         (tries (alist-get index (plist-get state :tries)))
         (outcome (plist-get state :outcome))
         ;; Its next agent step waiting for a free one: not running (no
         ;; spinner, not timed), saying why.
         (pooled (and (eq status 'running) (plist-get state :pool)))
         ;; A step that failed, its agent fixing it: who, and its try.
         (fixing (and (memq status '(running waiting)) (plist-get state :retry)
                      (agent-workflow--pane-fixing run job state)))
         (model (and agent (agent-workflow--pane-job-model job state)))
         (detail (string-join
                  (delq nil (list (when-let* (((eq status 'skipped))
                                              (conditions (agent-workflow--conditions-text job spec)))
                                    (format "its if: %s" conditions))
                                  (and agent (not (eq status 'skipped))
                                       (concat "agent " (plist-get agent :agent) (if model (format " (%s)" model) "")))
                                  (and asks (not (eq status 'skipped))
                                       (if (and (eq status 'done) (plist-get state :answer))
                                           (format "ask · %s" (string-join (plist-get state :answer) ", "))
                                         "ask"))
                                  (and (numberp (plist-get state :round)) (> (plist-get state :round) 1)
                                       (format "round %d" (plist-get state :round)))
                                  ;; One step: its fixing said on its job's line; several, fixing
                                  ;; there, who and its try on its step's.
                                  (and fixing (if (cdr steps) "fixing" fixing))
                                  ;; Its tries count the one running: a second, said.
                                  (and (not fixing) (numberp tries) (> tries 1) (memq status '(running waiting))
                                       (format "try %d" tries))
                                  (and (eq status 'done) outcome (not (equal outcome "done")) outcome)
                                  ;; What it left on the branch.
                                  (and (eq status 'done)
                                       (if (agent-workflow--uses-merge-p spec)
                                           (if (plist-get (agent-workflow-run-where run) :empty) "nothing to merge" "merged")
                                         (and (agent-workflow--job-edits-p run job)
                                              (plist-get state :start-commit)
                                              (equal (plist-get state :start-commit) (plist-get state :end-commit))
                                              "no commit")))
                                  (and (eq status 'waiting) "needs you")
                                  (and (eq status 'cancelled) "cancelled")
                                  (and (or (eq status 'pending) pooled) (plist-get state :why)
                                       (format "waits: %s" (plist-get state :why)))))
                  " · "))
         (mapped (if pooled "pending" (agent-workflow--pane-status status)))
         (item (list :name job :status mapped))
         (rounds (agent-workflow--pane-job-rounds job)))
    (unless (string-empty-p detail)
      (setq item (append item (list :detail detail))))
    ;; What its rounds were, unfolding (RET): when, how long, how ended.
    (when rounds
      (setq item (append item (list :body rounds))))
    (setq item (agent-workflow--pane-timed item times mapped))
    (if (not (cdr steps))
        item
      (append item
              (list :steps
                    (cl-loop for step in steps for i from 0
                             collect (let* ((fixed (and fixing (= i index)))
                                            (sub (cond ((memq status '(done skipped)) (if (eq status 'done) "done" "skipped"))
                                                       ;; Being fixed: it failed.
                                                       (fixed "failed")
                                                       ((memq status '(running waiting failed))
                                                        (cond ((< i index) "done")
                                                              ((and (= i index) pooled) "pending")
                                                              ((= i index) (symbol-name status))
                                                              (t "pending")))
                                                       ;; Its run cancelled: those it didn't end, grey.
                                                       ((eq status 'cancelled) (if (< i index) "done" "skipped"))
                                                       (t "pending")))
                                            (does (and (plist-get step :name) (agent-workflow--pane-step-does step))))
                                       (agent-workflow--pane-timed
                                        (append (list :name (agent-workflow--pane-step-name step) :status sub)
                                                ;; Named: what it does after it; being fixed, who fixes
                                                ;; it and its try.
                                                (and (or does fixed)
                                                     (list :detail (string-join (delq nil (list does (and fixed fixing)))
                                                                                " · "))))
                                        (alist-get i (plist-get times :steps)) sub))))))))

(defun agent-workflow--pane-job-model (job state)
  "The model JOB's agent runs on (STATE its job's), as its line says it:
its agent's session's while it's there (`agent-workflow--agent-runs-on'),
else as its journal last said it (`agent-workflow--pane-models'); nil
if neither knows."
  (or (when-let* ((agent (plist-get state :agent))
                  ((agent-workflow-agent-p agent))
                  ((buffer-live-p (agent-workflow-agent-buffer agent))))
        (plist-get (agent-workflow--agent-runs-on agent) :model))
      (alist-get job agent-workflow--pane-models nil nil #'equal)))

(defun agent-workflow--pane-fixing (run job state)
  "JOB of RUN in STATE, its step :retry failed and its agent fixing it:
who fixes it and its try, as its step's detail says them (ci fixing it ·
try 1 of 6: its try that failed, of all it may have)."
  (let* ((index (plist-get state :retry))
         (step (nth index (plist-get (agent-workflow--job-spec run job) :steps)))
         (agent (plist-get state :agent))
         (who (or (and (plist-get state :fix-script) "its on-fail script")
                  (and agent (agent-workflow-agent-p agent) (agent-workflow-agent-definition agent))
                  (plist-get step :on-fail)
                  "its agent"))
         (tries (or (alist-get index (plist-get state :tries)) 1)))
    (if (plist-get state :resolving)
        ;; A merge's conflicts: its retries not counted.
        (format "%s resolving its conflicts" who)
      (format "%s fixing it · try %d of %d" who tries (1+ (or (plist-get step :retries) 0))))))

(defun agent-workflow--pane-graph (run)
  "RUN's jobs as a graph, beside its checklist in its jobs' box:
each a node, marked and coloured by its state (its round past 1 said), an
arrow from each job to those needing it."
  (let ((specs (plist-get (agent-workflow-run-workflow run) :jobs)))
    (list :id "graph" :type "graph"
          :nodes (mapcar (lambda (job)
                           (let* ((state (cdr job))
                                  (status (plist-get state :status))
                                  (round (plist-get state :round)))
                             (append
                              (list :id (car job)
                                    :label (concat (car job) " "
                                                   (pcase status
                                                     ('done "✓") ('running "●") ('waiting "◆")
                                                     ('skipped "–") ('failed "✗") ('cancelled "⊘") (_ "○"))
                                                   (if (and (numberp round) (> round 1)) (format " r%d" round) "")))
                              (pcase status
                                ('done '(:status "ok")) ('running '(:status "active"))
                                ('waiting '(:status "warning")) ('failed '(:status "error"))))))
                         (agent-workflow-run-jobs run))
          :edges (cl-loop for (job . spec) in specs
                          append (mapcar (lambda (need) (list need job)) (plist-get spec :needs))))))

(defun agent-workflow--pane-jobs (run)
  "RUN's checklist: its jobs, in its jobs' box (its count its title's).
Each unfolds to its rounds (RET on it), those you unfolded kept so as
it's drawn again.  Finished, it stays (its pane with it)."
  (let ((open (and (derived-mode-p 'agent-ui-canvas-mode)
                   (agent-workflow--pane-has-p (current-buffer) "jobs-box" "run")
                   (plist-get (agent-ui-get "jobs" :canvas (current-buffer) :section "run") :open))))
    (append (list :id "jobs" :type "steps" :close :false
                  :steps (mapcar (lambda (job) (agent-workflow--pane-job run (car job) (cdr job)))
                                 (agent-workflow-run-jobs run)))
            (and open (list :open open)))))

(defun agent-workflow--pane-jobs-title (run &optional asking)
  "RUN's jobs' box's title: Jobs, how many, how many done; who needs you.
Jobs · 3, none done; Jobs · 1 of 3 done; Jobs · 3 done; ASKING (a job):
Jobs · 3 · ◆ build needs you."
  (let ((all (length (agent-workflow-run-jobs run)))
        (done (cl-count-if (lambda (job) (eq (plist-get (cdr job) :status) 'done))
                           (agent-workflow-run-jobs run))))
    (concat (cond ((= done 0) (format "Jobs · %d" all))
                  ((= done all) (format "Jobs · %d done" all))
                  (t (format "Jobs · %d of %d done" done all)))
            (if asking (format " · ◆ %s needs you" asking) ""))))

(defun agent-workflow--pane-asking-id (job)
  "The id of JOB's live box with what it asks you under it: asking-JOB."
  (concat "asking-" (string-remove-prefix "now-" (agent-workflow--pane-box-id job))))

(defun agent-workflow--pane-jobs-box (run &optional asks boxes asking)
  "RUN's jobs in a box (`agent-workflow--pane-jobs-title' its title, ASKING:
the job it asks you of).

RUN's jobs in a box (`agent-workflow--pane-jobs-title' its title, ASKING:
the job it asks you of): its checklist and its graph side by side, each
half its width (one under the other where it's too narrow), then BOXES
\(its jobs at work, live: (JOB . BOX) each); a line between each.  ASKS
\(what it asks you) right under ASKING's box, no line between
them (what its agent asks, part of what it's at: asking-JOB, a panel of
both); else last (the run's own question, of a job at work on nothing)."
  (let* ((under (and asks (assoc asking boxes)))
         (boxes (mapcar (lambda (box)
                          (if (eq box under)
                              (list :id (agent-workflow--pane-asking-id (car box)) :type "panel" :border :false
                                    :children (cons (cdr box) asks))
                            (cdr box)))
                        boxes)))
    (append (apply #'agent-workflow--pane-boxed
                   "jobs-box" (agent-workflow--pane-jobs-title run asking)
                   (append (list (list :id "jobs-row" :type "panel" :layout "row" :border :false :min-width 20
                                       :children (list (agent-workflow--pane-jobs run) (agent-workflow--pane-graph run))))
                           boxes
                           (and (not under) asks)))
            (list :dividers t))))

(defun agent-workflow--pane-show-jobs-box (run pane asks)
  "RUN's jobs' box shown in PANE: its live boxes last, ASKS under its job's.
ASKS what it asks you (`agent-workflow--pane-needs'), placed by
`agent-workflow--pane-jobs-box'; its live boxes
\(`agent-workflow--pane-boxes-of') noted, each drawn again in its place as
it changes (`agent-workflow--pane-show-boxes').  A pane drawn before: its
live boxes on their own gone."
  (with-current-buffer pane
    (let ((boxes (agent-workflow--pane-boxes-of run)))
      (dolist (id (agent-workflow--pane-ids pane "run"))
        (when (string-prefix-p "now-" id)
          (agent-ui-remove id :canvas pane :section "run")))
      (agent-ui-show (agent-workflow--pane-jobs-box run asks boxes
                                                    (and asks (car agent-workflow--pane-asked)))
                     :canvas pane :section "run")
      (setq agent-workflow--pane-boxes boxes)
      (when (and boxes (not (timerp agent-workflow--pane-boxes-timer)))
        (setq agent-workflow--pane-boxes-timer (run-at-time 1 1 #'agent-workflow--pane-boxes-tick))))))

;; ====== DRAWING IT ======

(defun agent-workflow--pane-draw (run &optional made)
  "RUN's pane drawn again from RUN:
its header, its jobs and their live boxes, Needs you, Notes.  MADE: just
made (not shown while it's drawn)."
  (when-let* ((pane (agent-workflow--pane-live run)))
    (with-current-buffer pane
      (agent-workflow--pane-draw-in run pane made))))

(defun agent-workflow--pane-branch (run where)
  "RUN's WHERE (`agent-workflow-run-where') as a box under its header.
Titled with its branch (`agent-workflow--pane-git-title'): its way and its
buttons, its commits and its files changed side by side (one under the
other where it's too narrow), its worktree's removal, its base's note
\(`agent-workflow--pane-git'); nil while it has no branch."
  (when-let* ((title (agent-workflow--pane-git-title where)))
    (pcase-let ((`(,git ,commits ,changes ,removal ,note) (agent-workflow--pane-git run where)))
      (agent-workflow--pane-boxed
       "branch" title git
       (if (and commits changes)
           (list :id "branch-row" :type "panel" :layout "row" :border :false :min-width 28
                 :children (list commits changes))
         (or commits changes))
       removal note))))

(defun agent-workflow--pane-show-where (run pane)
  "RUN's branch's box under its header in PANE (`agent-workflow--pane-branch').
Shown, or removed once it has none."
  ;; A pane drawn before: its git's elements on their own, its worktree's row.
  (dolist (id '("where" "git" "commits" "changes" "removal" "where-note"))
    (when (agent-workflow--pane-has-p pane id)
      (agent-ui-remove id :canvas pane)))
  (if-let* ((box (agent-workflow--pane-branch run (agent-workflow-run-where run))))
      (agent-ui-show box :canvas pane)
    (when (agent-workflow--pane-has-p pane "branch")
      (agent-ui-remove "branch" :canvas pane))))

(defun agent-workflow--pane-where-tick ()
  "Where the work of each run not over with a pane is looked at again.
Its pane's look (`agent-workflow--pane-look') while a window shows it;
in none, nothing read, looked at once one does
\(`agent-workflow--pane-shown-h').  Stopped once there's none."
  (let ((any nil))
    (dolist (run agent-workflow--runs)
      (when-let* (((not (memq (agent-workflow-run-state run) agent-workflow--ended)))
                  (pane (agent-workflow--pane-live run)))
        (setq any t)
        (if (get-buffer-window pane 'visible)
            (with-demoted-errors "agent workflow's pane: %S"
              (agent-workflow--pane-look run pane))
          (with-current-buffer pane
            (setq agent-workflow--pane-where-stale t)))))
    (unless any
      (when (timerp agent-workflow--pane-where-timer)
        (cancel-timer agent-workflow--pane-where-timer))
      (setq agent-workflow--pane-where-timer nil))))

(defun agent-workflow--pane-look (run pane)
  "Where RUN's work is looked at again for its PANE, git read in the background.
PANE drawn again if it changed (a commit, files changed between its run's
events), else its header (its time, what it spent).  Read with
`agent-workflow--where-read-later': Emacs doesn't wait on git, as it would
on its ten or so commands each time."
  (with-current-buffer pane
    (setq agent-workflow--pane-where-stale nil))
  (let* ((waiting (eq (agent-workflow-run-state run) 'waiting))
         (stamp (and waiting (agent-workflow--where-stamp run))))
    (if (and stamp (equal stamp (buffer-local-value 'agent-workflow--pane-where-stamp pane)))
        ;; Waiting for you, nothing committed or staged since it was last
        ;; read: git not asked again (no agent at work on it).
        (agent-workflow--pane-show-header run pane)
      (agent-workflow--where-read-later
       run
       (lambda (where)
         (when (eq (agent-workflow--pane-live run) pane)
           (with-demoted-errors "agent workflow's pane: %S"
             (if (equal where (buffer-local-value 'agent-workflow--pane-where-shown pane))
                 (agent-workflow--pane-show-header run pane)
               (agent-workflow--pane-draw run))
             (when waiting
               (with-current-buffer pane
                 (setq agent-workflow--pane-where-stamp (agent-workflow--where-stamp-read stamp run)))))))))))

(defun agent-workflow--pane-show-header (run pane)
  "RUN's header in PANE drawn again: its time and spending, moving on."
  (let ((agent-ui-display-function #'ignore))
    (agent-ui-show (agent-workflow--pane-header run) :canvas pane)))

(defun agent-workflow--pane-shown-h (window)
  "WINDOW shows a run's pane: what passed it by in no window, done now.
Its live boxes drawn (`agent-workflow--pane-boxes-stale'), where its work
is looked at (`agent-workflow--pane-where-stale').  In the pane's
`window-buffer-change-functions'."
  (let* ((pane (window-buffer window))
         (boxes (buffer-local-value 'agent-workflow--pane-boxes-stale pane))
         (where (buffer-local-value 'agent-workflow--pane-where-stale pane)))
    (when (or boxes where)
      (with-current-buffer pane
        (setq agent-workflow--pane-boxes-stale nil
              agent-workflow--pane-where-stale nil))
      ;; Out of redisplay, which runs this hook.
      (run-at-time 0 nil (lambda ()
                           (when-let* (((buffer-live-p pane))
                                       (run (buffer-local-value 'agent-workflow--pane-run pane))
                                       ((eq (agent-workflow--pane-live run) pane)))
                             (with-demoted-errors "agent workflow's pane: %S"
                               (when boxes
                                 (agent-workflow--pane-show-boxes run pane))
                               (when (and where (not (memq (agent-workflow-run-state run) agent-workflow--ended)))
                                 (agent-workflow--pane-look run pane)))))))))

(defun agent-workflow--pane-draw-in (run pane made)
  "RUN's PANE drawn again, PANE's buffer current.
MADE: just made, nothing of it shown yet (see `agent-workflow--pane-draw')."
  (let ((agent-ui-display-function (if made #'ignore agent-ui-display-function)))
      (setq agent-workflow--pane-where-shown (agent-workflow-run-where run)
            agent-workflow--pane-where-stale nil)
      ;; A workflow's own run: what it was given, said nowhere else, over
      ;; its tiles (first shown, first in the pane).
      (when-let* ((inputs (agent-workflow--pane-inputs run)))
        (agent-ui-show inputs :canvas pane))
      (agent-ui-show (agent-workflow--pane-header run) :canvas pane)
      (agent-workflow--pane-show-where run pane)
      (unless (or (memq (agent-workflow-run-state run) agent-workflow--ended)
                  (timerp agent-workflow--pane-where-timer))
        (setq agent-workflow--pane-where-timer
              (run-at-time agent-workflow-pane-where-every agent-workflow-pane-where-every
                           #'agent-workflow--pane-where-tick)))
      ;; A pane drawn before: its graph, checklist and rounds on their own
      ;; (its rounds, a timeline, no more), its sections of its jobs' agents.
      (dolist (id '("graph" "jobs" "rounds"))
        (when (agent-workflow--pane-has-p pane id "run")
          (agent-ui-remove id :canvas pane :section "run")))
      (dolist (section (mapcar (lambda (section) (plist-get section :name)) (agent-ui-sections pane)))
        (when (string-prefix-p "job." section)
          (agent-ui-remove-section pane section)))
      (agent-workflow--pane-show-jobs-box run pane (agent-workflow--pane-needs run pane))
      (agent-ui-section pane "run" :state (pcase (agent-workflow-run-state run)
                                            ('running 'running) ('waiting 'needs-you) ('queued 'waiting)
                                            ('done 'done) ((or 'cancelled 'failed) 'failed)))
      (agent-workflow--pane-show-notes run pane)
      (agent-workflow--pane-show-boxes run pane)))

(defun agent-workflow--pane-show-notes (_run pane)
  "PANE's Notes (its agents' verdicts, a feed, each unfolding to its whole):
a box, Notes · how many, in its section once the first came, after Run
and Needs you, before Log; those you unfolded kept so."
  (let ((open (plist-get (and (agent-workflow--pane-has-p pane "notes-box" "notes")
                              (agent-ui-get "notes" :canvas pane :section "notes"))
                         :open)))
    (when-let* ((notes (agent-workflow--pane-notes-element open)))
      (unless (agent-workflow--pane-section-p pane "notes")
        (agent-ui-section pane "notes" :title "Notes" :divider nil :after (agent-workflow--pane-after-jobs)))
      ;; A pane drawn before: its notes on their own.
      (when (agent-workflow--pane-has-p pane "notes" "notes")
        (agent-ui-remove "notes" :canvas pane :section "notes"))
      (agent-ui-show (agent-workflow--pane-boxed "notes-box" (format "Notes · %d" (length (plist-get notes :steps)))
                                               notes)
                     :canvas pane :section "notes"))))

(defun agent-workflow--pane-changed (run)
  "RUN changed: its pane drawn again, if it has one.
One of `agent-workflow--run-handlers'."
  (when (agent-workflow--pane-live run)
    (with-demoted-errors "agent workflow's pane: %S"
      (agent-workflow--pane-draw run))))



(defun agent-workflow--pane-started (run shell)
  "RUN started: its pane opened, as `agent-workflow-pane-on-start' says.
In the window you're in, by default.  Unless from the SHELL, or Agent UI
is off.  One of `agent-workflow--started-handlers'."
  ;; Agent UI on (config/agent-ui.el), not its parts loaded: they come with
  ;; agent-shell, and a run may start before any session (its pane loads
  ;; them, `agent-workflow--pane-make').
  (unless (or shell (not (featurep 'agent-ui)))
    (pcase agent-workflow-pane-on-start
      ('hidden (agent-workflow-pane run))
      ((and (pred functionp) show) (funcall show run))
      (_ (agent-workflow-pane run 'here)))))


(provide 'agent-workflow-pane)

;;; agent-workflow-pane.el ends here
