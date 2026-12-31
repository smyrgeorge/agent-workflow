;;; agent-workflow-place.el --- Where a job works, made in the background  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yorgos S.

;; Author: Yorgos S.  <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-6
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

;; Where a job works, made before its first step: its issue's worktree (made
;; if it isn't there), and for a job that only reads its snapshot
;; (worktree.el).
;;
;; Git runs in the background: `git worktree add' checks the whole repository
;; out, then runs its post-checkout hook, which may take minutes.  The job is
;; running meanwhile, its :making this: it holds the branch if it edits, and
;; counts for its limits, and for the pool's if it starts with an agent.  Its
;; state's :starting is the step it starts at once its place is there; saved,
;; so that one Emacs stopped on begins there again.
;;
;; A folder is one's at a time (`agent-workflow--place-hold'): two jobs of a
;; run starting at once make its worktree once, the second finding it there;
;; and what one stopped left is cleared before the next makes it again.
;;
;; Stopped (its run cancelled, paused at once, sent back), git is
;; interrupted, its snapshot removed, and its worktree too if git was cut
;; off making it.  Paused, git goes on, but no step starts: the job is
;; pending again.  Git failing, its run asks you.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-worktree)
(require 'agent-workflow-runs)
(require 'agent-workflow-queue)

(declare-function agent-workflow--branch-end "agent-workflow-queue")
(declare-function agent-workflow--broke "agent-workflow-steps")
(declare-function agent-workflow--newest-run-p "agent-workflow-resume")
(declare-function agent-workflow--rebase-wait "agent-workflow-steps" (run function))
(declare-function agent-workflow--worktree-removal-soon "agent-workflow-resume")
(defvar agent-workflow--paused)

;; ====== ONE AT A TIME ======

(defvar agent-workflow--place-held (make-hash-table :test #'equal)
  "The folders a making holds: DIR to those waiting for it, functions, or t.")

(defun agent-workflow--place-hold (making dir function)
  "FUNCTION called once DIR is MAKING's, the ones before it done with it."
  (let ((take (lambda ()
                (setf (agent-workflow--making-release making) (lambda () (agent-workflow--place-give dir)))
                (agent-workflow--making-later making function)))
        (waiting (gethash dir agent-workflow--place-held)))
    (if (not waiting)
        (progn (puthash dir t agent-workflow--place-held)
               (funcall take))
      (puthash dir (append (and (listp waiting) waiting) (list take)) agent-workflow--place-held))))

(defun agent-workflow--place-give (dir)
  "DIR given to the next one waiting for it, if there's one."
  (let ((waiting (gethash dir agent-workflow--place-held)))
    (if (not (consp waiting))
        (remhash dir agent-workflow--place-held)
      (puthash dir (or (cdr waiting) t) agent-workflow--place-held)
      (funcall (car waiting)))))

(defun agent-workflow--place-release (making)
  "The folder MAKING holds given back."
  (when-let* ((release (agent-workflow--making-release making)))
    (setf (agent-workflow--making-release making) nil)
    (funcall release)))

;; ====== MADE ======

(defun agent-workflow--place-make (run job index)
  "JOB of RUN's place made in the background; then its step INDEX starts."
  (let ((edits (agent-workflow--job-edits-p run job))
        (making (agent-workflow--making-make)))
    (setf (agent-workflow--making-then making)
          (lambda (result)
            (with-demoted-errors "agent workflow: %S"
              (agent-workflow--placed run job making edits result))))
    (agent-workflow--job-set run job :status 'running :step index :starting index :making making :finished nil
                             :why (format "%s: waiting for its worktree" job))
    (agent-workflow--refresh run)
    (agent-workflow--changed run)
    ;; Its branch isn't checked out while a merge's rebase is under way, or
    ;; being undone (steps.el): once it's over.
    (agent-workflow--rebase-wait run (lambda () (agent-workflow--place-find run job making edits)))))

(defun agent-workflow--place-find (run job making edits)
  "JOB of RUN's place made for MAKING, which ends with it: (DIR BRANCH COMMIT).
The worktree if it EDITS, else a snapshot of it."
  (agent-workflow--place-worktree
   run making
   (lambda (place)
     (if edits
         (agent-workflow--git-read
          making (lambda () (let ((default-directory (car place))) (agent-workflow--git "rev-parse" "HEAD")))
          (lambda (commit) (agent-workflow--making-end making (list :made (list (car place) (cdr place) commit)))))
       (let ((project (agent-workflow-run-project run))
             (issue (agent-workflow-run-issue run)))
         (agent-workflow--place-hold
          making (agent-workflow-snapshot-directory project issue job)
          (lambda ()
            (agent-workflow--snapshot-make
             making project issue job place
             (lambda (snapshot) (agent-workflow--making-end making (list :made snapshot)))))))))))

(defun agent-workflow--place-worktree (run making then)
  "RUN's worktree made for MAKING if it isn't there; THEN given (DIR . BRANCH).
In your checkout: it, and the branch it's on.  Where its branch starts is
noted first, before it's made."
  (let* ((project (file-name-as-directory (agent-workflow-run-project run)))
         (issue (agent-workflow-run-issue run))
         (info (agent-workflow-run-info run))
         (own (agent-workflow--run-branch run))
         (note (lambda (base)
                 (unless (agent-workflow-run-base run)
                   ;; Unknown: a branch made before.
                   (setf (agent-workflow-run-base run) (or base (list :branch nil :commit nil)))
                   (agent-workflow--save-state run)))))
    (if (agent-workflow-run-checkout-p run)
        (agent-workflow--making-later
         making
         (lambda ()
           (agent-workflow--git-read
            making (lambda ()
                     (list :branch (agent-workflow--checkout-branch project)
                           :commit (let ((default-directory project)) (agent-workflow--git "rev-parse" "HEAD"))))
            (lambda (base)
              (funcall note base)
              (funcall then (cons project (plist-get base :branch)))))))
      (agent-workflow--place-hold
       making (agent-workflow-worktree-directory project issue)
       (lambda ()
         (agent-workflow--git-read
          making (lambda () (agent-workflow-worktree-base project issue own))
          (lambda (base)
            (funcall note base)
            (agent-workflow--worktree-make
             making project issue
             (list :type (plist-get info :type) :title (plist-get info :title) :branch own
                   :from (plist-get base :commit))
             (lambda (place)
               (agent-workflow--place-release making)
               (funcall then place))))))))))

(defun agent-workflow--placed (run job making edits result)
  "JOB of RUN's place is there, or git failed: RESULT, MAKING's.
Its step starts (EDITS: it works in the worktree, else on its snapshot);
not if runs were paused meanwhile: it's pending again.  Failed: RUN asks
you."
  (let ((index (plist-get (agent-workflow--job run job) :starting)))
    (when (eq (plist-get (agent-workflow--job run job) :making) making)
      (agent-workflow--job-set run job :making nil :why nil)
      (pcase result
        (`(:error ,err)
         (agent-workflow--place-clear run job)
         (agent-workflow--broke run job index
                                (replace-regexp-in-string "[\n\r]+" " " (error-message-string err)))
         (agent-workflow--changed run)
         ;; The agent it was counted for, another's.
         (agent-workflow--tick-soon))
        ((guard agent-workflow--paused)
         (agent-workflow--place-clear run job)
         (agent-workflow--job-set run job :status 'pending :why (format "%s: waiting: runs are paused" job))
         (agent-workflow--refresh run)
         (agent-workflow--changed run))
        (`(:made ,where)
         (agent-workflow--job-placed run job where edits index))))))

;; ====== STOPPED ======

(defun agent-workflow--place-stop (run job)
  "JOB of RUN's place, if it's being made, no more: nothing of it is left.
Nor of one Emacs stopped on."
  (let ((making (plist-get (agent-workflow--job run job) :making)))
    (when making
      (agent-workflow--job-set run job :making nil)
      (agent-workflow--making-stop making)
      ;; The agent it was counted for, another's.
      (agent-workflow--tick-soon))
    (when (or making (plist-get (agent-workflow--job run job) :starting))
      (agent-workflow--place-clear run job))))

(defun agent-workflow--place-clear (run job)
  "What was made of JOB of RUN's place cleared, in the background.
Its snapshot, and RUN's worktree if git was cut off making it."
  (let ((project (file-name-as-directory (agent-workflow-run-project run)))
        (issue (agent-workflow-run-issue run)))
    (unless (agent-workflow--job-edits-p run job)
      (agent-workflow--place-clearing
       project (agent-workflow-snapshot-directory project issue job)
       (lambda (making dir)
         (agent-workflow--worktree-clear making dir (lambda () (agent-workflow--making-end making nil))))))
    (unless (agent-workflow-run-checkout-p run)
      (let ((before (agent-workflow--worktree-state (agent-workflow-worktree-directory project issue))))
        (agent-workflow--place-clearing
         project (agent-workflow-worktree-directory project issue)
         (lambda (making dir)
           (let ((cleared (lambda ()
                            (agent-workflow--place-over run before)
                            (agent-workflow--making-end making nil))))
             (if (eq (agent-workflow--worktree-state dir) 'half)
                 (agent-workflow--worktree-clear making dir cleared)
               (funcall cleared)))))))))

(defun agent-workflow--place-clearing (project dir clear)
  "CLEAR called with a making and DIR, in PROJECT, once DIR is that making's.
An error is said."
  (let ((making (agent-workflow--making-make
                 :then (lambda (result)
                         (when (eq (car result) :error)
                           (message "Agent workflow: removing %s: %s" dir (error-message-string (cadr result))))))))
    (agent-workflow--place-hold making dir (lambda ()
                                             (let ((default-directory project))
                                               (funcall clear making dir))))))

(defun agent-workflow--place-over (run before)
  "RUN's worktree cleared, if git was cut off making it.
RUN over: its branch ends as one done's; a worktree git got to make whole
after all (BEFORE, its state as RUN was stopped) is removed soon, as a
cancelled run's."
  (when (and (memq (agent-workflow-run-state run) agent-workflow--ended)
             (agent-workflow--newest-run-p run))
    (pcase (agent-workflow--worktree-state
            (agent-workflow-worktree-directory (agent-workflow-run-project run) (agent-workflow-run-issue run)))
      ('nil (unless (agent-workflow-run-branch-end run)
              (agent-workflow--branch-end run)
              (agent-workflow--changed run)))
      ('whole (unless (eq before 'whole)
                (agent-workflow--worktree-removal-soon run))))))

;; ====== COUNTED ======

(defun agent-workflow--starting-agents (&optional workflow)
  "How many jobs whose place is being made start with an agent then.
Their agents counted before they're there.  WORKFLOW: its runs' only."
  (cl-loop for run in agent-workflow--runs
           when (or (not workflow) (equal (plist-get (agent-workflow-run-workflow run) :name) workflow))
           sum (seq-count (lambda (job)
                            (and (plist-get (cdr job) :making)
                                 (eq (plist-get (nth (plist-get (cdr job) :starting)
                                                     (plist-get (agent-workflow--job-spec run (car job)) :steps))
                                                :kind)
                                     'agent)))
                          (agent-workflow-run-jobs run))))

(provide 'agent-workflow-place)

;;; agent-workflow-place.el ends here
