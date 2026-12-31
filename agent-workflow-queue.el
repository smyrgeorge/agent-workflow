;;; agent-workflow-queue.el --- Starting runs, and the queue they wait in  -*- lexical-binding: t; -*-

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

;; Starting a run, the queue (which runs go, as the pool and their
;; limits allow) and the commands that start them.
;;
;; The commands: M-x agent-workflow-run-ticket, agent-workflow-run, their
;; issues picked as the issue list shows them.  A run itself: runs.el.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-agents)
(require 'agent-workflow-workflows)
(require 'agent-workflow-worktree)
(require 'agent-workflow-pool)
(require 'agent-workflow-tracker)
(require 'agent-workflow-trust)
(require 'agent-workflow-runs)
(require 'agent-workflow-imports)
(require 'agent-workflow-flows)

(declare-function vertico--exhibit "ext:vertico")

(declare-function agent-workflow--ensure-restored "agent-workflow-resume")
(declare-function agent-workflow--fix "agent-workflow-steps")
(declare-function agent-workflow--interrupted "agent-workflow-resume")
(declare-function agent-workflow--rebase-in "agent-workflow-steps" (run))
(declare-function agent-workflow--starting-agents "agent-workflow-place")
(declare-function agent-workflow-keep-worktree "agent-workflow-resume")
(declare-function agent-workflow-run-where "agent-workflow-where")
(declare-function agent-workflow-worktree-removal-time "agent-workflow-resume")
(defvar agent-workflow--paused)


;; ====== STARTING ONE ======

(defun agent-workflow--fitting (project info)
  "The workflows of PROJECT that fit the issue INFO:
its workflow:NAME label's (that one alone, if there's one), else those
whose for: has its type.  Their names."
  (let ((workflows (agent-workflow-workflows project)))
    (if-let* ((label (seq-find (lambda (label) (string-prefix-p "workflow:" label)) (plist-get info :labels))))
        (let ((name (string-remove-prefix "workflow:" label)))
          (cond ((not (assoc name workflows))
                 (agent-workflow--flow-refused project name)
                 (agent-workflow--refuse "%s's label %s: no such workflow (%s)" (plist-get info :id) label
                                         (agent-workflow--listed (mapcar #'car workflows))))
                ((plist-get (cdr (assoc name workflows)) :ticketless)
                 (agent-workflow--refuse "%s's label %s: %s runs without a ticket (M-x agent-workflow-run)"
                                         (plist-get info :id) label name))
                (t (list name))))
      (mapcar #'car (seq-filter (lambda (workflow) (and (not (plist-get (cdr workflow) :ticketless))
                                                        (member (plist-get info :type) (plist-get (cdr workflow) :for))))
                                workflows)))))

(defun agent-workflow--workflow-for (project info workflow)
  "The name of the workflow a run on the issue INFO of PROJECT takes:
WORKFLOW (a name), else the one that fits it (`agent-workflow--fitting').
A user error if there's no such workflow, none fits, or several do."
  (let ((workflows (agent-workflow-workflows project))
        (issue (plist-get info :id)))
    (cond
     (workflow (if (assoc workflow workflows)
                   workflow
                 (agent-workflow--flow-refused project workflow)
                 (user-error "No workflow %s (%s)" workflow (agent-workflow--listed (mapcar #'car workflows)))))
     (t (let ((fitting (agent-workflow--fitting project info)))
          (cond ((null fitting)
                 (user-error "No workflow for a %s like %s (%s): --workflow NAME" (plist-get info :type) issue
                             (agent-workflow--listed (mapcar #'car workflows))))
                ((cdr fitting)
                 (user-error "Several workflows fit %s, a %s: %s (--workflow NAME)" issue
                             (plist-get info :type) (string-join fitting ", ")))
                (t (car fitting))))))))

(defun agent-workflow--next-run-number (project issue)
  "The next run of ISSUE in PROJECT, after its folders and this Emacs's runs.
1 more than its runs' folders say, and this Emacs's runs of it.  Their
folders removed (by hand, a clean-up), the numbers of the runs still here
aren't taken again: two runs in one folder, the runs' list showing it
twice."
  (let ((dir (expand-file-name issue (agent-workflow--runs-directory project))))
    (1+ (apply #'max 0 (append (mapcar #'string-to-number
                                       (and (file-directory-p dir) (directory-files dir nil "\\`[0-9]+\\'")))
                               (delq nil (mapcar (lambda (run)
                                                   (and (equal (agent-workflow-run-issue run) issue)
                                                        (agent-workflow-run-n run)))
                                                 (agent-workflow-runs-of project))))))))

(cl-defun agent-workflow-start-run (project issue &key workflow (by "you") ask)
  "Start a run on ISSUE of PROJECT with WORKFLOW.

Start a run on ISSUE of PROJECT with WORKFLOW (a name; default: its
label's, else the one for its type), started BY (you, shell): the run.  A
user error, nothing started, if it can't: closed, an epic, a run already,
no workflow or several, the project busy (`agent-workflow-project-busy'),
the issue another tool's agent works on (`agent-workflow-issue-busy'), a
project's workflow you don't trust (ASK: you're asked, trust.el).  A
blocked issue's run is queued until its blockers close."
  (let* ((project (file-name-as-directory project))
         (workflows (agent-workflow-workflows project))
         (_ (when (and workflow (plist-get (cdr (assoc workflow workflows)) :ticketless))
              (user-error "%s runs without a ticket: M-x agent-workflow-run, or agent-workflow run --workflow %s"
                          workflow workflow)))
         (info (agent-workflow-issue project issue)))
    (cond
     ((equal (plist-get info :status) "closed") (user-error "%s is closed" issue))
     ((equal (plist-get info :type) "epic") (user-error "%s is an epic: its issues are run, not it" issue))
     ((agent-workflow-run-of project issue)
      (user-error "%s has a run already (%s)" issue (agent-workflow-run-name (agent-workflow-run-of project issue))))
     ((and workflow (plist-get (cdr (assoc workflow workflows)) :checkout) (agent-workflow--checkout-run project))
      (user-error "%s works in your checkout already: one run there at a time"
                  (agent-workflow-run-name (agent-workflow--checkout-run project))))
     ((agent-workflow-project-busy project)
      (user-error "%s" (agent-workflow-project-busy project)))
     ((agent-workflow-issue-busy project issue)
      (user-error "%s" (agent-workflow-issue-busy project issue))))
    (let* ((name (agent-workflow--workflow-for project info workflow))
           (spec (cdr (assoc name workflows))))
      (when (and (plist-get spec :checkout) (agent-workflow--checkout-run project))
        (user-error "%s works in your checkout already: one run there at a time"
                    (agent-workflow-run-name (agent-workflow--checkout-run project))))
      (agent-workflow--check-trust project spec ask)
      (agent-workflow--new-run project issue spec info by))))

(defun agent-workflow--new-run (project id spec info by &optional inputs)
  "A new run of PROJECT on ID (an issue's id; a workflow's own run: its name)
with the workflow SPEC, INFO its issue (a plist), started BY, given INPUTS
\(a workflow's own run: ((NAME . VALUE)...), checked): made, journaled,
queued.  Its issue in progress, if it's on one."
  ;; An older run's worktree removal waiting: not this one's, which
  ;; reuses its folder.
  (dolist (old (agent-workflow-runs-of project))
    (when (and (equal (agent-workflow-run-issue old) id) (agent-workflow-worktree-removal-time old))
      (agent-workflow-keep-worktree old t)
      (agent-workflow--changed old)))
  (let* ((n (agent-workflow--next-run-number project id))
         (dir (file-name-as-directory (expand-file-name (format "%s/%d" id n) (agent-workflow--runs-directory project))))
         (run (agent-workflow-run--make
               :project project :issue id :n n :dir dir :workflow spec :info info :inputs inputs :state 'queued
               :jobs (mapcar (lambda (job) (cons (car job) (list :status 'pending :step 0)))
                             (plist-get spec :jobs))
               :order (cl-incf agent-workflow--run-count))))
    ;; Its folder out of git first: in your checkout, its files aren't
    ;; changes of yours.
    (agent-workflow--keep-out-of-git project)
    (make-directory dir t)
    (agent-workflow--copy-workflow spec dir)
    (apply #'agent-workflow--journal run "run-started" :workflow (plist-get spec :name) :by by
           :ticket (if (agent-workflow-run-ticket-p run) t :false)
           :task (if (plist-get info :task) t :false)
           :main (let ((default-directory project))
                   (car (agent-workflow--git-lines "rev-parse" "HEAD")))
           (and inputs (list :inputs (agent-workflow--inputs-json inputs))))
    (setq agent-workflow--runs (append agent-workflow--runs (list run)))
    (agent-workflow--issue-write run :status "in_progress")
    (agent-workflow--issue-summary run)
    (agent-workflow--changed run)
    (agent-workflow--tick-soon)
    run))

(defun agent-workflow--workflow-info (spec)
  "What a run of SPEC (a workflow with no ticket) has for its issue:
its name for an id, its description for a title; no type, no labels."
  (list :id (plist-get spec :name) :title (or (plist-get spec :description) (plist-get spec :name))
        :description "" :acceptance "" :notes "" :type nil :priority 2 :status "open" :labels nil :blockers nil))

(cl-defun agent-workflow-start-workflow-run (project workflow &key (by "you") ask inputs)
  "Start a run of WORKFLOW (a name) in PROJECT, on no ticket (no ticket:
true), started BY (you, shell), given INPUTS: the run.  Its workflow's
name stands for an issue's id (its folder, worktree, log), its branch
run/NAME-N made from your checkout's HEAD; no issue.  INPUTS: an alist of
an input's name and its value (a string, or as Lisp has it), checked
against its workflow's inputs, their defaults filled in
\(`agent-workflow-inputs-given').  A user error, nothing started, if it
can't: no such workflow, one on tickets, an input wrong or missing, a run
of it already, its last run's worktree left with changes not committed, a
project's workflow you don't trust (ASK: you're asked, trust.el).  Another
tool's agents working on the project's issues stop no run on no ticket
\(`agent-workflow-project-busy'): it takes no issue."
  (let* ((project (file-name-as-directory project))
         (workflows (agent-workflow-workflows project))
         (spec (or (cdr (assoc workflow workflows))
                   (agent-workflow--flow-refused project workflow)
                   (user-error "No workflow %s (%s)" workflow (agent-workflow--listed (mapcar #'car workflows)))))
         (given (if (plist-get spec :ticketless)
                    ;; Its inputs checked before anything else is done.
                    (agent-workflow-inputs-given spec inputs)
                  (user-error "%s runs on a ticket: M-x agent-workflow-run-ticket, or agent-workflow run ISSUE --workflow %s"
                              workflow workflow))))
    ;; The workflows its jobs run given theirs, filled from them.
    (agent-workflow--scopes-check spec given)
    (cond
     ((agent-workflow-run-of project workflow)
      (user-error "%s has a run already (%s)" workflow (agent-workflow-run-name (agent-workflow-run-of project workflow))))
     ((and (plist-get spec :checkout) (agent-workflow--checkout-run project))
      (user-error "%s works in your checkout already: one run there at a time"
                  (agent-workflow-run-name (agent-workflow--checkout-run project)))))
    (agent-workflow--check-trust project spec ask)
    (unless (plist-get spec :checkout)
      (agent-workflow--fresh-worktree project workflow))
    (agent-workflow--new-run project workflow spec (agent-workflow--workflow-info spec) by given)))

(defun agent-workflow--checkout-run (project)
  "PROJECT's run not over that works in your checkout, or nil."
  (seq-find (lambda (run) (and (agent-workflow-run-checkout-p run)
                               (not (memq (agent-workflow-run-state run) agent-workflow--ended))))
            (agent-workflow-runs-of (file-name-as-directory project))))

(defun agent-workflow--fresh-worktree (project workflow)
  "WORKFLOW's last run's worktree in PROJECT.

WORKFLOW's last run's worktree in PROJECT (one cancelled, failed, or
done with changes not committed) removed, its branch kept: a new run's is
made anew, on its own branch.  A user error if it has changes not
committed: nothing lost."
  (let ((dir (agent-workflow-worktree-directory project workflow)))
    ;; Not one git was cut off making: made again as its run starts.
    (when (eq (agent-workflow--worktree-state dir) 'whole)
      (when (let ((default-directory dir)) (agent-workflow--git-lines "status" "--porcelain"))
        (user-error "%s's last run left changes not committed in %s: commit them or remove it first"
                    workflow (abbreviate-file-name (directory-file-name dir))))
      (agent-workflow-worktree-remove project workflow))))

;; ====== A TASK ======
;; A run on a task you type: its text the issue's, its first line its
;; title, the rest its description; its type task, its id task-N (the
;; project's next).  Kept in its run (its state.json): nothing written
;; elsewhere, nothing watched.  In a project no tracker serves, M-x
;; agent-workflow-run-ticket asks for one.

(defun agent-workflow--next-task-id (project)
  "The id of PROJECT's next task: task-N, N 1 more than its runs' folders say."
  (let ((root (agent-workflow--runs-directory project)))
    (format "task-%d"
            (1+ (apply #'max 0 (mapcar (lambda (dir)
                                         (if (string-match "\\`task-\\([0-9]+\\)\\'" dir)
                                             (string-to-number (match-string 1 dir))
                                           0))
                                       (and (file-directory-p root) (directory-files root))))))))

(defun agent-workflow-task-info (id text)
  "The issue of the task ID whose text is TEXT.
A plist as `agent-workflow-issue' has one: its first line its title, the
rest its description, its type task; :task t."
  (let ((lines (split-string (string-trim text) "\n")))
    (list :id id :title (string-trim (car lines))
          :description (string-trim (string-join (cdr lines) "\n"))
          :acceptance "" :notes "" :type "task" :priority 2 :status "open" :labels nil :blockers nil
          :task t)))

(cl-defun agent-workflow-start-task-run (project text &key workflow (by "you") ask)
  "Start a run on the task TEXT in PROJECT with WORKFLOW.

Start a run on the task TEXT in PROJECT with WORKFLOW (a name; default:
the one for a task), started BY (you, shell): the run.  TEXT's first
line is its title, the rest its description (`agent-workflow-task-info').
A user error, nothing started, if it can't: no text, no workflow or
several, a workflow with no ticket, one in your checkout while another
runs there, a project's workflow you don't trust (ASK: you're asked,
trust.el).  A task is no issue of a tracker: another tool's agents
working on the project's issues stop no run on it
\(`agent-workflow-project-busy')."
  (let* ((project (file-name-as-directory project))
         (workflows (agent-workflow-workflows project))
         (text (string-trim (or text ""))))
    (when (string-empty-p text)
      (user-error "Which task? Its text: its title, then its description"))
    (when (and workflow (plist-get (cdr (assoc workflow workflows)) :ticketless))
      (user-error "%s runs without a ticket: M-x agent-workflow-run, or agent-workflow run --workflow %s"
                  workflow workflow))
    (let* ((id (agent-workflow--next-task-id project))
           (info (agent-workflow-task-info id text))
           (name (agent-workflow--workflow-for project info workflow))
           (spec (cdr (assoc name workflows))))
      (cond
       ((and (plist-get spec :checkout) (agent-workflow--checkout-run project))
        (user-error "%s works in your checkout already: one run there at a time"
                    (agent-workflow-run-name (agent-workflow--checkout-run project)))))
      (agent-workflow--check-trust project spec ask)
      (agent-workflow--new-run project id spec info by))))

;; ====== THE QUEUE ======

(defvar agent-workflow--tick-timer nil "The next look at the runs, soon.")
(defvar agent-workflow--wait-timer nil "A look at the runs while some wait for something outside.")


(defun agent-workflow--tick-soon ()
  "The runs looked at once Emacs is free: what can start, starts."
  (unless (timerp agent-workflow--tick-timer)
    (setq agent-workflow--tick-timer
          (run-at-time 0 nil (lambda ()
                               (setq agent-workflow--tick-timer nil)
                               (agent-workflow-tick))))))

(defun agent-workflow--queue-order (runs)
  "RUNS as their queue has them: the highest priority first (its issue's:
0 first), then the one started first."
  (sort (copy-sequence runs)
        (lambda (a b)
          (let ((pa (plist-get (agent-workflow-run-info a) :priority))
                (pb (plist-get (agent-workflow-run-info b) :priority)))
            (if (/= pa pb) (< pa pb) (< (agent-workflow-run-order a) (agent-workflow-run-order b)))))))

(defun agent-workflow-tick ()
  "Look at every run not over, in the queue's order: what can start, starts."
  (dolist (run (agent-workflow--queue-order
                (seq-remove (lambda (run) (memq (agent-workflow-run-state run) agent-workflow--ended))
                            agent-workflow--runs)))
    (with-demoted-errors "agent workflow: %S"
      (agent-workflow--advance run)))
  ;; Waiting for blockers: looked at again a while later.
  (let ((outside (seq-some (lambda (run) (and (eq (agent-workflow-run-state run) 'queued)
                                              (agent-workflow-run-why run)))
                           agent-workflow--runs)))
    (cond ((and outside (not (timerp agent-workflow--wait-timer)))
           (setq agent-workflow--wait-timer (run-at-time agent-workflow-queue-check agent-workflow-queue-check
                                                         #'agent-workflow-tick)))
          ((and (not outside) (timerp agent-workflow--wait-timer))
           (cancel-timer agent-workflow--wait-timer)
           (setq agent-workflow--wait-timer nil)))))

(defun agent-workflow--status-of (run status)
  "RUN's jobs whose status is STATUS (a symbol, or a list of them)."
  (let ((statuses (if (listp status) status (list status))))
    (seq-filter (lambda (job) (memq (plist-get (cdr job) :status) statuses)) (agent-workflow-run-jobs run))))

(defun agent-workflow--startable (run)
  "RUN's jobs that can start, in order: pending, their needs done or skipped."
  (mapcar #'car
          (seq-filter (lambda (job)
                        (and (eq (plist-get (cdr job) :status) 'pending)
                             (seq-every-p (lambda (need)
                                            (memq (plist-get (agent-workflow--job run need) :status) '(done skipped)))
                                          (plist-get (agent-workflow--job-spec run (car job)) :needs))))
                      (agent-workflow-run-jobs run))))

(defun agent-workflow--job-edits-p (run job)
  "Non-nil if JOB of RUN may change the issue's branch:
one of its agents' agents (its agent steps', its steps' on-fail) lets it
edit, or one of its steps rewrites its history (rewrites-history:)."
  (let ((definitions (agent-workflow-agent-definitions (agent-workflow-run-project run))))
    (seq-some (lambda (step)
                (or (plist-get step :rewrites-history)
                    (seq-some (lambda (name)
                                (and name (agent-workflow-definition-edits-p
                                           (alist-get name definitions nil nil #'equal))))
                              (list (plist-get step :agent) (plist-get step :on-fail)))))
              (plist-get (agent-workflow--job-spec run job) :steps))))

(defun agent-workflow--editing (run)
  "The job of RUN holding the issue's branch.

The job of RUN holding the issue's branch (one that edits, running or
waiting for you), or nil."
  (car (seq-find (lambda (job) (and (memq (plist-get (cdr job) :status) '(running waiting))
                                    (agent-workflow--job-edits-p run (car job))))
                 (agent-workflow-run-jobs run))))

(defun agent-workflow--needs-agent-p (run job)
  "Non-nil if JOB of RUN's first step is an agent's."
  (eq (plist-get (car (plist-get (agent-workflow--job-spec run job) :steps)) :kind) 'agent))

(defun agent-workflow--refresh (run)
  "RUN's state worked out from its jobs:
waiting (for you) if one waits, saying why; else running if one runs
\(saying what another waits for); else queued while none started, waiting
for what its first pending job does, or for its first job's worktree."
  (let* ((jobs (agent-workflow-run-jobs run))
         (waiting (seq-find (lambda (job) (eq (plist-get (cdr job) :status) 'waiting)) jobs))
         (pending (seq-find (lambda (job) (and (memq (plist-get (cdr job) :status) '(pending running))
                                               (not (plist-get (cdr job) :making))
                                               (plist-get (cdr job) :why)))
                            jobs))
         (making (seq-find (lambda (job) (plist-get (cdr job) :making)) jobs))
         (started (seq-some (lambda (job) (not (eq (plist-get (cdr job) :status) 'pending))) jobs)))
    (cond
     (waiting (agent-workflow--set-state run 'waiting (plist-get (cdr waiting) :why)))
     ;; Its first job's worktree being made: queued till that job starts,
     ;; saying so (not journaled: its job started is, soon).
     ((and making (eq (agent-workflow-run-state run) 'queued)
           (not (seq-some (lambda (job) (and (eq (plist-get (cdr job) :status) 'running)
                                             (not (plist-get (cdr job) :making))))
                          jobs)))
      (setf (agent-workflow-run-why run) (plist-get (cdr making) :why)))
     ((seq-some (lambda (job) (eq (plist-get (cdr job) :status) 'running)) jobs)
      (agent-workflow--set-state run 'running (and pending (plist-get (cdr pending) :why))))
     (pending (agent-workflow--set-state run (if started 'running 'queued) (plist-get (cdr pending) :why))))))

(defun agent-workflow--advance (run)
  "RUN looked at:
its blockers (queued), its next job started if none runs, it's over once
every job is done or skipped."
  (catch 'wait
    (when (memq (agent-workflow-run-state run) agent-workflow--ended)
      (throw 'wait nil))
    (when (and (eq (agent-workflow-run-state run) 'queued) (agent-workflow-run-tracked-p run)
               ;; One starting already: its worktree's being made.
               (not (seq-some (lambda (job) (plist-get (cdr job) :making)) (agent-workflow-run-jobs run))))
      (let ((blockers (plist-get (agent-workflow-issue (agent-workflow-run-project run) (agent-workflow-run-issue run))
                                 :blockers)))
        (when blockers
          (agent-workflow--set-state run 'queued (concat "blocked by " (string-join blockers ", ")))
          (throw 'wait nil))))
    ;; A job interrupted (Emacs stopped, paused now): nothing new starts
    ;; until it's continued (resume.el).
    (when (agent-workflow--interrupted run)
      (throw 'wait nil))
    ;; Blocked since it started (watch.el): nothing new starts.
    (when-let* ((blockers (agent-workflow-run-blocked run)))
      (dolist (job (agent-workflow--startable run))
        (agent-workflow--job-set run job :why (format "%s: waiting: its issue is blocked by %s" job
                                                      (string-join blockers ", "))))
      (agent-workflow--refresh run)
      (throw 'wait nil))
    ;; Paused: nothing new starts.
    (when agent-workflow--paused
      (dolist (job (agent-workflow--startable run))
        (agent-workflow--job-set run job :why (format "%s: waiting: runs are paused" job)))
      (agent-workflow--refresh run)
      (throw 'wait nil))
    ;; Its worktree in the middle of a merge's rebase, or of undoing it
    ;; (steps.el): nothing new starts there till it's over.
    (when (agent-workflow--rebase-in run)
      (dolist (job (agent-workflow--startable run))
        (agent-workflow--job-set run job :why (format "%s: waiting: its branch is being rebased" job)))
      (agent-workflow--refresh run)
      (throw 'wait nil))
    ;; A running job's step waiting for an agent: started, if there's one.
    (dolist (job (agent-workflow-run-jobs run))
      (when-let* ((index (plist-get (cdr job) :pool))
                  ;; Still running (not interrupted, cancelled meanwhile).
                  ((eq (plist-get (cdr job) :status) 'running)))
        (unless (agent-workflow--no-agent run (car job))
          (agent-workflow--job-set run (car job) :pool nil :why nil)
          (if (consp index)
              ;; An agent to fix its step: (:fix INDEX OUTPUT WHAT).
              (apply #'agent-workflow--fix run (car job) (cdr index))
            (agent-workflow--agent-step run (car job) (nth index (plist-get (agent-workflow--job-spec run (car job)) :steps))
                                        index)))))
    ;; Every job that can start, starts; one skipped may let others.
    (let ((again t))
      (while again
        (setq again nil)
        (dolist (job (agent-workflow--startable run))
          ;; Over meanwhile (a job before failed as it started: an elisp
          ;; step's abort): nothing more starts.
          (when (memq (agent-workflow-run-state run) agent-workflow--ended)
            (throw 'wait nil))
          (cond
           ((not (agent-workflow--if-holds run job))
            (agent-workflow--job-set run job :status 'skipped :why nil)
            (agent-workflow--journal run "job-skipped" :job job
                                     :if (agent-workflow--conditions-text job (agent-workflow--job-spec run job)))
            (agent-workflow--changed run)
            (setq again t))
           ((and (agent-workflow--job-edits-p run job) (agent-workflow--editing run))
            (agent-workflow--job-set run job :why (format "%s: waiting for %s, which edits the branch" job
                                                          (agent-workflow--editing run))))
           ;; In your checkout: never over changes of yours (its agent
           ;; would commit them).
           ((and (agent-workflow-run-checkout-p run) (agent-workflow--job-edits-p run job)
                 (agent-workflow--checkout-dirty-p (agent-workflow-run-project run)))
            (agent-workflow--job-set run job :why (format "%s: waiting: your checkout has changes not committed (commit or stash them)" job)))
           ((and (agent-workflow--needs-agent-p run job) (>= (agent-workflow-pool-used) agent-workflow-pool))
            (agent-workflow--job-set run job :why (format "%s: waiting for an agent: %d of %d work" job
                                                          (agent-workflow-pool-used) agent-workflow-pool)))
           ((agent-workflow--over-limit run job)
            (agent-workflow--job-set run job :why (format "%s: waiting: %s" job (agent-workflow--over-limit run job))))
           (t (agent-workflow--job-start run job))))))
    (if (seq-every-p (lambda (job) (memq (plist-get (cdr job) :status) '(done skipped))) (agent-workflow-run-jobs run))
        (agent-workflow--run-done run)
      (agent-workflow--refresh run))))

(defun agent-workflow--run-done (run)
  "RUN is over, every job done or skipped:
its worktree removed, if it has nothing not committed; its branch
deleted or kept (`agent-workflow--branch-end'); said on its issue."
  ;; Its snapshots and worktree removed, its branch deleted or kept, first:
  ;; run done is its log's last line.
  (dolist (job (agent-workflow-run-jobs run))
    (agent-workflow-snapshot-remove (agent-workflow-run-project run) (agent-workflow-run-issue run) (car job)))
  (if (agent-workflow-run-checkout-p run)
      ;; In your checkout: its work is there; its issue, if it has one, done.
      (when (agent-workflow-run-ticket-p run)
        (agent-workflow--issue-close run (format "Done in your checkout, on %s"
                                                 (or (agent-workflow--checkout-branch (agent-workflow-run-project run))
                                                     "a detached HEAD"))))
    ;; Git refusing (its worktree in use): kept, said by its where.
    (ignore-error user-error
      (agent-workflow-worktree-remove (agent-workflow-run-project run) (agent-workflow-run-issue run)))
    (agent-workflow--branch-end run))
  ;; Where it is now (its worktree gone, merged, its branch deleted), said.
  (agent-workflow-run-where run t)
  (agent-workflow--set-state run 'done)
  (agent-workflow--journal run "run-done")
  (agent-workflow--issue-summary run))

(defun agent-workflow--branch-empty-p (run branch)
  "Whether BRANCH, RUN's issue's, got no commit since RUN's base.

Whether BRANCH, RUN's issue's, got no commit since RUN's base (where it
started); nil if that's unknown."
  (when-let* ((base (plist-get (agent-workflow-run-base run) :commit)))
    (let ((default-directory (agent-workflow-run-project run)))
      (equal (car (agent-workflow--git-lines "rev-list" "--count" (concat base ".." branch))) "0"))))

(defun agent-workflow--branch-end (run)
  "RUN done, its worktree removed:
its issue's branch deleted if its workflow says so (branch: delete, the
default) and its work is in the main branch (never a commit lost: your
checkout may be on another branch); else kept, saying why.  Journaled,
kept in RUN, its last commit too (:head: its files and commits read from
it once it's gone)."
  (let* ((project (agent-workflow-run-project run))
         (issue (agent-workflow-run-issue run))
         (default-directory project)
         (branch (agent-workflow--run-branch-made run))
         (into (agent-workflow-main-branch project)))
    (when branch
      (let ((empty nil)
            (head nil)
            (why (cond ((eq (plist-get (agent-workflow-run-workflow run) :branch) 'keep)
                        "its workflow keeps it (branch: keep)")
                       ((file-exists-p (expand-file-name ".git" (agent-workflow-worktree-directory project issue)))
                        "its worktree has changes not committed")
                       ((not (eql 0 (process-file "git" nil nil nil "merge-base" "--is-ancestor" branch into)))
                        (format "not merged into %s" into)))))
        (setq empty (agent-workflow--branch-empty-p run branch))
        (setq head (car (agent-workflow--git-lines "rev-parse" "--verify" "--quiet" (concat branch "^{commit}"))))
        (unless why
          (condition-case err
              ;; Merged into the main branch, checked: -D, as git's -d would
              ;; look at your checkout's branch instead.
              (agent-workflow--git "branch" "-D" branch)
            (error (setq why (error-message-string err)))))
        (setf (agent-workflow-run-branch-end run)
              (append (if why (list :branch branch :why why) (list :branch branch :deleted t :into into))
                      (and head (list :head head))
                      (and empty (list :empty t))))
        (if why
            (agent-workflow--journal run "branch-kept" :branch branch :why why :empty (if empty t :false))
          (agent-workflow--journal run "branch-deleted" :branch branch :into into :head head
                                   :empty (if empty t :false)))))))

;; ====== LIMITS ======
;; Under the pool's size: a workflow's concurrency, how many of the pool's
;; agents work on its runs at once (every project's); a job's, how many of it
;; run at once across its workflow's runs (merge: 1), scripts too.

(defun agent-workflow--working-for (workflow)
  "How many of the pool's agents work on runs of WORKFLOW (a name).
Those about to start, their job's place being made, too."
  (+ (agent-workflow--starting-agents workflow)
     (seq-count (lambda (agent)
                  (when-let* (((buffer-live-p (agent-workflow-agent-buffer agent)))
                              (found (agent-workflow--agent-run agent)))
                    (equal (plist-get (agent-workflow-run-workflow (car found)) :name) workflow)))
                agent-workflow--agents)))

(defun agent-workflow--running-of (workflow job)
  "How many runs of WORKFLOW (a name)
have their JOB running, or waiting for you."
  (seq-count (lambda (run)
               (and (equal (plist-get (agent-workflow-run-workflow run) :name) workflow)
                    (memq (plist-get (agent-workflow--job run job) :status) '(running waiting))))
             agent-workflow--runs))

(defun agent-workflow--no-agent (run job)
  "Why an agent can't start now for JOB of RUN, a step past its first.

Why an agent can't start now for JOB of RUN, a step past its first (a
later agent step, an on-fail agent), in words; nil if it can: the pool
full, or RUN's workflow at its concurrency (its agents at once)."
  (let* ((workflow (agent-workflow-run-workflow run))
         (name (plist-get workflow :name))
         (limit (plist-get workflow :concurrency)))
    (cond
     ((>= (agent-workflow-pool-used) agent-workflow-pool)
      (format "%s: waiting for an agent: %d of %d work" job (agent-workflow-pool-used) agent-workflow-pool))
     ((and limit (>= (agent-workflow--working-for name) limit))
      (format "%s: waiting: %s at its limit, %d of %d agents" job name (agent-workflow--working-for name) limit)))))

(defun agent-workflow--over-limit (run job)
  "Why JOB of RUN can't start for its limits, in words; nil if it can:
its job's concurrency reached, or (it needs an agent) its workflow's. An
agent started past its first step: `agent-workflow--no-agent'."
  (let* ((workflow (agent-workflow-run-workflow run))
         (name (plist-get workflow :name))
         (job-limit (plist-get (agent-workflow--job-spec run job) :concurrency))
         (limit (plist-get workflow :concurrency)))
    (cond
     ((and job-limit (>= (agent-workflow--running-of name job) job-limit))
      (format "%s at its limit, %d of %d" job (agent-workflow--running-of name job) job-limit))
     ((and limit (agent-workflow--needs-agent-p run job) (>= (agent-workflow--working-for name) limit))
      (format "%s at its limit, %d of %d agents" name (agent-workflow--working-for name) limit)))))

;; ====== YOU ======

;; The issues offered with their look (`agent-workflow-issue-affixes-function':
;; plain, their labels after them; your tracker's look, its icons and
;; badges), an epic saying it stands for its issues (its tracker giving
;; them).  Several picked at
;; once: separated by a comma, else, a title having one (which would cut
;; it in two: never a match, RET only filling the prompt), by the first of
;; ; | & no title has.
(defconst agent-workflow--separators '("," ";" "|" "&")
  "What may separate several issues picked: the first that's in no title.")

(defun agent-workflow--separator (candidates)
  "`crm-separator' for CANDIDATES (strings):
the first of `agent-workflow--separators' none of them has."
  (let ((separator (or (seq-find (lambda (separator)
                                   (not (seq-some (lambda (candidate) (string-search separator candidate))
                                                  candidates)))
                                 agent-workflow--separators)
                       "‖")))
    (propertize (concat "[ \t]*" (regexp-quote separator) "[ \t]*")
                'separator separator
                'description (if (equal separator ",") "comma-separated list"
                               (format "list separated by %s" separator)))))

(defun agent-workflow-issue-affixes (issue _statuses)
  "An issue's (PREFIX . SUFFIX) in the issue picker: its labels after it.
ISSUE is the issue as its tracker lists it (a plist:
`agent-workflow-open-issues'); STATUSES, the open issues' (a table, id
-> status: those blocking it).  The default of
`agent-workflow-issue-affixes-function'."
  (cons "" (when-let* ((labels (plist-get issue :labels)))
             (concat "  " (mapconcat (lambda (label) (propertize label 'face 'shadow)) labels " ")))))

(defun agent-workflow--issue-affixes (project issue statuses)
  "ISSUE's (PREFIX . SUFFIX) in PROJECT's picker (see above).
ISSUE as `agent-workflow-open-issues' has it, STATUSES the open
issues' (a table, id -> status: those blocking it)."
  (let* ((affixes (funcall agent-workflow-issue-affixes-function issue statuses))
         (epic (and (equal (plist-get issue :type) "epic")
                    (agent-workflow--tracker-function project :children)
                    (propertize "  (epic: its issues)" 'face 'shadow))))
    (cons (or (car affixes) "") (concat epic (cdr affixes)))))

(defun agent-workflow--issues-table (candidates affixes)
  "A completion table of CANDIDATES (an alist)
in its tracker's order, each with its AFFIXES (a table, candidate ->
\(PREFIX . SUFFIX))."
  (lambda (string predicate action)
    (if (eq action 'metadata)
        `(metadata (display-sort-function . identity)
                   (cycle-sort-function . identity)
                   (affixation-function
                    . ,(lambda (names)
                         (mapcar (lambda (name)
                                   (let ((affix (gethash name affixes)))
                                     (list name (or (car affix) "") (or (cdr affix) ""))))
                                 names))))
      (complete-with-action action candidates string predicate))))

(defun agent-workflow--read-issues (project)
  "The issues you pick in PROJECT, several at once (an epic: its open issues):
their ids."
  (let* ((issues (agent-workflow-open-issues project))
         (width (seq-reduce (lambda (width issue) (max width (string-width (plist-get issue :id)))) issues 0))
         (statuses (make-hash-table :test #'equal))
         (affixes (make-hash-table :test #'equal))
         (candidates (mapcar (lambda (issue)
                               (cons (concat (string-pad (plist-get issue :id) width) "  " (plist-get issue :title))
                                     issue))
                             issues))
         (separator (agent-workflow--separator (mapcar #'car candidates))))
    (unless issues
      (user-error "No open issue in %s" (agent-workflow--project-name project)))
    (dolist (issue issues)
      (puthash (plist-get issue :id) (plist-get issue :status) statuses))
    (dolist (candidate candidates)
      (puthash (car candidate) (agent-workflow--issue-affixes project (cdr candidate) statuses) affixes))
    ;; The prefixes as wide as the widest: the ids in a column (a type is a
    ;; word in a terminal, an icon in a graphic frame).
    (let ((widest (seq-max (cons 0 (mapcar (lambda (affix) (string-width (car affix)))
                                           (hash-table-values affixes))))))
      (maphash (lambda (name affix)
                 (puthash name (cons (concat (car affix) (make-string (- widest (string-width (car affix))) ?\s))
                                     (cdr affix))
                          affixes))
               affixes))
    (or (seq-mapcat (lambda (choice)
                      (let ((issue (cdr (assoc choice candidates))))
                        (if (and (equal (plist-get issue :type) "epic")
                                 (agent-workflow--tracker-function project :children))
                            (agent-workflow-epic-issues project (plist-get issue :id))
                          (list (plist-get issue :id)))))
                    ;; crm loaded first: its `crm-separator' bound as its own
                    ;; (crm may not be loaded yet).
                    (progn (require 'crm)
                           (dlet ((crm-separator separator))
                             (completing-read-multiple "Run on: " (agent-workflow--issues-table candidates affixes)
                                                       nil t))))
        (user-error "No issue picked"))))

(defconst agent-workflow--picker-gap 2
  "The columns between two of the workflow picker's.")

(defun agent-workflow--workflow-group-title (origin)
  "The workflow picker's divider for workflows of ORIGIN."
  (pcase origin
    ('local (format "local · %s/workflows/" agent-workflow-local-directory))
    ('project (format "project · %s/workflows/" agent-workflow-directory))
    (_ "starters")))

(defun agent-workflow--workflow-rows (project info width)
  "The workflow picker's rows for the issue INFO of PROJECT.

The workflow picker's rows for the issue INFO of PROJECT, WIDTH columns
at most (`agent-workflow--rows'): every workflow taking a ticket, those
that fit it first in each group (its workflow:NAME label's, or those whose
for: has its type): ● fits, ○ doesn't, dimmed; the types each is for (its
label's, said)."
  (let* ((label (seq-find (lambda (label) (string-prefix-p "workflow:" label)) (plist-get info :labels)))
         (labelled (and label (string-remove-prefix "workflow:" label)))
         (type (plist-get info :type)))
    (agent-workflow--rows
     (seq-remove (lambda (workflow) (plist-get (cdr workflow) :ticketless))
                 (agent-workflow-workflows project))
     width
     (lambda (workflow)
       (if labelled
           (equal (car workflow) labelled)
         (and (member type (plist-get (cdr workflow) :for)) t)))
     (lambda (workflow)
       (cond ((and labelled (equal (car workflow) labelled)) (concat "its " label))
             ((plist-get (cdr workflow) :for)
              (concat "for " (string-join (plist-get (cdr workflow) :for) ", ")))
             (t ""))))))

(defun agent-workflow--rows (workflows width &optional fits for)
  "The rows of a workflow picker for WORKFLOWS ((NAME . SPEC)...).

The rows of a workflow picker for WORKFLOWS ((NAME . SPEC)...), WIDTH
columns at most: ((NAME PREFIX SUFFIX ORIGIN FITS)...), grouped by where
they come from (yours, the project's, the starters), each a row of columns
as the agent workspace's role picker has them: a mark, its name, its
description, its jobs, FOR's text (a function of a workflow: the tickets
it's for).  FITS (a function of a workflow): those it fits first in each
group, marked ● (FOR's text in green), the others ○, dimmed; nil: each
marked ▶, none dimmed.  Columns that don't fit the width dropped from the
right (its jobs first), its description cut with …."
  (let* ((fits* (or fits #'always))
         (origins '(local project starter))
         (sorted (seq-mapcat (lambda (origin)
                               (let ((these (seq-filter (lambda (workflow)
                                                          (eq (or (plist-get (cdr workflow) :origin) 'starter) origin))
                                                        workflows)))
                                 (append (seq-filter fits* these) (seq-remove fits* these))))
                             origins))
         (cells (mapcar (lambda (workflow)
                          (let ((spec (cdr workflow)))
                            (list :name (car workflow)
                                  :fits (and (funcall fits* workflow) t)
                                  :description (or (plist-get spec :description) "")
                                  :jobs (mapconcat #'car (plist-get spec :jobs) " · ")
                                  :for (or (and for (funcall for workflow)) ""))))
                        sorted))
         (gap agent-workflow--picker-gap)
         (widest (lambda (key) (apply #'max 0 (mapcar (lambda (cell) (string-width (plist-get cell key))) cells))))
         (names (funcall widest :name))
         (shown (seq-filter (lambda (key) (> (funcall widest key) 0)) '(:for :jobs)))
         (cap (lambda (key) (if (eq key :jobs) 32 40)))
         (room (lambda (keys) (apply #'+ (mapcar (lambda (key) (+ gap (min (funcall cap key) (funcall widest key)))) keys))))
         (description-room (lambda (keys) (- width 2 names gap (funcall room keys)))))
    ;; Its jobs dropped first, then the types, while the description can't
    ;; have 20 columns.
    (while (and shown (< (funcall description-room shown) (min 20 (funcall widest :description))))
      (setq shown (remq (if (memq :jobs shown) :jobs :for) shown)))
    (let ((described (max 0 (min (funcall widest :description) (funcall description-room shown)))))
      (mapcar
       (lambda (cell)
         (let* ((fit (plist-get cell :fits))
                (parts (append (and (> described 3)
                                    (list (agent-ui-pad (plist-get cell :description) described)))
                               (mapcar (lambda (key)
                                         (agent-ui-pad (plist-get cell key)
                                                       (min (funcall cap key) (funcall widest key))))
                                       (reverse shown))))
                (suffix (string-trim-right
                         (concat (make-string (- names (string-width (plist-get cell :name))) ?\s)
                                 (mapconcat (lambda (part) (concat (make-string gap ?\s) part)) parts "")))))
           (cond ((not fits))
                 (fit
                  (when-let* ((at (and (memq :for shown) (string-search (plist-get cell :for) suffix))))
                    (add-face-text-property at (+ at (length (plist-get cell :for))) 'success t suffix)))
                 (t (add-face-text-property 0 (length suffix) 'shadow t suffix)))
           (list (plist-get cell :name)
                 (cond ((not fits) (propertize "▶ " 'face 'font-lock-keyword-face))
                       (fit (propertize "● " 'face 'success))
                       (t (propertize "○ " 'face 'shadow)))
                 suffix
                 (or (plist-get (cdr (assoc (plist-get cell :name) workflows)) :origin) 'starter)
                 fit)))
       cells))))

(defun agent-workflow--read-in-place (prompt names default)
  "One of NAMES read in the minibuffer with PROMPT (a match required).

One of NAMES read in the minibuffer with PROMPT (a match required),
DEFAULT selected where it is: vertico moves a default to the top, out of
its group, so there it's given none and DEFAULT is selected once vertico
has listed them.  An empty answer is DEFAULT."
  (let* ((vertico (bound-and-true-p vertico-mode))
         (answer
          (minibuffer-with-setup-hook
              (lambda ()
                (when (and vertico default (fboundp 'vertico--goto))
                  (letrec ((select (lambda ()
                                     (remove-hook 'post-command-hook select t)
                                     (when-let* ((index (and (local-variable-p 'vertico--input)
                                                             (seq-position (bound-and-true-p vertico--candidates)
                                                                           default))))
                                       (vertico--goto index)
                                       (vertico--exhibit)))))
                    (add-hook 'post-command-hook select 90 t))))
            (completing-read prompt names nil t nil nil (unless vertico default)))))
    (if (string-empty-p answer) (or default answer) answer)))

(defun agent-workflow--read-from-rows (prompt rows &optional default)
  "A workflow read with PROMPT from ROWS.

A workflow read with PROMPT from ROWS (a function of a width: its rows,
`agent-workflow--rows'), each its row of columns, grouped, in their order,
DEFAULT selected where it is (default: the first): its name.  An error if
there are none."
  (let* ((cache nil)
         (row-list (lambda ()
                     (let ((width (1- (window-body-width (or (active-minibuffer-window) (minibuffer-window))))))
                       (unless (eq (car cache) width)
                         (setq cache (cons width (funcall rows width))))
                       (cdr cache))))
         (names (mapcar #'car (funcall row-list)))
         (completion-extra-properties
          (list :affixation-function
                (lambda (candidates)
                  (let ((now (funcall row-list)))
                    (mapcar (lambda (name)
                              (if-let* ((row (assoc name now)))
                                  (list (if (nth 4 row) name (propertize name 'face 'shadow)) (nth 1 row) (nth 2 row))
                                (list name "" "")))
                            candidates)))
                :group-function
                (lambda (name transform)
                  (if transform
                      name
                    (when-let* ((row (assoc name (funcall row-list))))
                      (agent-workflow--workflow-group-title (nth 3 row)))))
                :display-sort-function #'identity
                :cycle-sort-function #'identity)))
    (unless names
      (user-error "No workflow to pick"))
    (agent-workflow--read-in-place prompt names (or default (car names)))))

(defun agent-workflow--read-workflow (project issue)
  "ISSUE's workflow in PROJECT, always asked.
See `agent-workflow--read-workflow-for'."
  (agent-workflow--read-workflow-for project (append (list :id issue) (agent-workflow-issue project issue))))

(defun agent-workflow--read-workflow-for (project info)
  "The workflow of a run on the issue INFO (a plist) in PROJECT, always asked:
every workflow taking a ticket (yours, the project's, the starters),
grouped, a row of columns each (`agent-workflow--workflow-rows'), those
that fit it first, the first of them selected."
  (let* ((rows (lambda (width) (agent-workflow--workflow-rows project info width)))
         (all (funcall rows 120)))
    (unless all
      (user-error "No workflow takes a ticket (M-x agent-workflow-run runs those that don't)"))
    (agent-workflow--read-from-rows
     (format "Workflow for %s (a %s%s): " (plist-get info :id) (or (plist-get info :type) "task")
             (if-let* ((title (plist-get info :title))
                       ((not (string-empty-p title))))
                 (concat ": " (agent-ui-truncate title 40))
               ""))
     rows
     (car (or (seq-find (lambda (row) (nth 4 row)) all) (car all))))))

(defun agent-workflow--started (started refused)
  "STARTED runs said to `agent-workflow-started-functions'.

STARTED runs said to `agent-workflow-started-functions', and with those
REFUSED ((ID . WHY)...) in the echo area."
  (dolist (run started)
    (agent-workflow--run-hook agent-workflow--started-handlers 'agent-workflow-started-functions
                              run agent-workflow-from-shell))
  (message "%s" (string-join
                 (delq nil (list (and started (concat "Started: " (mapconcat #'agent-workflow-run-name started ", ")))
                                 (and refused (concat "refused: " (mapconcat (lambda (r) (format "%s (%s)" (car r) (cdr r)))
                                                                             refused "; ")))))
                 "; ")))

(defun agent-workflow--read-ticketless (project)
  "A workflow of PROJECT that runs without a ticket, picked from its rows.

A workflow of PROJECT that runs without a ticket, picked from its rows
\(`agent-workflow--rows': its name, its description, its jobs), grouped by
where it comes from: its name."
  (let ((workflows (seq-filter (lambda (workflow) (plist-get (cdr workflow) :ticketless))
                               (agent-workflow-workflows project))))
    (unless workflows
      (user-error "No workflow of %s runs without a ticket (each says ticket: true); on a ticket: M-x agent-workflow-run-ticket"
                  (file-name-nondirectory (directory-file-name project))))
    (agent-workflow--read-from-rows "Run the workflow: "
                                    (lambda (width) (agent-workflow--rows workflows width)))))

(defun agent-workflow--read-input (input)
  "INPUT's value (INPUT a plist, read), asked in the minibuffer:
a choice of its options, a boolean y or n, else text, its default
offered (its text not read for keys and quotes, a pattern's as it is);
asked again while it isn't one INPUT takes, or a required one is empty.
A string, as `agent-workflow-input-value' gives it; empty: none given."
  (let* ((name (plist-get input :name))
         (default (plist-get input :default))
         (what (if-let* ((description (plist-get input :description))) (format "%s (%s)" name description) name))
         (wrong nil))
    (catch 'value
      (while t
        (let* ((prompt (concat (if wrong (format "[%s] " wrong) "") what))
               (value (pcase (plist-get input :type)
                        ('boolean (if (y-or-n-p (concat prompt "? ")) "true" "false"))
                        ((guard (plist-get input :options))
                         (completing-read (format-prompt "%s" default prompt) (plist-get input :options)
                                          nil t nil nil default))
                        ('text (read-string (format-prompt "%s, C-q C-j a new line" default prompt)
                                            nil nil default))
                        (_ (read-string (format-prompt "%s" default prompt) nil nil default)))))
          (setq wrong
                (cond ((and (string-empty-p value) (plist-get input :required)) "required")
                      ((string-empty-p value) (throw 'value ""))
                      (t (condition-case err
                             (throw 'value (agent-workflow-input-value input value))
                           (user-error (error-message-string err)))))))))))

(defun agent-workflow--read-inputs (project workflow)
  "The inputs of WORKFLOW (a name) of PROJECT, each asked in turn.
See `agent-workflow--read-input'.  ((NAME . VALUE)...); nil if it has none."
  (mapcar (lambda (input) (cons (car input) (agent-workflow--read-input (cdr input))))
          (plist-get (cdr (assoc workflow (agent-workflow-workflows project))) :inputs)))

(defun agent-workflow-run (workflow &optional project inputs)
  "Start a run of WORKFLOW (a name)
of PROJECT (default: the current one's), on no ticket: a workflow that
doesn't say ticket: true (see `agent-workflow-start-workflow-run'), given
INPUTS (an alist of an input's name and its value).  Interactively, picked
among them, then each of its inputs asked.  Return (STARTED . REFUSED), as
`agent-workflow-run-ticket' does.  On a ticket:
\[agent-workflow-run-ticket]."
  (interactive (let* ((project (or (agent-workflow-project) (user-error "Not in a git repository")))
                      (workflow (agent-workflow--read-ticketless project)))
                 (list workflow project (agent-workflow--read-inputs project workflow))))
  (let ((project (or project (agent-workflow-project) (user-error "Not in a git repository")))
        started refused)
    (agent-workflow--ensure-restored project)
    (condition-case err
        (push (agent-workflow-start-workflow-run project workflow :by "you" :ask (called-interactively-p 'any)
                                                 :inputs inputs)
              started)
      (user-error (push (cons workflow (error-message-string err)) refused)))
    (agent-workflow--started started refused)
    (cons started refused)))

(defun agent-workflow-run-ticket (issues &optional workflow project)
  "Start runs on ISSUES (ids)
of PROJECT (default: the current one's), each with WORKFLOW, else its
own: those started and those refused, said.  Interactively, the issues
picked among its tracker's, several at once (an epic: its open issues),
then each one's workflow, always asked: every workflow that takes a
ticket, yours, the project's and the starters, those that fit it first
\(those that run without a ticket left out: \[agent-workflow-run]).  A
project no tracker serves: a task asked instead
\(\[agent-workflow-run-task]).  Return (STARTED . REFUSED): runs, and
\(ISSUE . WHY) each."
  (interactive (let ((project (or (agent-workflow-project) (user-error "Not in a git repository"))))
                 (list (and (agent-workflow-tracker project) (agent-workflow--read-issues project)) nil project)))
  (let ((project (or project (agent-workflow-project) (user-error "Not in a git repository")))
        (interactive (called-interactively-p 'any)))
    (if (and (null issues) interactive (not (agent-workflow-tracker project)))
        (let ((default-directory project))
          (call-interactively #'agent-workflow-run-task))
      (let (started refused)
        (agent-workflow--ensure-restored project)
        (dolist (issue issues)
          (condition-case err
              (push (agent-workflow-start-run project issue
                                              :workflow (or workflow
                                                            (and interactive
                                                                 (agent-workflow--read-workflow project issue)))
                                              :by "you" :ask interactive)
                    started)
            (user-error (push (cons issue (error-message-string err)) refused))))
        (setq started (nreverse started) refused (nreverse refused))
        (agent-workflow--started started refused)
        (cons started refused)))))

(defun agent-workflow-run-task (text &optional workflow project)
  "Start a run on the task TEXT in PROJECT, with WORKFLOW.

Start a run on the task TEXT in PROJECT (default: the current one's),
with WORKFLOW, else the one for a task: started or refused, said.
TEXT's first line is its title, the rest its description; its id task-N.
Interactively, TEXT read (a line, its title; a newline typed with
\\[quoted-insert] starts its description), then its workflow, always asked
\(see \\[agent-workflow-run-ticket]).  Return (STARTED . REFUSED), as
`agent-workflow-run-ticket' does."
  (interactive (let* ((project (or (agent-workflow-project) (user-error "Not in a git repository")))
                      (text (read-string "Task (its title; C-q C-j, then its description): ")))
                 (when (string-blank-p text)
                   (user-error "No task"))
                 (list text
                       (agent-workflow--read-workflow-for
                        project (agent-workflow-task-info (agent-workflow--next-task-id project) text))
                       project)))
  (let ((project (or project (agent-workflow-project) (user-error "Not in a git repository")))
        started refused)
    (agent-workflow--ensure-restored project)
    (condition-case err
        (push (agent-workflow-start-task-run project text :workflow workflow :by "you"
                                             :ask (called-interactively-p 'any))
              started)
      (user-error (push (cons "task" (error-message-string err)) refused)))
    (agent-workflow--started started refused)
    (cons started refused)))

(provide 'agent-workflow-queue)

;;; agent-workflow-queue.el ends here
