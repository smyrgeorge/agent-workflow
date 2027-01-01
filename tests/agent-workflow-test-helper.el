;;; agent-workflow-test-helper.el --- What Agent workflow's tests share  -*- lexical-binding: t; -*-

;;; Commentary:

;; Loaded first by `make test', in `emacs -Q --batch': Agent workflow
;; loaded with its parts, Agent UI's and agent-shell, every folder they
;; write to in a temp folder of the run's own (nothing written to the
;; user's Emacs directory, nor to their git config), and the tools the
;; tests share: throwaway projects (git repositories), their issues a test
;; tracker's (in memory), runs in them with stand-in agents
;; (tests/stand-in.el, agent-shell's mock agent kind running it), their
;; jobs, prompts and journal read back.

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
(dolist (name '("GIT_AUTHOR_NAME" "GIT_AUTHOR_EMAIL" "GIT_COMMITTER_NAME" "GIT_COMMITTER_EMAIL" "EMAIL"))
  (setenv name nil))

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

;; A test's server leaves nothing to stop as this Emacs exits.
;; `server-start' puts `server-force-stop' on `kill-emacs-hook', and
;; nothing takes it off: run once the test's `let' of `server-name' and
;; `server-socket-dir' is over, it stops the server their global values
;; name, and deletes its socket when it doesn't answer at once (an Emacs
;; busy): the user's, were this Emacs's socket folder theirs.  A test
;; stops its server itself.
(advice-add 'server-start :after
            (lambda (&rest _) (remove-hook 'kill-emacs-hook #'server-force-stop))
            '((name . agent-workflow-test-server-start)))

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

;; ====== GIT AND ISSUES ======

(defun agent-workflow-test--call (program &rest args)
  "Run PROGRAM with ARGS in `default-directory'.
An error with its output if it fails."
  (with-temp-buffer
    (let ((status (apply #'call-process program nil t nil args)))
      (unless (eql status 0)
        (error "%s %s: %s" program (string-join args " ") (string-trim (buffer-string)))))))

(defun agent-workflow-test-git-user ()
  "`default-directory', a git repository, commits as a test user.
In its own config: its copies too, and git run by the code under test."
  (agent-workflow-test--call "git" "config" "user.name" "T")
  (agent-workflow-test--call "git" "config" "user.email" "t@t"))

(defun agent-workflow-test-git-nobody ()
  "`default-directory', a git repository, has no identity of its own.
Nor does git guess one from the machine's user: a commit then fails."
  (agent-workflow-test--call "git" "config" "--unset" "user.name")
  (agent-workflow-test--call "git" "config" "--unset" "user.email")
  (agent-workflow-test--call "git" "config" "user.useConfigOnly" "true"))

(defun agent-workflow-test-git-who (commit)
  "COMMIT's author and committer, in `default-directory': (AUTHOR COMMITTER)."
  (agent-workflow--git-lines "log" "-1" "--format=%an <%ae>%n%cn <%ce>" commit))

;; THE TEST TRACKER
;; Issues in memory, as an issue tracker has them (`agent-workflow-trackers'):
;; each test project's own, ids demo-1, demo-2...; what a run writes on them
;; kept (their status, notes, summary; closed, why).

(defvar agent-workflow-test-issues (make-hash-table :test #'equal)
  "The test tracker's projects: their folder -> (:issues ISSUES :next N).
ISSUES, plists (:id :title :description :type :priority :status :labels
:notes :parent :deps :summary :reason), first first.")

(defun agent-workflow-test--project-key (project)
  "PROJECT's key in `agent-workflow-test-issues'."
  (file-name-as-directory (file-truename project)))

(defun agent-workflow-test-track (project)
  "PROJECT's issues tracked by the test tracker, none yet."
  (puthash (agent-workflow-test--project-key project) (list :issues nil :next 1) agent-workflow-test-issues))

(defun agent-workflow-test--tracked (project)
  "PROJECT's entry in the test tracker, or nil."
  (gethash (agent-workflow-test--project-key project) agent-workflow-test-issues))

(defun agent-workflow-test--issue (project id)
  "Issue ID of PROJECT in the test tracker (its plist, changed in place), or nil."
  (seq-find (lambda (issue) (equal (plist-get issue :id) id))
            (plist-get (agent-workflow-test--tracked project) :issues)))

(defun agent-workflow-test--issue-set (project id &rest changes)
  "Issue ID of PROJECT given CHANGES (keys and values)."
  (let ((issue (or (agent-workflow-test--issue project id) (error "No issue %s" id))))
    (while changes
      (setq issue (plist-put issue (pop changes) (pop changes))))
    (let ((entry (agent-workflow-test--tracked project)))
      (plist-put entry :issues (mapcar (lambda (other) (if (equal (plist-get other :id) id) issue other))
                                       (plist-get entry :issues))))
    issue))

(defun agent-workflow-test--open-p (issue)
  (member (plist-get issue :status) '("open" "in_progress")))

(defconst agent-workflow-test-tracker
  (list :name "Test"
        :detect #'agent-workflow-test--tracked
        :issue (lambda (project id)
                 (when-let* ((issue (agent-workflow-test--issue project id)))
                   (append (list :blockers (seq-remove (lambda (dep)
                                                         (equal (plist-get (agent-workflow-test--issue project dep)
                                                                           :status)
                                                                "closed"))
                                                       (plist-get issue :deps)))
                           (copy-sequence issue))))
        :issues (lambda (project)
                  (mapcar (lambda (issue) (append (copy-sequence issue) (list :data issue)))
                          (seq-filter #'agent-workflow-test--open-p
                                      (plist-get (agent-workflow-test--tracked project) :issues))))
        :children (lambda (project id)
                    (mapcar (lambda (issue) (plist-get issue :id))
                            (seq-filter (lambda (issue)
                                          (and (equal (plist-get issue :parent) id)
                                               (agent-workflow-test--open-p issue)
                                               (not (equal (plist-get issue :type) "epic"))))
                                        (plist-get (agent-workflow-test--tracked project) :issues))))
        :update (lambda (project id changes)
                  (when-let* ((issue (agent-workflow-test--issue project id)))
                    (when (plist-member changes :status)
                      (agent-workflow-test--issue-set project id :status (plist-get changes :status)))
                    (when-let* ((notes (plist-get changes :notes)))
                      (agent-workflow-test--issue-set project id :notes
                                                      (let ((old (plist-get issue :notes)))
                                                        (if (and old (not (string-empty-p old)))
                                                            (concat old "\n" notes)
                                                          notes))))
                    (when (plist-member changes :summary)
                      (agent-workflow-test--issue-set project id :summary (plist-get changes :summary)))))
        :close (lambda (project id reason)
                 (when (agent-workflow-test--issue project id)
                   (agent-workflow-test--issue-set project id :status "closed" :reason reason)))
        :types '("bug" "feature" "task" "epic" "chore"))
  "The test tracker: issues in memory (see above).")

;; ====== RUNS ======

(defconst agent-workflow-test-awr--definition "---\ndescription: does a job\n---\nDo it.\n")

(defconst agent-workflow-test-awr--feature "description: build, then review
ticket: true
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
  "A project NAME, its issues the test tracker's, with its agents and a workflow.
The agents build and review and the workflow feature: its folder."
  (let ((dir (file-name-as-directory (expand-file-name (concat "awr/" name) agent-workflow-test-tmp))))
    (when (file-exists-p dir) (delete-directory dir t))
    (make-directory dir t)
    (let ((default-directory dir))
      (agent-workflow-test--call "git" "init" "-q")
      (agent-workflow-test-git-user)
      (write-region "A test project.\n" nil (expand-file-name "README" dir))
      (agent-workflow-test--call "git" "add" "README")
      (agent-workflow-test--call "git" "commit" "-q" "-m" "First")
      (agent-workflow-test-track dir)
      (dolist (file '("agents/build.md" "agents/review.md"))
        (make-directory (expand-file-name ".agent-workflow/agents" dir) t)
        (write-region agent-workflow-test-awr--definition nil
                      (expand-file-name (concat ".agent-workflow/" file) dir)))
      (make-directory (expand-file-name ".agent-workflow/workflows" dir) t)
      (write-region agent-workflow-test-awr--feature nil
                    (expand-file-name ".agent-workflow/workflows/feature.yml" dir)))
    (file-name-as-directory (file-truename dir))))

(defmacro agent-workflow-test-awr (name &rest body)
  "BODY in a new project NAME (`project', `default-directory'), its issues
the test tracker's.  No starters, no runs or agents before or after."
  (declare (indent 1))
  `(progn
     (let* ((agent-workflow-trackers (list agent-workflow-test-tracker))
            (project (agent-workflow-test-awr--project ,name))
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
         ;; Its runs' timers gone with them: a worktree removed by itself
         ;; soon, its panes' looks.  Due later, they read git as another
         ;; test waits.
         (maphash (lambda (_run removal) (cancel-timer (car removal))) agent-workflow--worktree-removals)
         (clrhash agent-workflow--worktree-removals)
         (when (timerp agent-workflow--pane-where-timer) (cancel-timer agent-workflow--pane-where-timer))
         (setq agent-workflow--pane-where-timer nil)))))

(defun agent-workflow-test-awr--issue (project title &rest args)
  "An issue of PROJECT in the test tracker: TITLE, a feature unless ARGS
say (\"--type\" TYPE, \"--priority\" N, \"--parent\" ID, \"--description\"
TEXT, \"--deps\" \"blocked-by:ID\").  Its id."
  (let* ((entry (or (agent-workflow-test--tracked project) (error "%s isn't tracked" project)))
         (id (format "demo-%d" (plist-get entry :next)))
         (option (lambda (name default) (or (cadr (member name args)) default))))
    (plist-put entry :next (1+ (plist-get entry :next)))
    (plist-put entry :issues
               (append (plist-get entry :issues)
                       (list (list :id id :title title :description (funcall option "--description" "")
                                   :type (funcall option "--type" "feature")
                                   :priority (let ((priority (funcall option "--priority" nil)))
                                               (if priority (string-to-number priority) 2))
                                   :status "open" :labels nil :notes "" :acceptance ""
                                   :parent (funcall option "--parent" nil)
                                   :deps (when-let* ((deps (funcall option "--deps" nil)))
                                           (list (string-remove-prefix "blocked-by:" deps)))))))
    id))

(defun agent-workflow-test-awr--close (project id)
  "Issue ID of PROJECT closed by hand."
  (agent-workflow-test--issue-set project id :status "closed"))

(defun agent-workflow-test-awr--block (project id blocker)
  "Issue ID of PROJECT blocked by BLOCKER, by hand."
  (agent-workflow-test--issue-set project id :deps
                                  (append (plist-get (agent-workflow-test--issue project id) :deps) (list blocker))))

(defun agent-workflow-test-awr--update (project id &rest changes)
  "Issue ID of PROJECT changed by hand: CHANGES, keys and values (:labels...)."
  (apply #'agent-workflow-test--issue-set project id changes))

(defun agent-workflow-test-awr--shown (project id)
  "Issue ID of PROJECT as the test tracker has it: a plist (:status, :notes,
:summary, :reason...)."
  (copy-sequence (agent-workflow-test--issue project id)))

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

(defun agent-workflow-test-awr--at-work-p (run job)
  "Whether JOB of RUN runs, the place it works in made."
  (and (eq (agent-workflow-test-awr--job run job) 'running)
       (not (plist-get (agent-workflow--job run job) :starting))))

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
