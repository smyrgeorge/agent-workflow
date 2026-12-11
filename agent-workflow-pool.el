;;; agent-workflow-pool.el --- The pool: agent sessions working on runs' jobs  -*- lexical-binding: t; -*-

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

;; The pool: agent sessions, as many at once as `agent-workflow-pool'
;; says.
;;
;; An agent has no role and no name: it's a job's, known by its issue and
;; job ("demo-a1b · review"), started for an agent step with that step's
;; agent, in the issue's worktree (worktree.el).  Its session is
;; agent-shell's (its buffer named so): its permissions, questions, usage
;; and resuming (by its session's id) are agent-shell's.  It's told, in its
;; system prompt, the job it does, where, what it never does and how it
;; ends a step; then its agent's instructions, their variables filled in.
;; On an issue of the project's tracker, it's given and told what the
;; tracker says (its environment, how it reads the issue: tracker.el).
;;
;; Its Agent UI canvas is its session's, as any session's, but opens no pane
;; of its own unless it asks you something there: kept with its session,
;; its run's pane's live box opening it (Show session).
;;
;; A project where another tool's agents work on its issues has no agents
;; of the pool for runs on those issues: they would take the same ones
;; (`agent-workflow-project-busy-functions' says so); a run on no ticket,
;; or a task, takes none, and runs.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'map)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-agents)
(require 'agent-workflow-worktree)
(require 'agent-workflow-tracker)

(declare-function agent-ui-canvas-session "agent-ui-agent" (canvas))
(declare-function agent-workflow--count-tokens "agent-workflow-budget" ())


(declare-function agent-workflow--pane-asks-p "agent-workflow-pane")
(declare-function agent-workflow--pane-quiet-p "agent-workflow-pane")
(declare-function agent-workflow--tick-soon "agent-workflow-queue")

(declare-function agent-shell--start "agent-shell")
(declare-function agent-shell-subscribe-to "agent-shell")
(declare-function agent-shell-insert "agent-shell")
(declare-function agent-shell--prompt-queue-confirm-kill-buffer "agent-shell-prompt-queue")
(declare-function shell-maker--process "shell-maker")
(declare-function shell-maker-busy "shell-maker")
(declare-function agent-shell--prompt-queue-enqueue "agent-shell-prompt-queue")
(declare-function agent-shell--prompt-input-start "agent-shell-prompt")
(defvar agent-shell--state)
(defvar agent-shell-buffer-name-format)
(defvar shell-maker-prompt-before-killing-buffer)
(defvar agent-ui-display-function)
(defvar agent-shell-system-prompt)

;; ====== AN AGENT ======

(cl-defstruct (agent-workflow-agent (:constructor agent-workflow-agent--make)
                                    (:copier nil))
  project                ; its project's main checkout
  issue                  ; the issue whose run it works for: "demo-a1b"
  job                    ; its job: "review"
  definition                ; its step's agent, a name
  kind                   ; its step's kind, over its agent's: codex
  model                  ; its step's model, over its agent's: "opus"
  effort                 ; its step's effort, over its agent's: "high"
  worktree               ; the issue's worktree, where it works
  branch                 ; the issue's branch
  commit                 ; a reading job's: the commit its snapshot is at
  buffer                 ; its agent-shell session
  session-id             ; its session's id, once known: to resume it
  resumed                ; the session it was asked to resume, if any
  pending                ; its first message, sent once its session is ready
  values                 ; its variables' values: an alist
  outcomes               ; the outcomes it may give, besides done
  tracked                ; non-nil if its issue is its tracker's (not a task)
  stopping               ; non-nil while it's stopped by us
  (tokens 0))            ; its turns' tokens so far, each turn's added as it ends (budget.el)

(defvar agent-workflow--agents nil
  "Every agent of the pool, in every project, as they started.")

(defvar agent-workflow--starting nil
  "The agent whose session starts, while its config is made.

The agent whose session starts, while its config is made (see
`agent-workflow-agent-context').")

(defvar-local agent-workflow--agent nil
  "In an agent's session: its agent.")

(defvar agent-workflow-agent-event-functions nil
  "Called with an agent and an event of its session.

Called with an agent and an event of its session (agent-shell's: an
alist, its :event turn-complete, clean-up...), as they come.")

(defconst agent-workflow--agent-event-handlers
  '(agent-workflow--pane-agent-event agent-workflow--budget-event agent-workflow--agent-event)
  "Its parts' own, called with an agent and an event of its session, first.
Its live box (pane-boxes.el), its budget (budget.el), its run (runs.el);
then `agent-workflow-agent-event-functions'.")

(defun agent-workflow--model-name (value name description)
  "A model as it's said (its job's line, its box), VALUE its id.
NAME and DESCRIPTION, as its session lists it.  Its default: what it is
\(its description: Opus 5.5), else \"default model\"; another, its name
\(Sonnet 5.5), else its id."
  (cond ((equal value "default")
         (if (and description (not (string-blank-p description))) description "default model"))
        ((and name (not (string-blank-p name))) name)
        (t value)))

(defun agent-workflow--agent-runs-on (agent)
  "What AGENT's session runs on: (:model MODEL :effort EFFORT).
Each nil if not known.  As its session says them (its config options,
else its model: `agent-workflow--model-name'); until it does, what it
was asked for (its step's, else its agent's)."
  (let* ((buffer (agent-workflow-agent-buffer agent))
         (state (and (buffer-live-p buffer) (buffer-local-boundp 'agent-shell--state buffer)
                     (buffer-local-value 'agent-shell--state buffer)))
         (reported (and state (map-elt state :config-options)))
         ;; An option by its id, else its category (ACP's: model,
         ;; thought_level), as agent-shell finds it.
         (option (lambda (id category)
                   (or (seq-find (lambda (option) (equal (map-elt option :id) id)) reported)
                       (seq-find (lambda (option) (equal (map-elt option :category) category)) reported))))
         ;; What it was asked for: its step's, else its agent's.
         (asked (lambda (key)
                  (or (plist-get (list :model (agent-workflow-agent-model agent)
                                       :effort (agent-workflow-agent-effort agent))
                                 key)
                      (when-let* ((project (agent-workflow-agent-project agent)))
                        (plist-get (alist-get (agent-workflow-agent-definition agent)
                                              (and project (file-directory-p project) (agent-workflow-agent-definitions project))
                                              nil nil #'equal)
                                   key))))))
    (list :model (if-let* ((model (funcall option "model" "model")))
                     (let* ((value (map-elt model :current-value))
                            (entry (seq-find (lambda (entry) (equal (map-elt entry :value) value))
                                             (map-elt model :options))))
                       (agent-workflow--model-name value (map-elt entry :name) (map-elt entry :description)))
                   (if-let* ((id (and state (map-nested-elt state '(:session :model-id)))))
                       (let ((entry (seq-find (lambda (entry) (equal (map-elt entry :model-id) id))
                                              (map-nested-elt state '(:session :models)))))
                         (agent-workflow--model-name id (map-elt entry :name) (map-elt entry :description)))
                     (and (not reported) (funcall asked :model))))
          :effort (if-let* ((effort (funcall option "effort" "thought_level")))
                      (map-elt effort :current-value)
                    (and (not reported) (funcall asked :effort))))))

(defun agent-workflow-agents (&optional project)
  "The pool's agents (PROJECT: only its), as they started."
  (seq-filter (lambda (agent)
                (or (null project) (equal (agent-workflow-agent-project agent) project)))
              agent-workflow--agents))

(defun agent-workflow-agent-name (agent)
  "How AGENT is known: \"demo-a1b · review\"."
  (format "%s · %s" (agent-workflow-agent-issue agent) (agent-workflow-agent-job agent)))

(defun agent-workflow-buffer-agent (&optional buffer)
  "The agent whose session BUFFER (default: the current one) is, or nil."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer) (buffer-local-value 'agent-workflow--agent buffer))))

(defun agent-workflow-pool-used ()
  "How many of the pool's agents work: those whose session lives."
  (seq-count (lambda (agent) (buffer-live-p (agent-workflow-agent-buffer agent))) agent-workflow--agents))

;; ====== ANOTHER TOOL'S AGENTS THERE ======

(defun agent-workflow-project-busy (project)
  "Why the pool may not run agents in PROJECT now, or nil.
The first reason `agent-workflow-project-busy-functions' gives: another
tool's agents already work on its issues there.  Asked for runs on its
tracker's issues only."
  (run-hook-with-args-until-success 'agent-workflow-project-busy-functions project))

(defun agent-workflow-issue-busy (project issue)
  "Why a run may not take ISSUE of PROJECT now, or nil.
The first reason `agent-workflow-issue-busy-functions' gives: another
tool's agent works on it."
  (run-hook-with-args-until-success 'agent-workflow-issue-busy-functions project issue))

;; ====== ITS DEFINITION, FILLED IN ======

(defun agent-workflow--agent-values (agent)
  "AGENT's variables' values:
those it was given, then where it works (a run with no ticket gives its
{issue}: its name)."
  (let ((project (directory-file-name (agent-workflow-agent-project agent))))
    (append (agent-workflow-agent-values agent)
            (list (cons "issue" (agent-workflow-agent-issue agent))
                  (cons "branch" (agent-workflow-agent-branch agent))
                  (cons "worktree" (directory-file-name (agent-workflow-agent-worktree agent)))
                  (cons "main" project)
                  (cons "main-branch" (agent-workflow-main-branch (file-name-as-directory project)))
                  (cons "project" (file-name-nondirectory project))))))

(defun agent-workflow-agent-kind-of (agent)
  "The kind AGENT runs on:
its step's, else its agent file's, else `agent-workflow-kind' (its
definition not filled in)."
  (or (agent-workflow-agent-kind agent)
      (plist-get (alist-get (agent-workflow-agent-definition agent)
                            (and (agent-workflow-agent-project agent)
                                 (file-directory-p (agent-workflow-agent-project agent))
                                 (agent-workflow-agent-definitions (agent-workflow-agent-project agent)))
                            nil nil #'equal)
                 :kind)
      agent-workflow-kind))

(defun agent-workflow-definition-filled (agent)
  "AGENT's definition (a copy).

AGENT's definition (a copy), its tools and deny with their variables
filled in shell-quoted (a rule names an exact command: Bash(git -C {main}
commit:*)), its instructions with them as they are; its step's kind, model
and effort over its own, its :kind as it runs (else `agent-workflow-kind').
On its tracker's issue, the tracker's tools too (reading it)."
  (let* ((definition (copy-sequence (alist-get (agent-workflow-agent-definition agent)
                                            (agent-workflow-agent-definitions (agent-workflow-agent-project agent))
                                            nil nil #'equal)))
         (values (agent-workflow--agent-values agent))
         (quoted (mapcar (lambda (value) (cons (car value) (and (cdr value) (shell-quote-argument (cdr value)))))
                         values)))
    (setq definition (plist-put definition :kind (or (agent-workflow-agent-kind agent) (plist-get definition :kind)
                                                     agent-workflow-kind)))
    (when (agent-workflow-agent-model agent)
      (setq definition (plist-put definition :model (agent-workflow-agent-model agent))))
    (when (agent-workflow-agent-effort agent)
      (setq definition (plist-put definition :effort (agent-workflow-agent-effort agent))))
    (dolist (key '(:tools :deny))
      (when (plist-get definition key)
        (setq definition (plist-put definition key (mapcar (lambda (rule) (agent-workflow-fill rule quoted))
                                                     (plist-get definition key))))))
    (when-let* (((agent-workflow-agent-tracked agent))
                (tools (agent-workflow-tracker-tools (agent-workflow-agent-project agent))))
      (setq definition (plist-put definition :tools (append (plist-get definition :tools) tools))))
    (when (plist-get definition :instructions)
      (setq definition (plist-put definition :instructions (agent-workflow-fill (plist-get definition :instructions) values))))
    definition))

;; ====== WHAT IT'S TOLD ======

(defun agent-workflow-agent-context ()
  "What the agent whose session starts is told, after what every session is:
the job it does and where, how it ends a step, what it never does; then
its agent's instructions.  nil for any other session.  Given its
session's system prompt while `agent-workflow-system-prompt'; else yours
to give it."
  (when-let* ((agent agent-workflow--starting))
    (let* ((definition (agent-workflow-definition-filled agent))
           (instructions (plist-get definition :instructions))
           (outcomes (cons "done" (agent-workflow-agent-outcomes agent))))
      (concat
       (format "You are an agent of the user's agent workflow, in Emacs: you do the job %s of the \
run on the issue %s, in %s, and nothing else. You have no name: you're known as \"%s\".

%s Never switch, make or rename branches, push, or change, relabel or close the issue: the \
workflow does that.%s

When your job is done, end it with %s done %s \"notes\": the outcome (%s), and your notes: \
first a line of your verdict, 80 characters at most (the user's pane shows it), then what the next \
jobs and the user need to know, in a few short bullets (file:line). Then end your turn. Without it, the run \
waits for the user. How to do a job of a run (reading the issue, your canvas, being sent back, \
outcomes): read %s first."
               (agent-workflow-agent-job agent) (agent-workflow-agent-issue agent)
               (file-name-nondirectory (directory-file-name (agent-workflow-agent-project agent)))
               (agent-workflow-agent-name agent)
               (if-let* ((commit (agent-workflow-agent-commit agent)))
                   (format "You work in a snapshot of the issue's branch %s at %s, a git worktree of its own, \
%s: read it, run what you need there, but change nothing and commit nothing: your job only reads."
                           (agent-workflow-agent-branch agent) (substring commit 0 (min 12 (length commit)))
                           (directory-file-name (agent-workflow-agent-worktree agent)))
                 (format "You work in the issue's git worktree, %s, on its branch %s: make your changes and \
commits there, never in the project's main checkout (%s), which is the user's. Commit on that branch."
                         (directory-file-name (agent-workflow-agent-worktree agent))
                         (agent-workflow-agent-branch agent)
                         (directory-file-name (agent-workflow-agent-project agent))))
               (if-let* ((context (and (agent-workflow-agent-tracked agent)
                                       (agent-workflow-tracker-context (agent-workflow-agent-project agent)
                                                                       (agent-workflow-agent-issue agent)
                                                                       (agent-workflow-agent-job agent)))))
                   (concat " " context)
                 "")
               agent-workflow-command
               (if (cdr outcomes) "OUTCOME" "done")
               (if (cdr outcomes)
                   (concat "one of " (string-join outcomes ", "))
                 "done")
               (abbreviate-file-name agent-workflow-step-skill))
       (when (and instructions (not (string-empty-p (string-trim instructions))))
         (concat "\n\n" (string-trim instructions)))))))

;; ====== STARTING ONE ======

(defun agent-workflow--environment (agent)
  "AGENT's environment variables (\"NAME=VALUE\"):
who it is for us (AGENT_WORKFLOW_ISSUE, _JOB); on its tracker's issue,
the tracker's (`agent-workflow-tracker-environment')."
  (append (list (concat "AGENT_WORKFLOW_ISSUE=" (agent-workflow-agent-issue agent))
                (concat "AGENT_WORKFLOW_JOB=" (agent-workflow-agent-job agent)))
          (and (agent-workflow-agent-tracked agent)
               (agent-workflow-tracker-environment (agent-workflow-agent-project agent)
                                                   (agent-workflow-agent-issue agent)
                                                   (agent-workflow-agent-job agent)))))

(defconst agent-workflow--protected
  '(".agent-workflow/**" ".agent-shell/agent-workflow/workflows/**" ".agent-shell/agent-workflow/agents/**"
    ".agent-shell/agent-workflow/runs/**/workflow.yml" ".agent-shell/agent-workflow/runs/**/workflows/**")
  "What runs an agent, which it never edits:
the project's workflows, agents and scripts, and yours (trusted without
asking: trust.el); a run's copies of its workflow and of those it runs
\(imports.el), what it goes on with once continued.")

(defun agent-workflow--protected-rules (project)
  "Claude Code's rules denying an agent edits of what runs it.

Claude Code's rules denying an agent edits of what runs it
\(`agent-workflow--protected'): where it works (relative), and in PROJECT's
main checkout (absolute, //...: a worktree's agent reaching it there)."
  (let ((patterns (append agent-workflow--protected
                          (and project
                               (mapcar (lambda (pattern)
                                         (concat "/" (file-name-as-directory (expand-file-name project)) pattern))
                                       agent-workflow--protected)))))
    (cl-loop for tool in '("Edit" "Write" "NotebookEdit")
             append (mapcar (lambda (pattern) (format "%s(%s)" tool pattern)) patterns))))

(defun agent-workflow--rules (definition &optional project)
  "DEFINITION's rules as Claude Code's syntax has them:
\(:tools RULES :deny RULES), its tools and ending its step
\(`agent-workflow-command' done) allowed, its deny and editing what runs
it (PROJECT's `agent-workflow--protected-rules') denied."
  (list :tools (append (plist-get definition :tools)
                       (list (format "Bash(%s done:*)" agent-workflow-command)))
        :deny (append (plist-get definition :deny) (agent-workflow--protected-rules project))))

(defun agent-workflow--claude-options (meta definition &optional project)
  "META, Claude Code's session meta.

META, Claude Code's session meta, with DEFINITION's tools in Claude Code's
options (allowedTools, disallowedTools); ending its step
\(`agent-workflow-command' done) always allowed, editing what runs it
never (`agent-workflow--protected-rules', PROJECT's)."
  (let* ((claude (alist-get 'claudeCode meta))
         (options (alist-get 'options claude))
         (rules (agent-workflow--rules definition project)))
    (setf (alist-get 'allowedTools options) (vconcat (plist-get rules :tools)))
    ;; What runs it (.agent-workflow/) never changed by it (trust.el).
    (setf (alist-get 'disallowedTools options) (vconcat (plist-get rules :deny)))
    (when options
      (setf (alist-get 'options claude) options
            (alist-get 'claudeCode meta) claude))
    meta))

(defun agent-workflow--config (agent)
  "The `agent-shell' config for AGENT's session (see the top of this file)."
  (let* ((definition (agent-workflow-definition-filled agent))
         (kind (or (alist-get (plist-get definition :kind) agent-workflow-kinds)
                   (error "No such kind of agent: %s" (plist-get definition :kind))))
         (model (plist-get definition :model))
         (effort (plist-get definition :effort))
         ;; Its mode: its agent's, else its kind's (Claude Code: auto).
         (mode (or (plist-get definition :mode)
                   (if (plist-get kind :claude-code) agent-workflow-permission-mode (plist-get kind :mode))))
         (config (copy-tree (let ((agent-workflow--starting agent)) (funcall (plist-get kind :config)))))
         (maker (alist-get :client-maker config))
         (environment (agent-workflow--environment agent)))
    (setf (alist-get :buffer-name config) (agent-workflow-agent-name agent))
    ;; What it's told, after agent-shell's system prompt (an agent that
    ;; takes none: in its first message, `agent-workflow--first-message').
    (when agent-workflow-system-prompt
      (setf (alist-get :system-prompt config)
            (string-join (delq nil (list (or (alist-get :system-prompt config) agent-shell-system-prompt)
                                         (let ((agent-workflow--starting agent)) (agent-workflow-agent-context))))
                         "\n\n")))
    (when model
      (setf (alist-get :default-model-id config) (lambda () model)))
    (when mode
      (setf (alist-get :default-session-mode-id config) (lambda () mode)))
    ;; Its effort, set once its model is (the levels are its model's), by
    ;; ACP's category for it (Claude Code's effort, another's reasoning
    ;; effort...): one it doesn't offer skipped, its session saying so.
    (when effort
      (let ((options (alist-get :default-config-options config)))
        (setf (alist-get :default-config-options config)
              (lambda ()
                (append (seq-remove (lambda (option) (member (car-safe option) '("effort" "thought_level")))
                                    (and options (funcall options)))
                        (list (cons "thought_level" effort)))))))
    (when (plist-get kind :claude-code)
      (setf (alist-get :session-meta config)
            (agent-workflow--claude-options (alist-get :session-meta config) definition
                                            (agent-workflow-agent-project agent))))
    (when maker
      (setf (alist-get :client-maker config)
            (lambda (buffer)
              (let ((client (funcall maker buffer)))
                (when client
                  (setf (alist-get :environment-variables client)
                        (append environment (alist-get :environment-variables client))))
                client))))
    config))

(cl-defun agent-workflow-start-agent (&key project issue job definition kind model effort type title branch
                                           values outcomes prompt snapshot resume place tracked)
  "Start an agent of the pool for the JOB of ISSUE's run in PROJECT.

Start an agent of the pool for the JOB of ISSUE's run in PROJECT, with
the DEFINITION (a name), KIND, MODEL and EFFORT over its own (a step's): its
session, fresh, in ISSUE's worktree (made on its branch from TYPE and
TITLE, or BRANCH, if it isn't there); PLACE, (DIR . BRANCH): there instead
\(your checkout, for a run there).  VALUES: its variables' values (an alist);
OUTCOMES: those it may give besides done; PROMPT: its first message, its
variables filled in, sent once it's ready.  SNAPSHOT: (DIR BRANCH COMMIT), a
reading job's snapshot it works in instead of the issue's worktree
\(`agent-workflow-snapshot').  RESUME: a session's id, its session resumed
\(agent-shell's; a fresh one if its agent can't).  TRACKED: ISSUE is its
tracker's (its environment and context given).  Return the agent.  A user
error, nothing started, if PROJECT is busy, the pool is full or
DEFINITION isn't one.  Busy (`agent-workflow-project-busy') matters only
for a TRACKED issue's run: one on no ticket, or a task, takes no issue."
  (require 'agent-shell)
  (let ((project (file-name-as-directory project)))
    (when-let* ((why (and tracked (agent-workflow-project-busy project))))
      (user-error "%s" why))
    ;; Its canvas opens no pane of its own (see ITS CANVAS below); its
    ;; turns' tokens counted (budget.el).
    (agent-workflow--take-canvases)
    (agent-workflow--count-tokens)
    (when (>= (agent-workflow-pool-used) agent-workflow-pool)
      (user-error "The pool is full: %d of %d agents work (agent-workflow-pool)"
                  (agent-workflow-pool-used) agent-workflow-pool))
    (unless (alist-get definition (agent-workflow-agent-definitions project) nil nil #'equal)
      (user-error "No agent %s: %s" definition
                  (agent-workflow--listed (mapcar #'car (agent-workflow-agent-definitions project)))))
    (pcase-let* ((`(,dir . ,branch) (cond (snapshot (cons (nth 0 snapshot) (nth 1 snapshot)))
                                          (place place)
                                          (t (agent-workflow-worktree project issue :type type :title title
                                                                      :branch branch))))
                 (agent (agent-workflow-agent--make :project project :issue issue :job job :definition definition
                                                    :kind kind :model model :effort effort
                                                    :worktree dir :branch branch :commit (nth 2 snapshot)
                                                    :values values :outcomes outcomes :resumed resume
                                                    :pending prompt :tracked tracked))
                 (made nil))
      (condition-case err
          (let* ((config (agent-workflow--config agent))
                 (agent-shell-buffer-name-format (lambda (name _project) name))
                 ;; What it's told worked out as it starts, it bound
                 ;; (`agent-workflow-agent-context').
                 (buffer (setq made (let ((agent-workflow--starting agent))
                                      (agent-shell--start :config config :no-focus t :new-session t
                                                          :session-strategy 'new :cwd dir :session-id resume)))))
            (with-current-buffer buffer
              (setq agent-workflow--agent agent)
              ;; Stopping it asks nothing: not agent-shell's "N prompts
              ;; queued.  Kill anyway?", nor shell-maker's to save its
              ;; transcript, nor Emacs's about its process when quitting.
              (remove-hook 'kill-buffer-query-functions #'agent-shell--prompt-queue-confirm-kill-buffer t)
              (setq-local shell-maker-prompt-before-killing-buffer nil)
              (when-let* ((process (get-buffer-process (current-buffer))))
                (set-process-query-on-exit-flag process nil))
              ;; An agent other than Claude Code (which takes them as its
              ;; options): the same rules answer its permission requests
              ;; (`agent-workflow-session-rules-function').
              (let ((definition (agent-workflow-definition-filled agent)))
                (when (and agent-workflow-session-rules-function
                           (not (plist-get (alist-get (plist-get definition :kind) agent-workflow-kinds)
                                           :claude-code)))
                  (funcall agent-workflow-session-rules-function
                           (agent-workflow--rules definition project)))))
            (setf (agent-workflow-agent-buffer agent) buffer)
            (push agent agent-workflow--agents)
            (agent-shell-subscribe-to
             :shell-buffer buffer
             :on-event (lambda (event)
                         ;; An old session's events, once it's been replaced,
                         ;; aren't its; nor those of one we stop.
                         (when (and (eq (agent-workflow-agent-buffer agent) buffer)
                                    (not (agent-workflow-agent-stopping agent)))
                           ;; Its first message once it's ready: not at
                           ;; prompt-ready, which comes before its model and
                           ;; mode are set (a message then races with them).
                           (when (and (eq (map-elt event :event) 'init-finished)
                                      (agent-workflow-agent-pending agent))
                             (let ((first (agent-workflow-agent-pending agent)))
                               (setf (agent-workflow-agent-pending agent) nil)
                               (agent-workflow-send agent (agent-workflow--first-message
                                                           agent (agent-workflow-fill first (agent-workflow--agent-values agent))))))
                           (agent-workflow--run-hook agent-workflow--agent-event-handlers
                                                     'agent-workflow-agent-event-functions agent event))))
            agent)
        (error
         (when (buffer-live-p made)
           (let ((kill-buffer-query-functions nil)) (kill-buffer made)))
         (signal (car err) (cdr err)))))))

(defun agent-workflow--first-message (agent text)
  "TEXT, AGENT's first message:
what it's told first, if its agent takes no system prompt and
`agent-workflow-system-prompt' says to tell it."
  (if-let* ((agent-workflow-system-prompt)
            (buffer (agent-workflow-agent-buffer agent))
            ((buffer-live-p buffer))
            ((not (with-current-buffer buffer
                    (and (local-variable-p 'agent-shell--state)
                         (map-elt agent-shell--state :supports-system-prompt)))))
            (context (let ((agent-workflow--starting agent)) (agent-workflow-agent-context))))
      (concat "What follows is this session's system prompt from Emacs (your agent takes none from it): \
follow it for the whole session. Your first task comes after it.\n\n<system-prompt>\n"
              context "\n</system-prompt>\n\n" text)
    text))

(defun agent-workflow-agent-session (agent)
  "AGENT's session's id, once `agent-shell' knows it (kept: to resume it)."
  (or (agent-workflow-agent-session-id agent)
      (when-let* ((buffer (agent-workflow-agent-buffer agent))
                  ((buffer-live-p buffer))
                  (id (with-current-buffer buffer
                        (and (local-variable-p 'agent-shell--state)
                             (map-elt (map-elt agent-shell--state :session) :id)))))
        (setf (agent-workflow-agent-session-id agent) id))))

(defun agent-workflow-send (agent text &optional tries)
  "Send TEXT to AGENT's session:
once its prompt is live again if it's free (a turn just over draws it a
moment later: text put in before it is lost), looked at every tenth of a
second, 100 TRIES at most; after its turn if it works (agent-shell's
queue).  Its point moved to its end first: a session no window shows
keeps it where it was, and what's submitted is read from there."
  (let ((buffer (agent-workflow-agent-buffer agent))
        (tries (or tries 0)))
    (unless (buffer-live-p buffer)
      (user-error "%s has no session" (agent-workflow-agent-name agent)))
    (with-current-buffer buffer
      (cond
       ((shell-maker-busy)
        (agent-shell--prompt-queue-enqueue :prompt text))
       ((or (agent-shell--prompt-input-start) (>= tries 100))
        (goto-char (point-max))
        (agent-shell-insert :text text :submit t :no-focus t :shell-buffer buffer))
       (t (run-at-time 0.1 nil (lambda ()
                                 (when (buffer-live-p buffer)
                                   (agent-workflow-send agent text (1+ tries))))))))))

;; ====== STOPPING ONE ======

(defun agent-workflow--session-process (buffer)
  "The agent's process of the session BUFFER (its ACP client's), or nil."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* ((client (and (local-variable-p 'agent-shell--state)
                               (map-elt agent-shell--state :client))))
        (map-elt client :process)))))

(defun agent-workflow--process-tree (pid)
  "PID and its descendants, each (PID . START)."
  (let* ((table (delq nil (mapcar (lambda (pid)
                                    (when-let* ((attributes (process-attributes pid)))
                                      (list pid (alist-get 'ppid attributes) (alist-get 'start attributes))))
                                  (list-system-processes))))
         (tree (list pid))
         (more t))
    (while more
      (setq more nil)
      (dolist (entry table)
        (when (and (memq (nth 1 entry) tree) (not (memq (car entry) tree)))
          (push (car entry) tree)
          (setq more t))))
    (delq nil (mapcar (lambda (pid) (when-let* ((entry (assq pid table))) (cons pid (nth 2 entry)))) tree))))

(defun agent-workflow--reap (processes)
  "Kill PROCESSES, each (PID . START), still running.

Kill PROCESSES, each (PID . START), still running (the same ones: a pid
used again starts later)."
  (dolist (process processes)
    (when-let* ((attributes (process-attributes (car process)))
                (start (alist-get 'start attributes)))
      (when (and (cdr process) (< (abs (float-time (time-subtract start (cdr process)))) 1.0)
                 (not (member (alist-get 'state attributes) '("Z" "X"))))
        ;; Gone meanwhile: -1, nothing to do.
        (signal-process (car process) 'SIGKILL)))))

(defvar agent-workflow-agent-stop-functions nil
  "Called with an agent about to be stopped, its session still there.")

(defconst agent-workflow--agent-stop-handlers
  '(agent-workflow--pane-agent-stopped agent-workflow--agent-gone agent-workflow--agent-freed)
  "Its parts' own, called with an agent that stopped, first.
Its live box (pane-boxes.el), its budget (budget.el), the runs waiting
for one (runs.el); then `agent-workflow-agent-stop-functions'.")


(defun agent-workflow-stop-agent (agent)
  "Stop AGENT's session without asking.

Stop AGENT's session without asking, its processes killed
`agent-workflow-exit-timeout' seconds later if they're still running; it
leaves the pool.  Its session's id is kept, to resume it."
  (let ((buffer (agent-workflow-agent-buffer agent))
        processes)
    (agent-workflow-agent-session agent)
    (when (buffer-live-p buffer)
      (agent-workflow--run-hook agent-workflow--agent-stop-handlers 'agent-workflow-agent-stop-functions agent))
    (setf (agent-workflow-agent-stopping agent) t)
    (unwind-protect
        (when (buffer-live-p buffer)
          (when-let* ((process (agent-workflow--session-process buffer))
                      (pid (and (process-live-p process) (process-id process))))
            (setq processes (agent-workflow--process-tree pid)))
          (let ((kill-buffer-query-functions nil))
            (kill-buffer buffer))
          (when processes
            (run-at-time agent-workflow-exit-timeout nil #'agent-workflow--reap processes)))
      (setf (agent-workflow-agent-stopping agent) nil
            (agent-workflow-agent-buffer agent) nil)
      (setq agent-workflow--agents (delq agent agent-workflow--agents))
      ;; Its place free, its session gone already too (its hook not run
      ;; then): a run waiting for an agent gets it.
      (agent-workflow--tick-soon))
    processes))

(defvar agent-workflow-quit-hook nil
  "Run as Emacs quits, before the pool's agents are stopped.")

(defconst agent-workflow--quit-handlers
  '(agent-workflow--save-all agent-workflow--tracker-quit-h)
  "Its parts' own, called first as Emacs quits.
Every run saved (runs.el), what its trackers write later written
\(tracker.el); then `agent-workflow-quit-hook'.")

(defun agent-workflow--quit-h ()
  "Emacs quits:
every agent of the pool stopped, its processes given a second to exit,
then killed.  In `kill-emacs-hook'."
  (agent-workflow--run-hook agent-workflow--quit-handlers 'agent-workflow-quit-hook)
  (let ((processes (apply #'append (mapcar #'agent-workflow-stop-agent agent-workflow--agents)))
        (deadline (+ (float-time) 1.0)))
    (while (and processes (< (float-time) deadline)
                (seq-some (lambda (process) (process-attributes (car process))) processes))
      (sleep-for 0.05))
    (agent-workflow--reap processes)))

;; ====== ITS CANVAS ======

(defvar agent-workflow--canvas-fallback nil
  "Agent UI's display function before the pool's:
for canvases not an agent's of the pool.")

(defun agent-workflow--canvas-agent (canvas)
  "The pool's agent whose session CANVAS is, or nil."
  (when-let* ((session (agent-ui-canvas-session canvas)))
    (agent-workflow-buffer-agent session)))

(defun agent-workflow--display-canvas (canvas)
  "Agent UI's display function:
an agent's of the pool CANVAS opens no pane (kept with its session: its
run's pane's Show session), unless it asks you something there; nor does
a run's pane that stays out of the windows (pane.el); any other as
before."
  (unless (or (and (agent-workflow--canvas-agent canvas)
                   (not (and (fboundp 'agent-workflow--pane-asks-p) (agent-workflow--pane-asks-p canvas))))
              (and (fboundp 'agent-workflow--pane-quiet-p) (agent-workflow--pane-quiet-p canvas)))
    (funcall (or agent-workflow--canvas-fallback #'ignore) canvas)))

(defun agent-workflow--take-canvases ()
  "The pool's agents' canvases kept out of panes (see above).
Once Agent UI's parts are loaded: an agent starting, a run's pane made."
  (when (and (boundp 'agent-ui-display-function)
             (not (eq agent-ui-display-function #'agent-workflow--display-canvas)))
    (setq agent-workflow--canvas-fallback agent-ui-display-function
          agent-ui-display-function #'agent-workflow--display-canvas)))

(provide 'agent-workflow-pool)

;;; agent-workflow-pool.el ends here
