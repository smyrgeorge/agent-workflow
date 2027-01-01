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
;; Emacs waits on none of it, neither what may take long (a worktree made, the
;; merge, the suite) nor a quick question to git: each is a process, the next
;; thing done once it ends.  One merge at a time in a project: the others wait
;; their turn, in order.  A merge ends once, its worktree gone by then, with
;; one result.
;;
;; Several repositories' branches merge as one, all or none
;; (`agent-workflow-merge-branches'), each tried as above:
;;
;; 1. They begin together, once each is the next in its repository.  Asked
;;    for at once, they're in the same order in every one's queue: two such
;;    merges never wait for each other.
;; 2. Tried and tested side by side, in a worktree each.  One that passed
;;    waits for the others.  One that can't be merged, or you stopping it:
;;    the others are stopped, and none lands.
;; 3. All passed: each is looked at before any lands.  A file of yours in the
;;    way of one: none lands.  A main branch that moved: that one is tried
;;    and tested again, then all are looked at again.
;; 4. They land one after another, in the order given.  Git moves one
;;    repository's branch at a time: if one can't land after another did,
;;    what landed stays, those after it don't land, and the result says so.
;;    Called again, those merged have nothing to merge, and the rest merge.
;;
;; Several branches of one repository merge as one, all or none, with one run
;; of the suite (`agent-workflow-merge-batch'):
;;
;; 1. Each in turn, in the order given, in one worktree, a merge commit each.
;; 2. One that can't be (a conflict, files that need your go, a file of yours
;;    in its way): it's taken back, and the rest tried without it.  So all
;;    that can't are found at once, and it ends there: no suite, none lands.
;; 3. The suite runs once, on the last merge; then the main branch moves to it,
;;    as to one merge, tried again if it moved meanwhile.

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
  place        ; called with it before its suite starts: (:directory :log :environment :grace);
               ; it only reads, and may be called again (`agent-workflow--merge-read')
  on-event     ; called with suite-started, suite-ended or moved, and a plist
  callback     ; called with its result
  (state 'queued) ; queued, going, landing (the main branch moving), ending
  stopped      ; non-nil: you stopped it
  process      ; what stopping it stops: its suite, or git in its worktree
  main         ; the main branch
  base         ; its commit the merge is tried on
  merged)      ; the merge as tried, a commit

(cl-defstruct (agent-workflow--merging-member (:include agent-workflow--merging)
                                              (:constructor agent-workflow--merging-member-make) (:copier nil))
  "One repository's merge of several made as one.
Its state may be ready too (it passed, its worktree gone: it waits for the
others), and over."
  group        ; the `agent-workflow--merging-group' it's in
  result)      ; its own result, once it has one

(cl-defstruct (agent-workflow--merging-group (:constructor agent-workflow--merging-group-make) (:copier nil))
  "Several repositories' merges made as one, all or none, until it's over."
  members      ; its `agent-workflow--merging-member's, in the order they land
  callback     ; called with its result
  (state 'queued) ; queued, going, landing (one after another), ending
  stopped      ; non-nil: you stopped it
  cause)       ; the member that keeps the others from landing

(defvar agent-workflow--merges nil
  "The merges not over, in the order they were asked for.
Those made as one are each here, one after another.")

(cl-defstruct (agent-workflow--merging-batch (:include agent-workflow--merging)
                                             (:constructor agent-workflow--merging-batch-make) (:copier nil))
  "Several branches merged into one repository, all or none, its suite run once.
Its `branch' is theirs, in words; its `merged', the last one's merge."
  entries)     ; its `agent-workflow--merging-entry's, in the order they merge

(cl-defstruct (agent-workflow--merging-entry (:constructor agent-workflow--merging-entry-make) (:copier nil))
  "One branch of a batch, as it was tried last."
  branch
  message      ; its commit's
  go           ; non-nil: you agreed to it changing .agent-workflow/
  head         ; the commit it's at
  merged       ; its merge, a commit, once tried
  files        ; the files that merge changes
  empty        ; non-nil: an earlier branch has all of it, so it has no merge
  result)      ; why it can't be merged, or nothing: its own result; nil: it can

;; ====== ASKED FOR, STOPPED ======

(cl-defun agent-workflow-merge-branch (project branch callback
                                               &key suite name message go environment log timeout grace)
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
to it changing .agent-workflow/.  SUITE has BRANCH, BRANCHES (the same),
MAIN, MAIN_BRANCH and WORKTREE in its environment, and ENVIRONMENT's
\(\"NAME=VALUE\"...); its output goes to LOG, a file, and it's stopped after
TIMEOUT seconds
\(default: `agent-workflow-script-timeout').  Stopping the merge kills it at
once, or, with GRACE, tells it to end (SIGTERM) and kills it only GRACE
seconds later: for one that has something to stop elsewhere.  Return the
merge, for `agent-workflow-merge-stop'.

  (agent-workflow-merge-branch \"~/project/\" \"fix/lexer\"
                               (lambda (result) (message \"%S\" result))
                               :suite \"make test\")"
  (agent-workflow--merge-start
   :project project :branch branch :name name :suite suite :message message :go go
   :timeout (or timeout agent-workflow-script-timeout)
   :callback callback
   :place (agent-workflow--merge-place environment (and log (expand-file-name log)) grace)))

(cl-defun agent-workflow-merge-batch (project branches callback &key suite name environment log timeout grace)
  "Merge several BRANCHES into PROJECT's main branch, with one run of SUITE.
BRANCHES is a list of plists, each a `:branch', and its own `:name',
`:message' and `:go', as `agent-workflow-merge-branch' takes them.  Each is
merged in turn, in the order given, in one worktree, with a merge commit of
its own; SUITE runs once, on the last; then the main branch moves forward to
it, all of them in it, or it doesn't move.

Return at once: CALLBACK is called later, once, with a plist.  `:merges' is
each branch's own result, in the order given, as
`agent-workflow-merge-branch' gives it.  `:into' is the main branch, and
`:result' the whole's:

  merged   every branch is in the main branch now: `:commit', the last merge
  nothing  every one was already
  conflict, needs-go, waiting or broken
           `:branch', the first that can't be merged, with all its result
           has.  Each that can't is in `:merges': they're looked for
           together, before SUITE runs, and none landed
  suite-failed, stopped or broken
           the whole's, with no `:branch': none landed

In `:merges', a conflict may have `:with', the branches merged before it: it
may conflict with one of them, not with the main branch.  None: it's with
the main branch.  A result may be one more, held, with its `:why': the
branch didn't land, as the whole didn't.

NAME names the worktree, and the log (default: the first branch's).  SUITE,
ENVIRONMENT, LOG, TIMEOUT and GRACE are as `agent-workflow-merge-branch'
takes them; but for several branches SUITE has no BRANCH in its environment,
only BRANCHES, those it tests, one a line.  Return the merge, for
`agent-workflow-merge-stop'.

  (agent-workflow-merge-batch
   \"~/project/\" \='((:branch \"fix/lexer\") (:branch \"feat/pane\"))
   (lambda (result) (message \"%S\" (plist-get result :result)))
   :suite \"make test\")"
  (unless branches
    (agent-workflow--refuse "a batch needs a branch"))
  (let ((entries (mapcar (lambda (branch) (apply #'agent-workflow--merge-entry branch)) branches)))
    (agent-workflow--merge-queue
     (agent-workflow--merge-make
      #'agent-workflow--merging-batch-make
      :project project :entries entries :suite suite :callback callback
      :branch (mapconcat #'agent-workflow--merging-entry-branch entries ", ")
      :name (or name (plist-get (car branches) :name) (plist-get (car branches) :branch))
      :timeout (or timeout agent-workflow-script-timeout)
      :place (agent-workflow--merge-place environment (and log (expand-file-name log)) grace)))))

(cl-defun agent-workflow--merge-entry (&key branch name message go)
  "A branch of a batch, not tried yet.
BRANCH, NAME, MESSAGE and GO: as `agent-workflow-merge-branch' takes them."
  (unless branch
    (agent-workflow--refuse "a batch's branch needs its :branch"))
  (agent-workflow--merging-entry-make :branch branch :go go
                                      :message (or message (agent-workflow--merge-message branch (or name branch)))))

(defun agent-workflow-merge-branches (merges callback)
  "Merge several repositories' branches as one: all of them, or none.
MERGES is a list of plists, each a repository's folder (`:project'), its
`:branch', its own `:suite' or none, and any other key that
`agent-workflow-merge-branch' takes.  Each is tried and tested as that
does, side by side; once all pass, they land one after another, in the
order given.  One that can't be merged: none lands.

Return at once: CALLBACK is called later, once, with a plist.  `:merges' is
each repository's own result, in the order given: its `:project', and what
`agent-workflow-merge-branch' gives.  `:result' is the whole's:

  merged   every branch is in its main branch now
  nothing  every one was already
  partly   some landed, then the one of `:project' couldn't: something
           changed in between.  What landed stays: call it again for the rest
  stopped  you stopped it: none landed
  another  what kept them from landing, none did: the result of the one of
           `:project', with all it has (conflict and its `:files'...)

In `:merges', a result may be two more:

  held     `:why': it didn't land because another couldn't
  moved    `:why': its main branch moved after another landed

It begins once it's the next merge in every one of its repositories.
Whatever the result is, its worktrees are gone.  An error if MERGES names a
repository twice.  Return the merge, for `agent-workflow-merge-stop'.

  (agent-workflow-merge-branches
   \\='((:project \"~/lib/\" :branch \"fix/lexer\" :suite \"make test\")
     (:project \"~/project/\" :branch \"fix/lexer\"))
   (lambda (result) (message \"%S\" (plist-get result :result))))"
  (let* ((group (agent-workflow--merging-group-make :callback callback))
         (members (mapcar (lambda (merge) (apply #'agent-workflow--merge-member group merge)) merges))
         (projects (mapcar #'agent-workflow--merging-project members)))
    (when-let* ((twice (seq-find (lambda (project) (cdr (seq-filter (apply-partially #'equal project) projects)))
                                 projects)))
      (agent-workflow--refuse "%s twice: one merge in a repository" (abbreviate-file-name twice)))
    (setf (agent-workflow--merging-group-members group) members)
    (if (not members)
        (run-at-time 0 nil #'agent-workflow--merge-group-over group)
      ;; All at once: in the same order in every repository.
      (setq agent-workflow--merges (append agent-workflow--merges members))
      (agent-workflow--merge-advance (car projects)))
    group))

(cl-defun agent-workflow--merge-member (group &key project branch suite name message go environment log timeout grace)
  "A merge of GROUP, not begun.
PROJECT, BRANCH, SUITE, NAME, MESSAGE, GO, ENVIRONMENT, LOG, TIMEOUT and
GRACE: as `agent-workflow-merge-branch' takes them."
  (unless (and project branch)
    (agent-workflow--refuse "a merge needs its :project and its :branch"))
  (agent-workflow--merge-make
   #'agent-workflow--merging-member-make
   :group group :project project :branch branch :name name :suite suite :message message :go go
   :timeout (or timeout agent-workflow-script-timeout)
   :place (agent-workflow--merge-place environment (and log (expand-file-name log)) grace)))

(defun agent-workflow--merge-place (environment log &optional grace)
  "Where a merge's suite writes, and its environment: a merging's place.
ENVIRONMENT, LOG and GRACE are what the caller gave, or nil."
  (lambda (merging)
    (let ((directory (expand-file-name (concat agent-workflow-local-directory "/merges/")
                                       (agent-workflow--merging-project merging))))
      (list :directory directory
            :grace grace
            :log (or log
                     (expand-file-name (concat (agent-workflow--merging-name merging) ".log") directory))
            :environment
            (append environment
                    (agent-workflow--merge-branches-told merging)
                    (list (concat "MAIN=" (directory-file-name (agent-workflow--merging-project merging)))
                          (concat "MAIN_BRANCH=" (agent-workflow--merging-main merging))
                          (concat "WORKTREE="
                                  (directory-file-name (agent-workflow--merge-directory merging)))))))))

(defun agent-workflow--merge-branches-told (merging)
  "What says, in its suite's environment, which branches MERGING merges.
BRANCHES, one a line, and BRANCH, unless several were asked for: then it's
unset, even if Emacs's environment has one, as a suite would take it for all."
  (if (not (agent-workflow--merging-batch-p merging))
      (list (concat "BRANCH=" (agent-workflow--merging-branch merging))
            (concat "BRANCHES=" (agent-workflow--merging-branch merging)))
    (let ((entries (agent-workflow--merging-batch-entries merging)))
      ;; A name with no "=" unsets it (`agent-workflow--process-environment').
      (list (if (cdr entries) "BRANCH" (concat "BRANCH=" (agent-workflow--merging-entry-branch (car entries))))
            (concat "BRANCHES=" (mapconcat #'agent-workflow--merging-entry-branch
                                           (seq-remove #'agent-workflow--merging-entry-result entries) "\n"))))))

(defun agent-workflow-merge-stop (merging)
  "Stop MERGING, a merge that `agent-workflow-merge-branch' returned.
Or one that `agent-workflow-merge-batch' or `agent-workflow-merge-branches'
did, stopped as a whole.  Its result
is then stopped, once its worktree is gone.  Return non-nil; nil if it's
too late: it's over, or the main branch is moving to it (the first of
several is), never left half merged."
  (cond
   ((agent-workflow--merging-group-p merging) (agent-workflow--merge-group-stop merging))
   ((memq (agent-workflow--merging-state merging) '(queued going))
    (if (eq (agent-workflow--merging-state merging) 'going)
        (agent-workflow--merge-interrupt merging)
      (setf (agent-workflow--merging-stopped merging) t
            (agent-workflow--merging-state merging) 'ending)
      (run-at-time 0 nil #'agent-workflow--merge-over merging (agent-workflow--merge-stopped)))
    t)))

(defun agent-workflow--merge-interrupt (merging)
  "MERGING, going, stopped: it ends once what it runs has."
  (setf (agent-workflow--merging-stopped merging) t)
  (when-let* ((process (agent-workflow--merging-process merging)))
    ;; Git interrupted, not killed: it cleans up what it was making.
    (if (process-get process 'agent-workflow-suite)
        (agent-workflow--process-stop process (process-get process 'agent-workflow-grace))
      (interrupt-process process))))

(defun agent-workflow--merge-stopped ()
  "The result of a merge stopped."
  (list :result 'stopped :why "stopped"))

(cl-defun agent-workflow--merge-start (&rest args &key project &allow-other-keys)
  "A merge asked for, begun once those of its project before it are over.
ARGS: PROJECT, and the others `agent-workflow--merge-make' takes.  Return it."
  (agent-workflow--merge-queue
   (apply #'agent-workflow--merge-make #'agent-workflow--merging-make :project project args)))

(defun agent-workflow--merge-queue (merging)
  "MERGING the last of its project's merges, begun once it's the first.
Return it."
  (setq agent-workflow--merges (append agent-workflow--merges (list merging)))
  (agent-workflow--merge-advance (agent-workflow--merging-project merging))
  merging)

(cl-defun agent-workflow--merge-make (make &rest args &key project branch name message on-event &allow-other-keys)
  "A merge made with MAKE, its constructor, given ARGS, its slots.
PROJECT, BRANCH, NAME, MESSAGE and ON-EVENT are as the caller gave them,
those left out at their defaults: see `agent-workflow--merging'."
  (let ((name (or name branch)))
    (apply make
           :project (file-name-as-directory (file-truename (expand-file-name project)))
           :on-event (or on-event #'ignore)
           ;; A folder's name: feat/lexer, feat-lexer.
           :name (string-replace "/" "-" name)
           :message (or message (agent-workflow--merge-message branch name))
           ;; The first of a key given twice counts.
           args)))

(defun agent-workflow--merge-message (branch name)
  "The message of BRANCH's merge, called NAME: \"Merge fix/lexer (a1b)\"."
  (if (equal name branch) (format "Merge %s" branch)
    (format "Merge %s (%s)" branch name)))

(defun agent-workflow--merge-first (project)
  "PROJECT's first merge not over, or nil."
  (seq-find (lambda (merging) (equal (agent-workflow--merging-project merging) project))
            agent-workflow--merges))

(defun agent-workflow--merge-advance (project)
  "PROJECT's first merge begun, if it isn't.
One of several made as one: all of them, once each is its project's first."
  (when-let* ((merging (agent-workflow--merge-first project))
              ((eq (agent-workflow--merging-state merging) 'queued)))
    (if (not (agent-workflow--merging-member-p merging))
        (agent-workflow--merge-go merging)
      (let* ((group (agent-workflow--merging-member-group merging))
             (members (agent-workflow--merging-group-members group)))
        (when (and (eq (agent-workflow--merging-group-state group) 'queued)
                   (seq-every-p (lambda (member)
                                  (eq member (agent-workflow--merge-first (agent-workflow--merging-project member))))
                                members))
          (setf (agent-workflow--merging-group-state group) 'going)
          (mapc #'agent-workflow--merge-go members))))))

(defun agent-workflow--merge-go (merging)
  "MERGING, queued, begun soon."
  (setf (agent-workflow--merging-state merging) 'going)
  (agent-workflow--merge-later merging (lambda () (agent-workflow--merge-begin merging))))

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

(defun agent-workflow--merge-read (merging directory read then)
  "READ, a function asking git in DIRECTORY for MERGING, in the background:
THEN called with what it returns (`agent-workflow--git-later'), an error of
READ's MERGING's.  MERGING stopped meanwhile: git is asked nothing more."
  (let ((default-directory directory))
    (agent-workflow--git-later
     (lambda ()
       (unless (agent-workflow--merging-stopped merging)
         (condition-case err
             (list :read (funcall read))
           (error (list :error err)))))
     (lambda (answer)
       (agent-workflow--merge-later
        merging (lambda ()
                  (pcase answer
                    (`(:error ,err) (signal (car err) (cdr err)))
                    (`(:read ,value) (funcall then value)))))))))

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
         ;; Whatever git ends with, or if it can't start: on to the next.
         (worktree (lambda (args next)
                     (condition-case nil
                         (agent-workflow--process "agent-workflow-merge" (append '("git" "worktree") args)
                                                  :directory (agent-workflow--merging-project merging)
                                                  :on-end (lambda (&rest _) (run-at-time 0 nil next)))
                       (error (funcall next))))))
    (if (not (file-exists-p directory))
        (funcall then)
      (funcall worktree (list "remove" "--force" "--force" (directory-file-name directory))
               (lambda ()
                 (condition-case err
                     ;; Not one git knows, or not wholly removed.
                     (when (file-exists-p directory) (delete-directory directory t))
                   (error (message "Agent workflow: removing %s: %s" directory (error-message-string err))))
                 (funcall worktree '("prune") then))))))

(defun agent-workflow--merge-end (merging result)
  "MERGING ends with RESULT, its worktree removed first."
  (setf (agent-workflow--merging-state merging) 'ending)
  (agent-workflow--merge-clean merging (lambda () (agent-workflow--merge-over merging result))))

(defun agent-workflow--merge-over (merging result)
  "MERGING is over: its project's next begun, its callback given RESULT.
One of several made as one: what becomes of the others."
  (if (agent-workflow--merging-member-p merging)
      (agent-workflow--merge-member-over merging result)
    (setq agent-workflow--merges (delq merging agent-workflow--merges))
    (agent-workflow--merge-advance (agent-workflow--merging-project merging))
    (agent-workflow--merge-call (agent-workflow--merging-callback merging)
                                (agent-workflow--merge-result merging result)
                                (agent-workflow--merging-branch merging))))

(defun agent-workflow--merge-result (merging result)
  "RESULT, MERGING's, with what it merges into what."
  (if (agent-workflow--merging-batch-p merging)
      (agent-workflow--merge-batch-result merging result)
    (append result (list :branch (agent-workflow--merging-branch merging)
                         :into (agent-workflow--merging-main merging)))))

(defun agent-workflow--merge-call (callback result what)
  "CALLBACK given RESULT, of the merge of WHAT; an error of its own is said."
  (condition-case err
      (funcall callback result)
    (error (message "Agent workflow: after the merge of %s: %s" what (error-message-string err)))))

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
   merging (lambda ()
             (agent-workflow--merge-later
              merging (lambda ()
                        (if (agent-workflow--merging-batch-p merging) (agent-workflow--merge-batch-look merging)
                          (agent-workflow--merge-look merging)))))))

(defun agent-workflow--merge-look (merging)
  "Whether MERGING has something to merge, and may: then it's tried."
  (let ((project (agent-workflow--merging-project merging)))
    (agent-workflow--merge-read
     merging project (lambda () (agent-workflow--merge-looked merging))
     (pcase-lambda (`(,main ,base ,head ,result ,exclude))
       (setf (agent-workflow--merging-main merging) main
             (agent-workflow--merging-base merging) base)
       (if result
           (agent-workflow--merge-end merging result)
         (agent-workflow--merge-worktree merging exclude (lambda () (agent-workflow--merge-tried merging head))))))))

(defun agent-workflow--merge-worktree (merging exclude then)
  "MERGING's worktree made, at the commit it's tried on; then THEN.
EXCLUDE: the file to keep it out of git with, or nil, it is already."
  (when exclude (agent-workflow--exclude exclude))
  (let ((args (list "worktree" "add" "--force" "--force" "--detach"
                    (directory-file-name (agent-workflow--merge-directory merging)) (agent-workflow--merging-base merging))))
    (agent-workflow--merge-git merging (agent-workflow--merging-project merging) args
                               (lambda (status output)
                                 (unless (eql status 0) (agent-workflow--merge-refuse args output))
                                 (funcall then)))))

(defun agent-workflow--merge-looked (merging)
  "What git says of MERGING before it's tried: (MAIN BASE HEAD RESULT EXCLUDE).
MAIN is the main branch, BASE its commit, HEAD MERGING's branch's.  RESULT
is MERGING's if it isn't to be tried, else nil; EXCLUDE is then the file to
keep its worktree out of git with, if it isn't."
  (let* ((project (agent-workflow--merging-project merging))
         (main (agent-workflow-main-branch project))
         (base (agent-workflow--merge-commit main))
         (looked (agent-workflow--merge-look-at (agent-workflow--merging-branch merging)
                                                (agent-workflow--merging-go merging) base)))
    (list main base (car looked) (cdr looked) (unless (cdr looked) (agent-workflow--exclude-file project)))))

(defun agent-workflow--merge-look-at (branch go base)
  "What git says of BRANCH before it's merged with the commit BASE.
\(HEAD . RESULT): its commit, and its result if it isn't to be tried, else
nil.  GO non-nil: you agreed to it changing .agent-workflow/."
  (let ((head (agent-workflow--merge-commit branch)))
    (cons head
          (if (agent-workflow--git-p "merge-base" "--is-ancestor" head base)
              (list :result 'nothing)
            (when-let* (((not go))
                        ;; A file moved out of there is one changed too: no renames.
                        (changed (seq-filter (lambda (file) (string-prefix-p ".agent-workflow/" file t))
                                             (agent-workflow--merge-files "diff" "--name-only" "--no-renames" "-z"
                                                                          (concat base "..." head)))))
              (list :result 'needs-go :files changed))))))

(defun agent-workflow--merge-head (merging message head then)
  "The commit HEAD merged in MERGING's worktree, in a commit with MESSAGE.
THEN called with git's exit status and its output."
  (let ((directory (agent-workflow--merge-directory merging)))
    (agent-workflow--merge-read
     merging directory #'agent-workflow--git-identity
     (lambda (identity)
       (agent-workflow--merge-git
        merging directory (append identity (list "merge" "--no-ff" "--no-edit" "-m" message head)) then)))))

(defun agent-workflow--merge-tried (merging head)
  "HEAD, MERGING's branch's commit, merged in its worktree."
  (let ((directory (agent-workflow--merge-directory merging)))
    (agent-workflow--merge-head
     merging (agent-workflow--merging-message merging) head
     (lambda (status output)
       (if (eql status 0)
           (agent-workflow--merge-read
            merging directory (lambda () (agent-workflow--git "rev-parse" "HEAD"))
            (lambda (merged)
              (setf (agent-workflow--merging-merged merging) merged)
              (agent-workflow--merge-test merging)))
         (agent-workflow--merge-read
          merging directory #'agent-workflow--merge-conflicts
          (lambda (files)
            ;; No conflict: a hook of the project's refused it, say.
            (unless files (agent-workflow--merge-refuse '("merge") output))
            (agent-workflow--merge-end merging (list :result 'conflict :files files)))))))))

(defun agent-workflow--merge-conflicts ()
  "The files in conflict in `default-directory', a worktree."
  (agent-workflow--merge-files "diff" "--name-only" "--diff-filter=U" "-z"))

(defun agent-workflow--merge-test (merging)
  "MERGING's suite, if it has one, run on the merge as tried; then it lands."
  (if (not (agent-workflow--merging-suite merging))
      (agent-workflow--merge-land-cleaned merging)
    ;; A run's asks git for its environment.
    (agent-workflow--merge-read
     merging (agent-workflow--merging-project merging)
     (lambda () (funcall (agent-workflow--merging-place merging) merging))
     (lambda (place) (agent-workflow--merge-suite merging place)))))

(defun agent-workflow--merge-suite (merging place)
  "MERGING's suite run on the merge as tried; passed, it lands.
PLACE: where it writes, and its environment (`agent-workflow--merging')."
  (let* ((log (plist-get place :log))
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
    (process-put process 'agent-workflow-grace (plist-get place :grace))
    (setf (agent-workflow--merging-process merging) process)
    (funcall (agent-workflow--merging-on-event merging) 'suite-started (list :process process))))

;; ====== INTO THE MAIN BRANCH ======

(defun agent-workflow--merge-land-cleaned (merging)
  "MERGING's worktree removed, then the main branch moved to it.
One of several made as one: once the others passed too."
  (agent-workflow--merge-clean
   merging (lambda ()
             (agent-workflow--merge-later
              merging (lambda ()
                        (if (not (agent-workflow--merging-member-p merging))
                            (agent-workflow--merge-land merging)
                          (setf (agent-workflow--merging-state merging) 'ready)
                          (agent-workflow--merge-group-next (agent-workflow--merging-member-group merging))))))))

(defun agent-workflow--merge-moved-p (merging)
  "Non-nil if the main branch isn't where MERGING was tried any more.
It's then the commit it's at.  It only reads (`agent-workflow--merge-read')."
  (let* ((default-directory (agent-workflow--merging-project merging))
         (now (agent-workflow--merge-commit (agent-workflow--merging-main merging))))
    (unless (equal now (agent-workflow--merging-base merging)) now)))

(defun agent-workflow--merge-again (merging now)
  "MERGING tried again on the main branch, moved to the commit NOW: said.
But one of several made as one ends, if another landed already: they'd wait
half merged while its suite runs."
  (let ((group (and (agent-workflow--merging-member-p merging) (agent-workflow--merging-member-group merging))))
    (if (and group (agent-workflow--merge-group-landed-p group))
        (agent-workflow--merge-end
         merging (list :result 'moved
                       :why (format "%s moved after another repository's merge landed: merge it again"
                                    (agent-workflow--merging-main merging))))
      (when group (setf (agent-workflow--merging-group-state group) 'going))
      (setf (agent-workflow--merging-state merging) 'going)
      (funcall (agent-workflow--merging-on-event merging) 'moved
               (list :into (agent-workflow--merging-main merging) :from (agent-workflow--merging-base merging) :to now))
      (agent-workflow--merge-begin merging))))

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

(defun agent-workflow--merge-way (merging)
  "How the main branch can move to MERGING as it was tried, as things are.
Nothing is changed: it only reads (`agent-workflow--merge-read').  One of:

  (moved COMMIT)  it can't: it's at COMMIT now, not where MERGING was tried
  (branch)        the branch alone, checked out nowhere
  (checkout)      your checkout, on it
  (:result ...)   it can't: MERGING's result"
  (let* ((project (agent-workflow--merging-project merging))
         (default-directory project)
         (main (agent-workflow--merging-main merging)))
    (if-let* ((now (agent-workflow--merge-moved-p merging)))
        (list 'moved now)
      ;; Read last: moving the branch alone, git guards only where it's at, not
      ;; that it's checked out meanwhile.
      (let ((where (plist-get (seq-find (lambda (worktree) (equal (plist-get worktree :branch) main))
                                        (agent-workflow--worktrees project))
                              :dir)))
        (cond
         ((not where) (list 'branch))
         ((not (equal (file-truename where) project))
          (list :result 'waiting
                :why (format "%s is checked out in %s, not your checkout: merge it there, or check it out here"
                             main (abbreviate-file-name where))))
         (t
          (let* ((changed (agent-workflow--merge-files "diff" "--name-only" "--no-renames" "-z"
                                                       (agent-workflow--merging-base merging)
                                                       (agent-workflow--merging-merged merging)))
                 (both (seq-filter (lambda (file) (member file changed)) (agent-workflow--merge-yours))))
            (if both
                (agent-workflow--merge-waits both)
              (list 'checkout)))))))))

(defun agent-workflow--merge-waits (files)
  "The result of a merge that FILES, changed in your checkout, are in the way of."
  (list :result 'waiting :files files
        :why (format "your checkout has changes in %s: commit or stash them" (string-join files ", "))))

(defun agent-workflow--merge-land (merging)
  "The main branch moved to MERGING as it was tried, if it may."
  (agent-workflow--merge-read
   merging (agent-workflow--merging-project merging) (lambda () (agent-workflow--merge-way merging))
   (lambda (way)
     (let ((merged (agent-workflow--merging-merged merging)))
       (pcase way
         (`(moved ,now) (agent-workflow--merge-again merging now))
         ;; Only from where it was tried.
         ('(branch) (agent-workflow--merge-move
                     merging (list "update-ref"
                                   "-m" (format "agent workflow: merge %s" (agent-workflow--merging-branch merging))
                                   (concat "refs/heads/" (agent-workflow--merging-main merging))
                                   merged (agent-workflow--merging-base merging))))
         ('(checkout) (agent-workflow--merge-move merging (list "merge" "--ff-only" merged)))
         ((guard (agent-workflow--merging-batch-p merging)) (agent-workflow--merge-batch-waits merging way))
         (result (agent-workflow--merge-end merging result)))))))

(defun agent-workflow--merge-move (merging args)
  "The main branch moved forward to MERGING as tried, by git run with ARGS.
In your checkout, or it alone.  Not stopped from here on, nor by Emacs
quitting: half done, it would be left so."
  (setf (agent-workflow--merging-state merging) 'landing)
  (add-hook 'kill-emacs-hook #'agent-workflow--merge-kill-emacs-h)
  (agent-workflow--merge-git
   merging (agent-workflow--merging-project merging) args
   (lambda (status output)
     (setf (agent-workflow--merging-state merging) 'going)
     (if (eql status 0)
         (agent-workflow--merge-end merging (list :result 'merged :commit (agent-workflow--merging-merged merging)))
       (agent-workflow--merge-read
        merging (agent-workflow--merging-project merging) (lambda () (agent-workflow--merge-moved-p merging))
        (lambda (now)
          (unless now (agent-workflow--merge-refuse args output))
          (agent-workflow--merge-again merging now)))))))

(defun agent-workflow--merge-kill-emacs-h ()
  "As Emacs quits: a merge moving its main branch waited for, 10 s at most.
Several made as one: until the last landed.  On `kill-emacs-hook' once one
has."
  (let ((end (+ (float-time) 10)))
    (while (and (< (float-time) end)
                (seq-some (lambda (merging)
                            (or (and (eq (agent-workflow--merging-state merging) 'landing)
                                     (agent-workflow--merging-process merging))
                                (and (agent-workflow--merging-member-p merging)
                                     (eq (agent-workflow--merging-group-state
                                          (agent-workflow--merging-member-group merging))
                                         'landing))))
                          agent-workflow--merges))
      (accept-process-output nil 0.05))))

;; ====== SEVERAL BRANCHES, ONE SUITE ======

(defun agent-workflow--merge-batch-look (batch)
  "Which of BATCH's branches have something to merge, and may: they're tried.
What's wrong with one alone, not there, say, is its own result."
  (let ((project (agent-workflow--merging-project batch))
        (entries (agent-workflow--merging-batch-entries batch)))
    (agent-workflow--merge-read
     batch project
     (lambda ()
       (let* ((main (agent-workflow-main-branch project))
              (base (agent-workflow--merge-commit main)))
         (list main base
               (mapcar (lambda (entry)
                         (condition-case err
                             (agent-workflow--merge-look-at (agent-workflow--merging-entry-branch entry)
                                                            (agent-workflow--merging-entry-go entry) base)
                           (error (list nil :result 'broken :why (error-message-string err)))))
                       entries)
               (agent-workflow--exclude-file project))))
     (pcase-lambda (`(,main ,base ,looked ,exclude))
       (setf (agent-workflow--merging-main batch) main
             (agent-workflow--merging-base batch) base)
       (cl-loop for entry in entries for (head . result) in looked
                do (setf (agent-workflow--merging-entry-head entry) head
                         (agent-workflow--merging-entry-result entry) result
                         (agent-workflow--merging-entry-merged entry) nil
                         (agent-workflow--merging-entry-files entry) nil
                         (agent-workflow--merging-entry-empty entry) nil))
       (if-let* ((those (seq-remove #'agent-workflow--merging-entry-result entries)))
           (agent-workflow--merge-worktree batch exclude (lambda () (agent-workflow--merge-batch-try batch base those)))
         (agent-workflow--merge-batch-refuse batch))))))

(defun agent-workflow--merge-batch-try (batch from entries)
  "ENTRIES, those of BATCH left, merged one after another in its worktree.
FROM: the commit it's at.  One that can't be is taken back, its result why,
and the next is merged without it."
  (if (not entries) (agent-workflow--merge-batch-tried batch from)
    (let ((directory (agent-workflow--merge-directory batch))
          (entry (car entries)))
      (agent-workflow--merge-head
       batch (agent-workflow--merging-entry-message entry) (agent-workflow--merging-entry-head entry)
       (lambda (status output)
         (if (eql status 0)
             (agent-workflow--merge-read
              batch directory
              (lambda ()
                (let ((merged (agent-workflow--git "rev-parse" "HEAD")))
                  (cons merged (agent-workflow--merge-files "diff" "--name-only" "--no-renames" "-z" from merged))))
              (pcase-lambda (`(,merged . ,files))
                (setf (agent-workflow--merging-entry-merged entry) merged
                      (agent-workflow--merging-entry-files entry) files
                      ;; Git made no commit: one before it has all of it.
                      (agent-workflow--merging-entry-empty entry) (equal merged from))
                (agent-workflow--merge-batch-try batch merged (cdr entries))))
           (agent-workflow--merge-read
            batch directory #'agent-workflow--merge-conflicts
            (lambda (files)
              (setf (agent-workflow--merging-entry-result entry)
                    (if (not files)
                        ;; No conflict: a hook of the project's refused it, say.
                        (list :result 'broken :why (format "git merge: %s" (string-trim output)))
                      (append (list :result 'conflict :files files)
                              (when-let* ((with (agent-workflow--merge-batch-made batch)))
                                (list :with (mapcar #'agent-workflow--merging-entry-branch with))))))
              (let ((args (list "reset" "--quiet" "--hard" from)))
                (agent-workflow--merge-git
                 batch directory args
                 (lambda (status output)
                   (unless (eql status 0) (agent-workflow--merge-refuse args output))
                   (agent-workflow--merge-batch-try batch from (cdr entries)))))))))))))

(defun agent-workflow--merge-batch-made (batch)
  "The branches of BATCH that have a merge in its worktree."
  (seq-filter (lambda (entry) (and (agent-workflow--merging-entry-merged entry) (not (agent-workflow--merging-entry-empty entry))))
              (agent-workflow--merging-batch-entries batch)))

(defun agent-workflow--merge-batch-tried (batch merged)
  "BATCH's branches are tried, the last merge the commit MERGED.
What of yours is in their way is looked for before its suite runs: a branch
that can't be merged ends it here."
  (setf (agent-workflow--merging-merged batch) merged)
  (if (not (agent-workflow--merge-batch-made batch))
      (agent-workflow--merge-batch-refuse batch)
    (agent-workflow--merge-read
     batch (agent-workflow--merging-project batch) (lambda () (agent-workflow--merge-way batch))
     (lambda (way)
       (pcase way
         (`(moved ,now) (agent-workflow--merge-again batch now))
         ((or '(branch) '(checkout))
          (if (agent-workflow--merge-batch-refused batch) (agent-workflow--merge-batch-refuse batch)
            (agent-workflow--merge-test batch)))
         (result (agent-workflow--merge-batch-waits batch result)))))))

(defun agent-workflow--merge-batch-refused (batch)
  "The branches of BATCH that can't be merged."
  (seq-filter (lambda (entry) (not (memq (plist-get (agent-workflow--merging-entry-result entry) :result) '(nil nothing))))
              (agent-workflow--merging-batch-entries batch)))

(defun agent-workflow--merge-batch-refuse (batch)
  "BATCH ends as its first branch that can't be merged; none: nothing to merge."
  (agent-workflow--merge-end
   batch (if-let* ((entry (car (agent-workflow--merge-batch-refused batch))))
             (append (agent-workflow--merging-entry-result entry)
                     (list :branch (agent-workflow--merging-entry-branch entry)))
           (list :result 'nothing))))

(defun agent-workflow--merge-batch-waits (batch result)
  "BATCH ends: it waits for you, by RESULT (`agent-workflow--merge-way').
Your changed files in the way are of the branches that change them; the main
branch checked out elsewhere, every one waits."
  (let ((yours (plist-get result :files)))
    (dolist (entry (agent-workflow--merge-batch-made batch))
      (let ((files (seq-intersection yours (agent-workflow--merging-entry-files entry))))
        (when (or files (not yours))
          (setf (agent-workflow--merging-entry-result entry) (if files (agent-workflow--merge-waits files) result)))))
    (agent-workflow--merge-batch-refuse batch)))

(defun agent-workflow--merge-batch-result (batch result)
  "RESULT, BATCH's, with each of its branches' own."
  (let* ((into (agent-workflow--merging-main batch))
         (landed (eq (plist-get result :result) 'merged)))
    (append
     result
     (list :into into
           :merges
           (mapcar (lambda (entry)
                     (append (cond ((agent-workflow--merging-entry-result entry))
                                   ((not landed) (list :result 'held :why "nothing was merged"))
                                   ((agent-workflow--merging-entry-empty entry) (list :result 'nothing))
                                   (t (list :result 'merged :commit (agent-workflow--merging-entry-merged entry))))
                             (list :branch (agent-workflow--merging-entry-branch entry) :into into)))
                   (agent-workflow--merging-batch-entries batch))))))

;; ====== SEVERAL REPOSITORIES' AS ONE ======

(defun agent-workflow--merge-group-landed-p (group)
  "Non-nil if a merge of GROUP landed."
  (seq-some (lambda (member) (eq (plist-get (agent-workflow--merging-member-result member) :result) 'merged))
            (agent-workflow--merging-group-members group)))

(defun agent-workflow--merge-member-over (member result)
  "MEMBER, one of several made as one, ended with RESULT.
Unless it's in its main branch, the others don't land."
  (let ((group (agent-workflow--merging-member-group member)))
    (setf (agent-workflow--merging-state member) 'over
          (agent-workflow--merging-member-result member) result)
    (unless (or (memq (plist-get result :result) '(merged nothing))
                (eq (agent-workflow--merging-group-state group) 'ending))
      (agent-workflow--merge-group-hold group member))
    (agent-workflow--merge-group-next group)))

(defun agent-workflow--merge-group-hold (group cause)
  "GROUP lands nothing more: those of its merges still going are stopped.
CAUSE is the one that keeps the others; nil: you stopped them."
  (setf (agent-workflow--merging-group-state group) 'ending
        (agent-workflow--merging-group-cause group) cause)
  (dolist (member (agent-workflow--merging-group-members group))
    (pcase (agent-workflow--merging-state member)
      ('ready (setf (agent-workflow--merging-state member) 'over))
      ('going (agent-workflow--merge-interrupt member)))))

(defun agent-workflow--merge-group-stop (group)
  "GROUP stopped, as `agent-workflow-merge-stop' does: non-nil, or too late."
  (let ((state (agent-workflow--merging-group-state group)))
    (when (memq state '(queued going))
      (setf (agent-workflow--merging-group-stopped group) t)
      (agent-workflow--merge-group-hold group nil)
      ;; Going, one of them is still at work, the last to end ending it; or
      ;; they're looked at, all ready, and that ends it.
      (when (eq state 'queued)
        (run-at-time 0 nil #'agent-workflow--merge-group-over group))
      t)))

(defun agent-workflow--merge-group-next (group)
  "GROUP over if each of its merges is; else, those left all ready, landed."
  (let ((left (seq-remove (lambda (member) (eq (agent-workflow--merging-state member) 'over))
                          (agent-workflow--merging-group-members group))))
    (cond
     ((not left) (agent-workflow--merge-group-over group))
     ((seq-some (lambda (member) (not (eq (agent-workflow--merging-state member) 'ready))) left))
     ((eq (agent-workflow--merging-group-state group) 'landing) (agent-workflow--merge-land (car left)))
     (t (agent-workflow--merge-group-look group left)))))

(defun agent-workflow--merge-group-look (group ready)
  "READY, GROUP's merges that passed, landed if every one of them can.
They're looked at together, in the background, just before the first lands."
  (agent-workflow--git-later
   (lambda ()
     ;; Stopped meanwhile: git is asked nothing more.
     (unless (agent-workflow--merging-group-stopped group)
       (mapcar (lambda (member)
                 (cons member (condition-case err
                                  (agent-workflow--merge-way member)
                                (error (list :result 'broken :why (error-message-string err))))))
               ready)))
   (lambda (ways) (run-at-time 0 nil #'agent-workflow--merge-group-looked group ways))))

(defun agent-workflow--merge-group-looked (group ways)
  "GROUP's merges landed, one after another, if WAYS lets each.
WAYS: each that passed, with how it can land (`agent-workflow--merge-way')."
  (let ((refused (seq-filter (lambda (way) (eq (cadr way) :result)) ways))
        (moved (seq-filter (lambda (way) (eq (cadr way) 'moved)) ways)))
    (cond
     ((agent-workflow--merging-group-stopped group) (agent-workflow--merge-group-next group))
     (refused
      ;; Each said, for you to see to them at once.
      (pcase-dolist (`(,member . ,result) refused)
        (setf (agent-workflow--merging-state member) 'over
              (agent-workflow--merging-member-result member) result))
      (agent-workflow--merge-group-hold group (caar refused))
      (agent-workflow--merge-group-next group))
     (moved
      (pcase-dolist (`(,member moved ,now) moved)
        (agent-workflow--merge-again member now)))
     (t
      (setf (agent-workflow--merging-group-state group) 'landing)
      (agent-workflow--merge-land (caar ways))))))

(defun agent-workflow--merge-group-over (group)
  "GROUP is over: its repositories' next merges begun, its callback called."
  (let* ((members (agent-workflow--merging-group-members group))
         (merges (mapcar (lambda (member) (agent-workflow--merge-member-result group member)) members))
         (results (mapcar (lambda (merge) (plist-get merge :result)) merges))
         (cause (agent-workflow--merging-group-cause group)))
    (setf (agent-workflow--merging-group-state group) 'ending)
    (setq agent-workflow--merges (seq-difference agent-workflow--merges members #'eq))
    (dolist (member members)
      (agent-workflow--merge-advance (agent-workflow--merging-project member)))
    (agent-workflow--merge-call
     (agent-workflow--merging-group-callback group)
     (append (cond
              ((agent-workflow--merging-group-stopped group) (agent-workflow--merge-stopped))
              ((and cause (memq 'merged results))
               (list :result 'partly :project (agent-workflow--merging-project cause)))
              (cause (agent-workflow--merge-member-result group cause))
              ((memq 'merged results) (list :result 'merged))
              (t (list :result 'nothing)))
             (list :merges merges))
     (string-join (seq-uniq (mapcar #'agent-workflow--merging-branch members)) ", "))))

(defun agent-workflow--merge-member-result (group member)
  "MEMBER's own result, GROUP over: stopped or held if it has no other."
  (let ((result (agent-workflow--merging-member-result member))
        (cause (agent-workflow--merging-group-cause group)))
    (append
     (list :project (agent-workflow--merging-project member))
     (agent-workflow--merge-result
      member
      (cond
       ((and result (not (eq (plist-get result :result) 'stopped))) result)
       (cause (list :result 'held
                    :why (format "%s couldn't be merged"
                                 (abbreviate-file-name
                                  (directory-file-name (agent-workflow--merging-project cause))))))
       (t (agent-workflow--merge-stopped)))))))

(provide 'agent-workflow-merge)

;;; agent-workflow-merge.el ends here
