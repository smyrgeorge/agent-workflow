;;; agent-workflow-pool-tests.el --- Tests for Agent workflow: the pool  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-pool.el and worktree.el: the pool's agents, real
;; agent-shell sessions run by a stand-in agent
;; (examples/agent-workspace/stand-in.el, agent-shell's mock agent kind), each
;; a job's, with no role or name, started with its step's agent in its
;; issue's worktree; the pool's size; refused where an agent-workspace crew
;; runs; an agent's canvas opening no pane; stopped, leaving no process.

;;; Code:

(require 'agent-workflow-test-helper)

;; Git as git is, not as your ~/.gitconfig has it (hooks, signing...).

;; Nothing about this config's own issues in the stand-in's prompt.

;; The stand-in, given Claude Code's options as Claude Code is.

;; ====== HELPERS ======

(defvar agent-workflow-test-awp--log nil "The stand-in's log file, this test's.")

(defun agent-workflow-test-awp--git (&rest args)
  "Run git with ARGS in `default-directory'; its output."
  (with-temp-buffer
    (unless (eql 0 (apply #'call-process "git" nil t nil args))
      (error "git %S: %s" args (buffer-string)))
    (string-trim (buffer-string))))

(defun agent-workflow-test-awp--project (name)
  "A git repository NAME in the temp folder, with a commit, a .beads/
folder and an agent build of its own: its folder."
  (let ((dir (file-name-as-directory (expand-file-name (concat "awp/" name) agent-workflow-test-tmp))))
    (when (file-exists-p dir) (delete-directory dir t))
    (make-directory dir t)
    (let ((default-directory dir))
      (agent-workflow-test-awp--git "init" "-q" "-b" "main")
      (write-region "hello\n" nil (expand-file-name "README" dir))
      (agent-workflow-test-awp--git "add" "README")
      (agent-workflow-test-awp--git "-c" "user.name=Test" "-c" "user.email=test@example.com" "commit" "-q" "-m" "first")
      (make-directory (expand-file-name ".beads" dir))
      (make-directory (expand-file-name ".agent-workflow/agents" dir) t)
      (write-region "---
description: builds an issue with its tests
tools: Read, Bash(git -C {worktree} commit:*)
deny: Bash(git push:*)
model: sonnet
mode: acceptEdits
---
Build {issue} on {branch}, in {project}.
" nil (expand-file-name ".agent-workflow/agents/build.md" dir)))
    (file-name-as-directory (file-truename dir))))

(defmacro agent-workflow-test-awp--with-project (name &rest body)
  "BODY in a new project NAME (`project', `default-directory'), no starters,
every agent stopped after, the stand-in's log fresh."
  (declare (indent 1))
  `(let* ((project (agent-workflow-test-awp--project ,name))
          (default-directory project)
          (agent-workflow-starters-directory (agent-workflow-test-tmp-file "awp/no-starters/"))
          (agent-workflow--definitions-cache (make-hash-table :test #'equal))
          (agent-workflow--workflows-cache (make-hash-table :test #'equal))
          (agent-workflow-kind 'mock)
          (agent-workflow-test-awp--log (expand-file-name (concat "awp/" ,name ".log") agent-workflow-test-tmp))
          (process-environment (cons (concat "MOCK_ACP_LOG=" agent-workflow-test-awp--log) process-environment)))
     (ignore-errors (delete-file agent-workflow-test-awp--log))
     (unwind-protect (progn ,@body)
       (mapc #'agent-workflow-stop-agent agent-workflow--agents))))

(defun agent-workflow-test-awp--wait (predicate &optional timeout)
  "Wait until PREDICATE returns non-nil, TIMEOUT seconds at most (default 20):
its value, or nil."
  (let ((end (+ (float-time) (or timeout 20)))
        value)
    (while (and (not (setq value (funcall predicate))) (< (float-time) end))
      (accept-process-output nil 0.05))
    value))

(defun agent-workflow-test-awp--log-entries ()
  "What the stand-in logged: a plist each."
  (agent-workflow-test-json-lines agent-workflow-test-awp--log))

(defun agent-workflow-test-awp--logged (predicate)
  "The stand-in's entries PREDICATE holds for."
  (seq-filter predicate (agent-workflow-test-awp--log-entries)))

(defun agent-workflow-test-awp--start (project issue job &rest args)
  "An agent for JOB of ISSUE in PROJECT, with the agent build: ARGS more
of `agent-workflow-start-agent''s."
  (apply #'agent-workflow-start-agent
         (append args (list :project project :issue issue :job job :definition "build"))))

;; ====== THE WORKTREE ======

(ert-deftest agent-workflow-pool/an-issue-s-branch ()
  "TYPE/ID-WORDS: fix/ for a bug, feat/ for a feature, task/ for none, four
words, small ones out."
  (should (equal (agent-workflow-issue-branch "demo-a1b" "bug" "Lexer: escapes in strings are not read")
                 "fix/demo-a1b-escapes-strings-read"))
  (should (equal (agent-workflow-issue-branch "demo-a1b.3" "feature" "Agent workflow: a pool of agents")
                 "feat/demo-a1b.3-pool-agents"))
  (should (equal (agent-workflow-issue-branch "doom-x" nil nil) "task/doom-x"))
  (should (equal (agent-workflow-issue-branch "doom-x" "chore" "Café's menu") "chore/doom-x-cafes-menu")))

(ert-deftest agent-workflow-pool/an-issue-s-worktree ()
  "Made the first time on the issue's branch from your checkout's HEAD,
locked with the issue as its reason, out of git; reused after; removed
with its branch kept."
  (agent-workflow-test-awp--with-project "worktree"
    (pcase-let ((`(,dir . ,branch) (agent-workflow-worktree project "demo-1" :type "feature" :title "A pool")))
      (should (equal dir (expand-file-name ".agent-shell/agent-workflow/worktrees/demo-1/" project)))
      (should (equal branch "feat/demo-1-pool"))
      (should (file-exists-p (expand-file-name "README" dir)))
      (let ((entry (agent-workflow--worktree-entry project dir)))
        (should (equal (plist-get entry :branch) "feat/demo-1-pool"))
        (should (equal (plist-get entry :locked) "agent workflow: demo-1, in worktree")))
      ;; Out of git: the project's status doesn't see it.
      (should-not (string-match-p "agent-shell" (agent-workflow-test-awp--git "status" "--porcelain")))
      ;; Reused: its work kept; its title changed since, its branch too.
      (write-region "work\n" nil (expand-file-name "work.txt" dir))
      (should (equal (agent-workflow-worktree project "demo-1" :type "feature" :title "Renamed")
                     (cons dir "feat/demo-1-pool")))
      (should (file-exists-p (expand-file-name "work.txt" dir)))
      ;; Changes not committed: git refuses to remove it.
      (should-error (agent-workflow-worktree-remove project "demo-1") :type 'user-error)
      (delete-file (expand-file-name "work.txt" dir))
      (agent-workflow-worktree-remove project "demo-1")
      (should-not (file-exists-p dir))
      (should (member "feat/demo-1-pool" (split-string (agent-workflow-test-awp--git "branch" "--format=%(refname:short)") "\n")))
      ;; Its branch there: taken again.
      (should (equal (cdr (agent-workflow-worktree project "demo-1" :type "bug" :title "Other"))
                     "feat/demo-1-pool")))))

(defmacro agent-workflow-test-awp--counting (function &rest body)
  "BODY with FUNCTION's calls counted in `calls'."
  (declare (indent 1))
  `(let ((calls 0) (real (symbol-function ,function)))
     (cl-letf (((symbol-function ,function) (lambda (&rest args) (cl-incf calls) (apply real args))))
       ,@body)))

(ert-deftest agent-workflow-pool/a-worktree-listed-once ()
  "Made, reused or removed: git's worktrees listed once each, not again
for its lock and its branch (doom-8y4: git called again and again)."
  (agent-workflow-test-awp--with-project "listed"
    (agent-workflow-test-awp--counting 'agent-workflow--worktrees
      (should (equal (cdr (agent-workflow-worktree project "demo-1" :type "feature" :title "A pool"))
                     "feat/demo-1-pool"))
      (should (= calls 1))
      (should (plist-get (agent-workflow--worktree-entry project (agent-workflow-worktree-directory project "demo-1"))
                         :locked))
      (setq calls 0)
      (should (equal (cdr (agent-workflow-worktree project "demo-1")) "feat/demo-1-pool"))
      (should (= calls 1))
      (setq calls 0)
      (agent-workflow-worktree-remove project "demo-1")
      (should (= calls 1))
      (should-not (file-exists-p (agent-workflow-worktree-directory project "demo-1"))))))

(ert-deftest agent-workflow-pool/a-snapshot ()
  "Detached at its worktree's commit, made without listing git's
worktrees; its folder removed by hand (git still noting it): made again
over it; one there: replaced, nothing of it kept."
  (agent-workflow-test-awp--with-project "snapshot"
    (let* ((from (agent-workflow-worktree project "demo-1" :type "feature" :title "A pool"))
           (dir (agent-workflow-snapshot-directory project "demo-1" "review"))
           (head (let ((default-directory (car from))) (agent-workflow-test-awp--git "rev-parse" "HEAD"))))
      (agent-workflow-test-awp--counting 'agent-workflow--worktrees
        (should (equal (agent-workflow-snapshot project "demo-1" "review" :from from)
                       (list dir "feat/demo-1-pool" head)))
        (should (equal (let ((default-directory dir)) (agent-workflow-test-awp--git "rev-parse" "HEAD")) head))
        (delete-directory dir t)
        (should (string-match-p "demo-1@review" (agent-workflow-test-awp--git "worktree" "list")))
        (agent-workflow-snapshot project "demo-1" "review" :from from)
        (should (file-exists-p (expand-file-name "README" dir)))
        (write-region "scratch\n" nil (expand-file-name "scratch.txt" dir))
        (agent-workflow-snapshot project "demo-1" "review" :from from)
        (should (file-exists-p (expand-file-name "README" dir)))
        (should-not (file-exists-p (expand-file-name "scratch.txt" dir)))
        (should (= calls 0)))
      (agent-workflow-snapshot-remove project "demo-1" "review")
      (should-not (file-exists-p dir))
      (should-not (string-match-p "demo-1@review" (agent-workflow-test-awp--git "worktree" "list"))))))

(ert-deftest agent-workflow-pool/the-main-branch-read-once-a-turn ()
  "Read from git once a turn (doom-8y4: two git calls each time a job's
script, agent or pane asked); a change made meanwhile seen the next turn."
  (agent-workflow-test-awp--with-project "main-branch"
    (agent-workflow-test-awp--counting 'agent-workflow--main-branch-read
      (should (equal (agent-workflow-main-branch project) "main"))
      (should (equal (agent-workflow-main-branch (directory-file-name project)) "main"))
      (should (= calls 1))
      (agent-workflow-test-awp--git "branch" "-m" "main" "master")
      (should (equal (agent-workflow-main-branch project) "main"))
      (agent-workflow-test-sleep 0.01)
      (should (equal (agent-workflow-main-branch project) "master"))
      (should (= calls 2)))))

(ert-deftest agent-workflow-pool/no-worktree-without-a-commit ()
  (let ((dir (file-name-as-directory (make-temp-file (agent-workflow-test-tmp-file "awp-empty-") t))))
    (let ((default-directory dir))
      (agent-workflow-test-awp--git "init" "-q")
      (should-error (agent-workflow-worktree dir "demo-1") :type 'user-error))))

;; ====== AN AGENT ======

(defconst agent-workflow-test-awp--tracker
  (list :name "Test" :detect #'always
        :environment (lambda (_project id job) (list (format "TRACKER_ACTOR=%s/%s" id job)))
        :context (lambda (_project id _job) (format "Read the issue with: tracker show %s." id))
        :tools '("Bash(tracker show:*)"))
  "A tracker giving an agent its environment, context and tools.")

(ert-deftest agent-workflow-pool/an-agent ()
  "A job's agent: its session named by its issue and job, in the issue's
worktree, its tracker's environment and context (its issue the tracker's),
its agent's model, mode and tools (their variables filled in,
shell-quoted), told its job, how it ends it and its agent's instructions;
its first message sent."
  (agent-workflow-test-awp--with-project "agent"
    (let* ((agent-workflow-trackers (list agent-workflow-test-awp--tracker))
           (agent (agent-workflow-test-awp--start project "demo-1" "build" :type "feature" :title "A pool"
                                   :tracked t
                                   :outcomes '("approved" "changes")
                                   :values '(("issue.title" . "A pool"))
                                   :prompt "Build demo-1: {issue.title}")))
      (should (equal (agent-workflow-agent-name agent) "demo-1 · build"))
      (should (equal (buffer-name (agent-workflow-agent-buffer agent)) "demo-1 · build"))
      (should (eq (agent-workflow-buffer-agent (agent-workflow-agent-buffer agent)) agent))
      (should (equal (agent-workflow-agents project) (list agent)))
      (should (= (agent-workflow-pool-used) 1))
      (let ((worktree (expand-file-name ".agent-shell/agent-workflow/worktrees/demo-1/" project)))
        (should (equal (agent-workflow-agent-worktree agent) worktree))
        (should (equal (agent-workflow-agent-branch agent) "feat/demo-1-pool"))
        ;; Its process: in the worktree, who it is for us and its tracker.
        (let ((start (car (agent-workflow-test-awp--wait (lambda () (agent-workflow-test-awp--logged (lambda (e) (plist-get e :start))))))))
          (should start)
          (should (equal (plist-get start :cwd) worktree))
          (should (equal (plist-get (plist-get start :start) :AGENT_WORKFLOW_ISSUE) "demo-1"))
          (should (equal (plist-get (plist-get start :start) :TRACKER_ACTOR) "demo-1/build")))
        ;; Its session: its agent's tools, filled in.
        (let* ((new (car (agent-workflow-test-awp--wait
                          (lambda () (agent-workflow-test-awp--logged (lambda (e) (equal (plist-get e :method) "session/new")))))))
               (options (plist-get (plist-get (plist-get (plist-get new :params) :_meta) :claudeCode) :options)))
          ;; Ending its step needs no permission.
          (should (equal (plist-get options :allowedTools)
                         (list "Read" (format "Bash(git -C %s commit:*)" (shell-quote-argument (directory-file-name worktree)))
                               "Bash(tracker show:*)"
                               (format "Bash(%s done:*)" (expand-file-name "bin/agent-workflow" agent-workflow-test-root)))))
          ;; What runs it, never changed by it.
          ;; What runs it, never changed by it: the project's, yours (in
          ;; .agent-shell/), where it works and in the main checkout.
          (let ((denied (plist-get options :disallowedTools))
                (main (concat "/" (file-name-as-directory (expand-file-name project)))))
            (should (equal (car denied) "Bash(git push:*)"))
            (dolist (tool '("Edit" "Write" "NotebookEdit"))
              (dolist (pattern '(".agent-workflow/**" ".agent-shell/agent-workflow/workflows/**"
                                 ".agent-shell/agent-workflow/agents/**"
                                 ".agent-shell/agent-workflow/runs/**/workflow.yml"
                                 ".agent-shell/agent-workflow/runs/**/workflows/**"))
                (should (member (format "%s(%s)" tool pattern) denied))
                (should (member (format "%s(%s%s)" tool main pattern) denied))))
            (should (string-prefix-p "Edit(//" (seq-find (lambda (rule) (string-search main rule)) denied)))))
        ;; Its first message, its variables filled in.
        (should (agent-workflow-test-awp--wait
                 (lambda () (agent-workflow-test-awp--logged (lambda (e) (and (equal (plist-get e :method) "session/prompt")
                                                                (string-match-p "Build demo-1: A pool"
                                                                                (format "%S" (plist-get e :params))))))))))
      ;; Its model and mode, the agent's.
      (let ((config (agent-workflow--config agent)))
        (should (equal (funcall (alist-get :default-model-id config)) "sonnet"))
        (should (equal (funcall (alist-get :default-session-mode-id config)) "acceptEdits"))
        (should (equal (alist-get :buffer-name config) "demo-1 · build")))
      ;; What it's told.
      (let ((told (let ((agent-workflow--starting agent)) (agent-workflow-agent-context))))
        (should (string-match-p "you do the job build of the run on the issue demo-1" told))
        (should (string-match-p "known as \"demo-1 · build\"" told))
        (should (string-match-p (regexp-quote "bin/agent-workflow done OUTCOME \"notes\": the outcome (one of done, approved, changes)") told))
        (should (string-match-p "Never switch, make or rename branches, push, or change, relabel or close the issue" told))
        (should (string-match-p "the issue: the workflow does that\\. Read the issue with: tracker show demo-1\\." told))
        ;; On a task (not its tracker's): neither.
        (setf (agent-workflow-agent-tracked agent) nil)
        (should-not (string-match-p "tracker show" (let ((agent-workflow--starting agent))
                                                      (agent-workflow-agent-context))))
        (should-not (seq-find (lambda (variable) (string-prefix-p "TRACKER_" variable))
                              (agent-workflow--environment agent)))
        (setf (agent-workflow-agent-tracked agent) t)
        (should (string-suffix-p "Build demo-1 on feat/demo-1-pool, in agent." told)))
      (should-not (agent-workflow-agent-context)))))

(ert-deftest agent-workflow-pool/told-whatever-its-agent ()
  "What its session is told (agent-shell's system prompt, then its job's,
then every session's skill line): to an agent taking a system prompt from
Emacs (the stand-in, as Claude Code's adapter), as it; to one taking none,
before its first message, once."
  (agent-workflow-test-awp--with-project "told"
    (agent-workflow-test-awp--start project "demo-1" "build" :prompt "Build it")
    (let* ((new (car (agent-workflow-test-awp--wait
                      (lambda () (agent-workflow-test-awp--logged (lambda (e) (equal (plist-get e :method) "session/new")))))))
           (system (plist-get (plist-get new :params) :systemPrompt))
           (text (plist-get (car (plist-get system :content)) :text))
           (prompt (car (agent-workflow-test-awp--wait
                         (lambda () (agent-workflow-test-awp--logged (lambda (e) (equal (plist-get e :method) "session/prompt"))))))))
      (should (equal (plist-get system :mode) "append"))
      ;; After agent-shell's own: its built-in prompt, since agent-shell
      ;; has one (nil, or none before: ours first).
      (should (string-prefix-p (concat (when-let* ((builtin (bound-and-true-p agent-shell-builtin-system-prompt)))
                                         (concat builtin "\n\n"))
                                       "You are an agent of the user's agent workflow, in Emacs")
                               text))
      (should (string-match-p "you do the job build of the run on the issue demo-1" text))
      ;; Its first message, its own alone.
      (should (equal (mapcar (lambda (block) (plist-get block :text)) (plist-get (plist-get prompt :params) :prompt))
                     '("Build it")))))
  (agent-workflow-test-awp--with-project "told-first"
    (let ((process-environment (cons "MOCK_ACP_NO_SYSTEM_PROMPT=1" process-environment)))
      (let ((agent (agent-workflow-test-awp--start project "demo-1" "build" :prompt "Build it")))
        (let* ((new (car (agent-workflow-test-awp--wait
                          (lambda () (agent-workflow-test-awp--logged (lambda (e) (equal (plist-get e :method) "session/new")))))))
               (prompt (car (agent-workflow-test-awp--wait
                             (lambda () (agent-workflow-test-awp--logged (lambda (e) (equal (plist-get e :method) "session/prompt")))))))
               (blocks (mapcar (lambda (block) (plist-get block :text)) (plist-get (plist-get prompt :params) :prompt))))
          (should-not (plist-get (plist-get new :params) :systemPrompt))
          (should (= (length blocks) 1))
          (should (string-match-p "<system-prompt>\nYou are an agent of the user's agent workflow" (car blocks)))
          (should (string-match-p "you do the job build of the run on the issue demo-1" (car blocks)))
          (should (string-suffix-p "</system-prompt>\n\nBuild it" (car blocks))))
        ;; Its next message, its own alone.
        (agent-workflow-test-awp--wait (lambda () (not (with-current-buffer (agent-workflow-agent-buffer agent) (shell-maker-busy)))) 5)
        (agent-workflow-send agent "Again")
        (let ((again (car (last (agent-workflow-test-awp--wait
                                 (lambda () (let ((prompts (agent-workflow-test-awp--logged
                                                            (lambda (e) (equal (plist-get e :method) "session/prompt")))))
                                              (and (= (length prompts) 2) prompts))))))))
          (should (equal (mapcar (lambda (block) (plist-get block :text)) (plist-get (plist-get again :params) :prompt))
                         '("Again"))))))))

(ert-deftest agent-workflow-pool/a-step-s-model-and-effort ()
  "Its model and effort: its agent's, or its step's over them; its effort
set once its model is, as a config option (claude-agent-acp's effort)."
  (agent-workflow-test-awp--with-project "effort"
    ;; Its agent's: sonnet, no effort.
    (let ((agent (agent-workflow-test-awp--start project "demo-1" "build")))
      (should-not (alist-get :default-config-options (agent-workflow--config agent))))
    ;; Its step's, over them.
    (let* ((agent (agent-workflow-test-awp--start project "demo-2" "build" :model "opus" :effort "high"))
           (config (agent-workflow--config agent)))
      (should (equal (funcall (alist-get :default-model-id config)) "opus"))
      ;; By ACP's category for it (Claude Code's effort; another's own).
      (should (equal (funcall (alist-get :default-config-options config)) '(("thought_level" . "high"))))
      (should (equal (plist-get (agent-workflow-definition-filled agent) :effort) "high"))
      ;; Its session: its model set, then its effort.
      (let* ((set (car (agent-workflow-test-awp--wait
                        (lambda () (agent-workflow-test-awp--logged
                                    (lambda (e) (equal (plist-get e :method) "session/set_config_option")))))))
             (entries (agent-workflow-test-awp--log-entries))
             (model (seq-find (lambda (e) (and (equal (plist-get e :method) "session/set_model")
                                               (equal (plist-get (plist-get e :params) :modelId) "opus")))
                              entries)))
        (should (equal (plist-get (plist-get set :params) :configId) "effort"))
        (should (equal (plist-get (plist-get set :params) :value) "high"))
        (should model)
        (should (< (seq-position entries model) (seq-position entries set)))))))

(ert-deftest agent-workflow-pool/its-kind ()
  "Its kind: its step's, else its agent file's, else `agent-workflow-kind';
its session started with that kind's config, Claude Code's options only for
Claude Code."
  (agent-workflow-test-awp--with-project "kind"
    (let ((agent-workflow-kinds (append agent-workflow-kinds
                                        '((other :config agent-shell-mock-agent-make-agent-config)))))
      ;; The default: Claude Code's (the stand-in as it).
      (let ((agent (agent-workflow-test-awp--start project "demo-1" "build")))
        (should (eq (plist-get (agent-workflow-definition-filled agent) :kind) 'mock))
        (should (alist-get 'claudeCode (alist-get :session-meta (agent-workflow--config agent)))))
      ;; Its step's, another kind: no Claude Code options.
      (let ((agent (agent-workflow-test-awp--start project "demo-2" "build" :kind 'other)))
        (should (eq (plist-get (agent-workflow-definition-filled agent) :kind) 'other))
        (should-not (alist-get 'claudeCode (alist-get :session-meta (agent-workflow--config agent)))))
      ;; One that isn't: an error, nothing started.
      (should-error (agent-workflow-test-awp--start project "demo-3" "build" :kind 'nothing)))))

(ert-deftest agent-workflow-pool/a-cost-not-reported-is-unknown ()
  "An agent other than Claude Code whose session reported no cost (agent-shell
starts it at 0.0, no currency): its cost unknown; one reported: known. Claude
Code's: known (doom-38o.73)."
  (agent-workflow-test-awp--with-project "cost"
    (let ((agent-workflow-kinds (append agent-workflow-kinds
                                        '((other :config agent-shell-mock-agent-make-agent-config)))))
      (let ((other (agent-workflow-test-awp--start project "demo-1" "build" :kind 'other)))
        (should (plist-get (agent-workflow--agent-usage other) :unknown))
        (with-current-buffer (agent-workflow-agent-buffer other)
          (let ((usage (copy-alist (map-elt agent-shell--state :usage))))
            (setf (alist-get :cost-amount usage) 0.5
                  (alist-get :cost-currency usage) "USD")
            (map-put! agent-shell--state :usage usage)))
        (should-not (plist-get (agent-workflow--agent-usage other) :unknown))
        (should (equal (plist-get (agent-workflow--agent-usage other) :cost) 0.5)))
      (should-not (plist-get (agent-workflow--agent-usage (agent-workflow-test-awp--start project "demo-2" "build")) :unknown)))))

(defvar-local agent-workflow-test--rules nil
  "The rules `agent-workflow-session-rules-function' gave a session.")

(ert-deftest agent-workflow-pool/another-kind-s-rules ()
  "An agent other than Claude Code: its tools, ending its step, its deny and
what runs it given to `agent-workflow-session-rules-function', in its
session, to answer its permission requests by (Claude Code's: in its
options, not given): done allowed; edits of .agent-workflow/ denied,
there and in the main checkout."
  (agent-workflow-test-awp--with-project "rules"
    (let ((agent-workflow-kinds (append agent-workflow-kinds
                                        '((other :config agent-shell-mock-agent-make-agent-config))))
          (agent-workflow-session-rules-function (lambda (rules) (setq agent-workflow-test--rules rules))))
      (let* ((claude (agent-workflow-test-awp--start project "demo-1" "build"))
             (other (agent-workflow-test-awp--start project "demo-2" "build" :kind 'other))
             (rules (buffer-local-value 'agent-workflow-test--rules (agent-workflow-agent-buffer other))))
        (should-not (buffer-local-value 'agent-workflow-test--rules (agent-workflow-agent-buffer claude)))
        (should (member (format "Bash(%s done:*)" agent-workflow-command) (plist-get rules :tools)))
        (should (member "Edit(.agent-workflow/**)" (plist-get rules :deny)))
        (should (member (format "Write(/%s.agent-workflow/**)" project) (plist-get rules :deny)))))))

(ert-deftest agent-workflow-pool/the-pool-is-full ()
  "As many agents at once as the pool says, in every project; one stopped
makes room."
  (agent-workflow-test-awp--with-project "full"
    (let* ((agent-workflow-pool 2)
           (one (agent-workflow-test-awp--start project "demo-1" "build"))
           (two (agent-workflow-test-awp--start project "demo-2" "build")))
      (should (= (agent-workflow-pool-used) 2))
      (should (equal (cadr (should-error (agent-workflow-test-awp--start project "demo-3" "build") :type 'user-error))
                     "The pool is full: 2 of 2 agents work (agent-workflow-pool)"))
      (agent-workflow-stop-agent one)
      (should (= (agent-workflow-pool-used) 1))
      (should (agent-workflow-test-awp--start project "demo-3" "build"))
      (ignore two))))

(ert-deftest agent-workflow-pool/refused ()
  "No agent for a tracked issue's run where another tool's agents work
\(`agent-workflow-project-busy-functions'), nor with an agent that isn't
one; nothing made."
  (agent-workflow-test-awp--with-project "refused"
    (should (equal (cadr (should-error (agent-workflow-test-awp--start project "demo-1" "build" :definition "nobody") :type 'user-error))
                   "No agent nobody: build"))
    (let ((agent-workflow-project-busy-functions
           (list (lambda (_) nil)
                 (lambda (dir) (and (equal dir project) "A crew works in refused: its agents would take the same issues")))))
      (should (equal (agent-workflow-project-busy project) "A crew works in refused: its agents would take the same issues"))
      (should (equal (cadr (should-error (agent-workflow-test-awp--start project "demo-1" "build" :tracked t) :type 'user-error))
                     "A crew works in refused: its agents would take the same issues")))
    (should-not (agent-workflow-project-busy project))
    (should-not (agent-workflow-agents project))
    (should-not (file-exists-p (expand-file-name ".agent-shell/agent-workflow/worktrees/demo-1" project)))))

(ert-deftest agent-workflow-pool/no-ticket-where-others-work ()
  "Another tool's agents working on the project's issues
\(`agent-workflow-project-busy-functions'): an agent for a run on no
ticket, or a task, (not tracked) starts all the same: it takes no issue."
  (agent-workflow-test-awp--with-project "elsewhere"
    (let ((agent-workflow-project-busy-functions (list (lambda (_) "A crew works here"))))
      (let ((agent (agent-workflow-test-awp--start project "solo" "build")))
        (should agent)
        (should (buffer-live-p (agent-workflow-agent-buffer agent)))
        (agent-workflow-stop-agent agent)))))

(ert-deftest agent-workflow-pool/stopped-leaving-no-process ()
  "Stopped: its buffer gone without a question, its process ended, its
session's id kept; out of the pool."
  (agent-workflow-test-awp--with-project "stopped"
    (let* ((agent (agent-workflow-test-awp--start project "demo-1" "build" :prompt "hold"))
           (buffer (agent-workflow-agent-buffer agent))
           (pid (agent-workflow-test-awp--wait (lambda () (plist-get (plist-get (car (agent-workflow-test-awp--logged (lambda (e) (plist-get e :start)))) :start) :pid)))))
      (should pid)
      (should (agent-workflow-test-awp--wait (lambda () (agent-workflow-agent-session agent))))
      (agent-workflow-stop-agent agent)
      (should-not (buffer-live-p buffer))
      (should-not (agent-workflow-agent-buffer agent))
      (should (agent-workflow-agent-session-id agent))
      (should-not (agent-workflow-agents project))
      (should (agent-workflow-test-awp--wait (lambda () (let ((attributes (process-attributes pid)))
                                            (or (null attributes)
                                                (member (alist-get 'state attributes) '("Z" "X"))))))))))

(ert-deftest agent-workflow-pool/its-canvas-opens-no-pane ()
  "An agent's canvas isn't shown (kept for its ticket's pane); any other
canvas as before."
  (agent-workflow-test-awp--with-project "canvas"
    (let* ((agent (agent-workflow-test-awp--start project "demo-1" "build"))
           (shown nil)
           (agent-ui-display-function (lambda (canvas) (push canvas shown)))
           (ours (generate-new-buffer " canvas ours"))
           (other (generate-new-buffer " canvas other")))
      (unwind-protect
          (progn
            (with-current-buffer ours (setq-local agent-ui--session-buffer (agent-workflow-agent-buffer agent)))
            (with-current-buffer other (setq-local agent-ui--session-buffer (generate-new-buffer " a session")))
            (agent-ui-display ours)
            (agent-ui-display other)
            (should (equal shown (list other))))
        (kill-buffer ours)
        (kill-buffer other)))))

(ert-deftest agent-workflow-pool/an-agent-s-canvas-opens-only-asking ()
  "An agent of the pool's canvas opens no pane (it stays with its session),
unless it asks you something there; any other canvas as before."
  (let* ((opened nil)
         (agent-ui-display-function (lambda (canvas) (push canvas opened)))
         (asks nil))
    (agent-workflow--take-canvases)
    (cl-letf (((symbol-function 'agent-workflow--canvas-agent) (lambda (canvas) (equal canvas "agent's")))
              ((symbol-function 'agent-workflow--pane-asks-p) (lambda (_canvas) asks))
              ((symbol-function 'agent-workflow--pane-quiet-p) #'ignore))
      (agent-ui-display "agent's")
      (should-not opened)
      (setq asks t)
      (agent-ui-display "agent's")
      (should (equal opened '("agent's")))
      (setq asks nil)
      (agent-ui-display "another")
      (should (equal opened '("another" "agent's"))))))

(ert-deftest agent-workflow-pool/its-canvases-taken-beside-another-package-s ()
  "Another package wrapping Agent UI's display function (as agent-workspace
did), each taking canvases over again: a canvas neither's opens, once.
The pool wrapped it too, each wrapped the other's, and no canvas opened
\(Lisp nesting exceeds `max-lisp-eval-depth')."
  (let* ((opened nil)
         (agent-ui-display-functions nil)
         (agent-ui-display-function (lambda (canvas) (push canvas opened)))
         (before nil)
         (theirs (lambda (canvas) (funcall before canvas)))
         (take (lambda ()
                 (unless (eq agent-ui-display-function theirs)
                   (setq before agent-ui-display-function
                         agent-ui-display-function theirs)))))
    (cl-letf (((symbol-function 'agent-workflow--canvas-agent) #'ignore)
              ((symbol-function 'agent-workflow--pane-quiet-p) #'ignore))
      ;; Theirs loads, an agent starts, theirs taken over again (reloaded),
      ;; another agent starts.
      (funcall take)
      (agent-workflow--take-canvases)
      (funcall take)
      (agent-workflow--take-canvases)
      (agent-ui-display "a canvas")
      (should (equal opened '("a canvas")))
      (should (equal agent-ui-display-functions '(agent-workflow--display-canvas-h))))))

;;; agent-workflow-pool-tests.el ends here
