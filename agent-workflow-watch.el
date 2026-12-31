;;; agent-workflow-watch.el --- An issue or its branch changed by hand during its run  -*- lexical-binding: t; -*-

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

;; An issue, or its branch, changed by hand while its run goes.
;;
;; Each run not over is looked at again every `agent-workflow-queue-check'
;; seconds while there's one (and as you ask: `agent-workflow-watch'):
;;
;; - Its issue closed or deferred: its running steps are stopped (their
;;   work kept, their agents' sessions kept), and the run asks: go on (the
;;   issue in progress again), or cancel it.
;; - Blocked by a new dependency: no new job starts until it's unblocked,
;;   saying by what; jobs running finish.
;; - Its type, or its workflow:NAME label, changed: the run keeps its
;;   workflow, and its journal says so.
;; - Its title, description, acceptance or notes edited: the next steps
;;   read them anew.
;; - Its branch: your commits on it are work like any.  A job's commits no
;;   longer on it (a reset, a force-push) stop the run, asking: go on as it
;;   is now, or stop.  A rebase the run did, or its agent does (a merge's
;;   conflicts), isn't that: its commits are there anew; nor is a step of
;;   its own rewriting its history (rewrites-history:), while it runs.
;;
;; Its issue is read without making Emacs wait when its tracker can (its
;; :issue-later), the run looked at once it's read; and saved and drawn
;; again only if something changed.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-tracker)
(require 'agent-workflow-runs)
(require 'agent-workflow-queue)
(require 'agent-workflow-steps)
(require 'agent-workflow-resume)

(defvar agent-workflow--watch-timer nil "Looks at the runs' issues again, while there are runs.")

(defun agent-workflow--stop-running (run kind why)
  "RUN's running steps stopped, their work and sessions kept:
asking you (KIND), saying WHY.  A job waiting for you already keeps its
question."
  (let ((running (mapcar #'car (agent-workflow--status-of run 'running))))
    (dolist (job running)
      (agent-workflow--interrupt run job kind why))
    ;; None running: its next job holds the question, not started.
    (unless running
      (when-let* ((next (car (car (agent-workflow--status-of run 'pending)))))
        (agent-workflow--job-set run next :held t :ask (list :kind kind :step 0))
        (agent-workflow--wait run next (format "%s: %s" next why))))))

(defun agent-workflow--rewriting-p (run)
  "Non-nil if a step of RUN rewriting its branch's history is running.
One with rewrites-history: true."
  (seq-some (lambda (job)
              (and (eq (plist-get (cdr job) :status) 'running)
                   (plist-get (nth (or (plist-get (cdr job) :step) 0)
                                   (plist-get (agent-workflow--job-spec run (car job)) :steps))
                              :rewrites-history)))
            (agent-workflow-run-jobs run)))

(defun agent-workflow--commits-gone (run)
  "RUN's jobs whose commits aren't on its branch any more: their names.
None while its branch is being rebased by the run (a job :resolving its
merge's conflicts, a rebase under way, or `agent-workflow--rebases'
having one, its end not seen yet), or rewritten by a step of its
own (rewrites-history:): its commits move then, not lost
\(`agent-workflow--rebased', `agent-workflow--rewritten' move the jobs'
:end-commit after)."
  (let ((dir (agent-workflow--work-directory run)))
    (when (and (eq (agent-workflow--worktree-state dir) 'whole)
               (not (seq-some (lambda (job) (plist-get (cdr job) :resolving)) (agent-workflow-run-jobs run)))
               (not (agent-workflow--rebase-in run))
               (not (agent-workflow--rebasing-p dir))
               (not (agent-workflow--rewriting-p run)))
      (let ((default-directory dir))
        (mapcar #'car
                (seq-filter (lambda (job)
                              (when-let* ((commit (plist-get (cdr job) :end-commit)))
                                (not (eql 0 (process-file "git" nil nil nil "merge-base" "--is-ancestor" commit "HEAD")))))
                            (agent-workflow-run-jobs run)))))))

(defvar agent-workflow--watch-reading nil
  "The runs whose issue the watch is reading: ((RUN . SINCE)...).
SINCE, the time it began.  One not read after twice
`agent-workflow-queue-check' seconds is taken for lost: read again.")

(defun agent-workflow--watched-p (run)
  "Non-nil if the watch looks at RUN.
Not over, nor asking already whether to go on after its issue was
closed, or its commits gone."
  (not (or (memq (agent-workflow-run-state run) agent-workflow--ended)
           (seq-some (lambda (job) (memq (plist-get (plist-get (cdr job) :ask) :kind) '(closed moved)))
                     (agent-workflow-run-jobs run)))))

(defun agent-workflow-watch-run (run)
  "RUN's issue and branch looked at again: see the top of this file.
Its issue read by its tracker without making Emacs wait if it can (its
:issue-later: `agent-workflow-trackers'), RUN looked at once it's read;
a read of RUN's not over yet: nothing."
  (when-let* (((agent-workflow--watched-p run))
              ((not (when-let* ((reading (assq run agent-workflow--watch-reading)))
                      (< (- (float-time) (cdr reading)) (* 2 agent-workflow-queue-check)))))
              (reading (cons run (float-time))))
    (setq agent-workflow--watch-reading (cons reading (assq-delete-all run agent-workflow--watch-reading)))
    (let ((look (lambda (now)
                  ;; A read taken for lost, or RUN over or asking since:
                  ;; what it read isn't looked at.
                  (when (memq reading agent-workflow--watch-reading)
                    (setq agent-workflow--watch-reading (delq reading agent-workflow--watch-reading))
                    (when (agent-workflow--watched-p run)
                      (with-demoted-errors "agent workflow: %S"
                        (agent-workflow--watch-look run now)))))))
      (if (agent-workflow-run-tracked-p run)
          (agent-workflow--issue-later (agent-workflow-run-project run) (agent-workflow-run-issue run) look)
        ;; Not its tracker's issue (a task, no ticket): its branch only.
        (funcall look nil)))))

(defun agent-workflow--watch-look (run now)
  "RUN looked at, NOW its issue as its tracker has it (nil: its branch only).
What changed by hand acted on, then RUN saved and shown again
\(`agent-workflow--changed'), only if something did: every
`agent-workflow-queue-check' seconds, the run as it was isn't drawn
again."
  (let ((before (agent-workflow-run-info run))
        changed)
    (when now
      ;; Its text: the next steps read it anew.
      (dolist (key '(:title :description :acceptance :notes))
        (unless (equal (plist-get before key) (plist-get now key))
          (setf (plist-get (agent-workflow-run-info run) key) (plist-get now key)
                changed t)
          (agent-workflow--journal run "issue-changed" :what (substring (symbol-name key) 1))))
      ;; Its type, its workflow label: its workflow kept.
      (let ((label (lambda (info) (seq-find (lambda (l) (string-prefix-p "workflow:" l)) (plist-get info :labels)))))
        (unless (and (equal (plist-get before :type) (plist-get now :type))
                     (equal (funcall label before) (funcall label now)))
          (agent-workflow--journal run "issue-changed" :what "type or workflow label"
                                   :type (plist-get now :type) :label (funcall label now))
          (message "%s: its issue's type or workflow label changed: it keeps its workflow"
                   (agent-workflow-run-name run))
          (setf (plist-get (agent-workflow-run-info run) :type) (plist-get now :type)
                (plist-get (agent-workflow-run-info run) :labels) (plist-get now :labels)
                changed t)))
      ;; Its blockers.
      (let ((blockers (and (not (eq (agent-workflow-run-state run) 'queued)) (plist-get now :blockers))))
        (unless (equal blockers (agent-workflow-run-blocked run))
          (setf (agent-workflow-run-blocked run) blockers
                changed t)
          (agent-workflow--journal run "issue-changed" :what "blockers" :blockers (vconcat blockers))
          (agent-workflow--tick-soon)))
      ;; Closed, deferred.
      (when (member (plist-get now :status) '("closed" "deferred"))
        (agent-workflow--journal run "issue-changed" :what "status" :status (plist-get now :status))
        (agent-workflow--stop-running run 'closed (format "its issue was %s by hand: go on (it's in progress again), or cancel the run?"
                                                          (plist-get now :status)))
        (setq changed t)))
    ;; Its branch.
    (when-let* ((gone (agent-workflow--commits-gone run)))
      (agent-workflow--journal run "branch-moved" :jobs (vconcat gone))
      (agent-workflow--stop-running run 'moved (format "the commits of %s aren't on the branch any more (a reset, a force-push?): go on as it is now, or stop?"
                                                       (string-join gone ", ")))
      (setq changed t))
    (when changed
      (agent-workflow--changed run))))

(defun agent-workflow-watch ()
  "Every run not over looked at again (see the top of this file);
this looked at again later while there's one."
  (interactive)
  (let ((active (seq-remove (lambda (run) (memq (agent-workflow-run-state run) agent-workflow--ended))
                            agent-workflow--runs)))
    ;; A read for a run over since, its answer never come: forgotten.
    (setq agent-workflow--watch-reading (seq-filter (lambda (reading) (memq (car reading) active))
                                                    agent-workflow--watch-reading))
    (dolist (run active)
      (with-demoted-errors "agent workflow: %S" (agent-workflow-watch-run run)))
    (cond ((and active (not (timerp agent-workflow--watch-timer)))
           (setq agent-workflow--watch-timer (run-at-time agent-workflow-queue-check agent-workflow-queue-check
                                                          #'agent-workflow-watch)))
          ((and (not active) (timerp agent-workflow--watch-timer))
           (cancel-timer agent-workflow--watch-timer)
           (setq agent-workflow--watch-timer nil)))))

(defun agent-workflow--watch-soon (run)
  "RUN started: its watch started, if it isn't.
One of `agent-workflow--run-handlers'."
  (when (and (not (timerp agent-workflow--watch-timer))
             (not (memq (agent-workflow-run-state run) agent-workflow--ended)))
    (setq agent-workflow--watch-timer (run-at-time agent-workflow-queue-check agent-workflow-queue-check
                                                   #'agent-workflow-watch))))


(provide 'agent-workflow-watch)

;;; agent-workflow-watch.el ends here
