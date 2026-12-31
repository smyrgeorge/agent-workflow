;;; agent-workflow-flows.el --- Flows: how work moves between roles, read and checked  -*- lexical-binding: t; -*-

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

;; A flow says how an issue moves through the roles of a crew (agents that
;; each take issues by themselves): whose step comes after whose, and what
;; each step's outcome does.  It's written as a workflow is, and read and
;; checked here for whoever shows or follows it.  Nothing runs one:
;;
;;   name: change                    its file's name, if given
;;   description: ...                which issues it's for
;;   jobs:
;;     build:
;;       role: builder               a role's step
;;       parts:                      what's inside it, in order: a name and
;;         suite: "make test"        the regexp of the commands that are it
;;     review:
;;       needs: build
;;       role: reviewer
;;       outcomes:
;;         ok: goto merge            on to a later job, those between skipped
;;         ask: continue             on to the job that needs this one; none:
;;                                   the issue closes
;;     decide:
;;       needs: review
;;       role: user                  a step that waits for the user
;;       outcomes:
;;         approved: continue
;;         changes: rerun build      back to an earlier job
;;         dropped: end              the issue closes
;;         split: [flow change, flow audit check]
;;                                   it closes, another issue at the first job
;;                                   of the flow change, one at audit's check
;;     scan:
;;       needs: decide
;;       workflow: scan              a workflow of the project's
;;     publish:
;;       needs: scan
;;       run: scripts/publish.sh     a command, in the project's main checkout
;;       holds: [project, lib]       the repositories it works on
;;       batch: 4                    run once for 4 issues that wait, at most
;;     merge:
;;       needs: publish
;;       uses: merge                 the issue's branch merged
;;       runs-on: heavy              its commands, on such a machine
;;       batch: 4                    4 issues' branches, with one run of its suite
;;       with:
;;         suite: make test          its tests, on the merge; none: no tests
;;         repositories:             others whose branch merges with it, all or
;;           lib: make test          none: each its tests, or nothing for none
;;           docs:
;;       outcomes:
;;         done: end
;;         failed: rerun build
;;
;; A job takes needs:, outcomes:, and one of role:, workflow:, uses: and run:.
;; Without outcomes:, it has one: done, which is continue.  An agent's
;; (role:, not user) takes parts: too: whoever shows the flow says, from the
;; commands its agent runs, which part it's in.
;;
;; uses: and run: are steps that code does, no agent.  They mean what they do
;; in a workflow.  They end done or failed, no other way: done not among its
;; outcomes: is continue, failed not among them goes to the user.  No issue
;; starts at one.  Whoever reads the flows says that it knows them
;; (`agent-workflow-flows', :code-steps): to a reader from before them, such a
;; job would be a step of nobody's.
;;
;; holds: is of these steps alone: the repositories such a step works on, a
;; name or a list of them, so that whoever follows the flow can run steps on
;; others meanwhile.  project is the project's own; another is a repository's
;; folder's name, one the reader says there is (`agent-workflow-flows',
;; :repositories).  Without holds:, the job has no :holds: what that means is
;; the reader's to say.  changed, of a command alone, is every repository that
;; the issue's work changed: which those are, the reader finds, so it says that
;; it can (`agent-workflow-flows', :holds-changed); to any other it's an error.
;; It's read as the name changed, and so no repository's: one whose folder is
;; called that can't be held.  A merge finds its repositories itself.
;;
;; repositories: of a merge's with: are the other repositories merged with the
;; project's, as one (`agent-workflow-merge-branches').  Each is named as in
;; holds:, but not project, whose tests are suite:.  A reader that ignored
;; them would go on with branches not merged, so it too says that it knows
;; them (`agent-workflow-flows', :merge-repositories).
;;
;; runs-on: is of these steps alone too: one label, the kind of machine that a
;; run's command needs, or a merge's suite and its repositories' commands (the
;; merge itself is made here).  Which machines have it is the reader's to say.
;; One that ignored it would run the command here, so it too says that it knows
;; it (`agent-workflow-flows', :runs-on).
;;
;; batch: is of these steps alone too: how many issues that wait at the step a
;; command may be run once for, or a merge's suite, their branches merged
;; together (`agent-workflow-merge-batch'), a whole number above 0.  Without it,
;; one.  Which issues go together, how the command is told of them and what its
;; failure means for each are the reader's to say, so it too says that it knows
;; it (`agent-workflow-flows', :batch).  A merge with repositories: doesn't take
;; it: several branches in several repositories, all or none, isn't done.
;;
;; FLOW, read: a plist (:name :file :description :jobs ((NAME . JOB)...)
;; :workflows ((NAME . WORKFLOW)...)), WORKFLOW one its jobs name, as
;; `agent-workflow-workflows' gives it, JOB (:name :needs (JOB...) :role
;; ROLE :workflow NAME :kind KIND :suite COMMAND :repositories ((REPOSITORY .
;; COMMAND)...) :command COMMAND :runs-on LABEL :holds (REPOSITORY...) :batch
;; NUMBER :parts ((PART . REGEXP)...) :outcomes ((OUTCOME . THEN)...)), KIND of a step that
;; code does alone: merge, with its :suite or nil, and its :repositories, a
;; COMMAND nil for no tests, or run, with its :command.  REGEXP an Emacs one, THEN one of
;; continue, end, (rerun JOB), (goto JOB) and (flow (FLOW JOB)...), a pair for
;; each issue it leads to.
;;
;; Errors leave a flow out: what a workflow's YAML, names and needs: may
;; have wrong, a job with none of role:, workflow:, uses: and run:, or
;; several, a role not one there is, a workflow the project doesn't have or
;; with errors, a key of a workflow's jobs (approve:, if:, steps:,
;; agent:...), an outcome that isn't one, a rerun, goto or flow naming no
;; job, a rerun of a job not before it, a goto of one not after it, a flow
;; there isn't, a part whose regexp isn't one or matches any command, parts of
;; a step no agent does.  Of a step code does: uses: other than merge, a key
;; of with: but suite and repositories, repositories: with none, one that
;; isn't a name, project or one there isn't, or any at all when the reader
;; doesn't know them, no command, or several lines of them, an outcome but
;; done and failed, one that needs no job, or that another flow leads to, any
;; at all when the reader doesn't know them, a holds: that's empty, or has an
;; item that isn't a name, or a repository there isn't, or changed, of a merge
;; or when the reader doesn't know it, a runs-on: that isn't one label, or any
;; when the reader doesn't know it, a batch: of a merge with repositories:,
;; that isn't a whole number above 0, or any when the reader doesn't know it;
;; holds:, runs-on: or batch: of any other step.
;; Warnings: no description, an unknown key, continue where several jobs need
;; the job, runs-on: of a merge with no command.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-workflows)

;; ====== VARIABLES ======

(defconst agent-workflow--flow-kinds '("role" "workflow" "uses" "run")
  "The keys that say whose step a flow's job is: it has one of them.")

(defconst agent-workflow--flow-refused-keys
  (seq-difference (seq-uniq (append '("approve" "if" "steps" "concurrency" "max-rounds") agent-workflow--step-keys))
                  '("uses" "with" "run"))
  "The keys of a workflow's jobs a flow's don't take.")

(defconst agent-workflow--flow-label-regexp "\\`[A-Za-z0-9][A-Za-z0-9._-]*\\'"
  "A machine's label, as runs-on: names it.")

(defconst agent-workflow--flow-outcomes-said "continue, rerun JOB, goto JOB, flow NAME, flow NAME JOB, or end"
  "What an outcome of a flow may do, as a problem lists it.")

(defvar agent-workflow--flow-files (make-hash-table :test #'equal)
  "The flow files `agent-workflow-flows' read: FILE to its project.
Asked to run one of them, Agent workflow says it's a flow.")

;; ====== A FLOW FILE ======

(defun agent-workflow--flow-load (file)
  "FILE, a flow's, parsed, not checked yet.
A plist: :name (its file's), :file, :text, :data (its YAML as read,
:unread if it isn't) and :problems."
  (let ((name (file-name-sans-extension (file-name-nondirectory file)))
        (text "")
        (problems nil))
    (condition-case err
        (progn
          (setq text (agent-workflow--file-text file))
          (let ((data (agent-workflow--data-read
                       name text (lambda (level line format &rest args)
                                   (push (apply #'agent-workflow--problem level file line format args) problems)))))
            (list :name name :file file :text text :data data :problems (nreverse problems))))
      (error (list :name name :file file :text text :data :unread
                   :problems (list (agent-workflow--problem 'error file 1 "it can't be read: %s"
                                                            (error-message-string err))))))))

(defun agent-workflow--flow-jobs (loaded)
  "The jobs of LOADED (`agent-workflow--flow-load') as read, or nil."
  (let ((data (plist-get loaded :data)))
    (when-let* (((consp data))
                ((agent-workflow--mapping-p data))
                (jobs (cdr (assoc "jobs" data)))
                ((agent-workflow--mapping-p jobs)))
      jobs)))

(defun agent-workflow--flow-first-job (loaded)
  "The first job of LOADED (`agent-workflow--flow-load'), its name.
The first in its file that needs none; nil if it has no jobs."
  (let ((needs (agent-workflow--jobs-needs (agent-workflow--flow-jobs loaded))))
    (car (or (seq-find (lambda (job) (null (cdr job))) needs) (car needs)))))

(defun agent-workflow--flow-code-p (spec)
  "Non-nil if SPEC, a flow's job as read, is a step that code does.
It has uses: or run:, and no role: nor workflow:."
  (and (agent-workflow--mapping-p spec)
       (or (assoc "uses" spec) (assoc "run" spec))
       (not (or (assoc "role" spec) (assoc "workflow" spec)))))

(defun agent-workflow--flow-read (loaded flows roles repositories workflows
                                         code-steps merge-repositories runs-on holds-changed batch)
  "LOADED (`agent-workflow--flow-load') checked: (FLOW . PROBLEMS).
FLOW is a plist (see the top of this file), nil if it has errors.  FLOWS:
those of its folder, loaded; ROLES: the roles' names, REPOSITORIES: the
repositories' (any: not checked); WORKFLOWS: the project's, an alist of a
name and a workflow, or :broken.
CODE-STEPS, MERGE-REPOSITORIES, RUNS-ON, HOLDS-CHANGED and BATCH: as
`agent-workflow-flows' takes them."
  (let* ((name (plist-get loaded :name))
         (file (plist-get loaded :file))
         (data (plist-get loaded :data))
         (jobs (agent-workflow--flow-jobs loaded))
         (flow (list :name name :file file))
         (problems nil))
    (cl-flet ((problem (level path format &rest args)
                (push (apply #'agent-workflow--problem level file
                             (if (integerp path) path (agent-workflow--yaml-line (plist-get loaded :text) path))
                             format args)
                      problems)))
      (cond
       ((eq data :unread))
       ((not (and data (agent-workflow--mapping-p data)))
        (problem 'error 1 "not a flow: its keys (name, description, jobs) and their values"))
       (t
        (pcase-dolist (`(,key . ,value) data)
          (pcase key
            ("name"
             (unless (equal value name)
               (problem 'error '("name") "its name is %s, its file's %s: they must agree"
                        (agent-workflow--shown value) name)))
            ("description"
             (if (and (stringp value) (not (string-blank-p value)))
                 (setq flow (plist-put flow :description (string-trim value)))
               (problem 'warning '("description") "description: empty: say which issues it's for")))
            ("jobs")
            (_ (problem 'warning (list key) "unknown key %s: ignored (name, description, jobs)" key))))
        (unless (assoc "description" data)
          (problem 'warning 1 "no description: say which issues it's for (description: ...)"))
        (cond
         ((not (assoc "jobs" data)) (problem 'error 1 "no jobs: a flow's steps are its jobs (jobs: ...)"))
         ((not jobs) (problem 'error '("jobs") "jobs: each a name, then its keys (role: ...)"))
         (t
          (let ((needs (agent-workflow--jobs-needs jobs)))
            (setq flow (plist-put flow :jobs
                                  (cl-loop for (job . spec) in jobs
                                           collect (cons job (agent-workflow--flow-job-read
                                                              job spec needs flows roles repositories workflows
                                                              code-steps merge-repositories runs-on holds-changed batch
                                                              #'problem)))))
            (agent-workflow--cycle-said needs #'problem)
            (setq flow (plist-put flow :workflows
                                  (cl-loop for used in (seq-uniq (delq nil (mapcar (lambda (job) (plist-get (cdr job) :workflow))
                                                                                   (plist-get flow :jobs))))
                                           collect (assoc used workflows))))))))))
    (setq problems (agent-workflow--by-line (append (plist-get loaded :problems) (nreverse problems))))
    (cons (unless (agent-workflow--errors-p problems) flow) problems)))

(defun agent-workflow--flow-job-read (job spec needs flows roles repositories workflows
                                         code-steps merge-repositories runs-on holds-changed batch problem)
  "The job JOB of a flow, SPEC as read: a plist (see the top of this file).
NEEDS: every job's needs (an alist); FLOWS, ROLES, REPOSITORIES, WORKFLOWS,
CODE-STEPS, MERGE-REPOSITORIES, RUNS-ON, HOLDS-CHANGED and BATCH as
`agent-workflow--flow-read' takes them.  PROBLEM says what's wrong."
  (let ((read (list :name job))
        (path (list "jobs" job))
        (code (agent-workflow--flow-code-p spec)))
    (unless (let ((case-fold-search nil)) (string-match-p agent-workflow--name-regexp job))
      (funcall problem 'error path "job %s: a lowercase letter, then lowercase letters, digits or -" job))
    (if (not (and spec (agent-workflow--mapping-p spec)))
        (funcall problem 'error path "job %s: its keys (one of role:, workflow:, uses: and run:, then needs:, outcomes:)" job)
      (pcase-dolist (`(,key . ,value) spec)
        (let ((at (append path (list key))))
          (pcase key
            ("needs"
             (setq read (plist-put read :needs (agent-workflow--needs-read value at job (mapcar #'car needs) problem))))
            ("role"
             (cond ((not (and (stringp value) (not (string-blank-p value))))
                    (funcall problem 'error at "role %s: a role's name, or user" (agent-workflow--shown value)))
                   ((not (or (eq roles 'any) (equal value "user") (member value roles)))
                    (funcall problem 'error at "role %s: no such role (%s)" value
                             (string-join (seq-uniq (append roles '("user"))) ", ")))
                   (t (setq read (plist-put read :role value)))))
            ("workflow"
             (let ((found (and (stringp value) (cdr (assoc value workflows)))))
               (cond ((not (stringp value))
                      (funcall problem 'error at "workflow %s: a workflow's name" (agent-workflow--shown value)))
                     ((eq found :broken)
                      (funcall problem 'error at "workflow %s: its file has errors (agent-workflow check lists them)" value))
                     ((null found)
                      (funcall problem 'error at "workflow %s: no such workflow (%s)" value
                               (agent-workflow--listed (cl-loop for (name . workflow) in workflows
                                                                unless (eq workflow :broken) collect name))))
                     (t (setq read (plist-put read :workflow value))))))
            ("uses"
             (if (equal value "merge")
                 (setq read (plist-put read :kind 'merge))
               (funcall problem 'error at "job %s: uses %s: only merge" job (agent-workflow--shown value))))
            ("run"
             (when-let* ((command (agent-workflow--flow-command value at (format "job %s: run" job) problem)))
               (setq read (plist-put (plist-put read :kind 'run) :command command))))
            ("with"
             (cond ((not (assoc "uses" spec))
                    (funcall problem 'error at "job %s: with: only for uses: merge" job))
                   ((not (and value (agent-workflow--mapping-p value)))
                    (funcall problem 'error at "job %s: with: its suite (suite: make test), its repositories, or both" job))
                   (t (pcase-dolist (`(,k . ,v) value)
                        (let ((here (append at (list k))))
                          (pcase k
                            ("suite"
                             (when-let* ((suite (agent-workflow--flow-command v here (format "job %s: suite" job) problem)))
                               (setq read (plist-put read :suite suite))))
                            ("repositories"
                             (cond ((not code-steps)) ; Said of the job itself.
                                   ((not merge-repositories)
                                    (funcall problem 'error here "job %s: repositories: the package that reads this flow (agent-workspace, say) is too old to merge them; update it"
                                             job))
                                   (t (setq read (plist-put read :repositories
                                                            (agent-workflow--flow-repositories-read
                                                             v here job repositories problem))))))
                            ;; Not a warning: a suite misspelt would merge untested.
                            (_ (funcall problem 'error here "job %s: with: unknown key %s: only suite and repositories"
                                        job k))))))))
            ("holds"
             (if (or (assoc "role" spec) (assoc "workflow" spec))
                 (funcall problem 'error at "holds: only of a step that code does (uses: merge, run: COMMAND)")
               (when-let* ((holds (agent-workflow--flow-holds-read
                                   value at job repositories
                                   (cond ((not code-steps) t) ; Said of the job itself.
                                         ((assoc "uses" spec)
                                          "only of a command (run: COMMAND): a merge finds the repositories it changes itself")
                                         ((not holds-changed)
                                          "the package that reads this flow (agent-workspace, say) is too old to find them; update it")
                                         (t))
                                   problem)))
                 (setq read (plist-put read :holds holds)))))
            ("runs-on"
             (cond ((or (assoc "role" spec) (assoc "workflow" spec))
                    (funcall problem 'error at "runs-on: only of a step that code does (uses: merge, run: COMMAND)"))
                   ((not code-steps)) ; Said of the job itself.
                   ((not runs-on)
                    (funcall problem 'error at "job %s: runs-on: the package that reads this flow (agent-workspace, say) is too old to run it on another machine; update it"
                             job))
                   ((and (stringp value) (string-match-p agent-workflow--flow-label-regexp value))
                    (setq read (plist-put read :runs-on value)))
                   (t (funcall problem 'error at "job %s: runs-on %s: one machine's label (heavy): letters, digits, ., _ and -"
                               job (agent-workflow--shown value)))))
            ("batch"
             (cond ((or (assoc "role" spec) (assoc "workflow" spec))
                    (funcall problem 'error at "batch: only of a step that code does (uses: merge, run: COMMAND)"))
                   ((not code-steps)) ; Said of the job itself.
                   ((let ((with (cdr (assoc "with" spec))))
                      (and (agent-workflow--mapping-p with) (assoc "repositories" with)))
                    (funcall problem 'error at "job %s: batch: not of a merge with repositories: it merges one issue's branches at a time" job))
                   ((not batch)
                    (funcall problem 'error at "job %s: batch: the package that reads this flow (agent-workspace, say) is too old to do a step for several issues at once; update it"
                             job))
                   ((and (integerp value) (> value 0))
                    (setq read (plist-put read :batch value)))
                   (t (funcall problem 'error at "job %s: batch %s: how many issues it runs for at once, at most: a whole number above 0"
                               job (agent-workflow--shown value)))))
            ("outcomes"
             (if (not (and value (agent-workflow--mapping-p value)))
                 (funcall problem 'error at "outcomes: each an outcome, then what it does (%s)"
                          agent-workflow--flow-outcomes-said)
               (setq read (plist-put read :outcomes
                                     (cl-loop for (outcome . then) in value
                                              for here = (append at (list outcome))
                                              for does = (if (and code (not (member outcome '("done" "failed"))))
                                                             (ignore (funcall problem 'error here "job %s: outcome %s: only done and failed (uses: and run: have no other)"
                                                                              job outcome))
                                                           (agent-workflow--flow-outcome-read
                                                            outcome then here job needs flows problem))
                                              when does collect (cons outcome does))))))
            ("parts"
             (setq read (plist-put read :parts (agent-workflow--flow-parts-read value at job problem))))
            ((pred (lambda (key) (member key agent-workflow--flow-refused-keys)))
             (funcall problem 'error at "%s: not in a flow: a job takes one of role:, workflow:, uses: and run:, and needs:, outcomes:, parts:, with:, holds:, runs-on: and batch:"
                      key))
            (_ (funcall problem 'warning at "unknown key %s: ignored (role, workflow, uses, run, with, holds, runs-on, batch, needs, outcomes, parts)" key)))))
      (let ((kinds (seq-filter (lambda (kind) (assoc kind spec)) agent-workflow--flow-kinds)))
        (cond ((cdr kinds)
               (funcall problem 'error path "job %s: %s: only one of role:, workflow:, uses: and run:" job
                        (mapconcat (lambda (kind) (concat kind ":")) kinds " and ")))
              ((null kinds)
               (funcall problem 'error path "job %s: whose step it is (role: NAME, role: user), its workflow (workflow: NAME), or what code does (uses: merge, run: COMMAND)"
                        job))
              ((not code))
              ((not code-steps)
               (funcall problem 'error (append path kinds) "job %s: %s: a step that code does: the package that reads this flow (agent-workspace, say) is too old to follow it; update it"
                        job (car kinds)))
              ((not (assoc "needs" spec))
               (funcall problem 'error path "job %s: %s: it needs a job before it (needs: JOB): no issue starts at a step that code does"
                        job (car kinds)))))
      (when (and (assoc "parts" spec) (or (assoc "workflow" spec) code (equal (plist-get read :role) "user")))
        (funcall problem 'error (append path '("parts")) "parts: only of an agent's step (role: NAME): its commands say them"))
      (when (and (plist-get read :runs-on) (eq (plist-get read :kind) 'merge)
                 (not (seq-some #'identity (cons (plist-get read :suite) (mapcar #'cdr (plist-get read :repositories))))))
        (funcall problem 'warning (append path '("runs-on")) "job %s: runs-on: this merge has no command to run there (with: its suite)" job))
      (unless (assoc "outcomes" spec)
        (setq read (plist-put read :outcomes (list (cons "done" 'continue)))))
      ;; It ends done whatever its outcomes: say, and goes on then.
      (when (and code (plist-get read :outcomes) (not (assoc "done" (plist-get read :outcomes))))
        (setq read (plist-put read :outcomes (cons (cons "done" 'continue) (plist-get read :outcomes)))))
      ;; An issue is at one step: continue leads to one job.
      (when-let* ((continue (car (rassq 'continue (plist-get read :outcomes))))
                  (next (cl-loop for (other . its) in needs when (member job its) collect other))
                  ((cdr next)))
        (funcall problem 'warning (if (assoc continue (cdr (assoc "outcomes" spec))) (append path (list "outcomes" continue)) path)
                 "%s: continue: several jobs need %s (%s): say which (goto JOB)" continue job (string-join next ", "))))
    read))

(defun agent-workflow--flow-command (value at what problem)
  "VALUE as read at AT, a command on one line, trimmed; nil if it isn't.
\"make test\", say.  PROBLEM says so then, of WHAT (\"job publish: run\")."
  (if (and (stringp value) (not (string-blank-p value)) (not (string-search "\n" (string-trim value))))
      (string-trim value)
    (funcall problem 'error at "%s: one command, on one line (make test); several go in a script" what)
    nil))

(defun agent-workflow--flow-holds-read (value at job repositories changed problem)
  "The repositories the job JOB holds, VALUE as read at AT: their names.
\"lib\" is (\"lib\"), [project, lib, lib] is (\"project\" \"lib\").  One that
isn't a folder's name, or that's neither project nor one of REPOSITORIES
\(any: not checked), is left out, PROBLEM saying why; so is an empty VALUE.
\"changed\" stays as it is, no repository's name: CHANGED is t if JOB may say
it, else why it may not."
  (if (memq value '(nil :null))
      (funcall problem 'error at "job %s: holds: empty: project, or a repository's name, or a list of them" job)
    (let ((several (proper-list-p value)))
      (seq-uniq
       (cl-loop for name in (if several value (list value)) for i from 0
                for here = (if several (append at (list i)) at)
                when (cond ((not (equal name "changed"))
                            (agent-workflow--flow-repository-p name here (format "job %s: holds" job) repositories t problem))
                           ((stringp changed) (ignore (funcall problem 'error here "job %s: holds changed: %s" job changed)))
                           (t))
                collect name)))))

(defun agent-workflow--flow-repository-p (name at what repositories project problem)
  "Non-nil if NAME, read at AT, is one of REPOSITORIES (any: not checked).
Or project, if PROJECT is non-nil.  Else PROBLEM says why, of WHAT (\"job
publish: holds\"): it isn't a folder's name, or there's no such one."
  (cond
   ((not (and (stringp name) (not (string-blank-p name)) (not (member name '("." "..")))
              (not (string-match-p "[/\n]" name))))
    (funcall problem 'error at "%s %s: %sa repository's name (its folder's, no path)"
             what (agent-workflow--shown name) (if project "project, or " ""))
    nil)
   ((not (or (eq repositories 'any) (and project (equal name "project")) (member name repositories)))
    (funcall problem 'error at "%s %s: no such repository (%s)" what name
             (agent-workflow--listed (seq-uniq (append (and project '("project")) repositories))))
    nil)
   (t)))

(defun agent-workflow--flow-repositories-read (value at job repositories problem)
  "The repositories the merge JOB merges too, VALUE as read at AT.
{lib: make test, docs: } is ((\"lib\" . \"make test\") (\"docs\")).
One that's wrong is left out, PROBLEM saying why: project, one there isn't
\(see `agent-workflow--flow-repository-p' for REPOSITORIES), or its command."
  (if (not (and value (agent-workflow--mapping-p value)))
      (funcall problem 'error at "job %s: repositories: each a repository's name, then the command that tests it, or nothing (lib: make test)"
               job)
    (cl-loop for (name . command) in value
             for here = (append at (list name))
             for what = (format "job %s: repositories" job)
             if (equal name "project")
             do (funcall problem 'error here "%s project: it's merged already, its tests are suite: (suite: make test)" what)
             else if (agent-workflow--flow-repository-p name here what repositories nil problem)
             collect (cons name (unless (memq command '(nil :null))
                                  (agent-workflow--flow-command command here (concat what " " name) problem))))))

(defun agent-workflow--flow-parts-read (parts at job problem)
  "PARTS of the job JOB as read at AT: ((PART . REGEXP)...), in their order.
{suite: \"make test\"} is ((\"suite\" . \"make test\")).  One that's wrong is
left out, PROBLEM saying why: its name, or a regexp that isn't one, or that
matches any command."
  (if (not (and parts (agent-workflow--mapping-p parts)))
      (funcall problem 'error at "parts: each a name, then the regexp of the commands that are it")
    (cl-loop for (part . regexp) in parts
             for here = (append at (list part))
             for wrong = (cond
                          ((not (let ((case-fold-search nil)) (string-match-p agent-workflow--name-regexp part)))
                           "a lowercase letter, then lowercase letters, digits or -")
                          ((equal part job) "its step's own name: that's what it's called before its first part")
                          ((not (stringp regexp))
                           (format "%s: a regexp, in quotes" (agent-workflow--shown regexp)))
                          (t (condition-case err
                                 (and (string-match-p regexp "") (format "%s: it matches any command" regexp))
                               (invalid-regexp (format "%s: not a regexp: %s" regexp (cadr err))))))
             if wrong do (funcall problem 'error here "part %s: %s" part wrong)
             else collect (cons part regexp))))

(defun agent-workflow--flow-outcome-read (outcome then at job needs flows problem)
  "What OUTCOME of the job JOB does, THEN as read at AT; nil if it's wrong.
\"rerun build\" is (rerun \"build\"), \"end\" is end, \"flow ticket check\"
is (flow (\"ticket\" \"check\")).  NEEDS and FLOWS as
`agent-workflow--flow-job-read' takes them; PROBLEM says what's wrong."
  (let ((case-fold-search nil)
        (jobs (mapcar #'car needs)))
    (cond
     ((not (string-match-p agent-workflow--name-regexp outcome))
      (funcall problem 'error at "outcome %s: a lowercase letter, then lowercase letters, digits or -" outcome)
      nil)
     ((equal then "continue") 'continue)
     ((equal then "end") 'end)
     ((and (stringp then) (string-match "\\`\\(rerun\\|goto\\)[ \t]+\\([^ \t]+\\)\\'" then))
      (let ((does (intern (match-string 1 then)))
            (other (match-string 2 then)))
        (cond
         ((not (member other jobs))
          (funcall problem 'error at "%s: %s: no such job (%s)" outcome then (string-join jobs ", "))
          nil)
         ((and (eq does 'rerun) (not (or (equal other job) (member other (agent-workflow--before needs job)))))
          (funcall problem 'error at "%s: %s: not a job %s needs (directly or not): it isn't before it" outcome then job)
          nil)
         ((and (eq does 'goto) (not (member job (agent-workflow--before needs other))))
          (funcall problem 'error at "%s: %s: it doesn't need %s (directly or not): it isn't after it" outcome then job)
          nil)
         (t (list does other)))))
     (t
      (let ((targets (cond ((stringp then) (list then))
                           ((proper-list-p then) then))))
        (if (not (and targets
                      (seq-every-p (lambda (target)
                                     (and (stringp target)
                                          (string-match-p "\\`flow[ \t]+[^ \t]+\\(?:[ \t]+[^ \t]+\\)?\\'" target)))
                                   targets)))
            (progn (funcall problem 'error at (if (consp then) "%s %s: a list only of flow NAME, or flow NAME JOB"
                                                (concat "%s %s: " agent-workflow--flow-outcomes-said))
                            outcome (agent-workflow--shown then))
                   nil)
          (let ((read (cl-loop for target in targets for i from 0
                               collect (agent-workflow--flow-target-read
                                        outcome target (if (consp then) (append at (list i)) at) flows problem))))
            (and (not (memq nil read)) (cons 'flow read)))))))))

(defun agent-workflow--flow-target-read (outcome target at flows problem)
  "Where TARGET (\"flow NAME\", \"flow NAME JOB\") leads: (NAME JOB).
JOB is the flow's first if TARGET names none, nil if its file isn't YAML.
TARGET is OUTCOME's, at AT; one of no flow of FLOWS (loaded), or no job of
its, or one that code does, said with PROBLEM: nil."
  (pcase-let* ((`(,_ ,name ,job) (split-string target "[ \t]+" t))
               (flow (seq-find (lambda (flow) (equal (plist-get flow :name) name)) flows))
               (jobs (mapcar #'car (agent-workflow--flow-jobs flow))))
    (cond
     ((not flow)
      (funcall problem 'error at "%s: %s: no such flow (%s)" outcome target
               (string-join (mapcar (lambda (flow) (plist-get flow :name)) flows) ", "))
      nil)
     ;; Its jobs not read: its own file's problem.
     ((and job jobs (not (member job jobs)))
      (funcall problem 'error at "%s: %s: %s has no job %s (%s)" outcome target name job (string-join jobs ", "))
      nil)
     ((and job (agent-workflow--flow-code-p (cdr (assoc job (agent-workflow--flow-jobs flow)))))
      (funcall problem 'error at "%s: %s: %s's %s is a step that code does: no issue starts there" outcome target name job)
      nil)
     (t (list name (or job (agent-workflow--flow-first-job flow)))))))

;; ====== A FOLDER'S FLOWS ======

(cl-defun agent-workflow-flows (directory &key (roles 'any) (repositories 'any)
                                     (project (agent-workflow-project directory))
                                     code-steps merge-repositories runs-on holds-changed batch)
  "The flows of DIRECTORY, its NAME.yml files, read and checked anew.
\(FLOWS . PROBLEMS): FLOWS an alist of a name and its flow (a plist: see
the top of agent-workflow-flows.el), those with errors left out; PROBLEMS,
each (error|warning \"FILE:LINE: what\" FILE LINE \"what\").  ROLES: the
names of the roles there are, a list; a role: naming another is an error,
but user, always known (any, the default: not checked).  REPOSITORIES: the
names of the repositories a holds: or a merge's repositories: may name,
likewise, project always known to holds:.  PROJECT: whose workflows a
workflow: may name (default: DIRECTORY's).  CODE-STEPS: non-nil if you know
the steps that code does, uses: and run: (a job's :kind); else one is an
error, its flow left out.
MERGE-REPOSITORIES: non-nil if you merge a merge's :repositories with the
project's branch; else they're an error likewise.
RUNS-ON: non-nil if you run a step's commands on a machine with its :runs-on,
a label; else it's an error likewise.
HOLDS-CHANGED: non-nil if you find the repositories that an issue changed,
for a command whose holds: has changed (\"changed\" in its :holds); else it's
an error likewise.
BATCH: non-nil if you do a step once for several issues that wait at it, as
many as its :batch, a number, at most: a command run once, or a merge's suite
\(`agent-workflow-merge-batch'); else it's an error likewise.
No such folder: nil."
  (when (file-directory-p directory)
    (let* ((project (and project (file-name-as-directory (expand-file-name project))))
           (loaded (mapcar #'agent-workflow--flow-load
                           (directory-files (expand-file-name directory) t "\\`[^.].*\\.ya?ml\\'")))
           (workflows (and (seq-some (lambda (flow)
                                       (seq-some (lambda (job)
                                                   (and (agent-workflow--mapping-p (cdr job)) (assoc "workflow" (cdr job))))
                                                 (agent-workflow--flow-jobs flow)))
                                     loaded)
                           (agent-workflow--flow-workflows project)))
           flows problems)
      (dolist (flow loaded)
        (puthash (plist-get flow :file) project agent-workflow--flow-files)
        (pcase-let ((`(,read . ,found) (agent-workflow--flow-read flow loaded roles repositories workflows
                                                                       code-steps merge-repositories runs-on holds-changed batch)))
          (setq problems (append problems found))
          (when read
            (push (cons (plist-get flow :name) read) flows))))
      (cons (nreverse flows) problems))))

(defun agent-workflow--flow-workflows (project)
  "PROJECT's workflows a flow may name: ((NAME . WORKFLOW)...).
One whose file has errors is :broken."
  (let ((workflows (agent-workflow-workflows project)))
    (append workflows
            (cl-loop for (_ . file) in (agent-workflow--files project "workflows" "\\`[^.].*\\.ya?ml\\'")
                     for name = (file-name-sans-extension (file-name-nondirectory file))
                     unless (assoc name workflows) collect (cons name :broken)))))

;; ====== NOTHING RUNS ONE ======

(defun agent-workflow--flow-file-p (file)
  "Non-nil if FILE is written as a flow.
One of its jobs has a role:, or an outcome only a flow has."
  (seq-some (lambda (job)
              (let ((spec (cdr job)))
                (and (agent-workflow--mapping-p spec)
                     (or (assoc "role" spec)
                         (let ((outcomes (cdr (assoc "outcomes" spec))))
                           (and (agent-workflow--mapping-p outcomes)
                                (seq-some (lambda (outcome) (agent-workflow--flow-outcome-p (cdr outcome))) outcomes)))))))
            (agent-workflow--flow-jobs (agent-workflow--flow-load file))))

(defun agent-workflow--flow-refused (project name)
  "A user error if NAME, no workflow of PROJECT, is a flow; else nil.
A flow `agent-workflow-flows' read for PROJECT, or one put among its
workflows."
  (when-let* ((name)
              (project (file-name-as-directory (expand-file-name project)))
              (named (lambda (file) (equal (file-name-sans-extension (file-name-nondirectory file)) name)))
              (file (or (cl-loop for file being the hash-keys of agent-workflow--flow-files using (hash-value its)
                                 when (and (equal its project) (funcall named file) (file-exists-p file)) return file)
                        (seq-find (lambda (file) (and (funcall named file) (agent-workflow--flow-file-p file)))
                                  (mapcar #'cdr (agent-workflow--files project "workflows" "\\`[^.].*\\.ya?ml\\'"))))))
    (agent-workflow--refuse "%s is a flow, not a workflow (%s): it says how issues move between roles, whose agents do its steps; nothing runs it"
                            name (abbreviate-file-name file))))

(provide 'agent-workflow-flows)

;;; agent-workflow-flows.el ends here
