;;; agent-workflow-test-helper.el --- What Agent workflow's tests share  -*- lexical-binding: t; -*-

;;; Commentary:

;; Loaded first by `make test', in `emacs -Q --batch': Agent workflow
;; loaded with its parts, Agent UI's and agent-shell, every folder they
;; write to in a temp folder of the run's own (nothing written to the
;; user's Emacs directory, nor to their git config), and the tools the
;; tests share: throwaway Beads projects (bd init, copied from a template
;; made once a run), runs in them with stand-in agents (tests/stand-in.el,
;; agent-shell's mock agent kind running it), their jobs, prompts and
;; journal read back.  The run tests are skipped without bd.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'json)

;; ====== FOLDERS ======

(defconst agent-workflow-test-dir
  (file-name-directory (or load-file-name buffer-file-name))
  "The tests' folder.")

(defconst agent-workflow-test-root (expand-file-name "../" agent-workflow-test-dir)
  "The package's folder.")

(defconst agent-workflow-test-tmp
  (file-name-as-directory
   (file-truename (or (getenv "TEST_TMP") (make-temp-file "agent-workflow-tests-" t))))
  "This run's temp folder (its true name: buffers visit files by theirs).")

(defun agent-workflow-test-tmp-file (name)
  "NAME in the run's temp folder, its folders made."
  (let ((file (expand-file-name name agent-workflow-test-tmp)))
    (make-directory (file-name-directory file) t)
    file))

;; Their folders (`locate-user-emacs-file') in the temp folder.
(setq user-emacs-directory (agent-workflow-test-tmp-file "emacs.d/")
      agent-ui-trust-file (agent-workflow-test-tmp-file "emacs.d/agent-ui/trusted.eld")
      temporary-file-directory (agent-workflow-test-tmp-file "tmp/")
      find-file-visit-truename t
      vc-follow-symlinks t)

;; Nothing compiled to native code as it loads (processes of their own).
(setq native-comp-jit-compilation nil
      native-comp-enable-subr-trampolines nil)

;; git: none of the user's settings (their hooks, signing), nor the
;; system's; a test's repository says who commits.
(setenv "GIT_CONFIG_GLOBAL" "/dev/null")
(setenv "GIT_CONFIG_NOSYSTEM" "1")

;; ====== LOADED ======

(add-to-list 'load-path agent-workflow-test-root)
(add-to-list 'load-path agent-workflow-test-dir)
(require 'server)
(require 'agent-shell)
(require 'agent-shell-mock-agent)
(require 'agent-ui)
(require 'agent-ui-parts)
(agent-ui-mode 1)
(require 'agent-workflow)
;; Its parts, loaded when first used otherwise: not while a test fakes
;; one of their functions (loaded then, it would replace it).
(require 'agent-workflow-parts)

;; The stand-in agent, as agent-shell's mock agent kind runs it.
(setq agent-shell-mock-agent-acp-command
      (list (expand-file-name invocation-name invocation-directory)
            "--batch" "-Q" (concat "--init-directory=" (agent-workflow-test-tmp-file "mock-acp-home/"))
            "-l" (expand-file-name "stand-in.el" agent-workflow-test-dir) "-f" "mock-acp-main"))
(add-to-list 'agent-workflow-kinds '(mock :config agent-shell-mock-agent-make-agent-config :claude-code t))

;; ====== TOOLS ======

(defun agent-workflow-test-file (name content)
  "Write CONTENT to NAME in the temp folder; return its path."
  (let ((file (agent-workflow-test-tmp-file name)))
    (with-temp-file file (insert content))
    file))

(defun agent-workflow-test-messages (regexp)
  "How many lines of *Messages* match REGEXP."
  (with-current-buffer (messages-buffer)
    (count-matches regexp (point-min) (point-max))))

(defun agent-workflow-test-clear-messages ()
  "Empty *Messages*."
  (with-current-buffer (messages-buffer)
    (let ((inhibit-read-only t))
      (erase-buffer))))

(defun agent-workflow-test-json-lines (file)
  "FILE's lines, a JSON object each (JSON Lines), as plists.
Null and false nil, arrays lists; nil if there's no FILE.  Only the
lines ended: another process appending to FILE (a stand-in agent's log)
may be writing its last one as it's read."
  (when (file-exists-p file)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-max))
      (skip-chars-backward "^\n")
      (mapcar (lambda (line) (json-parse-string line :object-type 'plist :null-object nil :false-object nil
                                                :array-type 'list))
              (split-string (buffer-substring (point-min) (point)) "\n" t)))))

(defun agent-workflow-test--pump (seconds)
  "Up to SECONDS of Emacs at work: a redisplay, timers, processes' output."
  (redisplay t)
  (accept-process-output nil seconds))

(defun agent-workflow-test-sleep (seconds)
  "Let SECONDS pass, timers and processes running."
  (let ((end (+ (float-time) seconds)))
    (while (< (float-time) end)
      (agent-workflow-test--pump (min 0.05 (max 0.001 (- end (float-time))))))))

(defun agent-workflow-test-timers-run (&optional seconds)
  "Run the timers due now, and those they make due at once.
Until no timer that runs once is due; SECONDS at least (default 0.1),
processes' output read meanwhile; 20 s at most.  Not by the clock alone:
Emacs runs the due timers in its list's order, but stops at a repeating
one it has just set again: those due behind it wait for the next
`accept-process-output'."
  (let* ((start (float-time))
         (end (+ start (or seconds 0.1)))
         (limit (+ start 20)))
    (while (and (< (float-time) limit)
                (or (< (float-time) end)
                    (seq-some (lambda (timer) (and (not (timer--repeat-delay timer))
                                                   (time-less-p (timer--time timer) nil)))
                              timer-list)))
      (accept-process-output nil 0.02))))

(defun agent-workflow-test-process-sentinel (process _event)
  "A test's PROCESS's sentinel: it ended, all its output read.
A process is no longer live as soon as it exits, its last output maybe
still unread; Emacs reads what's left before it runs the sentinel."
  (unless (process-live-p process)
    (process-put process 'agent-workflow-test-ended t)))

(defun agent-workflow-test-process-ended-p (process)
  "Whether PROCESS, made with `agent-workflow-test-process-sentinel', ended."
  (process-get process 'agent-workflow-test-ended))

(defun agent-workflow-test-fresh (form)
  "FORM's value, read, from a fresh Emacs (batch, this one's load path).
Agent workflow loaded, its mode on, before FORM: as at Emacs's start."
  (with-temp-buffer
    (let ((status (apply #'call-process (expand-file-name invocation-name invocation-directory)
                         nil '(t nil) nil "-Q" "--batch"
                         (append (mapcan (lambda (dir) (list "-L" dir)) load-path)
                                 (list "--eval" (prin1-to-string
                                                 `(progn (setq user-emacs-directory
                                                               ,(agent-workflow-test-tmp-file "fresh.d/"))
                                                         (require 'agent-workflow)
                                                         (agent-workflow-mode 1)
                                                         (prin1 ,form))))))))
      (should (eql status 0))
      (car (read-from-string (buffer-string))))))

;; ====== GIT AND BEADS ======

(defvar agent-workflow-test-bd--templates nil
  "Projects `bd init' made, to copy: (ARGS . FOLDER) each.")

(defun agent-workflow-test-bd--call (program &rest args)
  "Run PROGRAM with ARGS in `default-directory'.
An error with its output if it fails."
  (with-temp-buffer
    (let ((status (apply #'call-process program nil t nil args)))
      (unless (eql status 0)
        (error "%s %s: %s" program (string-join args " ") (string-trim (buffer-string)))))))

(defun agent-workflow-test-git-user ()
  "`default-directory', a git repository, commits as a test user.
In its own config: its copies too, and git run by the code under test."
  (agent-workflow-test-bd--call "git" "config" "user.name" "T")
  (agent-workflow-test-bd--call "git" "config" "user.email" "t@t"))

(defun agent-workflow-test-bd-init (&rest args)
  "Make `default-directory' a bd project, as `bd init ARGS' there would.
A folder, empty or a new git repository: copied from the one bd init
made in a template folder, the first time this process asked for ARGS."
  (let* ((dir (file-name-as-directory (expand-file-name default-directory)))
         (template (or (cdr (assoc args agent-workflow-test-bd--templates))
                       (let ((folder (file-name-as-directory
                                      (make-temp-file (agent-workflow-test-tmp-file "bd-template-") t))))
                         (let ((default-directory folder))
                           (agent-workflow-test-bd--call "git" "init" "-q")
                           (agent-workflow-test-git-user)
                           (apply #'agent-workflow-test-bd--call "bd" "init" args)
                           (when-let* ((left (process-lines "git" "status" "--porcelain")))
                             (error "bd init left these uncommitted in %s: %s" folder
                                    (string-join left ", "))))
                         (push (cons args folder) agent-workflow-test-bd--templates)
                         folder))))
    ;; Its own repository (a git init there) replaced by the template's.
    (when (file-exists-p (expand-file-name ".git" dir))
      (delete-directory (expand-file-name ".git" dir) t))
    (agent-workflow-test-bd--call "cp" "-R" (concat template ".") dir)
    (let ((default-directory dir))
      (agent-workflow-test-bd--call "git" "config" "core.hooksPath"
                                    (expand-file-name ".beads/hooks" (file-truename dir))))))

;; ====== RUNS ======

(defconst agent-workflow-test-awr--definition "---\ndescription: does a job\n---\nDo it.\n")

(defconst agent-workflow-test-awr--feature "description: build, then review
for: [feature]
jobs:
  build:
    agent: build
    prompt: 'Build {issue}: {issue.title}'
  docs:
    needs: build
    if: (eq (issue-type) 'bug)
    agent: build
  review:
    needs: build
    agent: review
    prompt: 'Review {issue}. The builder said: {jobs.build.notes}'
    outcomes:
      approved: continue
      changes: rerun build
")

(defun agent-workflow-test-awr--project (name)
  "A Beads project NAME (prefix demo) with its agents and a workflow.
The agents build and review and the workflow feature: its folder."
  (let ((dir (file-name-as-directory (expand-file-name (concat "awr/" name) agent-workflow-test-tmp))))
    (when (file-exists-p dir) (delete-directory dir t))
    (make-directory dir t)
    (let ((default-directory dir))
      (agent-workflow-test-bd-init "--quiet" "--skip-agents" "--prefix" "demo")
      (agent-workflow-test-git-user)
      (dolist (file '("agents/build.md" "agents/review.md"))
        (make-directory (expand-file-name ".agent-workflow/agents" dir) t)
        (write-region agent-workflow-test-awr--definition nil
                      (expand-file-name (concat ".agent-workflow/" file) dir)))
      (make-directory (expand-file-name ".agent-workflow/workflows" dir) t)
      (write-region agent-workflow-test-awr--feature nil
                    (expand-file-name ".agent-workflow/workflows/feature.yml" dir)))
    (file-name-as-directory (file-truename dir))))

(defmacro agent-workflow-test-awr (name &rest body)
  "BODY in a new Beads project NAME (`project', `default-directory').
No starters, no runs or agents before or after; skipped without bd."
  (declare (indent 1))
  `(progn
     (skip-unless (executable-find "bd"))
     (let* ((project (agent-workflow-test-awr--project ,name))
            (default-directory project)
            (log (expand-file-name (concat "awr/" ,name ".log") agent-workflow-test-tmp))
            (agent-workflow-starters-directory (agent-workflow-test-tmp-file "awr/no-starters/"))
            (agent-workflow--definitions-cache (make-hash-table :test #'equal))
            (agent-workflow--workflows-cache (make-hash-table :test #'equal))
            (agent-workflow-kind 'mock)
            (agent-workflow--runs nil)
            (process-environment (cons (concat "MOCK_ACP_LOG=" log) process-environment)))
       (ignore-errors (delete-file log))
       ;; Its workflows trusted: they're the test's.
       (agent-ui-trust-project project)
       (unwind-protect (progn ,@body)
         (mapc #'agent-workflow-stop-agent agent-workflow--agents)
         (when (timerp agent-workflow--wait-timer) (cancel-timer agent-workflow--wait-timer))
         (setq agent-workflow--wait-timer nil)
         ;; Its writes on its issues done: none left for the next test.
         (agent-workflow-bd-writes-wait)))))

(defun agent-workflow-test-awr--issue (project title &rest args)
  "An issue of PROJECT: TITLE, a feature unless ARGS say (bd create's).
Its id."
  (let ((default-directory project))
    (with-temp-buffer
      (unless (eql 0 (apply #'call-process "bd" nil (list t nil) nil "create" "--title" title "--json"
                            (or args '("--type" "feature"))))
        (error "Bd create: %s" (buffer-string)))
      (alist-get 'id (json-parse-string (buffer-string) :object-type 'alist)))))

(defun agent-workflow-test-awr--bd (project &rest args)
  "Bd ARGS in PROJECT, its JSON.
Once the engine's writes queued are written (in the background)."
  (should (agent-workflow-bd-writes-wait))
  (let ((default-directory project))
    (with-temp-buffer
      (unless (eql 0 (apply #'call-process "bd" nil (list t nil) nil (append args '("--json"))))
        (error "Bd %S: %s" args (buffer-string)))
      (json-parse-string (buffer-string) :object-type 'alist :array-type 'list
                         :null-object nil :false-object nil))))

(defun agent-workflow-test-awr--shown (project id)
  "Issue ID of PROJECT as bd shows it."
  (let ((found (agent-workflow-test-awr--bd project "show" id)))
    (if (consp (caar found)) (car found) found)))

(defun agent-workflow-test-awr--wait (predicate &optional timeout)
  "Wait until PREDICATE returns non-nil, TIMEOUT seconds at most (20).
Its value, or nil."
  (let ((end (+ (float-time) (or timeout 20)))
        value)
    (while (and (not (setq value (funcall predicate))) (< (float-time) end))
      (accept-process-output nil 0.05))
    value))

(defun agent-workflow-test-awr--prompts (name)
  "The prompts the stand-ins of the test NAME got, in order."
  (cl-loop for entry in (agent-workflow-test-json-lines
                         (expand-file-name (concat "awr/" name ".log") agent-workflow-test-tmp))
           when (equal (plist-get entry :method) "session/prompt")
           collect (mapconcat (lambda (block) (or (plist-get block :text) ""))
                              (plist-get (plist-get entry :params) :prompt) "")))

(defun agent-workflow-test-awr--job (run job)
  "JOB's status in RUN."
  (plist-get (agent-workflow--job run job) :status))

(defun agent-workflow-test-awr--agent (run job)
  "The agent JOB of RUN holds, once it has one."
  (agent-workflow-test-awr--wait (lambda () (plist-get (agent-workflow--job run job) :agent))))

(defun agent-workflow-test-awr--journal (run)
  "RUN's journal: its events' names, in order."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "journal.jsonl" (agent-workflow-run-dir run)))
    (mapcar (lambda (line) (plist-get (json-parse-string line :object-type 'plist) :ev))
            (split-string (buffer-string) "\n" t))))

(defun agent-workflow-test-awr--finish (run job &optional outcome notes)
  "JOB of RUN's agent, its turn over, says it's done (OUTCOME, NOTES)."
  (let ((agent (agent-workflow-test-awr--agent run job)))
    (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run job) 'waiting))))
    (agent-workflow-done agent outcome (or notes "done"))
    (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run job) 'done))))))

(defun agent-workflow-test-awr--commit (dir file message)
  "A commit in DIR adding FILE, with MESSAGE, as an agent would make."
  (let ((default-directory dir))
    (write-region (concat message "\n") nil file)
    (call-process "git" nil nil nil "add" file)
    (call-process "git" nil nil nil "-c" "user.name=Agent" "-c" "user.email=agent@example.com"
                  "commit" "-q" "-m" message)))

(defun agent-workflow-test-awr--finish-step (run job &optional notes)
  "JOB of RUN's agent, its turn over, says its step is done (NOTES).
The job not waited to be done (its result may wait for your OK)."
  (let ((agent (agent-workflow-test-awr--agent run job)))
    (should (agent-workflow-test-awr--wait (lambda () (and (eq (agent-workflow-test-awr--job run job) 'waiting)
                                                           (not (agent-workflow-asking run))))))
    (agent-workflow-done agent nil (or notes "done"))))

(defun agent-workflow-test-aws--any-log (run pattern)
  "Non-nil if a log of RUN has PATTERN."
  (let ((dir (expand-file-name "logs" (agent-workflow-run-dir run))))
    (and (file-directory-p dir)
         (seq-some (lambda (file) (with-temp-buffer (insert-file-contents file) (re-search-forward pattern nil t)))
                   (directory-files dir t "\\.log\\'")))))

(provide 'agent-workflow-test-helper)

;;; agent-workflow-test-helper.el ends here
