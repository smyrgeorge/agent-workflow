;;; agent-workflow-core.el --- What the rest of Agent workflow uses  -*- lexical-binding: t; -*-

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

;; What the rest of agent-workflow uses: a project (its main checkout),
;; the places its workflows and agents come from, their problems, the
;; variables a prompt may name, a process Emacs doesn't wait on.
;;
;; A project's workflows and agents come from three places, in order, a
;; later one's replacing an earlier one's of the same name: the starters
;; (shipped with the package, starters/workflows/ and agents/), the
;; project's (.agent-workflow/, committed: read from your checkout, the
;; project's main one, never an agent's worktree) and yours
;; (.agent-shell/agent-workflow/, out of git).
;;
;; A problem is (LEVEL "FILE:LINE: what" FILE LINE "what"), LEVEL error or
;; warning: an error leaves its file out, a warning doesn't.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)

;; ====== THE PROJECT ======

(defun agent-workflow-project (&optional directory)
  "The project of DIRECTORY (default: `default-directory'):
its git repository's main checkout (from one of its worktrees too), or
nil."
  (let ((default-directory (file-name-as-directory
                            (expand-file-name (or directory default-directory)))))
    (when-let* ((common (and (file-directory-p default-directory)
                             (agent-workflow--git-line "rev-parse" "--path-format=absolute"
                                                       "--git-common-dir"))))
      ;; The common folder is the main checkout's .git (a bare repository
      ;; has none).
      (when (equal (file-name-nondirectory (directory-file-name common)) ".git")
        (file-name-as-directory (file-truename (file-name-directory (directory-file-name common))))))))

(defun agent-workflow--git-line (&rest args)
  "The first line git prints for ARGS in `default-directory'.

The first line git prints for ARGS in `default-directory', or nil if it
fails."
  (with-temp-buffer
    (when (eql 0 (apply #'process-file "git" nil '(t nil) nil args))
      (goto-char (point-min))
      (let ((line (buffer-substring-no-properties (point) (line-end-position))))
        (unless (string-empty-p line) line)))))

;; ====== A PROCESS ======

(defun agent-workflow--process-environment (environment)
  "ENVIRONMENT (\"NAME=VALUE\"...), before Emacs's: a process's environment.
A \"NAME\" alone takes that variable out of Emacs's.  It's not left to
`process-environment', which says the same of one: Emacs (31.1) then loses,
now and then, another variable whose name begins so (BRANCH, BRANCHES)."
  (let ((names (seq-remove (lambda (variable) (string-search "=" variable)) environment)))
    (append (seq-difference environment names)
            (if names
                (seq-remove (lambda (variable) (member (car (split-string variable "=")) names)) process-environment)
              process-environment))))

(cl-defun agent-workflow--process (name command &key directory environment timeout on-end)
  "COMMAND (a list) run in the background, a process called NAME:
in DIRECTORY, ENVIRONMENT (\"NAME=VALUE\"...) added to Emacs's, a \"NAME\"
alone taken out of it (`agent-workflow--process-environment').  Its output, its
errors in it, is in its buffer while it runs.  ON-END is called once, from
its sentinel, with its status and its output: its exit status, `timeout'
when it ran out of TIMEOUT seconds, or `stopped'
\(`agent-workflow--process-stop').  Return the process; an error if it
can't start."
  (let* ((buffer (generate-new-buffer (format " *%s*" name)))
         (default-directory (file-name-as-directory (or directory default-directory)))
         (process-environment (agent-workflow--process-environment environment))
         (timed-out nil)
         (timer nil)
         (process
          (condition-case err
              (make-process
               :name name :buffer buffer :command command :connection-type 'pipe :noquery t
               :sentinel (lambda (process _event)
                           (unless (process-live-p process)
                             (when timer (cancel-timer timer))
                             (let ((output (with-current-buffer buffer (buffer-string)))
                                   (status (cond ((process-get process 'agent-workflow-stopped) 'stopped)
                                                 (timed-out 'timeout)
                                                 (t (process-exit-status process)))))
                               (kill-buffer buffer)
                               (funcall on-end status output)))))
            (error (kill-buffer buffer)
                   (signal (car err) (cdr err))))))
    (when timeout
      (setq timer (run-at-time timeout nil (lambda ()
                                             (when (process-live-p process)
                                               (setq timed-out t)
                                               (agent-workflow--process-interrupt process))))))
    process))

(defun agent-workflow--process-interrupt (process)
  "PROCESS, which runs, interrupted; killed if it still runs 2 seconds later.
Git interrupted removes its locks; killed, it leaves them."
  (interrupt-process process)
  (run-at-time 2 nil (lambda () (when (process-live-p process) (kill-process process)))))

(defun agent-workflow--process-stop (process &optional grace)
  "PROCESS (`agent-workflow--process''s), if it still runs, killed: stopped.
GRACE: it's told to end (SIGTERM), it alone, and killed with what it started
only if it hasn't GRACE seconds later.  Told so already: nothing more."
  (when (process-live-p process)
    (cond
     ((not grace)
      (process-put process 'agent-workflow-stopped t)
      (delete-process process))
     ((not (process-get process 'agent-workflow-stopped))
      (process-put process 'agent-workflow-stopped t)
      (signal-process process 'SIGTERM)
      (run-at-time grace nil (lambda () (when (process-live-p process) (delete-process process))))))))

(defun agent-workflow--log-write (log output)
  "OUTPUT, a script's, written to the file LOG."
  (make-directory (file-name-directory log) t)
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region output nil log nil 'silent)))

(defun agent-workflow--script-file (project directory text shell)
  "How the script TEXT of PROJECT runs with SHELL (nil: bash):
a command line, its script written to a new file of DIRECTORY.  One line
naming a file of .agent-workflow/: your checkout's."
  (let* ((text (string-trim text))
         (text (if (and (not shell) (not (string-match-p "\n" text))
                        (string-match "\\`\\(?:\\./\\)?\\(\\.agent-workflow/[^ \t]+\\)" text)
                        (file-regular-p (expand-file-name (match-string 1 text) project)))
                   (concat (shell-quote-argument (expand-file-name (match-string 1 text) project))
                           (substring text (match-end 0)))
                 text))
         (file (make-temp-file (expand-file-name "script-" directory) nil
                               (if shell (concat "." (file-name-nondirectory (car (split-string shell)))) ".sh")
                               (concat text "\n"))))
    (append (split-string-and-unquote (or shell "bash")) (list file))))

;; ====== WHERE THEY COME FROM ======

(defvar agent-workflow-starters-directory
  (expand-file-name "starters/" agent-workflow--directory)
  "Where the starters are: its workflows/ and agents/, shipped with the package.")


(defun agent-workflow--places (project kind)
  "Where PROJECT's KIND (\"workflows\" or \"agents\")
come from, in order (a later one's replace an earlier one's of the same
name): ((ORIGIN . FOLDER)...), ORIGIN starter, project or local."
  (cons (cons 'starter (expand-file-name kind agent-workflow-starters-directory))
        (when project
          (list (cons 'project (expand-file-name kind (expand-file-name agent-workflow-directory project)))
                (cons 'local (expand-file-name kind (expand-file-name agent-workflow-local-directory project)))))))

(defun agent-workflow--files (project kind regexp)
  "PROJECT's KIND files whose names match REGEXP, in order.

PROJECT's KIND files whose names match REGEXP, in order (see
`agent-workflow--places'): ((ORIGIN . FILE)...).  A local one the
repository tracks (it committed it) is the project's: not yours, run
only once you trust it."
  (seq-mapcat (lambda (place)
                (when (file-directory-p (cdr place))
                  (let* ((files (directory-files (cdr place) t regexp))
                         (tracked (and files (eq (car place) 'local) (agent-workflow--tracked (cdr place)))))
                    (mapcar (lambda (file) (cons (if (member file tracked) 'project (car place)) file))
                            files))))
              (agent-workflow--places project kind)))

(defun agent-workflow--tracked (dir)
  "The files in DIR (full names) its git repository tracks."
  (let ((default-directory (file-name-as-directory dir)))
    (with-temp-buffer
      (when (eql 0 (process-file "git" nil '(t nil) nil "ls-files" "-z" "--" "."))
        (mapcar #'expand-file-name (split-string (buffer-string) "\0" t))))))

(defun agent-workflow--stamp (files)
  "FILES ((ORIGIN . FILE)...), their origins and modification times:
whether one changed since (or became the project's)."
  (mapcar (lambda (file)
            (list (cdr file) (car file) (file-attribute-modification-time (file-attributes (cdr file)))))
          files))

(defconst agent-workflow--name-regexp "\\`[a-z][a-z0-9-]*\\'"
  "A workflow's, an agent's, a job's name:
a lowercase letter, then lowercase letters, digits or -.")

;; ====== ITS HOOKS ======
;; A hook of Agent workflow (`agent-workflow-run-functions'...) is yours:
;; its parts' own handlers aren't added to it as they load, but called
;; first, in their order, where it runs (`agent-workflow--run-hook').

(defun agent-workflow--run-hook (handlers hook &rest args)
  "Call HANDLERS (its parts' own: function symbols) with ARGS, then HOOK's."
  (dolist (handler handlers)
    (apply handler args))
  (apply #'run-hook-with-args hook args))

;; ====== PROBLEMS ======

(defun agent-workflow--problem (level file line format &rest args)
  "A problem of FILE at LINE:
\(LEVEL \"FILE:LINE: what\" FILE LINE \"what\"), what FORMAT with ARGS."
  (let ((what (apply #'format format args)))
    (list level (format "%s:%d: %s" (abbreviate-file-name file) line what) file line what)))

(defun agent-workflow--by-line (problems)
  "PROBLEMS (a file's)
in the order of their lines, those of one line as they were."
  (sort (copy-sequence problems) (lambda (a b) (< (nth 3 a) (nth 3 b)))))

(defun agent-workflow--listed (names)
  "NAMES as a problem lists them: a, b, c; none."
  (if names (string-join names ", ") "none"))

(defun agent-workflow--refuse (format &rest args)
  "A user error saying FORMAT with ARGS as written:
its apostrophes kept (`user-error' would curl them)."
  (user-error "%s" (apply #'format format args)))

(defun agent-workflow--errors-p (problems)
  "Non-nil if PROBLEMS have an error."
  (assq 'error problems))

;; ====== DURATIONS ======

(defun agent-workflow--duration (value)
  "VALUE (a number of seconds, or text: 45s, 10m, 3h, 1h30m)
as seconds, or nil if it isn't one."
  (cond
   ((and (integerp value) (> value 0)) value)
   ((and (stringp value) (string-match-p "\\`\\(?:[0-9]+[hms]\\)+\\'" value))
    (let ((seconds 0) (start 0))
      (while (string-match "\\([0-9]+\\)\\([hms]\\)" value start)
        (cl-incf seconds (* (string-to-number (match-string 1 value))
                            (pcase (match-string 2 value) ("h" 3600) ("m" 60) ("s" 1))))
        (setq start (match-end 0)))
      (and (> seconds 0) seconds)))))

;; ====== VARIABLES ======

(defconst agent-workflow-variables
  '("issue" "issue.title" "issue.description" "issue.acceptance" "issue.notes"
    "branch" "main" "main-branch" "worktree" "project" "diff.stat"
    "output" "note" "round" "try")
  "The variables a step's prompt and an agent may name, as {NAME};
and {jobs.JOB.outcome}, {jobs.JOB.notes}, {jobs.JOB.answer} (its ask:
step's), JOB one of the workflow's jobs (or of a workflow one of them
runs: leaks.fix); {inputs.NAME}, one of its inputs (workflows.el).")

(defconst agent-workflow--variable-regexp "{\\([a-z][a-z0-9-]*\\(?:\\.[a-z0-9-]+\\)*\\)}"
  "A {variable} in a text: what looks like one ({ \"a\": 1 } doesn't).")

(defun agent-workflow-variables-in (text)
  "The variables TEXT names: ((NAME . OFFSET)...), in order."
  (let ((start 0) found)
    (while (string-match agent-workflow--variable-regexp text start)
      (push (cons (match-string 1 text) (match-beginning 0)) found)
      (setq start (match-end 0)))
    (nreverse found)))

(defun agent-workflow--variable-job (name)
  "The job NAME (a variable) is about, or nil.
NAME one of jobs.JOB.outcome, jobs.JOB.notes, jobs.JOB.answer: JOB,
maybe a job of the workflow another runs (jobs.leaks.fix.notes:
leaks.fix); another: nil."
  (when (string-match "\\`jobs\\.\\([a-z][a-z0-9-]*\\(?:\\.[a-z][a-z0-9-]*\\)*\\)\\.\\(outcome\\|notes\\|answer\\)\\'"
                      name)
    (match-string 1 name)))

(defun agent-workflow--variable-input (name)
  "The input NAME (a variable, inputs.INPUT) is about, INPUT; else nil."
  (let ((case-fold-search nil))
    (when (string-match "\\`inputs\\.\\([a-z][a-z0-9-]*\\)\\'" name)
      (match-string 1 name))))

(defun agent-workflow-variable-p (name)
  "Non-nil if NAME is a variable:
one of `agent-workflow-variables', a job's outcome, notes or answer, or
an input."
  (or (member name agent-workflow-variables) (agent-workflow--variable-job name)
      (agent-workflow--variable-input name)))

(defun agent-workflow-fill (text values)
  "TEXT, its variables filled in from VALUES.

TEXT, its variables filled in from VALUES (an alist of a variable's name
and its value, a string or nil: empty); one VALUES lacks left as it is,
but an input's: empty (an agent's file naming one its run's workflow
doesn't have)."
  (replace-regexp-in-string
   agent-workflow--variable-regexp
   (lambda (match)
     (let ((name (match-string 1 match)))
       (if-let* ((value (assoc name values)))
           (or (cdr value) "")
         ;; Its match data kept: replace-regexp-in-string replaces with it.
         (if (save-match-data (agent-workflow--variable-input name)) "" match))))
   text t t))

;; ====== A LINE OF A YAML FILE ======
;; yaml.el gives no positions: a problem's line is found again in the text,
;; by indentation (a block's keys more indented than it).

(defun agent-workflow--yaml-lines (text)
  "TEXT's lines as YAML has them:
a vector of (INDENT DASH KEY) each, INDENT the spaces before it (before
its dash), DASH the length of its \"- \" (0 without), KEY the mapping
key it starts with (nil: none, a blank line or a comment)."
  (vconcat
   (mapcar (lambda (line)
             (if (string-match "\\`\\([ ]*\\)\\(-[ ]+\\)?\\([^ #:][^:]*\\)?:\\(?:[ ]\\|\\'\\)" line)
                 (list (length (match-string 1 line)) (length (or (match-string 2 line) ""))
                       (match-string 3 line))
               (string-match "\\`\\([ ]*\\)\\(-[ ]+\\)?" line)
               (list (length (match-string 1 line)) (length (or (match-string 2 line) ""))
                     (and (match-string 2 line) (not (string-blank-p (substring line (match-end 0)))) ""))))
           (split-string text "\n"))))

(defun agent-workflow--yaml-line (text path)
  "The line of TEXT (a YAML file's) where PATH is:
a list of keys and, for a list's item, its index from 0 (\"jobs\"
\"build\" \"steps\" 1 \"run\"). The deepest found; 1 if not even the
first."
  (let* ((lines (agent-workflow--yaml-lines text))
         (from 0) (to (length lines)) (best 1))
    (cl-flet* ((indent (i) (nth 0 (aref lines i)))
               (inner (i) (+ (nth 0 (aref lines i)) (nth 1 (aref lines i))))
               (dash-p (i) (> (nth 1 (aref lines i)) 0))
               (key (i) (nth 2 (aref lines i)))
               (first (from to) (cl-loop for i from from below to when (key i) return i))
               (block-end (i limit)
                 ;; The next line, after I, as little indented as LIMIT.
                 (cl-loop for j from (1+ i) below (length lines)
                          when (and (key j) (<= (indent j) limit)) return j
                          finally return (length lines))))
      (catch 'done
        (dolist (step path)
          (let* ((head (or (first from to) (throw 'done nil)))
                 (found
                  (if (integerp step)
                      (let ((n -1))
                        (cl-loop for i from from below to
                                 when (and (key i) (dash-p i) (= (indent i) (indent head))
                                           (= (cl-incf n) step))
                                 return i))
                    (cl-loop for i from from below to
                             when (and (key i) (= (inner i) (inner head)) (equal (key i) step))
                             return i))))
            (unless found (throw 'done nil))
            (setq best (1+ found))
            (if (integerp step)
                ;; Its first key is on its dash's line.
                (setq from found to (block-end found (indent found)))
              (setq from (1+ found) to (block-end found (inner found))))))))
    best))

(defun agent-workflow--offset-line (text offset)
  "The line of TEXT at OFFSET (from 0)."
  (1+ (cl-count ?\n (substring text 0 (min (max 0 offset) (length text))))))

(provide 'agent-workflow-core)

;;; agent-workflow-core.el ends here
