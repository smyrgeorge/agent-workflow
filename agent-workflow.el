;;; agent-workflow.el --- Agent workflows: work on an issue in jobs and steps  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yorgos S.

;; Author: Yorgos S.  <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-5
;; URL: https://github.com/smyrgeorge/agent-workflow
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (agent-shell "0.99.0") (agent-ui "0.1.0") (yaml "1.2.0"))
;; Keywords: tools, convenience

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

;; Agent workflow describes the work on an issue as GitHub Actions does:
;; jobs, the order they run in, which run in parallel, and their steps.
;; A step is a script, Lisp in your Emacs, a built-in merge, or an agent:
;; an LLM in agent-shell, its tools, rules and instructions a Markdown
;; file.  Emacs is the engine: it starts each job, gives agent steps to
;; sessions of a pool, moves the issue (in your issue tracker:
;; `agent-workflow-trackers'), and writes a run's journal.  Each run has
;; its pane, an Agent UI canvas: its jobs, what needs you (answered
;; there), its agents at work, its log.
;;
;; A project keeps its workflows and agents in .agent-workflow/
;; (committed), yours in .agent-shell/agent-workflow/; starters come with
;; the package.  Runs are started with M-x agent-workflow-run-ticket (on
;; issues of your tracker's), M-x agent-workflow-run-task (on a task you
;; type), M-x agent-workflow-run (a workflow with no ticket), or from the
;; shell with bin/agent-workflow, which reaches Emacs through
;; emacsclient: it's also how an agent of a run ends its step.
;;
;; Setup:
;;
;;   (require 'agent-workflow)
;;   (server-start)          ; bin/agent-workflow reaches Emacs through it
;;   (agent-workflow-mode 1)
;;
;; `agent-workflow-mode' ties it to Emacs: runs not over come back when
;; Emacs starts again, the pool's sessions end with Emacs, every session
;; is told where the agent-workflow skill is (`agent-workflow-system-prompt').
;; Only this file is loaded with Emacs; the rest the first time it's
;; used.  The guide agents read is skills/agent-workflow/SKILL.md; see the
;; README for more.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defvar agent-shell--state)
(declare-function map-elt "map" (map key &optional default testfn))
(declare-function server-running-p "server" (&optional name))

;; ====== OPTIONS ======

(defgroup agent-workflow nil
  "Agent workflows: the work on an issue in jobs and steps, some an LLM."
  :group 'tools
  :prefix "agent-workflow-")

;; WHERE THEY ARE
;; A project's workflows (.yml) and agents (.md) come from three places, a
;; later one's replacing an earlier one's of the same name: the starters
;; (starters/ in this package), the project's (committed, read from your
;; checkout, never an agent's worktree) and yours (out of git).  Each in
;; its folder's workflows/ and agents/.
(defcustom agent-workflow-directory ".agent-workflow"
  "Where a project keeps its workflows and agents, committed.
Its workflows/ and agents/, relative to its main checkout."
  :type 'string)

(defcustom agent-workflow-local-directory ".agent-shell/agent-workflow"
  "Where a project keeps your own workflows and agents, out of git.
Its workflows/ and agents/, relative to its main checkout
\(.agent-shell/ is ignored).  They replace the project's and the starters
of the same name.  A run's files are kept there too (runs/)."
  :type 'string)

;; THE POOL
;; Agent sessions, as many at once as this says, in every project: an
;; agent has no role and no name, it's a job's, known by its issue and job
;; ("demo-a1b · review"), started with its step's agent in the issue's
;; worktree.
(defcustom agent-workflow-pool 3
  "How many agent sessions of the pool run at once, in every project."
  :type 'natnum)

(defcustom agent-workflow-permission-mode "auto"
  "The permission mode an agent starts in when its agent file gives none.
Claude Code's id (`agent-workflow-modes'): auto lets Claude decide what
needs your OK.  nil: Claude Code's own default."
  :type '(choice (const :tag "Claude Code's" nil) string))

(defcustom agent-workflow-kinds
  '((claude-code :config agent-shell-anthropic-make-claude-code-config :claude-code t)
    (codex :config agent-shell-openai-make-codex-config)
    (gemini-cli :config agent-shell-google-make-gemini-config)
    (opencode :config agent-shell-opencode-make-agent-config)
    (qwen-code :config agent-shell-qwen-make-agent-config)
    (copilot :config agent-shell-github-make-copilot-config)
    (goose :config agent-shell-goose-make-agent-config)
    (cursor :config agent-shell-cursor-make-agent-config))
  "The agents the pool can run, and how each one's session starts.
Each is a kind (a symbol: agent-shell's identifier for it) and a plist:
:config, a function returning agent-shell's config for it;
:claude-code, non-nil if it's Claude Code (an agent's tools go to its
options).  An agent file says which (kind:), a step over it, else
`agent-workflow-kind'."
  :type '(alist :key-type symbol :value-type plist))

(defcustom agent-workflow-kind 'claude-code
  "The kind of agent a step runs when neither it nor its agent file says.
A key of `agent-workflow-kinds'."
  :type 'symbol)

(defcustom agent-workflow-exit-timeout 7
  "Seconds a stopped session's processes have to exit, before any left is killed."
  :type 'number)

;; RUNS
;; A run whose issue is blocked is queued, looked at again this often.
(defcustom agent-workflow-queue-check 30
  "Seconds between looks at runs waiting for something outside Emacs.
Their issue's blockers closing."
  :type 'number)

;; RUNS COMING BACK
;; Emacs starting, the runs not over of the projects that had some (noted
;; here) are read back, a job that was running interrupted, waiting for
;; M-x agent-workflow-continue; continued by themselves if
;; `agent-workflow-continue-on-start' says so.
(defcustom agent-workflow-projects-file
  (locate-user-emacs-file "agent-workflow-projects.eld")
  "Where the projects that had runs are noted.
Their runs are read back as Emacs starts (`agent-workflow-mode')."
  :type 'file)

(defcustom agent-workflow-worktree-removal-delay 10
  "Seconds after a run is cancelled or fails before its worktree is removed.
Its pane counts them down, Keep worktree stopping it; only if nothing
in it would be lost (no change not committed): else it stays, for
\\[agent-workflow-remove-worktree].  nil: never by itself.  A run done
removes its own at once."
  :type '(choice (const :tag "Never by itself" nil) natnum))

(defcustom agent-workflow-continue-on-start nil
  "Non-nil: runs read back as Emacs starts are continued by themselves.
nil: they wait for \\[agent-workflow-continue]."
  :type 'boolean)

;; BUDGETS
(defcustom agent-workflow-budget nil
  "A run's budget when its workflow says none.
A plist (:cost DOLLARS :tokens N :time SECONDS), any of them; nil: no
cap."
  :type '(choice (const :tag "None" nil) plist))

;; SCRIPTS
(defcustom agent-workflow-script-timeout 1800
  "Seconds a step's script may run, unless its step's timeout: says."
  :type 'number)

;; LOOPS
;; An agent's outcome sending the work back (changes: rerun build) is
;; counted: past this many rounds (a job's or workflow's max-rounds says
;; otherwise), or 3 times that in all, the run asks you.
(defcustom agent-workflow-max-rounds 10
  "How many times a job may send the work back before the run asks you."
  :type 'natnum)

;; PROGRESS
(defcustom agent-workflow-pane-log-lines 200
  "How many of a run's last log lines its pane keeps.
Its Log shows the last few, scrolling back through these."
  :type 'natnum)

(defcustom agent-workflow-pane-on-start 'here
  "How a run started from Emacs shows its pane.
`here': in the window you're in.  `hidden': made, in no window: the runs
under treemacs list it (`agent-workflow-sidebar'), RET or a click there
shows it; it doesn't open by itself, not even when its run needs you.
A function: called with the run, to show its pane your way
\(`agent-workflow-pane')."
  :type '(choice (const :tag "In the window you're in" here)
                 (const :tag "Hidden: listed under treemacs" hidden)
                 (function :tag "Your own, called with the run")))

(defcustom agent-workflow-sidebar t
  "Non-nil: the open runs under treemacs, in a window of their own.
A run of a project treemacs shows is open while it isn't over, and once
it's over while its pane is open.  Only while there are some and
treemacs is shown: each its state (how it ended too), its name, its
time, a cell per job and what it's at; RET or a click shows its pane.
\[agent-workflow-toggle-sidebar] switches it, there and then."
  :type 'boolean
  :set (lambda (symbol value)
         (set-default-toplevel-value symbol value)
         ;; Its parts loaded: shown or gone, now.
         (when (fboundp 'agent-workflow--sidebar-refresh)
           (agent-workflow--sidebar-refresh))))

(defcustom agent-workflow-sidebar-runs 6
  "How many runs the runs under treemacs show at once; more scroll."
  :type 'natnum)

;; WHAT AN AGENT IS TOLD
(defcustom agent-workflow-system-prompt t
  "Non-nil: sessions are told of agent workflows in their system prompt.
Every session, where the agent-workflow skill is (to write, check or
run a project's workflows); an agent of the pool, the job it does, how
it ends a step and its agent's instructions (an agent that takes no
system prompt, in its first message).  nil: neither; tell them
yourself, with `agent-workflow-skill-context' and
`agent-workflow-agent-context'."
  :type 'boolean)

;; ITS PERMISSIONS
(defcustom agent-workflow-session-rules-function nil
  "Function answering a session's permission requests by its agent's rules.
For an agent other than Claude Code (which takes its tools as options):
called in its session's buffer as it starts, with its rules, a plist
\(:tools RULES :deny RULES) in Claude Code's syntax.  nil: none, its
requests asked of you."
  :type '(choice (const :tag "None" nil) function))

;; THE ISSUES
;; A run's issue comes from the project's issue tracker (Beads, GitHub's
;; issues...): none comes with the package; see docs/trackers.md.  In a
;; project no tracker serves, a run is on a task you type
;; (`agent-workflow-run-task'), or a workflow's own (`agent-workflow-run').
;;;###autoload
(defvar agent-workflow-trackers nil
  "The issue trackers runs read their issues from, and write on.
Each is a plist; a project's is the first whose :detect says it tracks
its issues.  Its functions take the project's folder first:

  :name     Its name, said in messages (\"Beads\").
  :detect   (PROJECT): non-nil if it tracks PROJECT's issues.
  :issue    (PROJECT ID): the issue, a plist (:id :title :description
            :acceptance :notes :type :priority :status :labels
            :blockers); its :status \"open\", \"in_progress\",
            \"closed\" or \"deferred\"; its :priority a number (0 the
            highest: the queue's order); its :blockers the ids of those
            it waits for, still open.  nil if there's none.
  :issues   (PROJECT): the open issues, as :issue has them (their
            blockers may be left out), each with its :data too: all
            the tracker has of it, in its own form (for the picker's
            look: `agent-workflow-issue-affixes-function').

Optional:

  :children (PROJECT ID): the ids of the open issues of the epic ID (an
            issue of type \"epic\").  None: an epic isn't run.
  :issue-later (PROJECT ID CALLBACK): the issue read without making
            Emacs wait (a process of its own), then CALLBACK called
            with it, as :issue gives it (nil if there's none or it
            couldn't be read), once.  The watch reads a run's issue
            every `agent-workflow-queue-check' seconds: without it,
            with :issue, Emacs waiting.
  :update   (PROJECT ID CHANGES): CHANGES written on the issue, a
            plist: :status (\"in_progress\" as its run starts or comes
            back, \"open\" once it's cancelled or failed), :notes (a
            text added to its notes: what a job said), :summary (its
            run as it is: (:workflow NAME :run N :state STATE :jobs
            ((JOB . STATUS)...) :running JOB)).  Called often: it should
            return at once, writing later (a summary replacing one not
            written yet).
  :close    (PROJECT ID REASON): the issue closed (its branch merged,
            or its run done in your checkout).
  :wait     (TIMEOUT): wait until what it writes later is written,
            TIMEOUT seconds at most; non-nil if it is (Emacs quits).
  :types    Its issue types (strings): a workflow's for: naming another
            is warned about.
  :environment (PROJECT ID JOB): environment variables (\"NAME=VALUE\")
            of the agent and the scripts doing JOB on issue ID.
  :tools    Tools an agent doing a job on one of its issues may use
            without asking, rules in Claude Code's syntax (reading the
            issue: \"Bash(bd show:*)\"), added to its agent's tools.
  :context  (PROJECT ID JOB): what that agent is told of the tracker
            (how it reads the issue), a sentence or two.")

;; THE ISSUE PICKER
(defcustom agent-workflow-issue-affixes-function #'agent-workflow-issue-affixes
  "Function giving an issue's look in the issue picker.
Called with the issue as its tracker lists it (a plist, :data all the
tracker has of it: `agent-workflow-trackers') and the open issues'
statuses (a table, id -> status); returns (PREFIX . SUFFIX), shown
before its id and after its title: a status icon and badges, its labels
as tags.  The default shows its labels."
  :type 'function)

;; A PROJECT'S OWN AGENTS
(defvar agent-workflow-project-busy-functions nil
  "Functions saying why the pool may not run agents in a project.
Each is called with the project's folder; the first non-nil it returns
\(text: why) stops a run on one of its tracker's issues starting, and
its agents: another tool's agents already work on its issues there.  A
run on no ticket, or on a task, takes no issue: never stopped by them.")

(defvar agent-workflow-issue-busy-functions nil
  "Functions saying why a run may not take an issue now.
Each is called with the project's folder and the issue's id; the first
non-nil it returns (text: why) stops a run on that issue starting:
another tool's agent works on it.")

;; ====== WHERE IT IS ======

(defconst agent-workflow--directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Agent workflow's folder, this file's: its command's, skills' and starters'.")

(defconst agent-workflow-command
  (expand-file-name "bin/agent-workflow" agent-workflow--directory)
  "The command bin/agent-workflow, its full path.
What you run from the shell, and what an agent runs to end its step.")

(defconst agent-workflow-skill
  (expand-file-name "skills/agent-workflow/SKILL.md" agent-workflow--directory)
  "The agent-workflow skill: writing, checking and running workflows.")

(defconst agent-workflow-step-skill
  (expand-file-name "skills/agent-workflow-step/SKILL.md" agent-workflow--directory)
  "The agent-workflow-step skill: doing a job of a run, as its agent.")

;; ====== ITS PARTS, LOADED WHEN NEEDED ======

;; Only this file is loaded with Emacs; the rest (agent-workflow-parts.el)
;; the first time a command is used, bin/agent-workflow asks, or runs come
;; back when Emacs starts (`agent-workflow-mode', once it's idle).
(dolist (fn '(agent-workflow-request agent-workflow-agent-context agent-workflow-issue-affixes
              agent-workflow-restore-all agent-workflow-pane
              agent-workflow-runs-of agent-workflow-run-of
              agent-workflow-project agent-workflow-workflows agent-workflow-flows
              agent-workflow-jobs-components
              agent-workflow-merge-branch agent-workflow-merge-batch
              agent-workflow-merge-branches agent-workflow-merge-stop
              agent-workflow-start-run agent-workflow-start-workflow-run
              agent-workflow-start-task-run agent-workflow-tracker-wait
              agent-workflow--quit-h))
  (autoload fn "agent-workflow-parts"))
(dolist (command '(agent-workflow-run agent-workflow-run-ticket agent-workflow-run-task
                   agent-workflow-list agent-workflow-check agent-workflow-dry-run agent-workflow-continue
                   agent-workflow-cancel agent-workflow-pause agent-workflow-unpause
                   agent-workflow-approve agent-workflow-reject agent-workflow-answer agent-workflow-back
                   agent-workflow-confirm agent-workflow-watch agent-workflow-remove-worktree
                   agent-workflow-toggle-sidebar))
  (autoload command "agent-workflow-parts" nil t))
;; Those this file calls, for the byte-compiler (the autoloads above are made
;; as it loads).
(declare-function agent-workflow-restore-all "agent-workflow-resume" ())
(declare-function agent-workflow--sidebar-refresh "agent-workflow-sidebar" ())
(declare-function agent-workflow--quit-h "agent-workflow-pool" ())
(declare-function agent-workflow--display-canvas-h "agent-workflow-pool" (canvas))
(declare-function agent-workflow-issue-affixes "agent-workflow-queue" (info statuses))
(declare-function agent-workflow--turn-tokens "agent-workflow-budget" (&rest args))

;; ====== WHAT EVERY SESSION IS TOLD ======

(defun agent-workflow-skill-context ()
  "The line every `agent-shell' session is told of agent workflows.
For its system prompt: where the skill is.  nil while Emacs runs no
server (the command couldn't reach it)."
  (when (and (fboundp 'server-running-p) (server-running-p))
    (format "Agent workflows: to write, check or run a project's agent workflows (its \
.agent-workflow/, %s), read %s first."
            (abbreviate-file-name agent-workflow-command)
            (abbreviate-file-name agent-workflow-skill))))

(defun agent-workflow--system-prompt-a (prompt)
  "PROMPT, agent-shell's system prompt for a session, with the skill's line.
Only for an agent that takes one, while `agent-workflow-system-prompt';
nil stays nil when it doesn't."
  (if-let* ((agent-workflow-system-prompt)
            ((boundp 'agent-shell--state))
            ((map-elt agent-shell--state :supports-system-prompt))
            (line (agent-workflow-skill-context)))
      (string-join (delq nil (list prompt line)) "\n\n")
    prompt))

;; ====== RUNS COMING BACK ======

(defvar agent-workflow-mode)

(defvar agent-workflow--restore-timer nil
  "The idle timer reading runs back, once, after Emacs started.")

(defun agent-workflow--known-projects-p ()
  "Non-nil if `agent-workflow-projects-file' notes a project."
  (and (file-readable-p agent-workflow-projects-file)
       (with-temp-buffer
         (insert-file-contents agent-workflow-projects-file)
         (consp (condition-case nil (read (current-buffer)) (error nil))))))

(defun agent-workflow--restore ()
  "Runs not over read back, if any project had runs.
Agent workflow's parts loaded only then."
  (setq agent-workflow--restore-timer nil)
  (when (and agent-workflow-mode (agent-workflow--known-projects-p))
    (agent-workflow-restore-all)))

(defun agent-workflow--kill-emacs-h ()
  "Emacs quits: the pool's sessions end with it, asking nothing."
  (when (featurep 'agent-workflow-pool)
    (agent-workflow--quit-h)))

;; ====== THE MODE ======

;;;###autoload
(define-minor-mode agent-workflow-mode
  "Tie Agent workflow to Emacs and `agent-shell'.
Runs not over come back once Emacs has started and been idle a second
\(continued if `agent-workflow-continue-on-start'); the pool's sessions
end with Emacs, asking nothing; every session is told where the
agent-workflow skill is (`agent-workflow-system-prompt').

Agent workflow's parts are loaded the first time it's used: not with
Emacs."
  :global t
  :group 'agent-workflow
  (if agent-workflow-mode
      (progn
        (advice-add 'agent-shell--system-prompt :filter-return #'agent-workflow--system-prompt-a)
        (add-hook 'kill-emacs-hook #'agent-workflow--kill-emacs-h)
        ;; Idle: once Emacs has started (an idle timer waits for it).
        (unless (or agent-workflow--restore-timer (featurep 'agent-workflow-parts))
          (setq agent-workflow--restore-timer (run-with-idle-timer 1 nil #'agent-workflow--restore))))
    (advice-remove 'agent-shell--system-prompt #'agent-workflow--system-prompt-a)
    (remove-hook 'kill-emacs-hook #'agent-workflow--kill-emacs-h)
    (when (timerp agent-workflow--restore-timer)
      (cancel-timer agent-workflow--restore-timer))
    (setq agent-workflow--restore-timer nil)))

(defun agent-workflow-unload-function ()
  "Agent workflow unloaded (`unload-feature'): its mode off, its advice gone.
Its hook on Agent UI's canvases too.  nil: the rest of the unloading as
usual."
  (agent-workflow-mode -1)
  (advice-remove 'agent-shell--save-usage #'agent-workflow--turn-tokens)
  (remove-hook 'agent-ui-display-functions #'agent-workflow--display-canvas-h)
  nil)

(provide 'agent-workflow)

;;; agent-workflow.el ends here
