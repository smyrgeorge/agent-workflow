;;; agent-workflow-tracker.el --- A project's issues, from its tracker  -*- lexical-binding: t; -*-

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

;; The project's issues, as runs need them, from its issue tracker
;; (`agent-workflow-trackers'): an issue read, the open ones (the
;; picker), an epic's; what a run writes on its issue (in progress, what
;; each job said, its summary; closed once merged: runs.el, ON THE
;; ISSUE), and what an agent doing a job on one is told and given.
;; Trackers don't come with the package: Beads, GitHub's issues and the
;; others are yours to add (docs/trackers.md).
;;
;; A project no tracker serves: a run is on a task you type (its text
;; its title and description, kept in its run: TASKS, queue.el), or a
;; workflow's own.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-core)

;; ====== THE PROJECT'S TRACKER ======

(defun agent-workflow-tracker (project)
  "PROJECT's issue tracker, or nil.
The first of `agent-workflow-trackers' that tracks its issues (its
:detect); nil if none does."
  (seq-find (lambda (tracker)
              (let ((detect (plist-get tracker :detect)))
                (and (functionp detect) (funcall detect project))))
            agent-workflow-trackers))

(defun agent-workflow--tracker-function (project key &optional required)
  "PROJECT's tracker's function KEY, or nil.
REQUIRED: a user error if there's no tracker, or it has no KEY."
  (let ((tracker (agent-workflow-tracker project)))
    (or (and tracker (plist-get tracker key))
        (when required
          (if tracker
              (agent-workflow--refuse "%s's tracker (%s) has no %s" (agent-workflow--project-name project)
                                      (or (plist-get tracker :name) "unnamed") key)
            (agent-workflow--refuse "%s has no issue tracker (`agent-workflow-trackers'): run on a task \
instead (M-x agent-workflow-run-task, agent-workflow run --task TEXT)"
                                    (agent-workflow--project-name project)))))))

(defun agent-workflow--project-name (project)
  "PROJECT's name, its folder's."
  (file-name-nondirectory (directory-file-name project)))

;; ====== AN ISSUE ======

(defun agent-workflow--issue-normal (issue &optional data)
  "ISSUE (a plist, a tracker's) with each key the engine reads:
those it lacks at their defaults (a task, open, priority 2).  DATA: its
:data kept (the picker's; a run's issue goes into its state.json without)."
  (append (list :id (plist-get issue :id)
                :title (or (plist-get issue :title) "")
                :description (or (plist-get issue :description) "")
                :acceptance (or (plist-get issue :acceptance) "")
                :notes (or (plist-get issue :notes) "")
                :type (or (plist-get issue :type) "task")
                :priority (or (plist-get issue :priority) 2)
                :status (or (plist-get issue :status) "open")
                :labels (plist-get issue :labels)
                :blockers (plist-get issue :blockers))
          (and data (plist-member issue :data) (list :data (plist-get issue :data)))))

(defun agent-workflow-issue (project id)
  "Issue ID of PROJECT, read by its tracker:
a plist (:id :title :description :acceptance :notes :type :priority
:status :labels :blockers), its blockers those it waits for still open.
A user error if there's none, or no tracker."
  (let ((issue (funcall (agent-workflow--tracker-function project :issue t) project id)))
    (unless (plist-get issue :id)
      (user-error "No issue %s" id))
    (agent-workflow--issue-normal issue)))

(defun agent-workflow--issue-later (project id callback)
  "Issue ID of PROJECT read by its tracker, CALLBACK called with it:
as `agent-workflow-issue' gives it, or nil if there's none or it
couldn't be read.  Read without making Emacs wait by the tracker's
:issue-later, CALLBACK called once it's read, from a timer (never in
the middle of the tracker's own code: its sentinel, its :wait); a
tracker without one reads it now, with its :issue, CALLBACK called
before this returns."
  (let ((read (lambda (issue)
                (funcall callback (and (plist-get issue :id) (agent-workflow--issue-normal issue))))))
    (if-let* ((later (agent-workflow--tracker-function project :issue-later)))
        (funcall later project id (lambda (issue) (run-at-time 0 nil read issue)))
      (funcall read (condition-case nil
                        (funcall (agent-workflow--tracker-function project :issue t) project id)
                      (user-error nil))))))

(defun agent-workflow-open-issues (project)
  "PROJECT's open issues, as its tracker lists them:
plists as `agent-workflow-issue' has them, each with :data (all the
tracker has of it, in its own form).  A user error without a tracker."
  (mapcar (lambda (issue) (agent-workflow--issue-normal issue t))
          (funcall (agent-workflow--tracker-function project :issues t) project)))

(defun agent-workflow-epic-issues (project id)
  "The ids of the open issues of PROJECT's epic ID, as its tracker has them.
None if it doesn't say (no :children)."
  (when-let* ((children (agent-workflow--tracker-function project :children)))
    (funcall children project id)))

(defun agent-workflow-issue-types (project)
  "PROJECT's tracker's issue types (its :types).
nil if it says none, or there's no tracker (a task's type is task)."
  (plist-get (agent-workflow-tracker project) :types))

;; ====== WHAT A RUN WRITES ======
;; Through the tracker's :update and :close (runs.el, ON THE ISSUE): a
;; tracker that has neither, nothing.  What fails is said, never an
;; error: the run goes on, its journal the record.

(defun agent-workflow-tracker-write (project id changes)
  "CHANGES written on issue ID of PROJECT by its tracker (its :update).
See `agent-workflow-trackers'.  Nothing if it doesn't write."
  (when-let* ((update (agent-workflow--tracker-function project :update)))
    (condition-case err
        (funcall update project id changes)
      (error (message "agent workflow: %s, %s: %s" id (car changes) (error-message-string err))))))

(defun agent-workflow-tracker-close (project id reason)
  "Issue ID of PROJECT closed for REASON by its tracker (its :close).
Nothing if it doesn't close."
  (when-let* ((close (agent-workflow--tracker-function project :close)))
    (condition-case err
        (funcall close project id reason)
      (error (message "agent workflow: %s not closed: %s" id (error-message-string err))))))

(defun agent-workflow-tracker-wait (&optional timeout)
  "Wait until what the trackers write later is written (their :wait).
TIMEOUT seconds at most each (their own default without); non-nil if it
is."
  (let ((done t))
    (dolist (tracker agent-workflow-trackers)
      (when-let* ((wait (plist-get tracker :wait)))
        (unless (condition-case err
                    (funcall wait timeout)
                  (error (message "agent workflow: %s's writes: %s" (or (plist-get tracker :name) "a tracker")
                                  (error-message-string err))
                         nil))
          (setq done nil))))
    done))

;; Emacs quits: what's left written first (10 s at most).
(defun agent-workflow--tracker-quit-h ()
  "What the trackers write later, written before Emacs quits (10 s at most).
One of `agent-workflow--quit-handlers'."
  (agent-workflow-tracker-wait 10))

;; ====== AN AGENT DOING A JOB ON AN ISSUE ======

(defun agent-workflow-tracker-environment (project id job)
  "The environment variables PROJECT's tracker gives JOB's agent and scripts.
\"NAME=VALUE\" strings, for the agent and the scripts doing JOB on issue
ID (its :environment)."
  (when-let* ((environment (agent-workflow--tracker-function project :environment)))
    (funcall environment project id job)))

(defun agent-workflow-tracker-tools (project)
  "The tools PROJECT's tracker lets an agent on one of its issues use.
Its :tools, rules in Claude Code's syntax (reading the issue)."
  (plist-get (agent-workflow-tracker project) :tools))

(defun agent-workflow-tracker-context (project id job)
  "What PROJECT's tracker tells the agent doing JOB on issue ID, or nil.
Its :context's text."
  (when-let* ((context (agent-workflow--tracker-function project :context))
              (text (funcall context project id job))
              ((stringp text))
              ((not (string-blank-p text))))
    (string-trim text)))

(provide 'agent-workflow-tracker)

;;; agent-workflow-tracker.el ends here
