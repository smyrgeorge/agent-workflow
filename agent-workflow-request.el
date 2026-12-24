;;; agent-workflow-request.el --- The shell's way in: bin/agent-workflow's requests  -*- lexical-binding: t; -*-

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

;; The shell's way in: bin/agent-workflow.
;;
;; bin/agent-workflow writes its request in a folder of its own (`request':
;; its operation, then the shell's folder, then its process's id; `payload':
;; JSON) and has Emacs answer it (emacsclient: `agent-workflow-request'), the
;; reply JSON in `reply'.
;;
;;   run {"issues": ["demo-a1b", "demo-c3d"], "workflow": "feature"}
;;        (workflow: optional; an epic's id: its open issues; no issues: the
;;        workflow's own run, one with no ticket), or {"task": "TEXT",
;;        "workflow": ...} (a run on a task: queue.el, A TASK) -> {"ok":
;;        true when one started, "started": [{"issue", "workflow", "run",
;;        "state", "why"}...], "refused": [{"issue", "error"}...]}; yours,
;;        refused from an agent's session
;;   done {"outcome": "changes", "notes": "..."} (outcome: optional, done)
;;        -> {"ok": true, "issue", "job", "outcome"}: the step of the agent
;;        that ran it ended (runs.el); refused from anywhere else
;;   back {"issue": "demo-a1b", "job": "build", "step": 0, "note": "...",
;;        "discard": false} (step, note, discard: optional) -> {"ok": true,
;;        "issue", "job", "step", "replaced": [jobs], "lost": [lines]}: the
;;        run sent back (back.el); yours, refused from an agent's session
;;   confirm {"issue": "demo-a1b", "choice": "go", "notes": [{"job":
;;        "review", "note": "..."}...], "more": {"cost": 5, "tokens": N,
;;        "time": "1h"}} (notes, more: optional) -> {"ok": true,
;;        "issue", "job", "choice"}: the run's question answered (back.el,
;;        LOOPS); yours, refused from an agent's session
;;   approve {"issue": "demo-a1b"}, reject {"issue": "demo-a1b", "note":
;;        "..."} -> {"ok": true, "issue", "job"}: the result the run waits
;;        for your OK on approved, or rejected (answers.el, APPROVAL); yours,
;;        refused from an agent's session
;;   answer {"issue": "demo-a1b", "job": "scope", "choices": ["The lexer"],
;;        "note": "..."} (job: optional, the one asking; note: optional) ->
;;        {"ok": true, "issue", "job", "answer": [labels]}: its ask: step
;;        answered (answers.el, AN ASK STEP); yours, refused from an agent's
;;        session
;;   continue {"issue": "demo-a1b", "current": false} (issue: optional,
;;        every interrupted run of the project) -> {"ok": true, "continued":
;;        [{"issue", "jobs"}...]}; cancel {"issue": "demo-a1b"} -> {"ok":
;;        true, "issue"}; pause {"now": false}, unpause {} -> {"ok": true,
;;        "paused"} (resume.el); yours, refused from an agent's session
;;   dry-run {"workflow": "feature", "issue": "demo-a1b", "outcomes":
;;        {"review": ["changes", "approved"]}, "exits": {"build.2": [1,
;;        0]}} (issue, outcomes, exits: optional) -> {"ok": true, "waves":
;;        [[lines]...], "end": {job: status...}, "stopped": why or null,
;;        "branch": what happens to its branch, or null (it stops)}:
;;        nothing run (dry.el); any shell's, an agent's too
;;   logs {"issue": "demo-a1b"} -> {"ok": true, "issue", "workflow",
;;        "run", "state", "why", "log", "journal", "state_file"}: its latest
;;        run, its log.txt made if it's gone (log.el); any shell's
;;   status {"issue": "demo-a1b"} (issue: optional, every run of the project
;;        not over) -> {"ok": true, "runs": [{"issue", "workflow", "run",
;;        "state", "why", "jobs": [{"name", "status", "outcome", "round",
;;        "why"}...], "asking": {"job", "kind"} or null (kind agent: its
;;        agent asks in its session, "question" and "session" too),
;;        "where": {"worktree" (null: gone), "branch", "deleted" (its run
;;        done), "base": {"branch", "commit"} or null, "into", "own",
;;        "with", "uncommitted", "merged", "checkout" (it works in your
;;        checkout: worktree is it)} or null, "spent": {"cost", "tokens", "time"},
;;        "budget": {...} or null, "log"}...]}; any shell's
;;   check {"file": "/abs/feature.yml"} (file: optional) -> {"ok": true
;;        when there's no error (else false, "error": "2 errors"),
;;        "project", "workflows": [names], "agents": [names], "problems":
;;        [{"level", "file", "line", "message"}...]}: the project's
;;        workflows and agents, or the one file, read anew (check.el)

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-agents)
(require 'agent-workflow-workflows)
(require 'agent-workflow-flows)
(require 'agent-workflow-pool)
(require 'agent-workflow-tracker)
(require 'agent-workflow-runs)
(require 'agent-workflow-queue)
(require 'agent-workflow-where)
(require 'agent-workflow-back)
(require 'agent-workflow-answers)
(require 'agent-workflow-resume)
(require 'agent-workflow-budget)
(require 'agent-workflow-log)
(require 'agent-workflow-list)
(require 'agent-workflow-dry)
(require 'agent-workflow-check)


(defun agent-workflow--request-check (directory payload)
  "Check DIRECTORY's project's workflows and agents, or PAYLOAD's file:
the reply, a plist."
  (let* ((default-directory (file-name-as-directory directory))
         (project (agent-workflow-project))
         (file (plist-get payload :file))
         (file (and (stringp file) (not (string-empty-p file)) (expand-file-name file)))
         (problems (progn
                     (when (and file (not (file-exists-p file)))
                       (agent-workflow--refuse "check: no file %s" (abbreviate-file-name file)))
                     (agent-workflow-check-problems project file))))
    (append
     (let ((errors (seq-count (lambda (p) (eq (car p) 'error)) problems)))
       (if (> errors 0)
           (list :ok :false :error (format "%d error%s" errors (if (= errors 1) "" "s")))
         (list :ok t)))
     (list :project (if project (directory-file-name project) :null)
           :workflows (vconcat (unless file (mapcar #'car (agent-workflow-workflows project))))
           :agents (vconcat (unless file (mapcar #'car (agent-workflow-agent-definitions project))))
           :problems (vconcat
                      (mapcar (pcase-lambda (`(,level ,_ ,file ,line ,what))
                                (list :level (symbol-name level) :file file :line line :message what))
                              problems))))))

(defun agent-workflow--request-run (directory payload pid)
  "Start runs on PAYLOAD's issues in DIRECTORY's project.

Start runs on PAYLOAD's issues in DIRECTORY's project, or its workflow's
own run (no issues, a workflow with no ticket): the reply.  Not from an
agent's session (PID, the command's, in one)."
  (when (agent-workflow--request-caller pid)
    (agent-workflow--refuse "run: yours to do, not an agent's"))
  (if (plist-member payload :task)
      (agent-workflow--request-task directory payload)
    (agent-workflow--request-issues directory payload)))

(defun agent-workflow--request-task (directory payload)
  "Start a run on PAYLOAD's task in DIRECTORY's project: the reply."
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (workflow (let ((name (plist-get payload :workflow))) (and (stringp name) (not (string-empty-p name)) name)))
         (run (let ((inhibit-message t)
                    (agent-workflow-from-shell t))
                (agent-workflow--ensure-restored project)
                (let ((run (condition-case err
                               (agent-workflow-start-task-run project (or (plist-get payload :task) "")
                                                              :workflow workflow :by "you")
                             (user-error (agent-workflow--refuse "nothing started: %s"
                                                                 (error-message-string err))))))
                  ;; Its pane opened, as a run on an issue's.
                  (agent-workflow--started (list run) nil)
                  run))))
    (list :ok t :error :null
          :started (vector (agent-workflow--run-reply run))
          :refused [])))

(defun agent-workflow--request-inputs (payload)
  "PAYLOAD's inputs ([{\"name\", \"value\"}...]) as an alist.
Each a name and its value; one given twice, its last."
  (reverse (mapcar (lambda (input) (cons (plist-get input :name) (plist-get input :value)))
                   (append (plist-get payload :inputs) nil))))

(defun agent-workflow--request-issues (directory payload)
  "Start runs on PAYLOAD's issues in DIRECTORY's project: the reply.
See `agent-workflow--request-run'."
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (issues (append (plist-get payload :issues) nil))
         (workflow (let ((name (plist-get payload :workflow))) (and (stringp name) (not (string-empty-p name)) name)))
         (refused nil)
         (expanded (seq-mapcat (lambda (issue)
                                 (condition-case err
                                     ;; An epic: its open issues (its tracker giving
                                     ;; them; else refused as the picker's).
                                     (if (and (equal (plist-get (agent-workflow-issue project issue) :type) "epic")
                                              (agent-workflow--tracker-function project :children))
                                         (or (agent-workflow-epic-issues project issue)
                                             (progn (push (cons issue "an epic with no open issue") refused) nil))
                                       (list issue))
                                   (user-error (push (cons issue (error-message-string err)) refused) nil)))
                               issues)))
    (unless (or issues workflow)
      (agent-workflow--refuse "run: which issues? agent-workflow run ISSUE..., or a workflow with no ticket: agent-workflow run --workflow NAME"))
    (when (and issues (agent-workflow--request-inputs payload))
      (agent-workflow--refuse "run: --input only for a workflow with no ticket (run --workflow NAME --input NAME=VALUE)"))
    (pcase-let ((`(,started . ,more) (let ((inhibit-message t)
                                           (agent-workflow-from-shell t))
                                       (if issues
                                           (agent-workflow-run-ticket expanded workflow project)
                                         (agent-workflow-run workflow project
                                                             (agent-workflow--request-inputs payload))))))
      (setq refused (append (nreverse refused) more))
      (list :ok (if started t :false)
            :error (if started :null (format "nothing started: %s"
                                             (mapconcat (lambda (r) (format "%s (%s)" (car r) (cdr r))) refused "; ")))
            :started (vconcat (mapcar #'agent-workflow--run-reply started))
            :refused (vconcat (mapcar (lambda (r) (list :issue (car r) :error (cdr r))) refused))))))

;; ITS LOG, ITS STATE

(defun agent-workflow--run-reply (run)
  "RUN as a reply says it:
its issue, workflow, number, state, what it waits for, its inputs, its
files (log.txt, made if it's gone; its journal; its state.json)."
  (list :issue (agent-workflow-run-issue run)
        :workflow (plist-get (agent-workflow-run-workflow run) :name)
        :run (agent-workflow-run-n run)
        :state (symbol-name (agent-workflow-run-state run))
        :why (or (agent-workflow-run-why run) :null)
        :inputs (agent-workflow--inputs-json (agent-workflow-run-inputs run))
        :log (agent-workflow-log-file run)
        :journal (expand-file-name "journal.jsonl" (agent-workflow-run-dir run))
        :state_file (expand-file-name "state.json" (agent-workflow-run-dir run))))

(defun agent-workflow--issue-run (project issue)
  "ISSUE's latest run in PROJECT: this Emacs's, else read from its folder;
a user error if it has none."
  (unless (and (stringp issue) (not (string-empty-p issue)))
    (agent-workflow--refuse "which issue?"))
  (or (car (sort (seq-filter (lambda (run) (equal (agent-workflow-run-issue run) issue))
                             (agent-workflow-runs-of project))
                 (lambda (a b) (> (agent-workflow-run-n a) (agent-workflow-run-n b)))))
      (let* ((root (expand-file-name issue (agent-workflow--runs-directory project)))
             (numbers (and (file-directory-p root)
                           (sort (delq nil (mapcar (lambda (dir) (and (string-match-p "\\`[0-9]+\\'" dir)
                                                                      (string-to-number dir)))
                                                   (directory-files root)))
                                 #'>)))
             (dir (and numbers (file-name-as-directory (expand-file-name (number-to-string (car numbers)) root)))))
        (and dir (or (gethash dir agent-workflow--read-runs)
                     (when-let* ((run (agent-workflow--read-run dir)))
                       (puthash dir run agent-workflow--read-runs)))))
      (user-error "%s has no run" issue)))

(defun agent-workflow--where-reply (run)
  "Where RUN's work is (`agent-workflow-run-where'), for status's reply."
  (if-let* ((where (agent-workflow-run-where run)))
      (let ((base (plist-get where :base)))
        (list :worktree (or (plist-get where :worktree) :null)
              :branch (or (plist-get where :branch) :null)
              :deleted (if (plist-get where :deleted) t :false)
              :base (if base (list :branch (or (plist-get base :branch) :null) :commit (plist-get base :commit)) :null)
              :into (plist-get where :into)
              :own (plist-get where :own)
              :with (plist-get where :with)
              :uncommitted (plist-get where :uncommitted)
              :merged (if (plist-get where :merged) t :false)
              :checkout (if (plist-get where :checkout) t :false)))
    :null))

(defun agent-workflow--request-status (directory payload)
  "The reply to status:
PAYLOAD's issue's latest run, else DIRECTORY's project's runs not over."
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (issue (plist-get payload :issue)))
    (agent-workflow--ensure-restored project)
    (list :ok t
          :runs (vconcat
                 (mapcar (lambda (run)
                           (let ((asking (agent-workflow-asking run))
                                 (agent-asking (agent-workflow-agent-asking run))
                                 (spent (agent-workflow-run-spent-now run))
                                 (budget (agent-workflow-run-budget run)))
                             (append (agent-workflow--run-reply run)
                                     (list :jobs (vconcat
                                                  (mapcar (lambda (job)
                                                            (let ((state (cdr job)))
                                                              (list :name (car job)
                                                                    :status (symbol-name (plist-get state :status))
                                                                    :outcome (or (plist-get state :outcome) :null)
                                                                    :round (or (plist-get state :round) 0)
                                                                    :why (or (plist-get state :why) :null))))
                                                          (agent-workflow-run-jobs run)))
                                           :asking (cond
                                                    (asking
                                                     (append
                                                      (list :job (car asking)
                                                            :kind (let ((kind (plist-get (cdr asking) :kind)))
                                                                    (if kind (symbol-name kind) "loop")))
                                                      ;; An ask: step's: its question and options.
                                                      (when (eq (plist-get (cdr asking) :kind) 'ask)
                                                        (let ((step (nth (plist-get (cdr asking) :step)
                                                                         (plist-get (agent-workflow--job-spec run (car asking))
                                                                                    :steps))))
                                                          (list :question (plist-get step :ask)
                                                                :options (vconcat (agent-workflow-ask-labels step))
                                                                :multiple (if (plist-get step :multiple) t :false))))))
                                                    (agent-asking
                                                     (let ((agent (plist-get (agent-workflow--job run (car agent-asking))
                                                                             :agent)))
                                                       (list :job (car agent-asking) :kind "agent"
                                                             :question (or (plist-get (cdr agent-asking) :what) :null)
                                                             :session (or (and agent (agent-workflow-agent-name agent))
                                                                          :null))))
                                                    (t :null))
                                           :where (agent-workflow--where-reply run)
                                           :spent (list :cost (plist-get spent :cost) :tokens (plist-get spent :tokens)
                                                        :time (plist-get spent :time))
                                           :budget (if budget
                                                       (list :cost (or (plist-get budget :cost) :null)
                                                             :tokens (or (plist-get budget :tokens) :null)
                                                             :time (or (plist-get budget :time) :null))
                                                     :null)))))
                         (if (and (stringp issue) (not (string-empty-p issue)))
                             (list (agent-workflow--issue-run project issue))
                           (seq-remove (lambda (run) (memq (agent-workflow-run-state run) agent-workflow--ended))
                                       (agent-workflow-runs-of project))))))))

;; WHO ASKS
;; Not what its shell says (AGENT_WORKFLOW_ISSUE can be unset or changed) but
;; where a request comes from: the script sends its process's id, and the
;; agent whose session's process is one of its ancestors sent it.

(defun agent-workflow--pid-ancestors (pid)
  "PID and its ancestors' ids, itself first (at most 64)."
  (let ((pids nil))
    (while (and (natnump pid) (> pid 1) (not (memq pid pids)) (< (length pids) 64))
      (push pid pids)
      (setq pid (alist-get 'ppid (process-attributes pid))))
    (nreverse pids)))

(defun agent-workflow--request-caller (pid)
  "The pool's agent whose session ran the command that sent a request:
the one whose session's process is an ancestor of PID (the script's);
nil."
  (when-let* ((ancestors (and pid (agent-workflow--pid-ancestors pid))))
    (seq-find (lambda (agent)
                (when-let* ((process (agent-workflow--session-process (agent-workflow-agent-buffer agent))))
                  (and (process-live-p process) (memq (process-id process) ancestors))))
              agent-workflow--agents)))

(defun agent-workflow--request-done (payload pid)
  "End the step of the agent that sent it (PID, its script's), as PAYLOAD says:
the reply."
  (let ((agent (or (agent-workflow--request-caller pid)
                   (agent-workflow--refuse "done: only an agent of a run ends its step, from its own session"))))
    (pcase-let* ((one (let ((one (plist-get payload :one))) (and (stringp one) (not (string-empty-p one)) one)))
                 ;; One argument, a word (an outcome's name, as `done changes'):
                 ;; the outcome, refused if it isn't one of its job's; text
                 ;; with spaces, the notes.
                 (word (and one (string-match-p agent-workflow--name-regexp one)))
                 (`(,run ,job ,outcome)
                  (agent-workflow-done agent
                                       (if word one (plist-get payload :outcome))
                                       (if (and one (not word)) one (plist-get payload :notes)))))
      (list :ok t :issue (agent-workflow-run-issue run) :job job :outcome outcome))))

(defun agent-workflow--request-back (directory payload pid)
  "Send DIRECTORY's project's run on PAYLOAD's issue back, as it says:
the reply.  Not from an agent's session (PID, the command's, in one)."
  (when (agent-workflow--request-caller pid)
    (agent-workflow--refuse "back: yours to do, not an agent's"))
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (issue (plist-get payload :issue))
         (_ (agent-workflow--ensure-restored project))
         (run (or (car (last (seq-filter (lambda (run) (equal (agent-workflow-run-issue run) issue))
                                         (agent-workflow-runs-of project))))
                  (user-error "back: %s has no run" issue)))
         (job (plist-get payload :job))
         (step (or (plist-get payload :step) 0))
         (discard (plist-get payload :discard))
         (lost (and discard (agent-workflow-back-lost run job)))
         (replaced (agent-workflow--back run job :step step :note (plist-get payload :note) :discard discard
                                        :by "you")))
    (list :ok t :issue issue :job job :step step :replaced (vconcat replaced)
          :lost (vconcat (append (car lost) (cdr lost))))))

(defun agent-workflow--request-confirm (directory payload pid)
  "Answer the question of DIRECTORY's project's run on PAYLOAD's issue:
the reply.  Not from an agent's session (PID, the command's, in one)."
  (when (agent-workflow--request-caller pid)
    (agent-workflow--refuse "confirm: yours to answer, not an agent's"))
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (issue (plist-get payload :issue))
         (_ (agent-workflow--ensure-restored project))
         (run (or (agent-workflow-run-of project issue) (user-error "confirm: %s has no run" issue)))
         (job (car (agent-workflow-asking run)))
         (notes (mapcar (lambda (note) (cons (plist-get note :job) (plist-get note :note)))
                        (append (plist-get payload :notes) nil)))
         (more (let ((more (plist-get payload :more)))
                 (and more (list :cost (plist-get more :cost) :tokens (plist-get more :tokens)
                                 :time (and (plist-get more :time) (agent-workflow--duration (plist-get more :time)))))))
         (choice (agent-workflow--confirm run (plist-get payload :choice) :notes notes :more more)))
    (list :ok t :issue issue :job job :choice choice)))

(defun agent-workflow--request-approval (directory payload pid reject)
  "Approve (REJECT: reject, with PAYLOAD's note)
the result DIRECTORY's project's run on PAYLOAD's issue waits for your
OK on: the reply.  Not from an agent's session."
  (when (agent-workflow--request-caller pid)
    (agent-workflow--refuse "%s: yours to decide, not an agent's" (if reject "reject" "approve")))
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (issue (plist-get payload :issue))
         (_ (agent-workflow--ensure-restored project))
         (run (or (agent-workflow-run-of project issue) (user-error "%s has no run" issue)))
         (job (if reject
                  (agent-workflow--reject run (or (plist-get payload :note) ""))
                (agent-workflow--approve run))))
    (list :ok t :issue issue :job job)))

(defun agent-workflow--request-answer (directory payload pid)
  "Answer the ask: step of DIRECTORY's project's run on PAYLOAD's issue:
the reply.  Not from an agent's session (PID, the command's, in one)."
  (when (agent-workflow--request-caller pid)
    (agent-workflow--refuse "answer: yours to answer, not an agent's"))
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (issue (plist-get payload :issue))
         (_ (agent-workflow--ensure-restored project))
         (run (or (agent-workflow-run-of project issue) (user-error "%s has no run" issue)))
         (job (let ((job (plist-get payload :job))) (and (stringp job) (not (string-empty-p job)) job)))
         (answered (agent-workflow--answer run job (append (plist-get payload :choices) nil)
                                           :note (plist-get payload :note))))
    (list :ok t :issue issue :job (car answered) :answer (vconcat (cdr answered)))))

(defun agent-workflow--request-project (directory pid what)
  "DIRECTORY's project, its runs read back, for WHAT (an operation):
a user error from an agent's session (PID, the command's, in one), or
outside a repository."
  (when (agent-workflow--request-caller pid)
    (agent-workflow--refuse "%s: yours to do, not an agent's" what))
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository"))))
    (agent-workflow--ensure-restored project)
    project))

(defun agent-workflow--request-continue (directory payload pid)
  "Continue PAYLOAD's issue's run.

Continue PAYLOAD's issue's run (none: every interrupted run of
DIRECTORY's project): the reply."
  (let* ((project (agent-workflow--request-project directory pid "continue"))
         (issue (plist-get payload :issue))
         (runs (if (and (stringp issue) (not (string-empty-p issue)))
                   (list (or (agent-workflow-run-of project issue) (user-error "%s has no run" issue)))
                 (seq-filter #'agent-workflow--interrupted (agent-workflow-runs-of project)))))
    (unless (seq-some #'agent-workflow--interrupted runs)
      (agent-workflow--refuse "continue: no run was interrupted"))
    (list :ok t :continued
          (vconcat (mapcar (lambda (run)
                             (list :issue (agent-workflow-run-issue run)
                                   :jobs (vconcat (agent-workflow--continue run :current (plist-get payload :current)))))
                           runs)))))

(defun agent-workflow--request-dry-run (directory payload)
  "A dry run in DIRECTORY's project, as PAYLOAD says: the reply."
  (let* ((default-directory (file-name-as-directory directory))
         (project (or (agent-workflow-project) (user-error "Not in a git repository")))
         (name (plist-get payload :workflow))
         (spec (or (alist-get name (agent-workflow-workflows project) nil nil #'equal)
                   (agent-workflow--flow-refused project name)
                   (agent-workflow--refuse "dry-run: no workflow %s" name)))
         (issue (plist-get payload :issue))
         (info (agent-workflow--dry-info project spec (and (stringp issue) (not (string-empty-p issue)) issue)))
         (chosen (lambda (object)
                   (cl-loop for (key value) on object by #'cddr
                            collect (cons (substring (symbol-name key) 1) (append value nil)))))
         (result (agent-workflow--dry-run spec :info info :outcomes (funcall chosen (plist-get payload :outcomes))
                                         :exits (funcall chosen (plist-get payload :exits))
                                         :definitions (agent-workflow-agent-definitions project)
                                         :project project
                                         :inputs (agent-workflow--request-inputs payload))))
    (list :ok t
          :inputs (agent-workflow--inputs-json (plist-get result :inputs))
          :waves (vconcat (mapcar #'vconcat (plist-get result :waves)))
          :end (cl-loop for (job . status) in (plist-get result :end)
                        append (list (intern (concat ":" job)) (symbol-name status)))
          :stopped (or (plist-get result :stopped) :null)
          :branch (or (plist-get result :branch) :null))))

(defun agent-workflow-request (dir)
  "Answer bin/agent-workflow's request in DIR (see the top of this file):
its reply written to DIR/reply.  Return t."
  (let* ((lines (split-string (with-temp-buffer
                                (insert-file-contents (expand-file-name "request" dir))
                                (buffer-string))
                              "\n"))
         (op (nth 0 lines))
         (directory (nth 1 lines))
         (pid (and (nth 2 lines) (string-match-p "\\`[0-9]+\\'" (nth 2 lines)) (string-to-number (nth 2 lines))))
         (payload-file (expand-file-name "payload" dir))
         (reply
          (condition-case err
              (let ((payload (when (file-exists-p payload-file)
                               (with-temp-buffer
                                 (let ((coding-system-for-read 'utf-8))
                                   (insert-file-contents payload-file))
                                 (json-parse-buffer :object-type 'plist :null-object nil
                                                    :false-object nil)))))
                (pcase op
                  ("check" (agent-workflow--request-check directory payload))
                  ("dry-run" (agent-workflow--request-dry-run directory payload))
                  ("run" (agent-workflow--request-run directory payload pid))
                  ("status" (agent-workflow--request-status directory payload))
                  ("logs"
                   (let* ((default-directory (file-name-as-directory directory))
                          (project (or (agent-workflow-project) (user-error "Not in a git repository"))))
                     (agent-workflow--ensure-restored project)
                     (append (list :ok t)
                             (agent-workflow--run-reply (agent-workflow--issue-run project (plist-get payload :issue))))))
                  ("done" (agent-workflow--request-done payload pid))
                  ("back" (agent-workflow--request-back directory payload pid))
                  ("confirm" (agent-workflow--request-confirm directory payload pid))
                  ("approve" (agent-workflow--request-approval directory payload pid nil))
                  ("reject" (agent-workflow--request-approval directory payload pid t))
                  ("answer" (agent-workflow--request-answer directory payload pid))
                  ("continue" (agent-workflow--request-continue directory payload pid))
                  ("cancel"
                   (let* ((project (agent-workflow--request-project directory pid "cancel"))
                          (issue (plist-get payload :issue))
                          (run (or (agent-workflow-run-of project issue) (user-error "%s has no run" issue))))
                     (agent-workflow--cancel run)
                     (list :ok t :issue issue)))
                  ((or "pause" "unpause")
                   (agent-workflow--request-project directory pid op)
                   (let ((inhibit-message t))
                     (if (equal op "pause") (agent-workflow-pause (plist-get payload :now)) (agent-workflow-unpause)))
                   (list :ok t :paused (if agent-workflow--paused t :false)))
                  (_ (list :ok :false :error (format "unknown operation %S; operations: %s" op
                                                     "run, done, back, confirm, approve, reject, answer, continue, cancel, pause, unpause, dry-run, check, logs, status")))))
            (json-parse-error (list :ok :false :error (format "not JSON: %s" (error-message-string err))))
            (error (list :ok :false :error (error-message-string err))))))
    (let ((coding-system-for-write 'utf-8-unix)
          ;; One that can't be written as JSON: an error said, not none.
          (json (condition-case err
                    (json-serialize (agent-ui-to-json reply))
                  (error (json-serialize
                          (agent-ui-to-json
                           (list :ok :false
                                 :error (format "its reply couldn't be written as JSON: %s"
                                                (error-message-string err)))))))))
      (with-temp-file (expand-file-name "reply" dir)
        (insert json "\n")))
    t))

(provide 'agent-workflow-request)

;;; agent-workflow-request.el ends here
