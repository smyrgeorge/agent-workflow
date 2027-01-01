;;; agent-workflow-steps.el --- Steps that aren't an agent's: scripts, Lisp, merge  -*- lexical-binding: t; -*-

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

;; The steps that aren't an agent's: run (a script), elisp (Lisp in your
;; Emacs) and uses (a built-in: merge).
;;
;; A run: or elisp: step with rewrites-history: true gives the branch's
;; commits new ids (a filter of its history): its job edits (it holds the
;; branch, in your checkout it waits for your changes), and the jobs'
;; commits it rewrote aren't a reset of yours: the watch leaves the run
;; alone while it runs, and their :end-commit follow once it's over.
;;
;; A run: step is GitHub Actions' run: its text a script, run by its shell
;; (bash by default; python, node, any interpreter), in the job's place (the
;; issue's worktree, or a reading job's snapshot), with ISSUE, BRANCH, MAIN,
;; MAIN_BRANCH, WORKTREE, JOB, ROUND and TRY in its environment, within its
;; timeout (`agent-workflow-script-timeout' if it has none).  One line naming
;; a file of .agent-workflow/ runs your checkout's copy of it, never the
;; branch's: an agent can't change the check it's run against.  Its output is
;; kept in the run's logs/ and journaled (its last lines).
;;
;;   exit 0     the next step
;;   exit 1     the work is wrong: its output goes to the job's agent (or,
;;              the job having none, one with the step's on-fail agent),
;;              which fixes it and says done; the step runs again (from
;;              its retry-from step: those between run again too), up to
;;              its retries (0 by default, its own tries counted); used
;;              up, the run asks you: go on (with a note for the agent),
;;              skip the step, or stop.  An on-fail script (on-fail: {run:
;;              ..., agent: ...}) first, FAILED_OUTPUT (its output's last
;;              200 lines) and FAILED_STEP in its environment: exit 0 it
;;              fixed it (the step runs again, as fixed: its tries
;;              counted); 1 it couldn't: to the agent (its output too),
;;              none, the run asks you; other, or a timeout, it broke: the
;;              run asks you (run it again, skip it, or stop)
;;   exit 3     it can't go on: the run failed (its agents stopped, its
;;              issue open again, its branch and worktree kept; resume.el)
;;   other, or a timeout: the script broke; no agent is sent, the run asks
;;              you: go (run it again), skip it, or stop
;;
;; An elisp: step runs in your Emacs, the run's helpers bound as in if:
;; (issue-id)...: returning is exit 0; signalling `agent-workflow-fail' (its
;; message the output) exit 1; `agent-workflow-abort' exit 3 (the run
;; failed); any other error, it broke.  Quick: it blocks
;; Emacs.
;;
;; uses: merge, safe.  It merges the issue's branch into the main branch,
;; never pushing: merge.el, which says how.  What comes of it here:
;; 1. Merged, or merged already (it's safe to run twice): the issue closed
;;    (a workflow's own run: there's none).
;; 2. The branch changes .agent-workflow/ (what runs the workflows): it
;;    waits for your go.
;; 3. A conflict: the branch is rebased onto the main one, if that goes
;;    cleanly, and tried again; else the on-fail agent rebases it, resolving
;;    the conflicts (its retries not counted), and the run goes back to its
;;    first job that edits (its checks, its review, run again on what was
;;    resolved).  Emacs doesn't wait on that rebase, nor on its hooks: see
;;    A MERGE'S REBASE.
;; 4. Its suite (with: {suite: make test}) failed on the merge: exit 1 as a
;;    script's (to the on-fail agent), else it broke.
;; 5. A change of yours in the way, or the main branch checked out in
;;    another worktree: it waits for you, saying which (go: try again).

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-worktree)
(require 'agent-workflow-pool)
(require 'agent-workflow-runs)
(require 'agent-workflow-queue)
(require 'agent-workflow-place)
(require 'agent-workflow-merge)

(declare-function agent-workflow-fail "agent-workflow-resume")
(declare-function agent-workflow--ask-step "agent-workflow-answers" (run job step index))
(declare-function agent-workflow--worktree-removal-soon "agent-workflow-resume" (run))

(define-error 'agent-workflow-fail "The step failed")
(define-error 'agent-workflow-abort "The run failed")


;; ====== THE AGENT THAT FIXES ======

(defun agent-workflow--fix (run job index output what &optional scripted also)
  "Step INDEX of JOB of RUN failed (WHAT, in words; OUTPUT its output):
its on-fail script first, if it has one (not SCRIPTED yet:
`agent-workflow--fix-script'); then the job's agent told, else one with
the step's on-fail agent started, to fix it and say done (ALSO, what its
script said, told too); the step then runs again.  No agent to send: the
run waits for you.  Its pane redrawn either way (who fixes it, or the
wait)."
  ;; Its output: {output} for the agent fixing it.
  (agent-workflow--job-set run job :output output)
  (if (and (not scripted)
           (plist-get (nth index (plist-get (agent-workflow--job-spec run job) :steps)) :on-fail-run))
      (agent-workflow--fix-script run job index output what)
    (agent-workflow--fix-1 run job index output what also))
  (agent-workflow--changed run))

(defun agent-workflow--fix-script (run job index output what)
  "Step INDEX of JOB of RUN failed (WHAT; OUTPUT its output):
its on-fail script run, FAILED_OUTPUT (OUTPUT's last 200 lines) and
FAILED_STEP (its name, else its number) in its environment, its output
in a log of its own (the step's .on-fail.log), its timeout the step's;
its end `agent-workflow--fix-script-ended'."
  (let* ((step (nth index (plist-get (agent-workflow--job-spec run job) :steps)))
         (log (concat (file-name-sans-extension (agent-workflow--log-file run job index)) ".on-fail.log"))
         (process-environment (append (list (concat "FAILED_OUTPUT=" (agent-workflow--tail output 200))
                                            (concat "FAILED_STEP=" (or (plist-get step :name) (number-to-string (1+ index)))))
                                      process-environment)))
    (agent-workflow--job-set run job :retry index :finished nil :fix-script t)
    (agent-workflow--journal run "fix-script" :job job :step index)
    (agent-workflow--spawn run job index (agent-workflow--script-command run (plist-get step :on-fail-run) nil)
                           :timeout (or (plist-get step :timeout) agent-workflow-script-timeout)
                           :log log :event "fix-script-ended"
                           :on-exit (lambda (status script-output)
                                      (agent-workflow--fix-script-ended run job index output what status script-output)))))

(defun agent-workflow--fix-script-ended (run job index output what status script-output)
  "Step INDEX of JOB of RUN's on-fail script ended with STATUS.

Step INDEX of JOB of RUN's on-fail script ended with STATUS (its exit, or
timeout), SCRIPT-OUTPUT (OUTPUT, WHAT the step's failure): 0, it fixed it:
the step runs again (from its retry-from step); 1, it couldn't: to the
job's agent, else its on-fail one (told what the script said too), none,
the run asks you; other, it broke: the run asks you."
  (agent-workflow--job-set run job :fix-script nil)
  (let ((step (nth index (plist-get (agent-workflow--job-spec run job) :steps)))
        (held (plist-get (agent-workflow--job run job) :agent)))
    (pcase status
      (0 (agent-workflow-step-ended run job))
      (1 (if (or (and held (buffer-live-p (agent-workflow-agent-buffer held))) (plist-get step :on-fail))
             (agent-workflow--fix run job index output what t
                                  (format "Its on-fail script ran first and couldn't fix it. Its output:\n\n%s"
                                          (agent-workflow--tail script-output 40)))
           (agent-workflow--job-set run job :retry nil)
           (agent-workflow--wait run job (format "%s: %s, and its on-fail script couldn't fix it" job what))
           (agent-workflow--changed run)))
      (_ (agent-workflow--job-set run job :retry nil)
         (agent-workflow--broke run job index (if (eq status 'timeout)
                                                  "its on-fail script ran out of time"
                                                (format "its on-fail script broke (it returned %s)" status)))
         (agent-workflow--changed run)))))

(defun agent-workflow--fix-1 (run job index output what &optional also)
  "`agent-workflow--fix''s work, its pane not redrawn (ALSO: see it).
For step INDEX of JOB of RUN, its OUTPUT, WHAT it was."
  (let* ((step (nth index (plist-get (agent-workflow--job-spec run job) :steps)))
         (state (agent-workflow--job run job))
         (held (plist-get state :agent))
         (from (agent-workflow--retry-from run job index))
         (prompt (format "%s (try %d of %d). Its output:\n\n%s\n\n%sFix it, commit, then say done again: %s."
                          what (agent-workflow--tries run job index) (1+ (or (plist-get step :retries) 0))
                          (agent-workflow--tail output 60)
                          (if also (concat also "\n\n") "")
                          (if (= from index)
                              "the step runs again"
                            (format "its job runs again from its step %d%s, then this one"
                                    (1+ from) (agent-workflow--step-called run job from)))))
         (definition (plist-get step :on-fail)))
    (agent-workflow--job-set run job :retry index :finished nil)
    (cond
     ((and held (buffer-live-p (agent-workflow-agent-buffer held)))
      (agent-workflow-send held prompt)
      (agent-workflow--journal run "fixing" :job job :step index :agent (agent-workflow-agent-name held)))
     ((not definition)
      (agent-workflow--job-set run job :retry nil)
      (agent-workflow--wait run job (format "%s: %s, and no agent fixes it (on-fail: an agent)" job what)))
     ((agent-workflow--no-agent run job)
      ;; The pool full, its workflow at its limit: it waits for an agent,
      ;; looked at again as one stops (queue.el's --advance).
      (agent-workflow--job-set run job :retry nil :pool (list :fix index output what t also)
                               :why (agent-workflow--no-agent run job))
      (agent-workflow--refresh run))
     (t
      (condition-case err
          (let* ((info (agent-workflow-run-info run))
                 (snapshot (plist-get state :snapshot))
                 (agent (agent-workflow-start-agent
                         :project (agent-workflow-run-project run) :issue (agent-workflow-run-issue run)
                         :job job :definition definition :type (plist-get info :type) :title (plist-get info :title)
                         :branch (agent-workflow--run-branch run)
                         :place (and (agent-workflow-run-checkout-p run) (agent-workflow--run-worktree run))
                         :values (append (agent-workflow--job-values run job) (agent-workflow--run-values run job))
                         :prompt prompt :snapshot snapshot
                         :tracked (agent-workflow-run-tracked-p run))))
            (agent-workflow--job-set run job :agent agent)
            (agent-workflow--journal run "fixing" :job job :step index :agent (agent-workflow-agent-name agent)
                                     :definition definition))
        (error (agent-workflow--job-set run job :retry nil)
               (agent-workflow--wait run job (format "%s: %s, and its agent didn't start: %s" job what
                                                     (error-message-string err)))))))))

(defun agent-workflow--step-called (run job index)
  "Step INDEX of JOB of RUN's name, as \" (NAME)\"; none: \"\"."
  (if-let* ((name (plist-get (nth index (plist-get (agent-workflow--job-spec run job) :steps)) :name)))
      (format " (%s)" name)
    ""))

(defun agent-workflow--step-named (step)
  "STEP's name, as \", NAME\"; none: \"\"."
  (if-let* ((name (plist-get step :name))) (concat ", " name) ""))

(defun agent-workflow--tries (run job index)
  "How many times step INDEX of JOB of RUN has run, this round."
  (or (alist-get index (plist-get (agent-workflow--job run job) :tries)) 0))

(defun agent-workflow--tail (text lines)
  "TEXT's last LINES lines."
  (let ((all (split-string (string-trim-right (or text "")) "\n")))
    (string-join (last all lines) "\n")))

(defun agent-workflow--failed (run job index output what)
  "Step INDEX of JOB of RUN failed, the work wrong (exit 1):
fixed and run again, while its retries last; used up, the run asks you."
  (let ((step (nth index (plist-get (agent-workflow--job-spec run job) :steps))))
    (if (> (agent-workflow--tries run job index) (or (plist-get step :retries) 0))
        (progn
          (agent-workflow--job-set run job :ask (list :kind 'retries :step index :output output :what what))
          (agent-workflow--journal run "asked" :job job :step index :kind "retries")
          (agent-workflow--wait run job (format "%s: %s, its retries used up: go on, skip it, or stop?" job what)))
      (agent-workflow--fix run job index output what))))

(defun agent-workflow--broke (run job index why)
  "Step INDEX of JOB of RUN broke (WHY): no agent sent, the run asks you."
  (agent-workflow--job-set run job :ask (list :kind 'broke :step index :what why))
  (agent-workflow--journal run "asked" :job job :step index :kind "broke")
  (agent-workflow--wait run job (format "%s: %s: run it again, skip it, or stop?" job why)))

(defun agent-workflow--count-try (run job index)
  "Step INDEX of JOB of RUN runs once more: its tries counted."
  (let ((tries (plist-get (agent-workflow--job run job) :tries)))
    (setf (alist-get index tries) (1+ (or (alist-get index tries) 0)))
    (agent-workflow--job-set run job :tries tries)))

;; ====== A SCRIPT ======

(defun agent-workflow-input-variable (name)
  "The environment variable of the input NAME: INPUT_NAME, - as _."
  (concat "INPUT_" (upcase (replace-regexp-in-string "-" "_" name))))

(defun agent-workflow--script-environment (run job)
  "A script's environment for JOB of RUN (\"NAME=VALUE\"...).
Its run's inputs, INPUT_NAME each (`agent-workflow-input-variable'); a
job of a workflow a job of the run's runs, that workflow's.  On
its tracker's issue, the tracker's too
\(`agent-workflow-tracker-environment')."
  (let* ((project (agent-workflow-run-project run))
         (state (agent-workflow--job run job)))
    (append (list (concat "ISSUE=" (agent-workflow-run-issue run))
                  (concat "BRANCH=" (or (nth 1 (plist-get state :snapshot))
                                        (let ((default-directory (agent-workflow--work-directory run)))
                                          (or (car (agent-workflow--git-lines "branch" "--show-current")) ""))))
                  (concat "MAIN=" (directory-file-name project))
                  (concat "MAIN_BRANCH=" (agent-workflow-main-branch project))
                  (concat "WORKTREE=" (directory-file-name (plist-get state :dir)))
                  (concat "JOB=" job)
                  (format "ROUND=%d" (or (plist-get state :round) 1))
                  (format "TRY=%d" (max 1 (agent-workflow--tries run job (plist-get state :step)))))
            (mapcar (lambda (input) (concat (agent-workflow-input-variable (car input)) "=" (cdr input)))
                    (agent-workflow--job-inputs run job))
            (and (agent-workflow-run-tracked-p run)
                 (agent-workflow-tracker-environment project (agent-workflow-run-issue run) job)))))

(defun agent-workflow--script-command (run text shell)
  "How RUN runs the script TEXT with SHELL (nil: bash):
a command line, its script written to a file of the run's
\(`agent-workflow--script-file')."
  (agent-workflow--script-file (agent-workflow-run-project run) (agent-workflow-run-dir run) text shell))

(defun agent-workflow--log-file (run job index)
  "Where the output of step INDEX of JOB of RUN goes, this round and try."
  (let ((state (agent-workflow--job run job)))
    (expand-file-name (format "logs/%s.r%d.t%d.%d.log" job (or (plist-get state :round) 1)
                              (agent-workflow--tries run job index) (1+ index))
                      (agent-workflow-run-dir run))))

(cl-defun agent-workflow--spawn (run job index command &key on-exit timeout log (event "script-ended"))
  "Run COMMAND (a list) for step INDEX of JOB of RUN in the job's place:
its output logged (in LOG, default the step's:
`agent-workflow--log-file'), its end journaled as EVENT; ON-EXIT called
with its exit status \(timeout when it ran out of TIMEOUT seconds) and its
output."
  (let ((log (or log (agent-workflow--log-file run job index))))
    (condition-case err
        (agent-workflow--job-set
         run job :process
         (agent-workflow--process
          "agent-workflow-script" command
          :directory (plist-get (agent-workflow--job run job) :dir)
          :environment (agent-workflow--script-environment run job)
          :timeout timeout
          :on-end (lambda (status output)
                    ;; Its end goes on even if its journal can't be written.
                    (unwind-protect
                        (agent-workflow--script-ended run job index status output log event)
                      (unless (eq status 'stopped)
                        ;; Out of the sentinel: what follows may send an
                        ;; agent a message, which agent-shell can't from
                        ;; inside one.
                        (run-at-time 0 nil on-exit status output))))))
      ;; Never started (its interpreter missing, its folder gone): its step
      ;; broke, as one that returned other than 0, 1, 3 (never left running).
      (error
       (agent-workflow--journal run "script-ended" :job job :step index :exit "can't start"
                                :tail (error-message-string err))
       (run-at-time 0 nil #'agent-workflow--broke run job index
                    (format "its step %d can't start: %s" (1+ index) (error-message-string err)))))))

(defun agent-workflow--script-ended (run job index status output log event)
  "The script of step INDEX of JOB of RUN ended with STATUS: OUTPUT in LOG.
Journaled as EVENT, unless the run stopped it."
  (agent-workflow--log-write log output)
  (agent-workflow--job-set run job :process nil)
  (unless (eq status 'stopped)
    (agent-workflow--journal run event :job job :step index
                             :exit (if (eq status 'timeout) "timeout" status)
                             :log (file-relative-name log (agent-workflow-run-dir run))
                             :tail (agent-workflow--tail output 20))))

(defun agent-workflow--stop-process (run job)
  "JOB of RUN's script or merge stopped, if one is going:
nothing more of it reaches the run.  Its place being made is stopped too
\(`agent-workflow--place-stop'), and its merge's rebase undone, soon
\(`agent-workflow--rebase-stop')."
  (agent-workflow--place-stop run job)
  (agent-workflow--job-set run job :looking nil)
  (when-let* ((rebase (agent-workflow--rebase-in run))
              ((eq (agent-workflow--rebase-run rebase) run))
              ((equal (agent-workflow--rebase-job rebase) job)))
    (agent-workflow--rebase-stop rebase))
  (when-let* ((merging (plist-get (agent-workflow--job run job) :merging)))
    (agent-workflow--job-set run job :merging nil)
    (agent-workflow-merge-stop merging))
  (when-let* ((process (plist-get (agent-workflow--job run job) :process)))
    (agent-workflow--process-stop process)))

(defun agent-workflow--step-done-or-failed (run job index status output what)
  "Step INDEX of JOB of RUN ended with STATUS (its exit, or timeout), OUTPUT:
on to the next, fixed, or asked (see the top of this file).  One
rewriting the branch's history (rewrites-history:), however it ended:
the jobs' commits it rewrote followed (`agent-workflow--rewritten')."
  (when (plist-get (nth index (plist-get (agent-workflow--job-spec run job) :steps)) :rewrites-history)
    (agent-workflow--rewritten run))
  (pcase status
    (0 (agent-workflow-step-ended run job))
    (1 (agent-workflow--failed run job index output (format "%s returned 1" what)))
    (3 (agent-workflow-fail run (format "%s: %s: %s" job what
                                        (or (car (last (split-string (string-trim (or output "")) "\n" t)))
                                            "it returned 3"))
                            :job job :step index))
    ('timeout (agent-workflow--broke run job index (format "%s ran out of time" what)))
    (_ (agent-workflow--broke run job index (format "%s broke (it returned %s)" what status)))))

(defun agent-workflow--run-step (run job step index)
  "The run: step STEP (INDEX of JOB of RUN):
its script, as the top of this file says."
  (agent-workflow--count-try run job index)
  (let ((what (format "its step %d%s (%s)" (1+ index) (agent-workflow--step-named step)
                      (agent-workflow--short (plist-get step :run)))))
    (agent-workflow--journal run "step-started" :job job :step index :kind "run"
                             :try (agent-workflow--tries run job index))
    (agent-workflow--spawn run job index (agent-workflow--script-command run (plist-get step :run) (plist-get step :shell))
                           :timeout (or (plist-get step :timeout) agent-workflow-script-timeout)
                           :on-exit (lambda (status output)
                                      (agent-workflow--step-done-or-failed run job index status output what)))))

(defun agent-workflow--short (text)
  "TEXT's first line, at most 40 columns."
  (agent-ui-truncate (car (split-string (string-trim (or text "")) "\n")) 40))

;; ====== LISP ======

(defun agent-workflow--elisp-step (run job step index)
  "The elisp: step STEP (INDEX of JOB of RUN):
its Lisp, evaluated in your Emacs with the run's helpers, in the job's
place."
  (agent-workflow--count-try run job index)
  (agent-workflow--journal run "step-started" :job job :step index :kind "elisp"
                           :try (agent-workflow--tries run job index))
  (let ((what (format "its step %d%s (elisp)" (1+ index) (agent-workflow--step-named step)))
        (default-directory (file-name-as-directory (plist-get (agent-workflow--job run job) :dir)))
        (outcome nil))
    (setq outcome
          (condition-case err
              (progn
                (agent-workflow--with-helpers run (agent-workflow--job-scope job)
                  (let ((text (plist-get step :elisp)) (start 0))
                    (while (not (string-blank-p (substring text start)))
                      (let ((read (read-from-string text start)))
                        (setq start (cdr read))
                        (eval (car read) t)))))
                (list 0 ""))
            (agent-workflow-fail (list 1 (error-message-string err)))
            (agent-workflow-abort (list 3 (error-message-string err)))
            (error (list 2 (error-message-string err)))))
    (agent-workflow--journal run "script-ended" :job job :step index :exit (car outcome) :tail (cadr outcome))
    (agent-workflow--step-done-or-failed run job index (car outcome) (cadr outcome) what)))

;; ====== A MERGE'S REBASE ======
;; Its hooks run, its commits are signed: it may take long, or hang.  So each
;; git of it is a process Emacs doesn't wait on, the rebase itself with the
;; step's time limit, and none can ask: it has no terminal, its input is
;; closed.
;;
;; Until it's over, the run's worktree isn't on its branch.  So it's kept in
;; `agent-workflow--rebases', where others look:
;;
;; - The watch reports no commits gone (watch.el): it's over only once the
;;   jobs' commits have been moved to the rebased branch.
;; - No job of a run in that worktree starts (queue.el), nor its merge again;
;;   one continued has its place made once it's over (place.el).
;;
;; Stopped (the run cancelled, paused now, sent back, Emacs quitting): git is
;; interrupted, then its rebase aborted.  Only then is it over.

(cl-defstruct (agent-workflow--rebase (:constructor agent-workflow--rebase-make) (:copier nil))
  "A run's rebase of its branch, as its merge conflicts, until it's over."
  run
  job          ; its merge's
  index        ; its merge's step
  branch
  main         ; what it's rebased onto
  directory    ; the run's worktree
  process      ; git rebase, while it runs; not its --abort
  began        ; non-nil: git rebase was started, so one under way is ours
  stopped      ; non-nil: the run goes on with none of it
  after)       ; functions called once it's over

(defvar agent-workflow--rebases nil "The runs' rebases (`agent-workflow--rebase') not over.")

(defun agent-workflow--rebase-in (run)
  "The rebase not over in RUN's worktree, or nil.
RUN's own, or that of a run on its issue before it, cancelled."
  (when agent-workflow--rebases
    (let ((directory (agent-workflow--work-directory run)))
      (seq-find (lambda (rebase) (equal (agent-workflow--rebase-directory rebase) directory))
                agent-workflow--rebases))))

(defun agent-workflow--rebase-wait (run function)
  "FUNCTION called once no rebase is under way in RUN's worktree: now, if none is."
  (if-let* ((rebase (agent-workflow--rebase-in run)))
      (push function (agent-workflow--rebase-after rebase))
    (funcall function)))

(defun agent-workflow--merge-conflict (run job index branch main)
  "BRANCH conflicts with MAIN, for step INDEX of JOB of RUN:
rebased onto it if that goes cleanly (and the merge tried again), else
the on-fail agent rebases it, resolving.  Its own rebase that failed
aborted; never one under way (its agent's).  All in the background."
  (let* ((directory (agent-workflow--work-directory run))
         (rebase (agent-workflow--rebase-make :run run :job job :index index :branch branch :main main
                                              :directory directory)))
    (push rebase agent-workflow--rebases)
    (agent-workflow--rebase-read
     rebase
     (lambda ()
       (and (not (agent-workflow--rebasing-p directory))
            (null (agent-workflow--git-lines "status" "--porcelain"))
            (list :identity (agent-workflow--git-identity))))
     (lambda (clean)
       (cond
        ;; Over already.
        ((agent-workflow--rebase-stopped rebase))
        (clean (agent-workflow--rebase-start rebase (plist-get clean :identity)))
        (t (agent-workflow--rebase-to-agent rebase)))))))

(defun agent-workflow--rebase-start (rebase identity)
  "REBASE's git rebase started; what comes of it.
IDENTITY: git's arguments for who commits (`agent-workflow--git-identity')."
  (let* ((run (agent-workflow--rebase-run rebase))
         (step (nth (agent-workflow--rebase-index rebase)
                    (plist-get (agent-workflow--job-spec run (agent-workflow--rebase-job rebase)) :steps))))
    (setf (agent-workflow--rebase-process rebase)
          (agent-workflow--rebase-git
           rebase (append identity (list "rebase" (agent-workflow--rebase-main rebase)))
           (or (plist-get step :timeout) agent-workflow-script-timeout)
           (lambda (status)
             (if (eql status 0)
                 (agent-workflow--rebase-done rebase)
               (agent-workflow--rebase-undo rebase))))
          (agent-workflow--rebase-began rebase) t)))

(defun agent-workflow--rebase-done (rebase)
  "REBASE went cleanly: its run's jobs' commits moved, its merge tried again."
  (let ((run (agent-workflow--rebase-run rebase))
        (job (agent-workflow--rebase-job rebase))
        (index (agent-workflow--rebase-index rebase)))
    (agent-workflow--rebase-read
     rebase (lambda () (agent-workflow--git "rev-parse" "HEAD"))
     (lambda (head)
       (agent-workflow--journal run "rebased" :job job :step index :onto (agent-workflow--rebase-main rebase))
       (agent-workflow--rebased run head)
       (agent-workflow--rebase-over rebase)
       (unless (agent-workflow--rebase-stopped rebase)
         (agent-workflow--merge-try run job index)
         (agent-workflow--merge-branch-step run job index (agent-workflow--rebase-branch rebase)))))))

(defun agent-workflow--rebase-undo (rebase)
  "REBASE, its git rebase failed or stopped, aborted; then its agent's.
Stopped: over, once the jobs' commits are where the branch is, as git may
have been done with it just before."
  ;; No hook of the project's: one that hangs would hang this too.
  (agent-workflow--rebase-git
   rebase '("-c" "core.hooksPath=/dev/null" "rebase" "--abort") 60
   (lambda (_status)
     (if (not (agent-workflow--rebase-stopped rebase))
         (agent-workflow--rebase-to-agent rebase)
       (agent-workflow--rebase-read
        rebase (lambda () (agent-workflow--git "rev-parse" "HEAD"))
        (lambda (head)
          (agent-workflow--rebased (agent-workflow--rebase-run rebase) head)
          (agent-workflow--rebase-over rebase)))))))

(defun agent-workflow--rebase-to-agent (rebase)
  "REBASE over, not done: its merge's on-fail agent told to do it, resolving."
  (let ((run (agent-workflow--rebase-run rebase))
        (job (agent-workflow--rebase-job rebase))
        (main (agent-workflow--rebase-main rebase)))
    (agent-workflow--job-set run job :resolving t)
    (agent-workflow--rebase-over rebase)
    (agent-workflow--fix
     run job (agent-workflow--rebase-index rebase)
     (format "Merging %s into %s conflicts. Rebase it onto %s here (git rebase %s), resolving the conflicts, \
and commit." (agent-workflow--rebase-branch rebase) main main main)
     "its merge conflicts")))

(defun agent-workflow--rebase-git (rebase args timeout then)
  "Git run with ARGS in REBASE's worktree, TIMEOUT seconds at most: its process.
In the background, THEN called with its status.  What it would ask fails."
  (let ((process (agent-workflow--process
                  "agent-workflow-rebase" (cons "git" args)
                  :directory (agent-workflow--rebase-directory rebase)
                  ;; No terminal to ask on, not one Emacs was started from either.
                  :environment '("GIT_TERMINAL_PROMPT=0" "SSH_ASKPASS_REQUIRE=never" "GPG_TTY")
                  :timeout timeout
                  :on-end (lambda (status _output)
                            (setf (agent-workflow--rebase-process rebase) nil)
                            (run-at-time 0 nil #'agent-workflow--rebase-next rebase then status)))))
    ;; Nor an input to read an answer from.
    (when (process-live-p process) (process-send-eof process))
    process))

(defun agent-workflow--rebase-read (rebase read then)
  "READ, asking git in REBASE's worktree, in the background.
THEN called with what it returned."
  (let ((default-directory (agent-workflow--rebase-directory rebase)))
    (agent-workflow--git-answer
     read (lambda (answer)
            (agent-workflow--rebase-next
             rebase (pcase-lambda (`(,kind ,value))
                      (if (eq kind :error) (signal (car value) (cdr value))
                        (funcall then value)))
             answer)))))

(defun agent-workflow--rebase-next (rebase then value)
  "THEN called with VALUE, for REBASE; an error of its: it's over, its step broke."
  (condition-case err
      (funcall then value)
    (error
     (agent-workflow--rebase-over rebase)
     (if (agent-workflow--rebase-stopped rebase)
         (message "Agent workflow: undoing a rebase: %s" (error-message-string err))
       (agent-workflow--broke (agent-workflow--rebase-run rebase) (agent-workflow--rebase-job rebase)
                              (agent-workflow--rebase-index rebase)
                              (format "its merge: %s" (error-message-string err)))))))

(defun agent-workflow--rebase-over (rebase)
  "REBASE is over, its run's worktree on its branch again: what waited goes on."
  (when (memq rebase agent-workflow--rebases)
    (setq agent-workflow--rebases (delq rebase agent-workflow--rebases))
    (let ((run (agent-workflow--rebase-run rebase)))
      (when (agent-workflow--rebase-stopped rebase)
        (agent-workflow--changed run)
        ;; Not looked at while it was in the middle of one.
        (when (memq (agent-workflow-run-state run) agent-workflow--ended)
          (agent-workflow--worktree-removal-soon run))))
    (mapc #'funcall (agent-workflow--rebase-after rebase))
    (agent-workflow--tick-soon)))

(defun agent-workflow--rebase-stop (rebase)
  "REBASE stopped: its run goes on with none of it.
Its git rebase, if it was started, is interrupted and undone; it's over
only then.  Git undoing one already isn't interrupted."
  (unless (agent-workflow--rebase-stopped rebase)
    (setf (agent-workflow--rebase-stopped rebase) t)
    (cond
     ;; Only looked at so far: nothing to undo, a rebase there not ours.
     ((not (agent-workflow--rebase-began rebase))
      (agent-workflow--rebase-over rebase))
     ((process-live-p (agent-workflow--rebase-process rebase))
      (agent-workflow--process-interrupt (agent-workflow--rebase-process rebase))))))

(defun agent-workflow--rebases-settle (rebases)
  "REBASES stopped and undone, waited for: 5 s at most."
  (mapc #'agent-workflow--rebase-stop rebases)
  (let ((end (+ (float-time) 5)))
    (while (and (seq-some (lambda (rebase) (memq rebase agent-workflow--rebases)) rebases)
                (< (float-time) end))
      (accept-process-output nil 0.05))))

(defun agent-workflow--rebase-settle (run)
  "The rebase in RUN's worktree, if there's one, stopped and undone.
Waited for: what's next changes that worktree at once."
  (when-let* ((rebase (agent-workflow--rebase-in run)))
    (agent-workflow--rebases-settle (list rebase))))

(defun agent-workflow--rebases-quit-h ()
  "As Emacs quits: no worktree left in the middle of a run's rebase.
One of `agent-workflow--quit-handlers'."
  (agent-workflow--rebases-settle (copy-sequence agent-workflow--rebases)))

;; ====== MERGE ======

(defun agent-workflow--merge-step (run job _step index)
  "The uses: merge step, INDEX of JOB of RUN:
the issue's branch, read in the background, merged
\(`agent-workflow--merge-branch-step').  A rebase of RUN's stopped and
still being undone: once it is, as its branch isn't checked out till then."
  (agent-workflow--merge-try run job index)
  ;; What it is now, compared by `eq': stopped meanwhile, it's gone.
  (let* ((look (list 'look))
         (looking-p (lambda () (eq (plist-get (agent-workflow--job run job) :looking) look)))
         (read (lambda ()
                 (when (funcall looking-p)
                   (let ((default-directory (agent-workflow-worktree-directory
                                             (agent-workflow-run-project run) (agent-workflow-run-issue run))))
                     (agent-workflow--git-answer
                      (lambda () (agent-workflow--git "branch" "--show-current"))
                      (lambda (answer)
                        (when (funcall looking-p)
                          (agent-workflow--job-set run job :looking nil)
                          (pcase answer
                            (`(:error ,err)
                             (agent-workflow--broke run job index
                                                    (format "its merge: %s" (error-message-string err))))
                            (`(:read ,branch) (agent-workflow--merge-branch-step run job index branch)))))))))))
    (agent-workflow--job-set run job :looking look)
    (agent-workflow--rebase-wait run read)))

(defun agent-workflow--git-answer (read then)
  "READ, a function asking git, run in the background; then THEN, out of it.
THEN is called from a timer, never from git's sentinel, with (:read VALUE),
what READ returned, or (:error ERR), its error (`agent-workflow--git-later')."
  (agent-workflow--git-later
   (lambda ()
     (condition-case err (list :read (funcall read))
       (error (list :error err))))
   (lambda (answer) (run-at-time 0 nil then answer))))

(defun agent-workflow--merge-branch-step (run job index branch)
  "BRANCH merged, for the uses: merge step INDEX of JOB of RUN.
By `agent-workflow--merge-start'; what comes of it:
`agent-workflow--merge-ended'."
  (condition-case err
      (let ((step (nth index (plist-get (agent-workflow--job-spec run job) :steps)))
            (merging nil))
        (setq merging
              (agent-workflow--merge-start
               :project (agent-workflow-run-project run) :branch branch :name (agent-workflow-run-issue run)
               :suite (plist-get (plist-get step :with) :suite)
               :timeout (or (plist-get step :timeout) agent-workflow-script-timeout)
               :go (plist-get (agent-workflow--job run job) :protected-ok)
               ;; Asked as its suite starts: its log is its try's.
               :place (lambda (_merging)
                        (list :directory (agent-workflow-run-dir run)
                              :log (agent-workflow--log-file run job index)
                              :environment (agent-workflow--script-environment run job)))
               :on-event (lambda (event data) (agent-workflow--merge-event run job index event data))
               :callback (lambda (result)
                           (if (eq (plist-get (agent-workflow--job run job) :merging) merging)
                               (progn
                                 (agent-workflow--job-set run job :merging nil)
                                 (agent-workflow--merge-ended run job step index result))
                             ;; Stopped by the run too late, the main branch
                             ;; moving already: said, no more.
                             (when (eq (plist-get result :result) 'merged)
                               (agent-workflow--journal run "merged" :job job :step index :branch branch
                                                        :into (plist-get result :into)
                                                        :already :false :empty :false))))))
        (agent-workflow--job-set run job :merging merging))
    (error (agent-workflow--broke run job index (format "its merge: %s" (error-message-string err))))))

(defun agent-workflow--merge-try (run job index)
  "The merge, step INDEX of JOB of RUN, is tried once more: counted, journaled."
  (agent-workflow--count-try run job index)
  (agent-workflow--journal run "step-started" :job job :step index :kind "merge"
                           :try (agent-workflow--tries run job index)))

(defun agent-workflow--merge-event (run job index event data)
  "EVENT, with DATA, of the merge of step INDEX of JOB of RUN:
its suite's process shown in the pane, its end journaled as a script's;
the main branch moved: journaled, a try more."
  (pcase event
    ('suite-started (agent-workflow--job-set run job :process (plist-get data :process)))
    ('suite-ended (agent-workflow--script-ended run job index (plist-get data :status) (plist-get data :output)
                                                (plist-get data :log) "script-ended"))
    ('moved (agent-workflow--journal run "main-moved" :job job :step index :into (plist-get data :into)
                                     :from (plist-get data :from) :to (plist-get data :to))
            (agent-workflow--merge-try run job index))))

(defun agent-workflow--merge-ended (run job step index result)
  "The merge of STEP, INDEX of JOB of RUN, ended with RESULT, a plist.
See `agent-workflow-merge-branch' for what it holds."
  (condition-case err
      (let ((branch (plist-get result :branch))
            (main (plist-get result :into))
            (files (plist-get result :files))
            (why (plist-get result :why)))
        (pcase (plist-get result :result)
          ('merged (agent-workflow--merged run job index branch main nil))
          ('nothing (agent-workflow--merged run job index branch main t))
          ;; What runs the workflows changed by the branch: merged only once
          ;; you say so (trust.el).
          ('needs-go
           (agent-workflow--job-set run job :ask (list :kind 'protected :step index))
           (agent-workflow--journal run "asked" :job job :step index :kind "protected" :files (vconcat files))
           (agent-workflow--wait run job (format "%s: its branch changes what runs the workflows (%s): merge it \
anyway (go), or stop?" job (string-join files ", "))))
          ('waiting
           (agent-workflow--job-set run job :ask (list :kind 'merge :step index))
           (when files
             (agent-workflow--journal run "asked" :job job :step index :kind "merge" :files (vconcat files)))
           (agent-workflow--wait run job (format "%s: its merge waits: %s, then go" job why)))
          ('conflict (agent-workflow--merge-conflict run job index branch main))
          ('suite-failed
           (agent-workflow--step-done-or-failed run job index (plist-get result :status) (plist-get result :output)
                                                (format "its suite (%s), on the merge"
                                                        (agent-workflow--short (plist-get (plist-get step :with) :suite)))))
          (_ (agent-workflow--broke run job index (format "its merge: %s" why)))))
    (error (agent-workflow--broke run job index (format "its merge: %s" (error-message-string err))))))

(defun agent-workflow--rebasing-p (dir)
  "Non-nil if a rebase is under way in DIR (a worktree):
its conflicts being resolved."
  (let ((default-directory dir))
    (seq-some (lambda (name)
                (file-exists-p (expand-file-name (agent-workflow--git "rev-parse" "--git-path" name) dir)))
              '("rebase-merge" "rebase-apply"))))

(defun agent-workflow--rebased (run &optional head)
  "RUN's branch rebased by the run.

RUN's branch rebased by the run (onto the main branch, its conflicts
resolved): its jobs' commits are there anew, under other names; their
:end-commit moved to the branch as it is now, for the watch (watch.el).
HEAD: the commit it's at, if it was read already."
  (let ((head (or head
                  (let ((default-directory (agent-workflow--work-directory run)))
                    (agent-workflow--git "rev-parse" "HEAD")))))
    (dolist (job (agent-workflow-run-jobs run))
      (when (plist-get (cdr job) :end-commit)
        (agent-workflow--job-set run (car job) :end-commit head)))))

(defun agent-workflow--rewritten (run)
  "RUN's branch's history rewritten by a step of its own (rewrites-history:).
Its jobs' commits no longer on it are there under other names: their
:end-commit moved to the branch as it is now, for the watch (watch.el)."
  (let ((dir (agent-workflow--work-directory run)))
    (when (file-directory-p dir)
      (let* ((default-directory dir)
             (head (agent-workflow--git "rev-parse" "HEAD")))
        (dolist (job (agent-workflow-run-jobs run))
          (when-let* ((commit (plist-get (cdr job) :end-commit)))
            (unless (eql 0 (process-file "git" nil nil nil "merge-base" "--is-ancestor" commit "HEAD"))
              (agent-workflow--job-set run (car job) :end-commit head))))))))

(defun agent-workflow--merged (run job index branch main already)
  "BRANCH is merged into MAIN.

For step INDEX of JOB of RUN, BRANCH is merged into MAIN (ALREADY: it
was; with no commit since its run
started, nothing to merge): the issue closed (a run with no ticket: none),
the step over."
  (let ((empty (and already (agent-workflow--branch-empty-p run branch))))
    (agent-workflow--journal run "merged" :job job :step index :branch branch :into main
                             :already (if already t :false) :empty (if empty t :false))
    (when (agent-workflow-run-ticket-p run)
      (agent-workflow--issue-close run (if empty
                                           (format "Nothing to merge: %s has no commit" branch)
                                         (format "Merged %s into %s" branch main)))))
  (agent-workflow-step-ended run job))

(defvar agent-workflow-step-functions
  (list (cons 'run #'agent-workflow--run-step)
        (cons 'elisp #'agent-workflow--elisp-step)
        (cons 'uses (lambda (run job step index)
                      (pcase (plist-get step :uses)
                        ("merge" (agent-workflow--merge-step run job step index)))))
        (cons 'ask (lambda (run job step index) (agent-workflow--ask-step run job step index))))
  "How a step of each kind runs, but agent steps:
\((KIND . FUNCTION)...), FUNCTION called with the run, the job's name,
the step (a plist) and its index, and calling
`agent-workflow-step-ended' once it's over.")

(provide 'agent-workflow-steps)

;;; agent-workflow-steps.el ends here
