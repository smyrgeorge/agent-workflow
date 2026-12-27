;;; agent-workflow-merge.el --- A branch merged into the main one, with a run or without  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yorgos S.

;; Author: Yorgos S.  <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-6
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

;; A branch merged into the main branch (`agent-workflow-main-branch':
;; origin's HEAD, else main, else master), never pushed.  A run's uses:
;; merge step merges with it (steps.el), and so does your code, with no run
;; (`agent-workflow-merge-branch').
;;
;; 1. A worktree of its own left from a merge cut off (Emacs stopped in the
;;    middle) removed.
;; 2. In the main branch already: nothing to merge (it's safe to run twice).
;;    Changing .agent-workflow/, what runs the workflows: it needs your go.
;; 3. Tried in a worktree of its own, detached at the main branch.  A
;;    conflict: said, with its files.
;; 4. Its suite run there, on the merge.
;; 5. The main branch moved meanwhile (another merge, your commits): tried
;;    again on it, never merged blind nor overwritten.
;; 6. Into the main branch, forward only, to the merge as it was tried:
;;    where it's checked out in your checkout, there, only if none of the
;;    files it changes has a change of yours; checked out in another
;;    worktree, it waits; where it isn't, the branch is moved to the merge,
;;    no tree touched.
;;
;; What may take long (a worktree made, the merge, the suite) is a process
;; Emacs doesn't wait on, the next thing done once it ends.  One merge at a
;; time in a project: the others wait their turn, in order.  A merge ends
;; once, its worktree gone by then, with one result.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-worktree)

(cl-defstruct (agent-workflow--merging (:constructor agent-workflow--merging-make) (:copier nil))
  "A merge asked for, until it's over."
  project      ; its folder
  branch       ; the branch it merges
  name         ; its worktree's: NAME@merge-try
  suite        ; its suite, a script's text, or nil
  message      ; its commit's
  timeout      ; its suite's, in seconds
  go           ; non-nil: you agreed to it changing .agent-workflow/
  place        ; called with it as its suite starts: (:directory :log :environment)
  on-event     ; called with suite-started, suite-ended or moved, and a plist
  callback     ; called with its result
  (state 'queued) ; queued, going, landing (the main branch moving), ending
  stopped      ; non-nil: you stopped it
  process      ; what stopping it stops: its suite, or git in its worktree
  main         ; the main branch
  base         ; its commit the merge is tried on
  merged)      ; the merge as tried, a commit

(defvar agent-workflow--merges nil
  "The merges not over, in the order they were asked for.")

;; ====== ASKED FOR, STOPPED ======

(cl-defun agent-workflow-merge-branch (project branch callback
                                               &key suite name message go environment log timeout)
  "Merge BRANCH into PROJECT's main branch, as a run's uses: merge does.
With no run, and no worktree of BRANCH: tried in a worktree of its own,
SUITE (a script's text) run there, then the main branch moved forward to
it, never pushed.  Return at once: CALLBACK is called later, once, with
its result, a plist: `:branch', `:into' (the main branch) and `:result':

  merged        `:commit', the merge
  nothing       the main branch has BRANCH already
  conflict      `:files'
  suite-failed  `:status' (its exit status, or timeout), `:log', `:output'
  waiting       `:why', `:files': your changed files in the way, or (no
                files) the main branch checked out in another worktree
  needs-go      `:files', those of .agent-workflow/ that BRANCH changes
  stopped       `:why' (`agent-workflow-merge-stop')
  broken        `:why'

Whatever it is, the merge is over, its worktree gone; but merged, your
checkout is as it was.  To go on (what was in the way gone, the go
given), call it again: it's safe to, after Emacs stopped in the middle
too.  A second merge in PROJECT waits for the first.

NAME names its worktree, and its log (default: BRANCH).  MESSAGE is its
commit's (default: \"Merge BRANCH (NAME)\").  GO non-nil: the user agreed
to it changing .agent-workflow/.  SUITE has BRANCH, MAIN, MAIN_BRANCH and
WORKTREE in its environment, and ENVIRONMENT's (\"NAME=VALUE\"...); its
output goes to LOG, a file, and it's stopped after TIMEOUT seconds
\(default: `agent-workflow-script-timeout').  Return the merge, for
`agent-workflow-merge-stop'.

  (agent-workflow-merge-branch \"~/project/\" \"fix/lexer\"
                               (lambda (result) (message \"%S\" result))
                               :suite \"make test\")"
  (agent-workflow--merge-start
   :project project :branch branch :name name :suite suite :message message :go go
   :timeout (or timeout agent-workflow-script-timeout)
   :callback callback
   :place (agent-workflow--merge-place branch environment (and log (expand-file-name log)))))

(defun agent-workflow--merge-place (branch environment log)
  "Where BRANCH's suite writes, and its environment: a merging's place.
ENVIRONMENT and LOG are what the caller gave, or nil."
  (lambda (merging)
    (let ((directory (expand-file-name (concat agent-workflow-local-directory "/merges/")
                                       (agent-workflow--merging-project merging))))
      (list :directory directory
            :log (or log
                     (expand-file-name (concat (agent-workflow--merging-name merging) ".log") directory))
            :environment
            (append environment
                    (list (concat "BRANCH=" branch)
                          (concat "MAIN=" (directory-file-name (agent-workflow--merging-project merging)))
                          (concat "MAIN_BRANCH=" (agent-workflow--merging-main merging))
                          (concat "WORKTREE="
                                  (directory-file-name (agent-workflow--merge-directory merging)))))))))

(defun agent-workflow-merge-stop (merging)
  "Stop MERGING, a merge `agent-workflow-merge-branch' returned.
Its result is then stopped, once its worktree is gone.  Return non-nil;
nil if it's too late: it's over, or the main branch is moving to it, never
left half merged."
  (when (memq (agent-workflow--merging-state merging) '(queued going))
    (setf (agent-workflow--merging-stopped merging) t)
    (if (eq (agent-workflow--merging-state merging) 'queued)
        (progn
          (setf (agent-workflow--merging-state merging) 'ending)
          (run-at-time 0 nil #'agent-workflow--merge-over merging (agent-workflow--merge-stopped)))
      (when-let* ((process (agent-workflow--merging-process merging)))
        ;; Git interrupted, not killed: it cleans up what it was making.
        (if (process-get process 'agent-workflow-suite)
            (agent-workflow--process-stop process)
          (interrupt-process process))))
    t))

(defun agent-workflow--merge-stopped ()
  "The result of a merge stopped."
  (list :result 'stopped :why "stopped"))

(cl-defun agent-workflow--merge-start (&key project branch name suite message timeout go place on-event callback)
  "A merge asked for, begun once those of its project before it are over.
PROJECT, BRANCH, NAME, SUITE, MESSAGE, TIMEOUT, GO, PLACE, ON-EVENT and
CALLBACK: see `agent-workflow--merging'.  Return it."
  (let* ((project (file-name-as-directory (file-truename (expand-file-name project))))
         (name (or name branch))
         (merging (agent-workflow--merging-make
                   :project project :branch branch :suite suite :timeout timeout :go go :place place
                   :on-event (or on-event #'ignore) :callback callback
                   ;; A folder's name: feat/lexer, feat-lexer.
                   :name (string-replace "/" "-" name)
                   :message (or message
                                (if (equal name branch)
                                    (format "Merge %s" branch)
                                  (format "Merge %s (%s)" branch name))))))
    (setq agent-workflow--merges (append agent-workflow--merges (list merging)))
    (agent-workflow--merge-advance project)
    merging))

(defun agent-workflow--merge-advance (project)
  "PROJECT's first merge begun, if it isn't."
  (when-let* ((merging (seq-find (lambda (other) (equal (agent-workflow--merging-project other) project))
                                 agent-workflow--merges))
              ((eq (agent-workflow--merging-state merging) 'queued)))
    (setf (agent-workflow--merging-state merging) 'going)
    (agent-workflow--merge-later merging (lambda () (agent-workflow--merge-begin merging)))))

;; ====== ONE THING AFTER ANOTHER ======

(defun agent-workflow--merge-later (merging then)
  "THEN called soon, out of any sentinel, for MERGING:
not if it was stopped meanwhile (it ends), nor if it ends already; an
error of THEN's: it broke."
  (run-at-time 0 nil
               (lambda ()
                 (cond
                  ((eq (agent-workflow--merging-state merging) 'ending))
                  ((agent-workflow--merging-stopped merging)
                   (agent-workflow--merge-end merging (agent-workflow--merge-stopped)))
                  (t
                   (condition-case err
                       (funcall then)
                     (error (agent-workflow--merge-end
                             merging (list :result 'broken :why (error-message-string err))))))))))

(defun agent-workflow--merge-git (merging directory args then)
  "Git run with ARGS in DIRECTORY for MERGING, in the background:
THEN called with its exit status and its output."
  (setf (agent-workflow--merging-process merging)
        (agent-workflow--process "agent-workflow-merge" (cons "git" args) :directory directory
                                 :on-end (lambda (status output)
                                           (setf (agent-workflow--merging-process merging) nil)
                                           (agent-workflow--merge-later
                                            merging (lambda () (funcall then status output)))))))

(defun agent-workflow--merge-refuse (args output)
  "An error: git ARGS failed, OUTPUT what it said."
  (agent-workflow--refuse "git %s: %s" (car args) (string-trim output)))

(defun agent-workflow--merge-directory (merging)
  "Where MERGING is tried."
  (agent-workflow-snapshot-directory (agent-workflow--merging-project merging) (agent-workflow--merging-name merging)
                                     "merge-try"))

(defun agent-workflow--merge-clean (merging then)
  "MERGING's worktree removed, whatever it has, if it's there; then THEN.
In the background, whether MERGING was stopped or not.  Its --force
twice: one git was cut off making is locked."
  (let* ((directory (agent-workflow--merge-directory merging))
         (project (agent-workflow--merging-project merging))
         (cleaned (lambda ()
                    (condition-case err
                        (let ((default-directory project))
                          ;; Not one git knows, or not wholly removed.
                          (when (file-exists-p directory) (delete-directory directory t))
                          (process-file "git" nil nil nil "worktree" "prune"))
                      (error (message "Agent workflow: removing %s: %s" directory (error-message-string err))))
                    (funcall then))))
    (if (not (file-exists-p directory))
        (funcall then)
      (condition-case nil
          (agent-workflow--process "agent-workflow-merge"
                                   (list "git" "worktree" "remove" "--force" "--force" (directory-file-name directory))
                                   :directory project
                                   :on-end (lambda (&rest _) (run-at-time 0 nil cleaned)))
        (error (funcall cleaned))))))

(defun agent-workflow--merge-end (merging result)
  "MERGING ends with RESULT, its worktree removed first."
  (setf (agent-workflow--merging-state merging) 'ending)
  (agent-workflow--merge-clean merging (lambda () (agent-workflow--merge-over merging result))))

(defun agent-workflow--merge-over (merging result)
  "MERGING is over: its project's next begun, its callback given RESULT."
  (setq agent-workflow--merges (delq merging agent-workflow--merges))
  (agent-workflow--merge-advance (agent-workflow--merging-project merging))
  (condition-case err
      (funcall (agent-workflow--merging-callback merging)
               (append result (list :branch (agent-workflow--merging-branch merging)
                                    :into (agent-workflow--merging-main merging))))
    (error (message "Agent workflow: after the merge of %s: %s" (agent-workflow--merging-branch merging)
                    (error-message-string err)))))

;; ====== TRIED ======

(defun agent-workflow--merge-commit (branch)
  "The commit BRANCH is at, in `default-directory'; an error if there's none."
  (or (car (agent-workflow--git-lines "rev-parse" "--verify" "--quiet" (format "refs/heads/%s^{commit}" branch)))
      (agent-workflow--refuse "no branch %s in %s" branch (abbreviate-file-name default-directory))))

(defun agent-workflow--merge-files (&rest args)
  "The files git prints for ARGS, its -z given, in `default-directory'.
Their names as they are, never quoted; an error if it fails."
  (pcase-let ((`(,status . ,output) (agent-workflow--git-call args)))
    (unless (eql status 0)
      (agent-workflow--refuse "git %s failed" (car args)))
    (split-string output "\0" t)))

(defun agent-workflow--merge-begin (merging)
  "MERGING tried, on the main branch as it is now:
what's left of one cut off removed first."
  (agent-workflow--merge-clean
   merging (lambda () (agent-workflow--merge-later merging (lambda () (agent-workflow--merge-look merging))))))

(defun agent-workflow--merge-look (merging)
  "Whether MERGING has something to merge, and may: then it's tried."
  (let* ((default-directory (agent-workflow--merging-project merging))
         (main (agent-workflow-main-branch default-directory))
         (base (agent-workflow--merge-commit main))
         (head (agent-workflow--merge-commit (agent-workflow--merging-branch merging)))
         (changed nil))
    (setf (agent-workflow--merging-main merging) main
          (agent-workflow--merging-base merging) base)
    (cond
     ((agent-workflow--git-p "merge-base" "--is-ancestor" head base)
      (agent-workflow--merge-end merging (list :result 'nothing)))
     ;; A file moved out of there is one changed too: no renames.
     ((and (not (agent-workflow--merging-go merging))
           (setq changed (seq-filter (lambda (file) (string-prefix-p ".agent-workflow/" file t))
                                     (agent-workflow--merge-files "diff" "--name-only" "--no-renames" "-z"
                                                                  (concat base "..." head)))))
      (agent-workflow--merge-end merging (list :result 'needs-go :files changed)))
     (t
      (agent-workflow--keep-out-of-git default-directory)
      (let ((args (list "worktree" "add" "--force" "--force" "--detach"
                        (directory-file-name (agent-workflow--merge-directory merging)) base)))
        (agent-workflow--merge-git merging default-directory args
                                   (lambda (status output)
                                     (unless (eql status 0) (agent-workflow--merge-refuse args output))
                                     (agent-workflow--merge-tried merging head))))))))

(defun agent-workflow--merge-tried (merging head)
  "HEAD, MERGING's branch's commit, merged in its worktree."
  (let ((default-directory (agent-workflow--merge-directory merging)))
    (agent-workflow--merge-git
     merging default-directory
     (list "-c" "user.name=agent workflow" "-c" "user.email=agent-workflow@localhost"
           "merge" "--no-ff" "--no-edit" "-m" (agent-workflow--merging-message merging) head)
     (lambda (status output)
       (let ((default-directory (agent-workflow--merge-directory merging)))
         (if (eql status 0)
             (progn
               (setf (agent-workflow--merging-merged merging) (agent-workflow--git "rev-parse" "HEAD"))
               (if (agent-workflow--merging-suite merging)
                   (agent-workflow--merge-suite merging)
                 (agent-workflow--merge-land-cleaned merging)))
           (if-let* ((files (agent-workflow--merge-files "diff" "--name-only" "--diff-filter=U" "-z")))
               (agent-workflow--merge-end merging (list :result 'conflict :files files))
             ;; No conflict: a hook of the project's refused it, say.
             (agent-workflow--merge-refuse '("merge") output))))))))

(defun agent-workflow--merge-suite (merging)
  "MERGING's suite run on the merge as tried; passed, it lands."
  (let* ((place (funcall (agent-workflow--merging-place merging) merging))
         (log (plist-get place :log))
         (command (progn
                    (make-directory (plist-get place :directory) t)
                    (agent-workflow--script-file (agent-workflow--merging-project merging) (plist-get place :directory)
                                                 (agent-workflow--merging-suite merging) nil)))
         (script (car (last command)))
         (process
          (agent-workflow--process
           "agent-workflow-script" command
           :directory (agent-workflow--merge-directory merging)
           :environment (plist-get place :environment)
           :timeout (agent-workflow--merging-timeout merging)
           :on-end
           (lambda (status output)
             (setf (agent-workflow--merging-process merging) nil)
             ;; It goes on even if its log can't be written.
             (unwind-protect
                 (progn
                   (delete-file script)
                   (agent-workflow--log-write log output)
                   (funcall (agent-workflow--merging-on-event merging) 'suite-ended
                            (list :status status :output output :log log)))
               (agent-workflow--merge-later
                merging
                (lambda ()
                  (if (eql status 0)
                      (agent-workflow--merge-land-cleaned merging)
                    (agent-workflow--merge-end
                     merging (list :result 'suite-failed :status status :log log :output output))))))))))
    (process-put process 'agent-workflow-suite t)
    (setf (agent-workflow--merging-process merging) process)
    (funcall (agent-workflow--merging-on-event merging) 'suite-started (list :process process))))

;; ====== INTO THE MAIN BRANCH ======

(defun agent-workflow--merge-land-cleaned (merging)
  "MERGING's worktree removed, then the main branch moved to it."
  (agent-workflow--merge-clean
   merging (lambda () (agent-workflow--merge-later merging (lambda () (agent-workflow--merge-land merging))))))

(defun agent-workflow--merge-moved-p (merging)
  "Non-nil if the main branch isn't where MERGING was tried any more:
said, and MERGING tried again on it."
  (let* ((default-directory (agent-workflow--merging-project merging))
         (now (agent-workflow--merge-commit (agent-workflow--merging-main merging))))
    (unless (equal now (agent-workflow--merging-base merging))
      (funcall (agent-workflow--merging-on-event merging) 'moved
               (list :into (agent-workflow--merging-main merging) :from (agent-workflow--merging-base merging) :to now))
      (agent-workflow--merge-begin merging)
      t)))

(defun agent-workflow--merge-yours ()
  "The files changed in `default-directory', a checkout, not committed.
Those untracked too, a renamed one under both its names."
  (let ((entries (agent-workflow--merge-files "status" "--porcelain" "--untracked-files=all" "-z"))
        (files nil))
    (while entries
      (let ((entry (pop entries)))
        (push (substring entry 3) files)
        ;; Its old name: an entry of its own, after it.
        (when (string-match-p "\\`\\(?:[RC]\\|.[RC]\\)" entry)
          (push (pop entries) files))))
    (nreverse files)))

(defun agent-workflow--merge-land (merging)
  "The main branch moved to MERGING as it was tried, if it may."
  (let* ((project (agent-workflow--merging-project merging))
         (default-directory project)
         (main (agent-workflow--merging-main merging))
         (base (agent-workflow--merging-base merging))
         (merged (agent-workflow--merging-merged merging))
         (where (plist-get (seq-find (lambda (worktree) (equal (plist-get worktree :branch) main))
                                     (agent-workflow--worktrees project))
                           :dir)))
    (cond
     ((agent-workflow--merge-moved-p merging))
     ((not where)
      (condition-case err
          (progn
            ;; Only from where it was tried.
            (agent-workflow--git "update-ref"
                                 "-m" (format "agent workflow: merge %s" (agent-workflow--merging-branch merging))
                                 (concat "refs/heads/" main) merged base)
            (agent-workflow--merge-end merging (list :result 'merged :commit merged)))
        (user-error (unless (agent-workflow--merge-moved-p merging)
                      (signal (car err) (cdr err))))))
     ((not (equal (file-truename where) project))
      (agent-workflow--merge-end
       merging (list :result 'waiting
                     :why (format "%s is checked out in %s, not your checkout: merge it there, or check it out here"
                                  main (abbreviate-file-name where)))))
     (t
      (let* ((changed (agent-workflow--merge-files "diff" "--name-only" "--no-renames" "-z" base merged))
             (both (seq-filter (lambda (file) (member file changed)) (agent-workflow--merge-yours))))
        (if both
            (agent-workflow--merge-end
             merging (list :result 'waiting :files both
                           :why (format "your checkout has changes in %s: commit or stash them"
                                        (string-join both ", "))))
          (agent-workflow--merge-checkout merging)))))))

(defun agent-workflow--merge-checkout (merging)
  "Your checkout, on the main branch, moved forward to MERGING as tried.
Not stopped from here on, nor by Emacs quitting: half done, it would be
left so."
  (setf (agent-workflow--merging-state merging) 'landing)
  (add-hook 'kill-emacs-hook #'agent-workflow--merge-kill-emacs-h)
  (agent-workflow--merge-git
   merging (agent-workflow--merging-project merging)
   (list "merge" "--ff-only" (agent-workflow--merging-merged merging))
   (lambda (status output)
     (setf (agent-workflow--merging-state merging) 'going)
     (cond ((eql status 0)
            (agent-workflow--merge-end merging (list :result 'merged :commit (agent-workflow--merging-merged merging))))
           ((agent-workflow--merge-moved-p merging))
           (t (agent-workflow--merge-refuse '("merge") output))))))

(defun agent-workflow--merge-kill-emacs-h ()
  "As Emacs quits: a merge moving your checkout waited for, 10 s at most.
On `kill-emacs-hook' once one has."
  (let ((end (+ (float-time) 10)))
    (while (and (< (float-time) end)
                (seq-some (lambda (merging)
                            (and (eq (agent-workflow--merging-state merging) 'landing)
                                 (agent-workflow--merging-process merging)))
                          agent-workflow--merges))
      (accept-process-output nil 0.05))))

(provide 'agent-workflow-merge)

;;; agent-workflow-merge.el ends here
