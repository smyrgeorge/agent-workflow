;;; agent-workflow-workflows.el --- Workflows: their jobs and steps, read and checked  -*- lexical-binding: t; -*-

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

;; Workflows: the work, as GitHub Actions describes it, some steps an
;; LLM.
;;
;; A workflow is a YAML file, NAME.yml (or .yaml), read with yaml.el:
;;
;;   name: feature                  its file's name, if given
;;   description: ...
;;   ticket: true                   it runs on a ticket (an issue, or a
;;                                  task), and only on one; default false:
;;                                  its own run, on none
;;   runs-in: checkout              its jobs work in your checkout, on its
;;                                  branch; default worktree (its own)
;;   for: [feature, task]           the issue types it's offered for
;;   concurrency: 3                 agents on its runs at once
;;   budget: {cost: 15, tokens: 2000000, time: 3h}
;;   max-rounds: 10                 a job sending the work back, then asked
;;   branch: keep                   its issue's branch once its run is done:
;;                                  delete (the default: once merged) or keep
;;   inputs:                        what its run is given (no ticket only):
;;     version:                     a name, then its keys: description:,
;;       required: true             type: (string, the default; text,
;;       pattern: '^[0-9.]+$'       number, boolean), options: (a choice),
;;     kind: {options: [a, b]}      default:, required:, pattern: (an
;;                                  Emacs regexp); {inputs.NAME} in prompts
;;   jobs:
;;     build:                       a job: a lowercase letter, then letters,
;;       steps:                     digits or -
;;         - agent: build           an LLM in agent-shell, agents/build.md
;;           prompt: Build {issue}.
;;         - run: tests/run.sh      any program (inline: run: |, shell:
;;           name: test             python...); a name, its step's
;;           timeout: 10m
;;           retries: 3
;;           retry-from: test       its retry starts again there (an
;;                                  earlier step, or its own: the default)
;;     review:
;;       needs: build               after it (a list too)
;;       if: (eq (issue-type) 'bug) Lisp, evaluated as the job starts
;;       agent: review              one step's keys on the job itself
;;       approve: true
;;       outcomes: {changes: rerun build, approved: continue}
;;       max-rounds: 10
;;       concurrency: 1
;;     leaks:
;;       workflow: leaks            a whole workflow, its jobs put in the
;;       with: {pushed: 5}          run (imports.el); with: its inputs
;;   A step is agent: (with prompt:, and kind:, model: and effort:, over its
;;   agent's), run: (with shell:), elisp: (Lisp in
;;   your Emacs), uses: (a built-in: merge, its with: {suite: make
;;   test}) or ask: (a question for you, with options: [A, B] or
;;   {label:, detail:, outcome:} each, multiple: and note:), with name:,
;;   timeout:, retries:, retry-from: (a step, its name or number), on-fail:
;;   (an agent, or {run: a script, agent: an agent}: the script first),
;;   approve:, rewrites-history: (true: a run: or elisp: step giving the
;;   branch's commits new ids, a filter of its history: its job edits, and
;;   the jobs' commits it rewrites aren't taken for a reset of yours).
;;
;; WORKFLOW, read: a plist (:name :file :description :ticketless (no ticket:
;; true) :checkout (runs-in: checkout) :for :concurrency
;; :budget (:cost :tokens :time) :max-rounds :branch (delete|keep; nil:
;; delete) :inputs ((NAME . INPUT)...) :jobs ((NAME . JOB)...)), INPUT
;; (:name :description :type string|text|number|boolean :options (LABEL...)
;; :default (as a run keeps it: a string) :required :pattern), JOB (:name :needs
;; :if :concurrency :approve :outcomes ((OUTCOME . continue|(rerun JOB))...)
;; :max-rounds :steps (STEP...)); one running a workflow (:name :needs :if
;; :workflow NAME :with ((KEY . VALUE)...)) has no steps until its
;; workflow is put in (`agent-workflow--imports-expand'), STEP (:kind
;; agent|run|elisp|uses|ask :agent :name :prompt :agent-kind (its kind:)
;; :model :effort :run :shell :elisp :uses
;; :with :ask (its question) :options ((:label :detail :outcome)...) :multiple
;; :note :timeout
;; :retries :retry-from (an index of its job's steps) :on-fail (an agent)
;; :on-fail-run (a script) :approve :rewrites-history),
;; durations in seconds.  Nothing in it is run here: if: and elisp: are only
;; read, to check them.
;;
;; A problem names the file and line (yaml.el gives none: found again in the
;; text, `agent-workflow--yaml-line').  Errors leave the workflow out: YAML that
;; doesn't parse, no jobs, a name (its file's) not a lowercase letter then
;; letters, digits or -, a name: not its file's, a needs, rerun or {jobs.X...}
;; naming no job, needs going round, a step with no kind or two, an agent: or
;; on-fail: naming no agent, a uses: no built-in, a shell: without run:, a
;; step's name: not a name or another's of its job, a retry-from: naming no
;; step of its job or one after it, a prompt:, kind:, model: or effort: on a
;; step not an agent's, a kind: not one there is, an if: not one Lisp form, an
;; elisp: not Lisp, a variable not one there is, a number, duration or
;; true/false that isn't one, a branch: neither delete nor keep, a ticket:
;; neither true nor false, a runs-in: neither worktree nor checkout, uses:
;; merge in one that runs in your checkout, an ask: without two options or
;; more (each a label, unique), options:, multiple: or note: on a step not
;; an ask:, an option's outcome: not done nor one of its job's outcomes:,
;; or with multiple: true, rewrites-history: on a step not a run: nor an
;; elisp:, inputs: in a workflow on a ticket, a job running a workflow
;; (workflow:) with a key but needs:, if: and with:, a rerun of one, a
;; {jobs.X...} of one (not of a job of its: X.JOB), a role: or an
;; outcome only a flow has (goto, flow, end: flows.el), an input's
;; name not a name, a type: not one there is, options: (fewer than two, or
;; two the same) or pattern: (not a regexp) on an input not a string's, a
;; default: its input doesn't take, {inputs.X} of no input.  Warnings: an
;; unknown key, required: with a default: or on a boolean, (input 'X) in an
;; if: or elisp: of no input, a for:
;; type the project's tracker doesn't have (if it says its types), a for:
;; in a workflow with no ticket, a {jobs.X...} of a job not before it, retries:,
;; retry-from: or on-fail: on an agent step, a model: or effort: not one there
;; is, a kind:, model: or effort: on an agent step after its job's first (its
;; agent's session goes on, as it started), no description, {issue.title}... in
;; a prompt of a workflow with no ticket, branch: in one that runs in your
;; checkout.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-agents)
(require 'agent-workflow-tracker)
(require 'agent-workflow-imports)

(declare-function yaml-parse-string "yaml")

;; ====== VARIABLES ======

(defconst agent-workflow-builtins '(("merge" "suite"))
  "The built-in steps (uses:), each with the keys its with: takes.")

(defvar agent-workflow--reading-types nil
  "While a project's workflows are read: its tracker's issue types, or nil.
A for: naming another is warned about (`agent-workflow-issue-types').")

(defconst agent-workflow-input-types '("string" "text" "number" "boolean")
  "The types a workflow's input may have (its type:), string the default.")

(defvar agent-workflow--reading-inputs :any
  "While a workflow's jobs are read: the names of its inputs, a list.
:any otherwise: {inputs.NAME} not checked (an agent's file).")

(defvar agent-workflow--reading-imports nil
  "While a workflow's jobs are read: those running a workflow (workflow:).
Their names: a list.  A rerun or a {jobs.X...} of one is refused; a
{jobs.X.JOB...}, a job of its workflow, checked once it's put in
\(`agent-workflow--imports-expand').")

(defconst agent-workflow--step-keys
  '("name" "agent" "prompt" "kind" "model" "effort" "run" "shell" "elisp" "uses" "with" "timeout" "retries"
    "retry-from" "on-fail" "approve" "ask" "options" "multiple" "note" "rewrites-history")
  "A step's keys.")

(defvar agent-workflow--workflows-cache (make-hash-table :test #'equal)
  "A project's workflows, as last read: project to (STAMP (WORKFLOWS .
PROBLEMS)), STAMP the files (its agents' too) and their times.")

;; ====== A WORKFLOW FILE ======

(defvar yaml--string-values)

(defun agent-workflow--yaml-parse (text)
  "TEXT parsed as YAML:
mappings alists with string keys, sequences lists, true t, false :false,
null :null; a quoted scalar (\"true\", '42') or a block one (| >) a
string, as YAML has it (yaml.el reads them as plain ones)."
  (require 'yaml)
  (let ((event (symbol-function 'yaml--scalar-event)))
    (cl-letf (((symbol-function 'yaml--scalar-event)
               (lambda (style value)
                 (let ((yaml--string-values (or yaml--string-values
                                                (member style '("single" "double" "folded")))))
                   (funcall event style value)))))
      (yaml-parse-string text :object-type 'alist :object-key-type 'string :sequence-type 'list
                         :null-object :null :false-object :false))))

(defun agent-workflow--mapping-p (value)
  "Non-nil if VALUE is a YAML mapping, as read.

Non-nil if VALUE is a YAML mapping, as read (an alist, maybe empty; not
one of its pairs, (KEY . SCALAR), a mapping given where a list goes)."
  (and (proper-list-p value) (seq-every-p (lambda (pair) (and (consp pair) (stringp (car pair)))) value)))

(defun agent-workflow--list-of (value)
  "VALUE if it's a YAML sequence as read (a proper list), else nil:
its problem said where it's read."
  (and (proper-list-p value) value))

(defun agent-workflow--names (value)
  "VALUE, a name or a list of them, as a list; nil if it isn't."
  (cond ((stringp value) (list value))
        ((and (listp value) (seq-every-p #'stringp value)) value)))

(defun agent-workflow--one-form-p (text)
  "Non-nil if TEXT is one Lisp form, nothing after it."
  (condition-case nil
      (let ((end (cdr (read-from-string text))))
        (string-blank-p (substring text end)))
    (error nil)))

(defun agent-workflow--lisp-p (text)
  "Non-nil if TEXT reads as Lisp forms, one or more."
  (condition-case nil
      (let ((start 0) (forms 0))
        (while (not (string-blank-p (substring text start)))
          (setq start (cdr (read-from-string text start)))
          (cl-incf forms))
        (> forms 0))
    (error nil)))

(defun agent-workflow--before (jobs name)
  "The jobs of JOBS (an alist of a name and its needs)
NAME needs, directly or not."
  (let ((seen nil) (todo (cdr (assoc name jobs))))
    (while todo
      (let ((job (pop todo)))
        (unless (member job seen)
          (push job seen)
          (setq todo (append (cdr (assoc job jobs)) todo)))))
    seen))

(defun agent-workflow--cycle (jobs)
  "A cycle in JOBS' needs (an alist of a name and its needs).

A cycle in JOBS' needs (an alist of a name and its needs), as the list
of its jobs, or nil."
  (catch 'cycle
    (let ((done nil))
      (cl-labels ((visit (name path)
                    (cond ((member name path)
                                  ;; From where it first went round, in the order
                           ;; it went.
                           (throw 'cycle (member name (reverse path))))
                          ((member name done))
                          (t (dolist (next (cdr (assoc name jobs)))
                               (visit next (cons name path)))
                             (push name done)))))
        (dolist (job jobs) (visit (car job) nil))
        nil))))

(defun agent-workflow--file-text (file)
  "FILE's text, read as UTF-8."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8)) (insert-file-contents file))
    (buffer-string)))

(defun agent-workflow--data-read (name text problem)
  "TEXT, the YAML of the workflow or flow NAME (its file's), parsed.
Said with PROBLEM (called with a level, a path or a line, and a format):
NAME not a name, TEXT not YAML (then :unread)."
  (unless (let ((case-fold-search nil)) (string-match-p agent-workflow--name-regexp name))
    (funcall problem 'error 1 "its name %s (its file's): a lowercase letter, then lowercase letters, digits or -" name))
  (condition-case err
      (agent-workflow--yaml-parse text)
    (error
     (funcall problem 'error
              (if (string-match "end of input \\([0-9]+\\)/" (error-message-string err))
                  (agent-workflow--offset-line text (string-to-number (match-string 1 (error-message-string err))))
                1)
              "not YAML: %s" (error-message-string err))
     :unread)))

(defun agent-workflow--jobs-needs (jobs)
  "What each of JOBS (as read: names and their keys) needs: ((JOB . NEEDS)...)."
  (mapcar (lambda (job)
            (cons (car job)
                  (and (agent-workflow--mapping-p (cdr job))
                       (agent-workflow--names (cdr (assoc "needs" (cdr job)))))))
          jobs))

(defun agent-workflow--needs-read (value at job jobs problem)
  "The needs: of JOB, VALUE as read at AT: names, nil if it isn't any.
One of no job of JOBS (their names), or its own, said with PROBLEM."
  (if-let* ((names (agent-workflow--names value)))
      (dolist (other names names)
        (cond ((equal other job) (funcall problem 'error at "needs %s: its own job" other))
              ((not (member other jobs))
               (funcall problem 'error at "needs %s: no such job (%s)" other (string-join jobs ", ")))))
    (funcall problem 'error at "needs %s: a job, or a list of them" (agent-workflow--shown value))
    nil))

(defun agent-workflow--cycle-said (needs problem)
  "Say with PROBLEM that NEEDS (((JOB . NEEDS)...), every job's) go round."
  (when-let* ((cycle (agent-workflow--cycle needs)))
    (funcall problem 'error (list "jobs" (car cycle) "needs") "needs go round: %s"
             (string-join (append cycle (list (car cycle))) " → "))))

(defun agent-workflow--flow-outcome-p (then)
  "Non-nil if THEN (an outcome's value, as read) is one only a flow has.
\"goto merge\", \"flow ticket check\" (or a list of them), \"end\"; not
\"continue\" nor \"rerun build\"."
  (if (consp then)
      (and (proper-list-p then) (seq-some #'agent-workflow--flow-outcome-p then))
    (and (stringp then)
         (let ((case-fold-search nil))
           (string-match-p "\\`\\(?:end\\|\\(?:goto\\|flow\\)\\(?:[ \t].*\\)?\\)\\'" then)))))

(cl-defun agent-workflow-workflow-read (file &optional (definitions 'any) as)
  "Read the workflow FILE: (WORKFLOW . PROBLEMS).
WORKFLOW is a plist (see the top of this file), nil if FILE has errors;
PROBLEMS, each (error|warning \"FILE:LINE: what\" FILE LINE \"what\"),
in the order of their lines. DEFINITIONS: the names its agent: and
on-fail: may name (any, the default: not checked). AS: its name, if not
its file's (a run's copy). A file whose reading signals: a problem of
its own (its name, line 1), not an error of every command reading the
project's workflows."
  (condition-case err
      (agent-workflow--workflow-read file definitions as)
    (error (cons nil (list (agent-workflow--problem 'error file 1 "it can't be read: %s"
                                                    (error-message-string err)))))))

(defun agent-workflow--workflow-read (file definitions as)
  "`agent-workflow-workflow-read''s work, for FILE, DEFINITIONS, AS."
  (let* ((name (or as (replace-regexp-in-string "\\.ya?ml\\'" "" (file-name-nondirectory file))))
         (text (agent-workflow--file-text file))
         (case-fold-search nil)
         (problems nil)
         ;; No ticket, unless it says ticket: true.
         (workflow (list :name name :file file :ticketless t))
         (data nil))
    (cl-flet* ((problem (level path format &rest args)
                 (push (apply #'agent-workflow--problem level file
                              (if (integerp path) path (agent-workflow--yaml-line text path))
                              format args)
                       problems))
               (count (path value min what)
                 ;; VALUE a whole number from MIN, or a problem: nil.
                 (if (and (integerp value) (>= value min))
                     value
                   (problem 'error path "%s %s: %s" what (agent-workflow--shown value)
                            (if (= min 0) "a whole number, 0 or more" "a whole number above 0"))
                   nil))
               (duration (path value what)
                 (or (agent-workflow--duration value)
                     (progn (problem 'error path "%s %s: a duration (45s, 10m, 3h, 1h30m)"
                                     what (agent-workflow--shown value))
                            nil)))
               (bool (path value what)
                 (pcase value
                   ('t t)
                   (:false nil)
                   (_ (problem 'error path "%s %s: true or false" what (agent-workflow--shown value)) nil))))
      (setq data (agent-workflow--data-read name text #'problem))
      (cond
       ((eq data :unread))
       ((not (and data (agent-workflow--mapping-p data)))
        (problem 'error 1 "not a workflow: its keys (name, for, jobs...) and their values"))
       (t
        (pcase-dolist (`(,key . ,value) data)
          (pcase key
            ("name"
             (unless (equal value name)
               (problem 'error '("name") "its name is %s, its file's %s: they must agree"
                        (agent-workflow--shown value) name)))
            ("description"
             (if (and (stringp value) (not (string-blank-p value)))
                 (setq workflow (plist-put workflow :description (string-trim value)))
               (problem 'warning '("description") "description: empty: say what it's for")))
            ("for"
             (if-let* ((types (agent-workflow--names value)))
                 (progn
                   (dolist (type types)
                     (when (and agent-workflow--reading-types
                                (not (member type agent-workflow--reading-types)))
                       (problem 'warning '("for") "for %s: not one of its tracker's types (%s)" type
                                (string-join agent-workflow--reading-types ", "))))
                   (setq workflow (plist-put workflow :for types)))
               (problem 'error '("for") "for %s: an issue type, or a list of them" (agent-workflow--shown value))))
            ("concurrency"
             (setq workflow (plist-put workflow :concurrency (count '("concurrency") value 1 "concurrency"))))
            ("max-rounds"
             (setq workflow (plist-put workflow :max-rounds (count '("max-rounds") value 1 "max-rounds"))))
            ("budget"
             (if (not (and value (agent-workflow--mapping-p value)))
                 (problem 'error '("budget") "budget: its cost, tokens or time")
               (let (budget)
                 (pcase-dolist (`(,k . ,v) value)
                   (pcase k
                     ("cost" (if (and (numberp v) (> v 0))
                                 (setq budget (plist-put budget :cost v))
                               (problem 'error '("budget" "cost") "cost %s: a number above 0 (dollars)"
                                        (agent-workflow--shown v))))
                     ("tokens" (setq budget (plist-put budget :tokens (count '("budget" "tokens") v 1 "tokens"))))
                     ("time" (setq budget (plist-put budget :time (duration '("budget" "time") v "time"))))
                     (_ (problem 'warning (list "budget" k) "unknown key %s: ignored (cost, tokens, time)" k))))
                 (setq workflow (plist-put workflow :budget budget)))))
            ("ticket"
             ;; true: it runs on a ticket; false, the default: its own run
             ;; (runs.el).
             (pcase value
               ('t (setq workflow (agent-workflow--with-ticket workflow t)))
               (:false nil)
               (_ (bool '("ticket") value "ticket"))))
            ("runs-in"
             ;; checkout: its jobs work in your checkout (runs.el).
             (pcase value
               ("worktree" nil)
               ("checkout" (setq workflow (plist-put workflow :checkout t)))
               (_ (problem 'error '("runs-in") "runs-in %s: worktree (its own: the default) or checkout (yours)"
                           (agent-workflow--shown value)))))
            ("branch"
             (if (member value '("delete" "keep"))
                 (setq workflow (plist-put workflow :branch (intern value)))
               (problem 'error '("branch") "branch %s: delete (once merged: the default) or keep"
                        (agent-workflow--shown value))))
            ("inputs"
             (setq workflow (plist-put workflow :inputs (agent-workflow--inputs-read value #'problem))))
            ("jobs")
            (_ (problem 'warning (list key) "unknown key %s: ignored" key))))
        (unless (plist-get workflow :description)
          (unless (assoc "description" data)
            (problem 'warning 1 "no description: say what it's for (description: ...)")))
        ;; Its for: offers it for issues of those types: on a ticket.
        (when (and (plist-get workflow :ticketless) (plist-get workflow :for))
          (problem 'warning '("for") "for: ignored: it runs on no ticket (ticket: true, to run on one)"))
        ;; Its inputs are its run's arguments: on a ticket, its issue says
        ;; what to do.
        (when (and (assoc "inputs" data) (not (plist-get workflow :ticketless)))
          (problem 'error '("inputs") "inputs: only in a workflow with no ticket (on a ticket, its issue says what to do)"))
        (let ((jobs (cdr (assoc "jobs" data)))
              ;; {inputs.NAME} and (input 'NAME) checked against them: every
              ;; name it declares, read well or not (said once, there).
              (agent-workflow--reading-inputs
               (let ((inputs (cdr (assoc "inputs" data))))
                 (cond ((not (assoc "inputs" data)) nil)
                       ((and inputs (agent-workflow--mapping-p inputs)) (mapcar #'car inputs))
                       (t :any)))))
          (cond
           ((not (assoc "jobs" data))
            (problem 'error 1 "no jobs: a workflow does its work in jobs (jobs: ...)"))
           ((not (and jobs (agent-workflow--mapping-p jobs)))
            (problem 'error '("jobs") "jobs: each a name, then its steps"))
           (t
            (let ((needs (agent-workflow--jobs-needs jobs))
                  (read-jobs nil)
                  (agent-workflow--reading-imports
                   (mapcar #'car (seq-filter (lambda (job) (and (agent-workflow--mapping-p (cdr job))
                                                                (assoc "workflow" (cdr job))))
                                             jobs))))
              (pcase-dolist (`(,job . ,spec) jobs)
                (push (cons job (agent-workflow--job-read job spec needs definitions #'problem
                                                          #'count #'duration #'bool))
                      read-jobs))
              (agent-workflow--cycle-said needs #'problem)
              (setq workflow (plist-put workflow :jobs (nreverse read-jobs)))
              ;; In your checkout: no branch of its own, nothing to merge.
              (when (plist-get workflow :checkout)
                (when (assoc "branch" data)
                  (problem 'warning '("branch") "branch: ignored: it runs in your checkout (runs-in: checkout), on its branch"))
                (pcase-dolist (`(,job . ,spec) (seq-filter (lambda (job) (agent-workflow--mapping-p (cdr job))) jobs))
                  (let ((steps (if (assoc "steps" spec)
                                   (cl-loop for step in (agent-workflow--list-of (cdr (assoc "steps" spec))) for i from 0
                                            collect (cons (list "jobs" job "steps" i "uses") step))
                                 (list (cons (list "jobs" job "uses") spec)))))
                    (pcase-dolist (`(,path . ,step) steps)
                      (when (and (agent-workflow--mapping-p step) (equal (cdr (assoc "uses" step)) "merge"))
                        (problem 'error path "uses merge: it runs in your checkout (runs-in: checkout): nothing to merge"))))))
              ;; No ticket: an issue's title, description... are empty.
              (when (plist-get workflow :ticketless)
                (pcase-dolist (`(,job . ,spec) (seq-filter (lambda (job) (agent-workflow--mapping-p (cdr job))) jobs))
                  (let ((steps (if (assoc "steps" spec)
                                   (cl-loop for step in (agent-workflow--list-of (cdr (assoc "steps" spec))) for i from 0
                                            collect (cons (list "jobs" job "steps" i "prompt") step))
                                 (list (cons (list "jobs" job "prompt") spec)))))
                    (pcase-dolist (`(,path . ,step) steps)
                      (let ((prompt (and (agent-workflow--mapping-p step) (cdr (assoc "prompt" step)))))
                        (when (stringp prompt)
                          (dolist (found (agent-workflow-variables-in prompt))
                            (when (string-prefix-p "issue." (car found))
                              (problem 'warning path "prompt: {%s}: empty, its workflow has no ticket (ticket: true, for one)"
                                       (car found)))))))))))))))))
    (setq problems (agent-workflow--by-line (nreverse problems)))
    (cons (unless (agent-workflow--errors-p problems) workflow) problems)))

(defun agent-workflow--with-ticket (workflow ticket)
  "WORKFLOW (a plist, read) on a ticket if TICKET, else on none."
  (if ticket
      (progn (cl-remf workflow :ticketless) workflow)
    (plist-put workflow :ticketless t)))

(defun agent-workflow--shown (value)
  "VALUE as a problem shows it."
  (pcase value
    ('t "true") (:false "false") (:null "null")
    ((pred stringp) value)
    (_ (format "%S" value))))

(defun agent-workflow--job-read (job spec needs definitions problem count duration bool)
  "The job JOB of a workflow, SPEC as read: a plist (see the top of this file).
NEEDS: every job's needs (an alist), DEFINITIONS the agents' names (any:
not checked); PROBLEM, COUNT, DURATION and BOOL report as
`agent-workflow-workflow-read' does."
  (let ((read (list :name job))
        (jobs (mapcar #'car needs))
        (path (list "jobs" job)))
    (unless (string-match-p agent-workflow--name-regexp job)
      (funcall problem 'error path "job %s: a lowercase letter, then lowercase letters, digits or -" job))
    (if (not (and spec (agent-workflow--mapping-p spec)))
        (funcall problem 'error path "job %s: its steps (steps: ...), or one step's keys (agent:, run:...)" job)
      (pcase-dolist (`(,key . ,value) spec)
        (let ((at (append path (list key))))
          (pcase key
            ("needs"
             (when-let* ((names (agent-workflow--needs-read value at job jobs problem)))
               (setq read (plist-put read :needs names))))
            ("role" (agent-workflow--role-said value at problem))
            ("if"
             (if (and (stringp value) (agent-workflow--one-form-p value))
                 (progn (agent-workflow--inputs-named value at "if" problem)
                        (setq read (plist-put read :if (string-trim value))))
               (funcall problem 'error at "if %s: one Lisp form, as (eq (issue-type) 'bug)"
                        (agent-workflow--shown value))))
            ("workflow"
             (if (and (stringp value) (string-match-p agent-workflow--name-regexp value))
                 (setq read (plist-put read :workflow value))
               (funcall problem 'error at "workflow %s: a workflow's name" (agent-workflow--shown value))))
            ;; A job running a workflow: its own keys only.
            ((guard (assoc "workflow" spec))
             (if (equal key "with")
                 (setq read (plist-put read :with (agent-workflow--import-with-read value at problem)))
               (funcall problem 'error at "%s: a job running a workflow (workflow:) takes needs:, if: and with: only"
                        key)))
            ("concurrency" (setq read (plist-put read :concurrency (funcall count at value 1 "concurrency"))))
            ("max-rounds" (setq read (plist-put read :max-rounds (funcall count at value 1 "max-rounds"))))
            ("approve" (setq read (plist-put read :approve (funcall bool at value "approve"))))
            ("outcomes"
             (if (not (and value (agent-workflow--mapping-p value)))
                 (funcall problem 'error at "outcomes: each an outcome, then continue or rerun JOB")
               (let (outcomes)
                 (pcase-dolist (`(,outcome . ,then) value)
                   (let ((here (append at (list outcome))))
                     (cond
                      ((not (string-match-p agent-workflow--name-regexp outcome))
                       (funcall problem 'error here "outcome %s: a lowercase letter, then lowercase letters, digits or -"
                                outcome))
                      ((equal then "continue") (push (cons outcome 'continue) outcomes))
                      ((and (stringp then) (string-match "\\`rerun[ \t]+\\([^ \t]+\\)\\'" then))
                       (let ((other (match-string 1 then)))
                         (cond
                          ((not (member other jobs))
                           (funcall problem 'error here "%s: rerun %s: no such job (%s)" outcome other
                                    (string-join jobs ", ")))
                          ((member other agent-workflow--reading-imports)
                           (funcall problem 'error here "%s: rerun %s: it runs a workflow (workflow:), no steps of its own to run again"
                                    outcome other))
                          ;; Only one it ran after: another may not have run yet.
                          ((not (or (equal other job) (member other (agent-workflow--before needs job))))
                           (funcall problem 'error here "%s: rerun %s: not a job %s needs (directly or not): it may not have run yet"
                                    outcome other job))
                          (t (push (cons outcome (list 'rerun other)) outcomes)))))
                      ((agent-workflow--flow-outcome-p then)
                       (funcall problem 'error here "%s %s: only in a flow, which nothing runs; in a workflow: continue, or rerun JOB"
                                outcome (if (consp then) (mapconcat #'agent-workflow--shown then ", ") then)))
                      (t (funcall problem 'error here "%s %s: continue, or rerun JOB" outcome
                                  (agent-workflow--shown then))))))
                 (setq read (plist-put read :outcomes (nreverse outcomes))))))
            ("steps")
            ((pred (lambda (k) (member k agent-workflow--step-keys))))
            (_ (funcall problem 'warning at "unknown key %s: ignored" key)))))
      (unless (assoc "workflow" spec)
        (let* ((steps (cdr (assoc "steps" spec)))
               ;; approve: a job's too (its last step's), beside steps: as well.
               (own (seq-filter (lambda (pair) (and (member (car pair) agent-workflow--step-keys)
                                                    (not (equal (car pair) "approve"))))
                                spec)))
          (cond
           ((and (assoc "steps" spec) own)
            (funcall problem 'error path "job %s: its steps (steps:) or one step's keys (%s), not both"
                     job (string-join (mapcar #'car own) ", ")))
           (own
            (setq read (plist-put read :steps (list (agent-workflow--step-read own path job needs definitions
                                                                               problem count duration bool)))))
           ;; A role:, said already: the step it'd be.
           ((and (assoc "role" spec) (not (assoc "steps" spec))))
           ((not (assoc "steps" spec))
            (funcall problem 'error path "job %s: no steps (steps: ...), nor one step's keys (agent:, run:...)" job))
           ((not (and (consp steps) (seq-every-p (lambda (step) (and step (agent-workflow--mapping-p step))) steps)))
            (funcall problem 'error (append path '("steps")) "steps: a list, each a step's keys (- run: ...)"))
           (t
            (setq read (plist-put read :steps
                                  (cl-loop for step in steps for i from 0
                                           collect (agent-workflow--step-read
                                                    step (append path (list "steps" i)) job needs definitions
                                                    problem count duration bool))))))
          (when (plist-get read :steps)
            (let ((paths (if own (list path)
                           (cl-loop for i from 0 below (length (plist-get read :steps))
                                    collect (append path (list "steps" i))))))
              (setq read (plist-put read :steps
                                    (agent-workflow--steps-named (plist-get read :steps) paths problem)))
              (agent-workflow--steps-session (plist-get read :steps) paths problem)
              ;; An ask: option's outcome: done, or one its job's outcomes: route.
              (cl-loop for step in (plist-get read :steps) for at in paths
                       do (dolist (option (plist-get step :options))
                            (let ((outcome (plist-get option :outcome)))
                              (unless (or (null outcome) (equal outcome "done")
                                          (assoc outcome (plist-get read :outcomes)))
                                (funcall problem 'error (append at '("options"))
                                         "outcome %s: done, or one of %s's outcomes: (%s)" outcome job
                                         (string-join (mapcar #'car (plist-get read :outcomes)) ", ")))))))))))
    read))

(defun agent-workflow--role-said (value at problem)
  "Say with PROBLEM that role: (VALUE, as read at AT) is for flows."
  (funcall problem 'error at "role %s: only in a flow, which nothing runs; a workflow's step is agent:, run:, elisp:, uses: or ask:"
           (agent-workflow--shown value)))

(defun agent-workflow--import-with-read (value at problem)
  "The with: of a job running a workflow, VALUE as read at AT.
\((KEY . VALUE)...), VALUE text, a number, t or :false, as YAML gives
it ({pushed: 5}: ((\"pushed\" . 5))); text may name the inputs of the
workflow read ({inputs.NAME}), filled in as the run starts.  Those with
errors said with PROBLEM and left out; its workflow's inputs checked
once it's put in (`agent-workflow--imports-expand')."
  (if (not (and value (agent-workflow--mapping-p value)))
      (progn (funcall problem 'error at "with: its workflow's inputs, each a name and a value ({pushed: 5})")
             nil)
    (seq-filter
     (pcase-lambda (`(,key . ,given))
       (let ((here (append at (list key))))
         (cond
          ((not (or (stringp given) (numberp given) (memq given '(t :false))))
           (funcall problem 'error here "with %s %s: a value (text, a number, true or false)" key
                    (agent-workflow--shown given))
           nil)
          ((not (stringp given)) t)
          (t (seq-every-p
              (lambda (found)
                (let ((input (agent-workflow--variable-input (car found))))
                  (cond ((not input)
                         (funcall problem 'error here "with %s: {%s}: only this workflow's inputs are filled in here ({inputs.NAME})"
                                  key (car found))
                         nil)
                        ((and (listp agent-workflow--reading-inputs)
                              (not (member input agent-workflow--reading-inputs)))
                         (funcall problem 'error here "with %s: {%s}: no such input (%s)" key (car found)
                                  (agent-workflow--inputs-said))
                         nil)
                        (t t))))
              (agent-workflow-variables-in given))))))
     value)))

(defvar agent-workflow--reading-definitions nil
  "While a project's workflows are read:
its agents (an alist), their kinds known to its steps' checks.")

(defun agent-workflow--step-spec-claude-p (spec)
  "Non-nil if the agent step SPEC (as read) runs Claude Code:
its kind:, else its agent file's
\(`agent-workflow--reading-definitions'), else `agent-workflow-kind'."
  (let ((kind (cdr (assoc "kind" spec))))
    (agent-workflow--claude-code-kind-p
     (if (stringp kind)
         (intern kind)
       (or (plist-get (alist-get (cdr (assoc "agent" spec)) agent-workflow--reading-definitions nil nil #'equal) :kind)
           agent-workflow-kind)))))

(defun agent-workflow--step-kind (step definitions &optional fixer)
  "The kind STEP's agent runs on (its FIXER's, its on-fail agent's):
its kind:, else its agent file's (DEFINITIONS), else
`agent-workflow-kind'."
  (or (and (not fixer) (plist-get step :agent-kind))
      (plist-get (alist-get (plist-get step (if fixer :on-fail :agent)) definitions nil nil #'equal) :kind)
      agent-workflow-kind))

(defun agent-workflow--other-kinds (workflow definitions)
  "WORKFLOW's agents that aren't Claude Code:
\((JOB . KIND)...), its agent steps' and its on-fail agents', DEFINITIONS
the project's agents."
  (cl-loop for (job . spec) in (plist-get workflow :jobs)
           append (cl-loop for step in (plist-get spec :steps)
                           append (delq nil
                                        (list (and (eq (plist-get step :kind) 'agent)
                                                   (let ((kind (agent-workflow--step-kind step definitions)))
                                                     (unless (plist-get (alist-get kind agent-workflow-kinds) :claude-code)
                                                       (cons job kind))))
                                              (and (plist-get step :on-fail)
                                                   (let ((kind (agent-workflow--step-kind step definitions t)))
                                                     (unless (plist-get (alist-get kind agent-workflow-kinds) :claude-code)
                                                       (cons job kind)))))))))

(defun agent-workflow--key-line (file key)
  "The line of FILE's top-level KEY (KEY: ...), else 1."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8)) (insert-file-contents file))
    (if (re-search-forward (concat "^" (regexp-quote key) ":") nil t) (line-number-at-pos) 1)))

(defun agent-workflow--steps-session (steps paths problem)
  "Say with PROBLEM a kind:, model: or effort:
on an agent step of a job's STEPS (each at its path in PATHS) after its
first: the job's agent goes on in the session that one started, its
kind, model and effort that one's."
  (when-let* ((first (cl-position-if (lambda (step) (eq (plist-get step :kind) 'agent)) steps)))
    (cl-loop for step in (nthcdr (1+ first) steps) for at in (nthcdr (1+ first) paths)
             when (eq (plist-get step :kind) 'agent)
             do (pcase-dolist (`(,key . ,said) '((:agent-kind . "kind") (:model . "model") (:effort . "effort")))
                  (when (plist-get step key)
                    (funcall problem 'warning (append at (list said))
                             "%s: its job's agent goes on in the session its step %d started, with its %s: ignored"
                             said (1+ first) said))))))

(defun agent-workflow--steps-named (steps paths problem)
  "A job's STEPS (each at its path in PATHS)
with their names checked (one a step, in its job) and each retry-from:
an index of theirs, an earlier step or its own (a number from 1, or a
step's name): those that aren't, said with PROBLEM and left out."
  (let ((names (mapcar (lambda (step) (plist-get step :name)) steps)))
    (cl-loop for step in steps for at in paths for i from 0
             collect
             (let ((name (plist-get step :name))
                   (from (plist-get step :retry-from)))
               (when (and name (member name (seq-take names i)))
                 (funcall problem 'error (append at '("name")) "name %s: another step's of its job" name))
               (if (not from)
                   step
                 (let ((index (if (integerp from)
                                  (and (<= from (length steps)) (1- from))
                                (seq-position names from)))
                       (at (append at '("retry-from"))))
                   (cond
                    ((not index)
                     (funcall problem 'error at "retry-from %s: no such step of its job (%s)" from
                              (if (delq nil (copy-sequence names))
                                  (string-join (delete-dups (delq nil (copy-sequence names))) ", ")
                                (format "1 to %d" (length steps))))
                     (plist-put step :retry-from nil))
                    ((> index i)
                     (funcall problem 'error at "retry-from %s: a step after it (its retry starts again at one before it, or itself)" from)
                     (plist-put step :retry-from nil))
                    (t (plist-put step :retry-from index)))))))))

(defun agent-workflow--step-read (spec path job needs definitions problem count duration bool)
  "A step of the job JOB, SPEC as read, at PATH:
a plist (see the top of this file).  As `agent-workflow--job-read' for
the rest."
  (let* ((kinds (seq-filter (lambda (kind) (assoc kind spec)) '("agent" "run" "elisp" "uses" "ask")))
         (kind (car kinds))
         (step (list :kind (and kind (intern kind)))))
    (cond
     ;; A role:, said below: the kind it'd be.
     ((and (null kinds) (assoc "role" spec)))
     ((null kinds)
      (funcall problem 'error path "a step with nothing to do: agent:, run:, elisp:, uses: or ask:"))
     ((cdr kinds)
      (funcall problem 'error path "a step does one thing: %s, not %s"
               (string-join kinds " or ") (string-join kinds " and "))))
    (pcase-dolist (`(,key . ,value) spec)
      (let ((at (append path (list key))))
        (pcase key
          ("agent"
           (cond ((not (stringp value)) (funcall problem 'error at "agent %s: an agent's name" (agent-workflow--shown value)))
                 ((and (listp definitions) (not (member value definitions)))
                  (funcall problem 'error at "agent %s: no such agent (%s)" value
                           (agent-workflow--listed definitions)))
                 (t (setq step (plist-put step :agent value)))))
          ("role" (agent-workflow--role-said value at problem))
          ("prompt"
           (if (not (stringp value))
               (funcall problem 'error at "prompt: its text")
             (unless (equal kind "agent")
               (funcall problem 'error at "prompt: only for an agent: step"))
             (dolist (found (agent-workflow-variables-in value))
               (let* ((variable (car found))
                      (other (agent-workflow--variable-job variable))
                      ;; A job of the workflow a job of this one runs
                      ;; (leaks.fix): that job's (leaks).
                      (owner (and other (car (split-string other "\\."))))
                      (input (agent-workflow--variable-input variable)))
                 (cond
                  ((not (agent-workflow-variable-p variable))
                   (funcall problem 'error at "prompt: {%s} isn't a variable (%s)" variable
                            (agent-workflow--variables-said)))
                  ((and input (listp agent-workflow--reading-inputs)
                        (not (member input agent-workflow--reading-inputs)))
                   (funcall problem 'error at "prompt: {%s}: no such input (%s)" variable
                            (agent-workflow--inputs-said)))
                  ((and other (not (assoc owner needs)))
                   (funcall problem 'error at "prompt: {%s}: no such job (%s)" variable
                            (string-join (mapcar #'car needs) ", ")))
                  ((and other (equal owner other) (member other agent-workflow--reading-imports))
                   (funcall problem 'error at "prompt: {%s}: %s runs a workflow: one of its jobs says it ({jobs.%s.JOB.%s})"
                            variable other other (car (last (split-string variable "\\.")))))
                  ((and other (not (equal owner other)) (not (member owner agent-workflow--reading-imports)))
                   (funcall problem 'error at "prompt: {%s}: %s runs no workflow (workflow:): no job %s of its"
                            variable owner (substring other (1+ (length owner)))))
                  ((and other (not (member owner (agent-workflow--before needs job))))
                   (funcall problem 'warning at "prompt: {%s}: %s isn't before %s (its needs): empty when it starts"
                            variable owner job)))))
             (setq step (plist-put step :prompt value))))
          ("kind"
           (cond ((not (equal kind "agent")) (funcall problem 'error at "kind: only for an agent: step"))
                 ((not (and (stringp value) (assq (intern value) (bound-and-true-p agent-workflow-kinds))))
                  (funcall problem 'error at "kind %s: not one of %s" (agent-workflow--shown value)
                           (agent-workflow--kinds-said)))
                 (t (setq step (plist-put step :agent-kind (intern value))))))
          ("model"
           (cond ((not (and (stringp value) (not (string-empty-p value))))
                  (funcall problem 'error at "model %s: a model (%s, a model's id)" (agent-workflow--shown value)
                           (string-join agent-workflow-models ", ")))
                 ((not (equal kind "agent")) (funcall problem 'error at "model: only for an agent: step"))
                 (t (when (and (agent-workflow--step-spec-claude-p spec) (not (agent-workflow--model-p value)))
                      (funcall problem 'warning at "model %s: not one of %s, nor a model's id (claude-...)"
                               value (string-join agent-workflow-models ", ")))
                    (setq step (plist-put step :model value)))))
          ("effort"
           (cond ((not (and (stringp value) (not (string-empty-p value))))
                  (funcall problem 'error at "effort %s: one of %s" (agent-workflow--shown value)
                           (string-join agent-workflow-efforts ", ")))
                 ((not (equal kind "agent")) (funcall problem 'error at "effort: only for an agent: step"))
                 (t (when (and (agent-workflow--step-spec-claude-p spec) (not (member value agent-workflow-efforts)))
                      (funcall problem 'warning at "effort %s: not one of %s"
                               value (string-join agent-workflow-efforts ", ")))
                    (setq step (plist-put step :effort value)))))
          ("run"
           (if (and (stringp value) (not (string-blank-p value)))
               (progn
                 ;; A file of the branch's: an agent can change it, and the
                 ;; check it is (trust.el).
                 (when (and (not (string-match-p "\n" (string-trim value)))
                            (string-match "\\`\\(?:\\./\\)?\\([^ \t]+/[^ \t]+\\)" (string-trim value))
                            (not (string-prefix-p ".agent-workflow/" (match-string 1 (string-trim value))))
                            (not (string-prefix-p "/" (match-string 1 (string-trim value)))))
                   (funcall problem 'warning at "run %s: a file of the branch's: its agents can change it (and make it pass); one of .agent-workflow/ runs your checkout's"
                            (match-string 1 (string-trim value))))
                 (setq step (plist-put step :run value)))
             (funcall problem 'error at "run: a program, or a script (run: |)")))
          ("shell"
           (cond ((not (assoc "run" spec)) (funcall problem 'error at "shell: only for a run: step"))
                 ((not (and (stringp value) (string-match-p "\\`[^ \t\n]+\\(?: [^\n]*\\)?\\'" value)))
                  (funcall problem 'error at "shell %s: an interpreter (bash, python...)" (agent-workflow--shown value)))
                 (t (setq step (plist-put step :shell value)))))
          ("elisp"
           (if (and (stringp value) (agent-workflow--lisp-p value))
               (progn (agent-workflow--inputs-named value at "elisp" problem)
                      (setq step (plist-put step :elisp value)))
             (funcall problem 'error at "elisp %s: Lisp (in YAML, a form with \": \" in it goes under elisp: |)"
                      (agent-workflow--shown value))))
          ("uses"
           (if (assoc value agent-workflow-builtins)
               (setq step (plist-put step :uses value))
             (funcall problem 'error at "uses %s: not a built-in (%s)" (agent-workflow--shown value)
                      (string-join (mapcar #'car agent-workflow-builtins) ", "))))
          ("with"
           (let ((takes (cdr (assoc (cdr (assoc "uses" spec)) agent-workflow-builtins))))
             (cond ((not (assoc "uses" spec)) (funcall problem 'error at "with: only for a uses: step"))
                   ((not (and value (agent-workflow--mapping-p value)))
                    (funcall problem 'error at "with: its keys and their values (suite: make test)"))
                   (t (let (with)
                        (pcase-dolist (`(,k . ,v) value)
                          (cond ((not (member k takes))
                                 (funcall problem 'warning (append at (list k)) "unknown key %s: ignored (%s)" k
                                          (agent-workflow--listed takes)))
                                ((not (stringp v))
                                 (funcall problem 'error (append at (list k)) "%s %s: text" k (agent-workflow--shown v)))
                                (t (setq with (plist-put with (intern (concat ":" k)) v)))))
                        (setq step (plist-put step :with with)))))))
          ("timeout" (setq step (plist-put step :timeout (funcall duration at value "timeout"))))
          ("retries"
           (when (equal kind "agent")
             (funcall problem 'warning at "retries: an agent step isn't retried (its script's are)"))
           (setq step (plist-put step :retries (funcall count at value 0 "retries"))))
          ("on-fail"
           ;; An agent (its agent fixes it), or {run: a script, agent: a
           ;; agent}: the script first, then the agent if it couldn't.
           (let ((agent-ok (lambda (at name)
                               (cond ((not (stringp name))
                                      (funcall problem 'error at "agent %s: an agent's name" (agent-workflow--shown name))
                                      nil)
                                     ((and (listp definitions) (not (member name definitions)))
                                      (funcall problem 'error at "on-fail %s: no such agent (%s)" name
                                               (agent-workflow--listed definitions))
                                      nil)
                                     (t t)))))
             (cond ((equal kind "agent")
                    (funcall problem 'warning at "on-fail: an agent step has no script to fail: ignored"))
                   ((null value)
                    (funcall problem 'error at "on-fail: run: (a script), agent: (an agent's name), or both"))
                   ((stringp value)
                    (when (funcall agent-ok at value)
                      (setq step (plist-put step :on-fail value))))
                   ((and value (agent-workflow--mapping-p value))
                    (let ((script (cdr (assoc "run" value)))
                          (agent (cdr (assoc "agent" value))))
                      (pcase-dolist (`(,k . ,_) value)
                        (unless (member k '("run" "agent"))
                          (funcall problem 'warning (append at (list k)) "unknown key %s: ignored (run, agent)" k)))
                      (cond ((not (or script agent))
                             (funcall problem 'error at "on-fail: run: (a script), agent: (an agent's name), or both"))
                            ((and script (not (and (stringp script) (not (string-blank-p script)))))
                             (funcall problem 'error (append at (list "run")) "run %s: a script"
                                      (agent-workflow--shown script)))
                            ((and agent (not (funcall agent-ok (append at (list "agent")) agent))))
                            (t (when script (setq step (plist-put step :on-fail-run script)))
                               (when agent (setq step (plist-put step :on-fail agent)))))))
                   (t (funcall problem 'error at "on-fail %s: an agent's name, or {run: a script, agent: an agent's name}"
                               (agent-workflow--shown value))))))
          ("approve" (setq step (plist-put step :approve (funcall bool at value "approve"))))
          ("rewrites-history"
           (if (member kind '("run" "elisp"))
               (setq step (plist-put step :rewrites-history (funcall bool at value "rewrites-history")))
             (funcall problem 'error at "rewrites-history: only for a run: or elisp: step (one rewriting the branch's commits)")))
          ("ask"
           (if (and (stringp value) (not (string-blank-p value)))
               (setq step (plist-put step :ask (string-trim value)))
             (funcall problem 'error at "ask %s: its question, as text" (agent-workflow--shown value))))
          ("options"
           (if (not (equal kind "ask"))
               (funcall problem 'error at "options: only for an ask: step")
             (setq step (plist-put step :options (agent-workflow--options-read value at problem)))))
          ((or "multiple" "note")
           (if (not (equal kind "ask"))
               (funcall problem 'error at "%s: only for an ask: step" key)
             (setq step (plist-put step (intern (concat ":" key)) (funcall bool at value key)))))
          ("name"
           (if (and (stringp value) (string-match-p agent-workflow--name-regexp value))
               (setq step (plist-put step :name value))
             (funcall problem 'error at "name %s: a lowercase letter, then lowercase letters, digits or -"
                      (agent-workflow--shown value))))
          ("retry-from"
           (cond ((equal kind "agent")
                  (funcall problem 'warning at "retry-from: an agent step isn't retried (its script's are): ignored"))
                 ((or (and (integerp value) (> value 0))
                      (and (stringp value) (string-match-p agent-workflow--name-regexp value)))
                  ;; Its step found once the job's are read
                  ;; (`agent-workflow--steps-named').
                  (setq step (plist-put step :retry-from value)))
                 (t (funcall problem 'error at "retry-from %s: a step of its job, its name or its number (from 1)"
                             (agent-workflow--shown value)))))
          (_ (funcall problem 'warning at "unknown key %s: ignored" key)))))
    (when (equal kind "ask")
      (dolist (key '("timeout" "retries" "retry-from" "on-fail" "approve"))
        (when (assoc key spec)
          (funcall problem 'warning (append path (list key)) "%s: an ask: step runs no script, its answer yours: ignored"
                   key)))
      (cond
       ((not (assoc "options" spec))
        (funcall problem 'error (append path '("ask")) "ask: its options (options: [Yes, No]), two or more"))
       ((and (plist-get step :multiple) (seq-some (lambda (option) (plist-get option :outcome)) (plist-get step :options)))
        (funcall problem 'error (append path '("options"))
                 "options: an option's outcome takes one answer, not several (multiple: true)"))))
    step))

(defun agent-workflow-ask-labels (step)
  "The labels of the options of STEP, an ask: step (its spec)."
  (mapcar (lambda (option) (plist-get option :label)) (plist-get step :options)))

(defun agent-workflow--options-read (value at problem)
  "An ask: step's options, VALUE as read at AT (PROBLEM reports):
\((:label LABEL :detail DETAIL :outcome OUTCOME)...), each a label, or
{label:, detail:, outcome:}; two at least, their labels unique."
  (let ((options nil)
        (scalar (lambda (v) (cond ((stringp v) (and (not (string-blank-p v)) (string-trim v)))
                                  ((numberp v) (number-to-string v))))))
    (if (not (and (proper-list-p value) (not (agent-workflow--mapping-p value))))
        (funcall problem 'error at "options: a list, each a label or {label:, detail:, outcome:}")
      (cl-loop
       for option in value for i from 0
       do (let ((here (append at (list i))))
            (cond
             ((funcall scalar option) (push (list :label (funcall scalar option)) options))
             ((and option (agent-workflow--mapping-p option))
              (let ((label (funcall scalar (cdr (assoc "label" option))))
                    (detail (cdr (assoc "detail" option)))
                    (outcome (cdr (assoc "outcome" option))))
                (pcase-dolist (`(,k . ,_) option)
                  (unless (member k '("label" "detail" "outcome"))
                    (funcall problem 'warning (append here (list k)) "unknown key %s: ignored (label, detail, outcome)" k)))
                (cond
                 ((not label) (funcall problem 'error here "an option: its label (label: Yes)"))
                 ((and detail (not (stringp detail)))
                  (funcall problem 'error (append here '("detail")) "detail %s: text" (agent-workflow--shown detail)))
                 ((and outcome (not (and (stringp outcome) (string-match-p agent-workflow--name-regexp outcome))))
                  (funcall problem 'error (append here '("outcome")) "outcome %s: a lowercase letter, then lowercase letters, digits or -"
                           (agent-workflow--shown outcome)))
                 (t (push (append (list :label label) (and detail (list :detail (string-trim detail)))
                                  (and outcome (list :outcome outcome)))
                          options)))))
             (t (funcall problem 'error here "option %s: a label (quoted, if it reads as true, false or null), or {label:, detail:, outcome:}"
                         (agent-workflow--shown option))))))
      (setq options (nreverse options))
      (let ((labels (mapcar (lambda (option) (plist-get option :label)) options)))
        (cond
         ((< (length value) 2) (funcall problem 'error at "options: two or more"))
         ((/= (length (seq-uniq labels (lambda (a b) (string-equal-ignore-case a b)))) (length labels))
          (funcall problem 'error at "options: each its own label (%s)" (string-join labels ", "))))))
    options))

;; ====== INPUTS ======
;; A workflow with no ticket takes inputs: its run's arguments, given as
;; it starts (M-x agent-workflow-run asks each; run --input NAME=VALUE),
;; checked then, kept with the run as strings: {inputs.NAME} in its
;; prompts, (input 'NAME) in its if: and elisp:, INPUT_NAME in its
;; scripts' environment.

(defun agent-workflow--inputs-read (value problem)
  "A workflow's inputs, VALUE as read (PROBLEM reports):
\((NAME . INPUT)...), in order; those with errors left out."
  (if (not (and value (agent-workflow--mapping-p value)))
      (progn (funcall problem 'error '("inputs")
                      "inputs: each a name, then its keys (description:, type:, options:, default:, required:, pattern:)")
             nil)
    (let (inputs)
      (pcase-dolist (`(,name . ,spec) value)
        (let ((at (list "inputs" name)))
          (cond
           ((not (string-match-p agent-workflow--name-regexp name))
            (funcall problem 'error at "input %s: a lowercase letter, then lowercase letters, digits or -" name))
           ((not (or (eq spec :null) (agent-workflow--mapping-p spec)))
            (funcall problem 'error at "input %s: its keys (description:, type:, options:...), or none (a text)"
                     name))
           (t (when-let* ((input (agent-workflow--input-read name (and (listp spec) spec) at problem)))
                (push (cons name input) inputs))))))
      (nreverse inputs))))

(defun agent-workflow--input-read (name spec at problem)
  "The input NAME, SPEC its keys as read at AT (PROBLEM reports):
a plist (see the top of this file), nil if it has an error."
  (let* ((type (cdr (assoc "type" spec)))
         (type (cond ((null type) "string")
                     ((member type agent-workflow-input-types) type)))
         (input (list :name name :type (and type (intern type))))
         (ok t))
    (cl-flet ((bad (key format &rest args)
                (apply problem 'error (if key (append at (list key)) at) format args)
                (setq ok nil)))
      (unless type
        (bad "type" "type %s: one of %s" (agent-workflow--shown (cdr (assoc "type" spec)))
             (string-join agent-workflow-input-types ", ")))
      (pcase-dolist (`(,key . ,value) spec)
        (pcase key
          ("type")
          ("description"
           (if (and (stringp value) (not (string-blank-p value)))
               (setq input (plist-put input :description (string-trim value)))
             (bad key "description %s: text" (agent-workflow--shown value))))
          ("options"
           (if (not (member type '(nil "string")))
               (bad key "options: only for a string input (type: %s)" type)
             (let ((labels (and (proper-list-p value) (not (agent-workflow--mapping-p value))
                                (mapcar (lambda (option) (cond ((stringp option)
                                                                (and (not (string-blank-p option)) (string-trim option)))
                                                               ((numberp option) (number-to-string option))))
                                        value))))
               (cond
                ((or (null labels) (memq nil labels))
                 (bad key "options: a list of choices, each a label (quoted, if it reads as true, false or null)"))
                ((< (length labels) 2) (bad key "options: two or more"))
                ((/= (length (seq-uniq labels #'string-equal-ignore-case)) (length labels))
                 (bad key "options: each its own (%s)" (string-join labels ", ")))
                (t (setq input (plist-put input :options labels)))))))
          ("pattern"
           (cond ((not (member type '(nil "string" "text")))
                  (bad key "pattern: only for a string or text input (type: %s)" type))
                 ((not (and (stringp value) (not (string-empty-p value))
                            (condition-case nil (progn (string-match-p value "") t) (invalid-regexp nil))))
                  (bad key "pattern %s: an Emacs regexp (as ^[0-9]+\\.[0-9]+$)" (agent-workflow--shown value)))
                 (t (setq input (plist-put input :pattern value)))))
          ("required"
           (pcase value
             ('t (setq input (plist-put input :required t)))
             (:false nil)
             (_ (bad key "required %s: true or false" (agent-workflow--shown value)))))
          ("default")
          (_ (funcall problem 'warning (append at (list key))
                      "unknown key %s: ignored (description, type, options, default, required, pattern)" key))))
      ;; Its default last: taken as given, its options and pattern known.
      (when-let* ((default (assoc "default" spec))
                  ((not (eq (cdr default) :null)))
                  (ok))
        (condition-case err
            (setq input (plist-put input :default (agent-workflow-input-value input (cdr default))))
          (user-error (bad "default" "default: %s" (error-message-string err)))))
      (when (plist-get input :required)
        (cond ((eq (plist-get input :type) 'boolean)
               (funcall problem 'warning (append at '("required")) "required: ignored: a boolean is false unless given")
               (cl-remf input :required))
              ((plist-member input :default)
               (funcall problem 'warning (append at '("required")) "required: ignored: its default stands for it")
               (cl-remf input :required))))
      (and ok input))))

(defun agent-workflow-input-value (input value)
  "VALUE given for INPUT (a plist, read), as a run keeps it: a string.

VALUE given for INPUT (a plist, read), as a run keeps it: a string; a
boolean true or false.  VALUE a string (as typed), or as YAML or Lisp
gives it (a number, t, :false, nil).  A user error saying why if INPUT
doesn't take it: not a number, not one of its options (taken in any
case), not matching its pattern."
  (let ((shown (agent-workflow--shown value)))
    (pcase (plist-get input :type)
      ('boolean
       (pcase (if (stringp value) (downcase (string-trim value)) value)
         ((or 't "true" "yes" "y" "on" "1") "true")
         ((or :false 'nil "false" "no" "n" "off" "0") "false")
         (_ (agent-workflow--refuse "%s: true or false" shown))))
      ('number
       (cond ((numberp value) (number-to-string value))
             ((and (stringp value) (string-match-p "\\`[-+]?[0-9]+\\(?:\\.[0-9]+\\)?\\'" (string-trim value)))
              (string-trim value))
             (t (agent-workflow--refuse "%s: a number" shown))))
      (_
       (let ((text (cond ((stringp value) value)
                         ((numberp value) (number-to-string value))
                         (t (agent-workflow--refuse "%s: text (quoted, if it reads as true, false or null)" shown))))
             (options (plist-get input :options))
             (pattern (plist-get input :pattern)))
         (when options
           (setq text (or (seq-find (lambda (option) (string-equal-ignore-case option (string-trim text))) options)
                          (agent-workflow--refuse "%s: one of %s" text (string-join options ", ")))))
         (when (and pattern (not (let ((case-fold-search nil)) (string-match-p pattern text))))
           (agent-workflow--refuse "%s: doesn't match its pattern, %s" text pattern))
         text)))))

(defun agent-workflow-inputs-given (workflow given &optional dry)
  "WORKFLOW's inputs (a plist, read), GIVEN the values given:
\((NAME . VALUE)...), every one of its inputs in order, VALUE a string
\(`agent-workflow-input-value'): the one given, else its default, else
empty (a boolean false).  GIVEN an alist of a name and a value (a
string, or as Lisp gives it); one empty or nil isn't given.  A user error,
saying each, if a name isn't one of its inputs, a value isn't one its
input takes, or a required input isn't given (DRY, a dry run's: empty)."
  (let* ((inputs (plist-get workflow :inputs))
         (unknown (seq-remove (lambda (name) (assoc name inputs)) (delete-dups (mapcar #'car given))))
         (wrong nil)
         (missing nil)
         (filled
          (mapcar (lambda (pair)
                    (let* ((input (cdr pair))
                           (value (cdr (assoc (car pair) given)))
                           (value (if (and (stringp value) (string-empty-p value)) nil value)))
                      (cons (car pair)
                            (cond
                             ((and (null value) (plist-member input :default)) (plist-get input :default))
                             ((and (null value) (plist-get input :required) (not dry)) (push (car pair) missing) "")
                             ((and (null value) (eq (plist-get input :type) 'boolean)) "false")
                             ((null value) "")
                             (t (condition-case err
                                    (agent-workflow-input-value input value)
                                  (user-error (push (format "%s %s" (car pair) (error-message-string err)) wrong)
                                              "")))))))
                  inputs))
         (said (append (and unknown
                            (list (if inputs
                                      (format "no input %s (%s)" (string-join unknown ", ")
                                              (string-join (mapcar #'car inputs) ", "))
                                    (format "it takes no input (%s given)" (string-join unknown ", ")))))
                       (nreverse wrong)
                       (and missing (list (format "%s not given (required)" (string-join (nreverse missing) ", ")))))))
    (when said
      (agent-workflow--refuse "%s: %s" (plist-get workflow :name) (string-join said "; ")))
    filled))

(defun agent-workflow-input-lisp (workflow name value)
  "VALUE (a string, as a run keeps it) of WORKFLOW's input NAME, as Lisp has it:
a boolean t or nil, a number a number; empty, nil; else the string."
  (let ((type (plist-get (cdr (assoc name (plist-get workflow :inputs))) :type)))
    (cond ((eq type 'boolean) (equal value "true"))
          ((or (null value) (string-empty-p value)) nil)
          ((eq type 'number) (string-to-number value))
          (t value))))

(defun agent-workflow--inputs-said ()
  "The inputs of the workflow read, as a problem lists them."
  (if agent-workflow--reading-inputs
      (string-join agent-workflow--reading-inputs ", ")
    "it has none: inputs:"))

(defun agent-workflow--inputs-named (text at key problem)
  "Warn with PROBLEM of each (input \\='NAME) in TEXT (at AT, its KEY:)
that isn't one of the inputs of the workflow read: nil."
  (when (listp agent-workflow--reading-inputs)
    (let ((start 0))
      (while (string-match "(input[ \t\n]+'\\([a-z][a-z0-9-]*\\))" text start)
        (let ((name (match-string 1 text)))
          (setq start (match-end 0))
          (unless (member name agent-workflow--reading-inputs)
            (funcall problem 'warning at "%s: (input '%s): no such input (%s): nil" key name
                     (agent-workflow--inputs-said))))))))

;; ====== A PROJECT'S WORKFLOWS ======

(defun agent-workflow--workflow-read-with (file definitions)
  "FILE read as a workflow of a project whose agents are DEFINITIONS.

FILE read as a workflow of a project whose agents are DEFINITIONS (an
alist of names and definitions), as the project reads it: (WORKFLOW .
PROBLEMS), WORKFLOW nil if it's refused.  Its agents' kinds, models and
efforts known from their files; one that runs in your checkout with an
agent of another kind than Claude Code refused."
  (pcase-let ((`(,workflow . ,problems) (let ((agent-workflow--reading-definitions definitions))
                                          (agent-workflow-workflow-read file (mapcar #'car definitions)))))
    ;; One that runs in your checkout: its agents Claude Code (it alone
    ;; kept from editing what runs them there).
    (when-let* ((workflow)
                ((plist-get workflow :checkout))
                (other (car (agent-workflow--other-kinds workflow definitions))))
      (setq problems
            (append problems
                    (list (agent-workflow--problem
                           'error file (agent-workflow--key-line file "runs-in")
                           "runs-in checkout: %s's agent runs on %s, not Claude Code: in your checkout, nothing keeps it from editing .agent-workflow/ (what runs it)"
                           (car other) (cdr other))))
            workflow nil))
    (cons workflow problems)))

(defun agent-workflow--workflows-read (project)
  "PROJECT's workflows and their problems, read again if a file changed.

PROJECT's workflows and their problems, read again if a file changed
\(its agents' too): (WORKFLOWS . PROBLEMS), WORKFLOWS an alist of a name
and its workflow, in order (the starters first), each one's :origin where
its file is (starter, project, local), its :replaces the origin of the one
of its name it replaced."
  (let* ((files (agent-workflow--files project "workflows" "\\`[^.].*\\.ya?ml\\'"))
         (definitions (agent-workflow-agent-definitions project))
         (agent-workflow--reading-types (and project (agent-workflow-issue-types project)))
         (stamp (cons (agent-workflow--stamp files)
                      (car (gethash (or project "") agent-workflow--definitions-cache))))
         (key (or project ""))
         (cached (gethash key agent-workflow--workflows-cache)))
    (if (equal (car cached) stamp)
        (cadr cached)
      (let (workflows problems broken)
        (dolist (file files)
          (pcase-let ((`(,workflow . ,found) (agent-workflow--workflow-read-with (cdr file) definitions)))
            (setq problems (append problems found))
            (unless workflow
              (push (replace-regexp-in-string "\\.ya?ml\\'" "" (file-name-nondirectory (cdr file))) broken))
            (when workflow
              (let* ((name (plist-get workflow :name))
                     (replaced (alist-get name workflows nil nil #'equal)))
                (setq workflow (plist-put workflow :origin (car file)))
                (when replaced
                  (setq workflow (plist-put workflow :replaces (plist-get replaced :origin))))
                (setf (alist-get name workflows nil nil #'equal) workflow)))))
        (setq workflows (nreverse workflows))
        ;; The workflows its jobs run put in, each as the project has it
        ;; (its last of that name), those with errors said so.
        (let ((known (append workflows (mapcar (lambda (name) (cons name :broken))
                                               (seq-remove (lambda (name) (assoc name workflows)) broken))))
              (kept nil))
          (pcase-dolist (`(,name . ,workflow) workflows)
            (pcase-let ((`(,whole . ,found) (agent-workflow--imports-expand workflow known)))
              (setq problems (append problems found))
              (when whole
                (push (cons name whole) kept))))
          (setq workflows (nreverse kept)))
        (let ((value (cons workflows problems)))
          (puthash key (list stamp value) agent-workflow--workflows-cache)
          value)))))

(defun agent-workflow-workflows (&optional project)
  "PROJECT's workflows (default: the current project's):
an alist of a name and its workflow, the starters, the project's and
yours."
  (car (agent-workflow--workflows-read (or project (agent-workflow-project)))))

(defun agent-workflow-workflow-problems (&optional project)
  "What's wrong with PROJECT's workflow files."
  (cdr (agent-workflow--workflows-read (or project (agent-workflow-project)))))

(provide 'agent-workflow-workflows)

;;; agent-workflow-workflows.el ends here
