;;; agent-workflow-imports.el --- A job running a whole workflow, put in its run  -*- lexical-binding: t; -*-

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

;; A job may run a whole workflow, as a reusable workflow of GitHub
;; Actions does (jobs.NAME.uses: ./other.yml):
;;
;;   jobs:
;;     leaks:
;;       workflow: leaks             the project's workflow leaks
;;       with: {pushed: 5}           its inputs; {inputs.NAME} of this one's
;;     github:
;;       needs: leaks                once every job of leaks is done or skipped
;;       workflow: github
;;
;; Such a job takes needs:, if: and with: only.  Its workflow is put in the
;; run: its jobs become the run's, each named after the job running it
;; (leaks.audit, leaks.fix), those needing none of its own after the job's
;; needs, every one under the job's if: too; a job needing leaks waits for
;; all of them (it needs its last ones: those none of its others needs).
;; One run, one journal, one pane, one budget: a second run in your
;; checkout couldn't start, and runs waiting on each other would make
;; continuing, cancelling and budgets theirs to agree on.
;;
;; Inside it, names are its own: its needs, rerun, if: and elisp:
;; ((job-outcome 'audit)), {jobs.audit.notes}; its inputs
;; ({inputs.pushed}, (input 'pushed), INPUT_PUSHED) are given by with:,
;; else their defaults.  Outside, a job of it is IMPORT.JOB
;; ({jobs.leaks.fix.notes}, (job-outcome 'leaks.fix)).  Its budget,
;; concurrency, for:, branch: and description are the importing workflow's;
;; its max-rounds stays with its jobs.  A step of it failing the run (exit
;; 3, an abort) fails the whole run.
;;
;; Checked (an error each): a workflow there is, without errors, not going
;; round (a imports b imports a), working where the importing one does
;; (runs-in:), on no ticket unless the importing one is on one (ticket:
;; true), each with: one of its inputs and a value it takes, its required
;; inputs given.
;;
;; A run keeps the workflows it imports beside its own copy
;; (RUN/workflows/NAME.yml): continued after Emacs restarts, it runs as it
;; started.  One of them a project's own, the run is run only once you
;; trust the project, as its own would be (trust.el).
;;
;; The workflow, put together: :jobs flattened; :scopes ((SCOPE . (:workflow
;; NAME :inputs INPUTS :with WITH :needs NEEDS))...), SCOPE the name of a
;; job running a workflow (leaks; leaks.inner for one leaks's job inner
;; runs), INPUTS the workflow's (as workflows.el reads them), WITH its
;; with: as read, NEEDS its needs: as written, named as the run names them;
;; :imports ((NAME . (:file FILE :origin ORIGIN))...), every workflow it
;; imports, directly or not.  A job put in has :ifs ((SCOPE . FORM)...):
;; the if: of the jobs running its workflow, outermost first, each read in
;; its own SCOPE (nil: the run's workflow's).  One whose needs aren't those
;; its file gives it has :arrows, those, named as the run names them, each a
;; job or a SCOPE: what its pane draws, a workflow's jobs a group (none for
;; one started by its workflow's needs: they're the SCOPE's).

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow-core)

(declare-function agent-workflow-workflow-read "agent-workflow-workflows" (file &optional definitions as))
(declare-function agent-workflow-input-value "agent-workflow-workflows" (input value))
(declare-function agent-workflow-inputs-given "agent-workflow-workflows" (workflow given &optional dry))
(declare-function agent-workflow-input-lisp "agent-workflow-workflows" (workflow name value))

;; ====== SCOPES ======

(defun agent-workflow--job-scope (name)
  "The scope of the job NAME, the job running its workflow; nil if none.
\"leaks.audit\" is in \"leaks\", \"a.leaks.audit\" in \"a.leaks\", \"build\"
in none (the run's own workflow)."
  (when-let* ((dot (string-match-p "\\.[^.]*\\'" name)))
    (substring name 0 dot)))

(defun agent-workflow--scoped (scope name)
  "The run's name for the job NAME of the workflow SCOPE runs.
NAME as its workflow names it: \"audit\" in \"leaks\" is \"leaks.audit\";
in nil (the run's own workflow), \"audit\"."
  (if scope (concat scope "." name) name))

(defun agent-workflow--conditions (name spec)
  "What the job NAME (SPEC, its plist) runs under: ((SCOPE . FORM)...).
The if: of the jobs running its workflow, outermost first, then its own;
each with the scope its names are read in.  A job of the run's own
workflow with if: (eq (issue-type) \\='bug): ((nil . \"(eq (issue-type)
\\='bug)\")); none: nil."
  (append (plist-get spec :ifs)
          (and (plist-get spec :if) (list (cons (agent-workflow--job-scope name) (plist-get spec :if))))))

(defun agent-workflow--conditions-text (name spec)
  "What the job NAME (SPEC, its plist) runs under, in words; nil: nothing.
Its conditions' Lisp joined: \"(> (input \='n) 0) and (equal (job-outcome
\='audit) \"leaks\")\"."
  (when-let* ((conditions (agent-workflow--conditions name spec)))
    (mapconcat (lambda (condition) (string-trim (cdr condition))) conditions " and ")))

(defun agent-workflow--scope-inputs (workflow inputs scope)
  "The inputs of the workflow SCOPE runs, in a run of WORKFLOW given INPUTS.
INPUTS ((NAME . VALUE)...) are the run's (SCOPE nil: they).  A workflow
put in it is given its with:, {inputs.NAME} in it filled from the scope
running it, its defaults for the rest (`agent-workflow-inputs-given'):
\((NAME . VALUE)...), VALUE a string; with: {pushed: \"{inputs.n}\"}, n
\"3\": ((\"pushed\" . \"3\")).  A user error if a value isn't one its
input takes."
  (if (null scope)
      inputs
    (let ((info (cdr (assoc scope (plist-get workflow :scopes))))
          (outer (mapcar (lambda (input) (cons (concat "inputs." (car input)) (cdr input)))
                         (agent-workflow--scope-inputs workflow inputs (agent-workflow--job-scope scope)))))
      (agent-workflow-inputs-given
       (list :name (format "%s (workflow %s)" scope (plist-get info :workflow)) :inputs (plist-get info :inputs))
       (mapcar (lambda (pair)
                 (cons (car pair) (if (stringp (cdr pair)) (agent-workflow-fill (cdr pair) outer) (cdr pair))))
               (plist-get info :with))))))

(defun agent-workflow--scope-input (workflow inputs scope name)
  "The input NAME of the workflow SCOPE runs, as Lisp has it.
In a run of WORKFLOW given INPUTS (`agent-workflow--scope-inputs'): a
boolean t or nil, a number a number, empty nil
\(`agent-workflow-input-lisp')."
  (agent-workflow-input-lisp (if scope (cdr (assoc scope (plist-get workflow :scopes))) workflow)
                             name (cdr (assoc name (agent-workflow--scope-inputs workflow inputs scope)))))

(defun agent-workflow--scopes-check (workflow inputs)
  "A user error if a workflow WORKFLOW puts in can't take its with:.
Its run given INPUTS: each with: filled ({inputs.NAME}), taken by its
input (`agent-workflow--scope-inputs')."
  (dolist (scope (plist-get workflow :scopes))
    (agent-workflow--scope-inputs workflow inputs (car scope))))

(defun agent-workflow--project-code-p (workflow)
  "Non-nil if WORKFLOW (a plist, read) runs code of its project's.
It's the project's (:origin project), or a workflow it imports is."
  (or (eq (plist-get workflow :origin) 'project)
      (seq-some (lambda (import) (eq (plist-get (cdr import) :origin) 'project))
                (plist-get workflow :imports))))

;; ====== PUT IN ======

(defun agent-workflow--imports-p (workflow)
  "Non-nil if WORKFLOW (a plist, read) has a job running a workflow."
  (seq-some (lambda (job) (plist-get (cdr job) :workflow)) (plist-get workflow :jobs)))

(defun agent-workflow--within (job scope)
  "SCOPE, of the workflow JOB runs, as the run names it.
JOB \"leaks\": nil is \"leaks\", \"inner\" \"leaks.inner\"."
  (if scope (concat job "." scope) job))

(defun agent-workflow--arrows (spec)
  "What the job of SPEC (its plist) comes after, as its workflow's file says.
Its :arrows (jobs, and jobs running a workflow), else its needs."
  (plist-get spec (if (plist-member spec :arrows) :arrows :needs)))

(defun agent-workflow--import-jobs (job spec inner)
  "The jobs of INNER (a workflow, put together) as the job JOB runs it.
SPEC is JOB's plist: its needs go to those needing none of INNER's own,
its if: to every one.  Each named JOB.NAME, its needs, arrows, rerun and
the scopes of its conditions renamed so; its workflow's max-rounds its
own if it has none."
  (mapcar
   (pcase-lambda (`(,name . ,own))
     (let ((own (copy-sequence own)))
       (setq own (plist-put own :name (agent-workflow--scoped job name)))
       (setq own (plist-put own :arrows (mapcar (lambda (need) (agent-workflow--scoped job need))
                                                (agent-workflow--arrows own))))
       (setq own (plist-put own :needs (if (plist-get own :needs)
                                           (mapcar (lambda (need) (agent-workflow--scoped job need))
                                                   (plist-get own :needs))
                                         (plist-get spec :needs))))
       (setq own (plist-put own :outcomes
                            (mapcar (lambda (outcome)
                                      (pcase (cdr outcome)
                                        (`(rerun ,other) (cons (car outcome) (list 'rerun (agent-workflow--scoped job other))))
                                        (_ outcome)))
                                    (plist-get own :outcomes))))
       (setq own (plist-put own :ifs (append (and (plist-get spec :if) (list (cons nil (plist-get spec :if))))
                                             (mapcar (lambda (condition)
                                                       (cons (agent-workflow--within job (car condition)) (cdr condition)))
                                                     (plist-get own :ifs)))))
       (when (and (not (plist-get own :max-rounds)) (plist-get inner :max-rounds))
         (setq own (plist-put own :max-rounds (plist-get inner :max-rounds))))
       (cons (agent-workflow--scoped job name) own)))
   (plist-get inner :jobs)))

(defun agent-workflow--imports-expand (workflow workflows &optional chain)
  "WORKFLOW (a plist, read) with the workflows its jobs run put in.

WORKFLOW (a plist, read) with the workflows its jobs run (workflow:
NAME) put in, as the top of this file says: (WORKFLOW . PROBLEMS),
WORKFLOW nil if PROBLEMS have an error, PROBLEMS its file's (each at the
job's line).  WORKFLOWS: those it may run, an alist of a name and a
workflow (a plist, read: its own jobs running workflows put in too), or
:broken (its file has errors).  CHAIN: the workflows being put together
around it, innermost first (one of them again: it goes round).  One with
no job running a workflow: as it is."
  (if (not (agent-workflow--imports-p workflow))
      (cons workflow nil)
    (let ((file (plist-get workflow :file))
          (chain (cons (plist-get workflow :name) chain))
          (text nil) (problems nil) (jobs nil) (scopes nil) (imports nil) (put-in nil))
      (cl-flet ((problem (path format &rest args)
                  (unless text
                    (setq text (with-temp-buffer
                                 (let ((coding-system-for-read 'utf-8)) (insert-file-contents file))
                                 (buffer-string))))
                  (push (apply #'agent-workflow--problem 'error file (agent-workflow--yaml-line text path) format args)
                        problems)))
        (pcase-dolist (`(,job . ,spec) (plist-get workflow :jobs))
          (if-let* ((name (plist-get spec :workflow)))
              (when-let* ((inner (agent-workflow--import-one job spec name workflow workflows chain #'problem)))
                (push job put-in)
                (setq jobs (append (reverse (agent-workflow--import-jobs job spec inner)) jobs))
                (push (cons job (list :workflow name :inputs (plist-get inner :inputs) :with (plist-get spec :with)
                                      :needs (plist-get spec :needs)))
                      scopes)
                (pcase-dolist (`(,scope . ,info) (plist-get inner :scopes))
                  (push (cons (agent-workflow--within job scope)
                              (plist-put (copy-sequence info) :needs
                                         (mapcar (lambda (need) (agent-workflow--scoped job need))
                                                 (plist-get info :needs))))
                        scopes))
                (dolist (import (cons (cons name (list :file (plist-get inner :file)
                                                       :origin (plist-get inner :origin)))
                                      (plist-get inner :imports)))
                  (unless (assoc (car import) imports)
                    (push import imports))))
            (push (cons job spec) jobs)))
        (let* ((all (reverse jobs))
               (names (mapcar #'car all)))
          (setq jobs (mapcar (pcase-lambda (`(,name . ,spec))
                               (cons name (agent-workflow--needs-put-in spec put-in all)))
                             all))
          ;; Its own prompts naming a job of a workflow it runs
          ;; ({jobs.leaks.fix.notes}): one there is.
          (pcase-dolist (`(,job . ,spec) (plist-get workflow :jobs))
            (dolist (step (plist-get spec :steps))
              (dolist (found (and (plist-get step :prompt) (agent-workflow-variables-in (plist-get step :prompt))))
                (when-let* ((other (agent-workflow--variable-job (car found)))
                            (scope (agent-workflow--job-scope other))
                            ((member (car (split-string other "\\.")) put-in))
                            ((not (member other names))))
                  (problem (list "jobs" job) "prompt: {%s}: %s has no job %s (%s)" (car found) scope
                           (substring other (1+ (length scope)))
                           (agent-workflow--listed (agent-workflow--scope-jobs scope names)))))))))
      (setq problems (agent-workflow--by-line (nreverse problems)))
      (cons (unless (agent-workflow--errors-p problems)
              (let ((workflow (copy-sequence workflow)))
                (setq workflow (plist-put workflow :jobs jobs))
                (setq workflow (plist-put workflow :scopes (nreverse scopes)))
                (plist-put workflow :imports (nreverse imports))))
            problems))))

(defun agent-workflow--scope-jobs (scope names)
  "The jobs of the workflow SCOPE runs, among NAMES, by its names for them.
SCOPE \"leaks\", NAMES (\"check\" \"leaks.audit\" \"leaks.fix\"):
\(\"audit\" \"fix\")."
  (let ((prefix (concat scope ".")))
    (mapcar (lambda (name) (substring name (length prefix)))
            (seq-filter (lambda (name) (string-prefix-p prefix name)) names))))

(defun agent-workflow--needs-put-in (spec put-in jobs)
  "SPEC, a job's plist, needing the last jobs of each workflow it needs.
A need in PUT-IN, a job running a workflow, is its jobs among JOBS (the
run's, an alist) that none of its others needs: once they're done or
skipped, all of it is.  needs: (check leaks), leaks.fix needing
leaks.audit: (check leaks.fix); :arrows (check leaks), what it was."
  (if (not (seq-some (lambda (need) (member need put-in)) (plist-get spec :needs)))
      spec
    (plist-put (plist-put (copy-sequence spec) :arrows (agent-workflow--arrows spec)) :needs
               (seq-mapcat (lambda (need)
                             (if (not (member need put-in))
                                 (list need)
                               (let ((its (seq-filter (lambda (job) (string-prefix-p (concat need ".") (car job)))
                                                      jobs)))
                                 (seq-remove (lambda (name)
                                               (seq-some (lambda (job) (member name (plist-get (cdr job) :needs))) its))
                                             (mapcar #'car its)))))
                           (plist-get spec :needs)))))

(defun agent-workflow--import-one (job spec name workflow workflows chain problem)
  "The workflow NAME the job JOB (SPEC) of WORKFLOW runs, put together.
Nil if it can't be, said with PROBLEM (called with a path and a
format).  WORKFLOWS and CHAIN as `agent-workflow--imports-expand' takes
them."
  (let ((at (list "jobs" job "workflow"))
        (found (cdr (assoc name workflows))))
    (cl-flet ((where (spec) (if (plist-get spec :checkout) "your checkout (runs-in: checkout)"
                              "a worktree of its own (runs-in: worktree)")))
      (cond
       ((member name chain)
        (funcall problem at "workflow %s: it goes round: %s" name (string-join (reverse (cons name chain)) " → "))
        nil)
       ((eq found :broken)
        (funcall problem at "workflow %s: its file has errors (agent-workflow check lists them)" name)
        nil)
       ((null found)
        (funcall problem at "workflow %s: no such workflow (%s)" name
                 (agent-workflow--listed (mapcar #'car (seq-remove (lambda (other) (eq (cdr other) :broken))
                                                                   workflows))))
        nil)
       ((and (plist-get workflow :ticketless) (not (plist-get found :ticketless)))
        (funcall problem at "workflow %s: it runs on a ticket (ticket: true), this one on none: it'd have no issue" name)
        nil)
       ((not (eq (not (plist-get found :checkout)) (not (plist-get workflow :checkout))))
        (funcall problem at "workflow %s: it works in %s, this one in %s: both must work in the same place"
                 name (where found) (where workflow))
        nil)
       (t
        (pcase-let ((`(,inner . ,found-problems) (agent-workflow--imports-expand found workflows chain)))
          (if (not inner)
              (progn (funcall problem at "workflow %s: it can't be put in: %s" name
                              (nth 1 (assq 'error found-problems)))
                     nil)
            (and (agent-workflow--with-checked job spec name inner problem) inner))))))))

(defun agent-workflow--with-checked (job spec name inner problem)
  "Non-nil if the with: of the job JOB (SPEC) fits INNER, the workflow NAME.
Each key one of its inputs, each value one its input takes (one naming
{inputs.X}: as the run starts), every input it requires given; else
said with PROBLEM (called with a path and a format)."
  (let ((inputs (plist-get inner :inputs))
        (with (plist-get spec :with))
        (ok t))
    (pcase-dolist (`(,key . ,value) with)
      (let ((input (cdr (assoc key inputs)))
            (at (list "jobs" job "with" key)))
        (cond
         ((not input)
          (funcall problem at "with %s: %s has no input %s (%s)" key name key
                   (if inputs (string-join (mapcar #'car inputs) ", ") "it takes none"))
          (setq ok nil))
         ((and (stringp value) (agent-workflow-variables-in value)))
         (t (condition-case err
                (agent-workflow-input-value input value)
              (user-error (funcall problem at "with %s: %s" key (error-message-string err))
                          (setq ok nil)))))))
    (dolist (input inputs)
      (when (and (plist-get (cdr input) :required) (not (assoc (car input) with)))
        (funcall problem (list "jobs" job "with") "with: %s's input %s is required (with: {%s: ...})"
                 name (car input) (car input))
        (setq ok nil)))
    ok))

;; ====== A RUN'S COPY ======

(defun agent-workflow--copy-workflow (workflow dir)
  "WORKFLOW's files copied into DIR, a run's folder: what it runs, kept.
Its own as workflow.yml, each workflow it imports as workflows/NAME.yml
\(those of a copy before gone)."
  (copy-file (plist-get workflow :file) (expand-file-name "workflow.yml" dir) t)
  (let ((copies (expand-file-name "workflows" dir)))
    (when (file-directory-p copies)
      (delete-directory copies t))
    (pcase-dolist (`(,name . ,import) (plist-get workflow :imports))
      (make-directory copies t)
      (copy-file (plist-get import :file) (expand-file-name (concat name ".yml") copies) t))))

(defun agent-workflow--copies (dir)
  "The workflows a run's folder DIR keeps beside its own (workflows/), read.
An alist of a name and a workflow (a plist), :broken if it can't be read."
  (let ((copies (expand-file-name "workflows" dir)))
    (and (file-directory-p copies)
         (mapcar (lambda (file)
                   (let ((name (file-name-base file)))
                     (cons name (or (car (agent-workflow-workflow-read file 'any name)) :broken))))
                 (directory-files copies t "\\`[^.].*\\.yml\\'")))))

(defun agent-workflow--run-workflow-read (dir name)
  "The workflow NAME a run's folder DIR keeps, as it started; nil if broken.
Its copy (workflow.yml), the workflows it imports put in from theirs
beside it (`agent-workflow--copy-workflow')."
  (when-let* ((workflow (car (agent-workflow-workflow-read (expand-file-name "workflow.yml" dir) 'any name))))
    (car (agent-workflow--imports-expand workflow (agent-workflow--copies dir)))))

(provide 'agent-workflow-imports)

;;; agent-workflow-imports.el ends here
