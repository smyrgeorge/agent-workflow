;;; agent-workflow-worktree.el --- An issue's worktree, where its run's agents work  -*- lexical-binding: t; -*-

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

;; An issue's worktree: where the agents of its run's jobs work, one
;; after another, on the issue's branch.
;;
;; One per issue, not per agent: an agent is a job's, gone once its job ends,
;; and git checks a branch out in one worktree only.  It's
;; .agent-shell/agent-workflow/worktrees/ISSUE (out of git: .agent-shell/ in
;; the repository's info/exclude), on the issue's branch, TYPE/ID-WORDS
;; (fix/ for a bug, feat/ for a feature: fix/demo-a1b-lexer-escapes), made
;; from your checkout's HEAD the first time a job needs it, else reused as
;; it is.  It's locked with the issue as its reason, so `git worktree prune'
;; and `remove' leave it alone, and kept until its run ends.  A job starting
;; has it made in the background, Emacs not waiting (place.el).
;;
;; A workflow's own run (no ticket, runs.el) has its workflow's name for
;; ISSUE and a branch of its own, run/NAME-N, made anew each run.
;;
;; The branch's name made from the issue's type and title
;; (fix/demo-a1b-lexer-escapes).

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'ucs-normalize)                ; macOS's Emacs has it loaded, Linux's not

;; ====== GIT ======

(defun agent-workflow--git (&rest args)
  "Run git with ARGS in `default-directory':
its output, or a user error with what git said."
  (pcase-let ((`(,status . ,output) (agent-workflow--git-call args t)))
    (unless (eql status 0)
      (agent-workflow--refuse "git %s: %s" (car args) (string-trim output)))
    (string-trim output)))

(defvar agent-workflow--git-heard nil
  "While git is read in the background (`agent-workflow--git-later'):
what it answered so far, a hash table of (DIRECTORY ERRORS . ARGS) to what
`agent-workflow--git-call' returns, or (:signal . ERROR) if it couldn't
start there.")

(defun agent-workflow--git-call (args &optional errors)
  "Git run with ARGS in `default-directory': (STATUS . OUTPUT).
STATUS its exit status (0: it succeeded), OUTPUT what it printed, its
errors left out, or in it with ERRORS.  While git is read in the background
\(`agent-workflow--git-later'): its answer from there, or ARGS thrown
there to be asked."
  (if agent-workflow--git-heard
      (let ((key (cl-list* (file-name-as-directory (expand-file-name default-directory)) (and errors t) args)))
        (pcase (or (gethash key agent-workflow--git-heard)
                   (throw 'agent-workflow--git-later (list :ask key)))
          (`(:signal . ,err) (signal (car err) (cdr err)))
          (answer answer)))
    (with-temp-buffer
      (cons (apply #'process-file "git" nil (if errors t '(t nil)) nil args) (buffer-string)))))

(defun agent-workflow--git-lines (&rest args)
  "The lines git prints for ARGS in `default-directory'; none if it fails."
  (pcase-let ((`(,status . ,output) (agent-workflow--git-call args)))
    (and (eql status 0) (split-string output "\n" t))))

(defun agent-workflow--git-p (&rest args)
  "Whether git succeeds with ARGS in `default-directory':
\(\"merge-base\" \"--is-ancestor\" A B) whether commit A is in B."
  (eql 0 (car (agent-workflow--git-call args))))

(defun agent-workflow--git-identity ()
  "Git's arguments for who commits in `default-directory', before its command.
None when git's configuration says who, else what it lacks:
\(\"-c\" \"user.email=agent-workflow@localhost\") with only a name there.  Git
takes GIT_AUTHOR_NAME, author.name and the like over these by itself.  It
only reads (`agent-workflow--git-later')."
  (append (unless (agent-workflow--git-lines "config" "user.name")
            '("-c" "user.name=agent workflow"))
          (unless (agent-workflow--git-lines "config" "user.email")
            ;; EMAIL is what git itself takes with no user.email.
            (list "-c" (concat "user.email=" (if (string-empty-p (or (getenv "EMAIL") ""))
                                                 "agent-workflow@localhost"
                                               (getenv "EMAIL")))))))

(defun agent-workflow--git-later (read then)
  "READ, a function asking git, with git run in the background:
THEN called with what it returns, Emacs never waiting on git.

READ asks git with `agent-workflow--git-lines', `agent-workflow--git-p' or
`agent-workflow--git', never to change anything: it may be asked twice.
Each time it asks something git hasn't answered yet, it's stopped there,
git started on it (a process Emacs doesn't wait on), and READ called again
once git answered, with every answer so far: called again and again, it
only reads.  Git not starting (its folder gone) is READ's to handle, as
`process-file' would signal it; an error of READ's is said, THEN called
with nil, `debug-on-error' or not: from git's sentinel, the debugger
would leave THEN never called, what waits on it waiting."
  (let ((heard (make-hash-table :test #'equal))
        (directory default-directory))
    (cl-labels
        ((try ()
           (pcase (condition-case err
                      (catch 'agent-workflow--git-later
                        ;; Where it was called from, each time: called again
                        ;; from git's sentinel, in whatever buffer's current.
                        (let ((agent-workflow--git-heard heard)
                              (default-directory directory))
                          (list :read (funcall read))))
                    (error (message "Agent workflow: reading git: %S" err)
                           nil))
             (`(:read ,value) (funcall then value))
             (`(:ask ,key) (ask key))
             (_ (funcall then nil))))
         (ask (key)
           (let ((default-directory (car key))
                 (buffer (generate-new-buffer " *agent-workflow-git*" t))
                 (errors nil))
             (condition-case err
                 (progn
                   ;; Its folder gone: refused, as `process-file' refuses it
                   ;; (a process would start, and fail).
                   (unless (file-accessible-directory-p default-directory)
                     (signal 'file-missing (list "Setting current directory" "No such file or directory"
                                                 default-directory)))
                   ;; Its errors left out or not, as `agent-workflow--git-call's.
                   (unless (cadr key)
                     (setq errors (make-pipe-process :name "agent-workflow-git errors" :buffer nil :noquery t
                                                     :filter #'ignore :sentinel #'ignore)))
                   (make-process
                    :name "agent-workflow-git" :buffer buffer :command (cons "git" (cddr key))
                    :connection-type 'pipe :noquery t :stderr errors
                    :sentinel (lambda (process _event)
                                (unless (process-live-p process)
                                  (when errors (delete-process errors))
                                  (puthash key (cons (process-exit-status process)
                                                     (with-current-buffer buffer (buffer-string)))
                                           heard)
                                  (kill-buffer buffer)
                                  (try)))))
               (error
                (when errors (delete-process errors))
                (kill-buffer buffer)
                (puthash key (cons :signal err) heard)
                (try))))))
      (try))))

(defun agent-workflow--exclude-file (project)
  "The file to keep PROJECT's .agent-shell/ out of git with, or nil: it is.
The repository's info/exclude.  It only reads (`agent-workflow--git-later')."
  (let ((default-directory project))
    (unless (agent-workflow--git-p "check-ignore" "-q" ".agent-shell/agent-workflow")
      (expand-file-name "info/exclude"
                        (agent-workflow--git "rev-parse" "--path-format=absolute" "--git-common-dir")))))

(defun agent-workflow--exclude (file)
  "Agents' .agent-shell/ kept out of git by FILE, a repository's info/exclude."
  (make-directory (file-name-directory file) t)
  (write-region "\n# Agents' worktrees, transcripts (agent-shell)\n/.agent-shell/\n" nil file t 'silent))

(defun agent-workflow--keep-out-of-git (project)
  "PROJECT's .agent-shell/ kept out of git, if it isn't:
in the repository's info/exclude (every worktree shares it), so neither
the project nor a branch gets a changed .gitignore."
  (when-let* ((file (agent-workflow--exclude-file project)))
    (agent-workflow--exclude file)))

;; ====== NOW, OR IN THE BACKGROUND ======
;; A worktree, a snapshot are made by one code, written as steps, each given
;; what follows it.  A command of yours makes them now, Emacs waiting; a
;; job's start gives a making, and git then runs in the background (`git
;; worktree add' checks a whole repository out, then runs its post-checkout
;; hook, which may take minutes).

(cl-defstruct (agent-workflow--making (:constructor agent-workflow--making-make)
                                      (:copier nil))
  process                ; git's, while a command that changes something runs
  stopped                ; non-nil once it's stopped: nothing more of it runs
  release                ; what gives back the folder it holds, or nil
  over                   ; non-nil once it ended
  then)                  ; called once with (:made WHERE) or (:error ERR); not if it's stopped

(defun agent-workflow--making-end (making result)
  "MAKING ends with RESULT: the folder it holds given back, its `then' told.
Stopped, it's told nothing."
  (unless (agent-workflow--making-over making)
    (setf (agent-workflow--making-over making) t)
    (when-let* ((release (agent-workflow--making-release making)))
      (setf (agent-workflow--making-release making) nil)
      (funcall release))
    (unless (agent-workflow--making-stopped making)
      (funcall (agent-workflow--making-then making) result))))

(defun agent-workflow--making-later (making function)
  "FUNCTION called soon, out of any sentinel, for MAKING.
Not if it was stopped meanwhile: it ends; an error of FUNCTION's ends it."
  (run-at-time 0 nil
               (lambda ()
                 (condition-case err
                     (if (agent-workflow--making-stopped making)
                         (agent-workflow--making-end making nil)
                       (funcall function))
                   (error (agent-workflow--making-end making (list :error err)))))))

(defun agent-workflow--making-stop (making)
  "MAKING stopped: the git it runs interrupted, with the hook git runs.
Killed if they're still there 2 seconds later.  It ends once git has."
  (setf (agent-workflow--making-stopped making) t)
  (when-let* ((process (agent-workflow--making-process making))
              ((process-live-p process)))
    ;; Interrupted first: git then removes its lock files.
    (interrupt-process process)
    (run-at-time 2 nil (lambda () (when (process-live-p process) (delete-process process))))))

(defun agent-workflow--git-read (making read then)
  "READ, a function asking git, called; THEN called with what it returns.
MAKING: in the background (`agent-workflow--git-later')."
  (if (not making)
      (funcall then (funcall read))
    (agent-workflow--git-later
     (lambda ()
       (unless (agent-workflow--making-stopped making)
         (condition-case err
             (list :read (funcall read))
           (error (list :error err)))))
     (lambda (answer)
       (agent-workflow--making-later
        making (lambda ()
                 (pcase answer
                   (`(:error ,err) (signal (car err) (cdr err)))
                   (`(:read ,value) (funcall then value)))))))))

(defun agent-workflow--git-do (making args then &optional whatever)
  "Git run with ARGS in `default-directory', to change something.
THEN called with its exit status; an error with what git said if it
fails, unless WHATEVER.  MAKING: in the background."
  (let* ((directory default-directory)
         (ended (lambda (status output)
                  (unless (or whatever (eql status 0))
                    (agent-workflow--refuse "git %s: %s" (car args) (string-trim output)))
                  (let ((default-directory directory)) (funcall then status)))))
    (if (not making)
        (pcase-let ((`(,status . ,output) (agent-workflow--git-call args t)))
          (funcall ended status output))
      (setf (agent-workflow--making-process making)
            (agent-workflow--process
             "agent-workflow-worktree" (cons "git" args)
             :on-end (lambda (status output)
                       (setf (agent-workflow--making-process making) nil)
                       (agent-workflow--making-later making (lambda () (funcall ended status output)))))))))

;; ====== THE BRANCH ======

(defconst agent-workflow--slug-length 48 "A slug's most characters.")

(defun agent-workflow-slug (text)
  "TEXT as words of a branch's name: lowercased, a leading \"Area:
\" dropped (\"Agent workflow: \"), apostrophes dropped, accents too,
every other run of characters but a-z and 0-9 one -, at most 48
characters, cut at a -.  \"\" when nothing's left."
  (let ((text (downcase (string-trim text))))
    (when (string-match "\\`[[:alnum:]][^:\n]\\{0,29\\}:[[:space:]]+" text)
      (let ((rest (substring text (match-end 0))))
        (when (string-match-p "[[:alnum:]]" rest)
          (setq text rest))))
    ;; Accents dropped: é decomposed, e and its mark, the mark gone.
    (setq text (replace-regexp-in-string "['\u2019\u0300-\u036f]" "" (ucs-normalize-NFD-string text)))
    (setq text (string-trim (replace-regexp-in-string "[^a-z0-9]+" "-" text) "-+" "-+"))
    (when (> (length text) agent-workflow--slug-length)
      (let ((cut (substring text 0 (1+ agent-workflow--slug-length))))
        (setq text (if (string-match "-[^-]*\\'" cut)
                       (substring cut 0 (match-beginning 0))
                     (substring text 0 agent-workflow--slug-length)))))
    (string-trim text "-+" "-+")))

(defconst agent-workflow--small-words
  '("a" "an" "the" "and" "or" "of" "on" "in" "into" "to" "for" "its" "it" "is" "are" "be" "by"
    "with" "as" "at" "from" "that" "this" "not" "per" "one" "must" "always" "never" "than" "so")
  "Words an issue's branch leaves out of its title.")

(defun agent-workflow-issue-branch (issue &optional type title)
  "The branch of ISSUE (its id) of TYPE (its tracker's), titled TITLE:
TYPE/ID-WORDS, fix/ for a bug, feat/ for a feature, task/ when its type
isn't known, then 4 of its title's words, small ones left out
\(\"fix/demo-a1b-lexer-escapes\"); no words left: TYPE/ID."
  (let ((type (agent-workflow-slug (or type "")))
        (words (string-join (seq-take (seq-remove (lambda (word) (member word agent-workflow--small-words))
                                                  (split-string (agent-workflow-slug (or title "")) "-" t))
                                      4)
                            "-")))
    (concat (pcase type ("bug" "fix") ("feature" "feat") ("" "task") (_ type)) "/" issue
            (if (string-empty-p words) "" (concat "-" words)))))

(defvar agent-workflow--main-branches nil
  "Each project's main branch read this turn:
\((PROJECT . BRANCH)...), forgotten once Emacs is back in its loop (a
timer at 0 s).")

(defun agent-workflow-main-branch (project)
  "PROJECT's main branch:
origin's HEAD's, else main, else master, else the branch your checkout
is on.  Read from git once a turn: what one thing does (a job starting:
its script's environment, its agent's values, where its work is) asks
for it again and again, two git calls each."
  (let ((project (file-name-as-directory (expand-file-name project))))
    (or (cdr (assoc project agent-workflow--main-branches))
        (let ((branch (agent-workflow--main-branch-read project)))
          (unless agent-workflow--main-branches
            (run-at-time 0 nil (lambda () (setq agent-workflow--main-branches nil))))
          (push (cons project branch) agent-workflow--main-branches)
          branch))))

(defun agent-workflow--main-branch-read (project)
  "PROJECT's main branch, read from git (see `agent-workflow-main-branch')."
  (let* ((default-directory project)
         (branches (agent-workflow--git-lines "for-each-ref" "--format=%(refname:short)" "refs/heads/")))
    (or (when-let* ((head (car (agent-workflow--git-lines "symbolic-ref" "--short" "refs/remotes/origin/HEAD")))
                    (name (string-remove-prefix "origin/" head)))
          (and (member name branches) name))
        (seq-find (lambda (name) (member name branches)) '("main" "master"))
        (car (agent-workflow--git-lines "branch" "--show-current"))
        "main")))

;; ====== THE WORKTREE ======

(defun agent-workflow-worktree-directory (project issue)
  "Where ISSUE's worktree is in PROJECT."
  (file-name-as-directory
   (expand-file-name issue (expand-file-name "worktrees" (expand-file-name agent-workflow-local-directory project)))))

(defun agent-workflow--worktree-reason (project issue)
  "Why ISSUE's worktree in PROJECT is locked: \"agent workflow:
demo-a1b, in myproject\"."
  (format "agent workflow: %s, in %s" issue (file-name-nondirectory (directory-file-name project))))

(defun agent-workflow--worktrees (project)
  "PROJECT's worktrees as git lists them:
a plist each (:dir, :branch, :locked: its reason, or t)."
  (let ((default-directory project)
        worktrees current)
    (dolist (line (split-string (agent-workflow--git "worktree" "list" "--porcelain") "\n"))
      (cond ((string-prefix-p "worktree " line)
             (when current (push current worktrees))
             (setq current (list :dir (file-name-as-directory (substring line 9)))))
            ((string-prefix-p "branch refs/heads/" line)
             (setq current (plist-put current :branch (substring line 18))))
            ((string-match "\\`locked\\(?: \\(.*\\)\\)?\\'" line)
             (setq current (plist-put current :locked (or (match-string 1 line) t))))))
    (when current (push current worktrees))
    (nreverse worktrees)))

(defun agent-workflow--worktree-entry (project dir)
  "PROJECT's worktree DIR as git lists it, or nil."
  (let ((dir (file-name-as-directory (file-truename dir))))
    (seq-find (lambda (worktree) (equal (plist-get worktree :dir) dir))
              (agent-workflow--worktrees project))))

(defun agent-workflow--worktree-state (dir)
  "What's in DIR, a worktree's folder: `whole', `half', or nil, no worktree.
Half: git was cut off as it checked it out (Emacs quit, its run
cancelled).  It has no index yet, and git's own lock on it, never one of
ours, which comes once it's whole.  Read from its files, git not asked."
  (let ((dot (expand-file-name ".git" dir)))
    (cond ((file-directory-p dot) 'whole) ; a checkout
          ((not (file-exists-p dot)) nil)
          ((when-let* ((own (with-temp-buffer
                              (insert-file-contents dot)
                              (and (looking-at "gitdir: \\(.+\\)") (expand-file-name (match-string 1) dir))))
                       ((not (file-exists-p (expand-file-name "index" own))))
                       (lock (expand-file-name "locked" own))
                       ((file-exists-p lock)))
             (with-temp-buffer
               (insert-file-contents lock)
               (not (looking-at-p "agent workflow: "))))
           'half)
          (t 'whole))))

(defun agent-workflow--worktree-clear (making dir then)
  "The worktree DIR of `default-directory' gone, whatever it has; then THEN.
Git's note of it too, locked or not.  MAKING: in the background."
  (let ((name (directory-file-name dir)))
    (agent-workflow--git-do
     ;; Twice: one git was cut off making is locked.
     making (list "worktree" "remove" "--force" "--force" name)
     (lambda (status)
       (if (eql status 0)
           (funcall then)
         ;; Not one git knows, or not wholly removed.
         (when (file-exists-p dir) (delete-directory dir t))
         (agent-workflow--worktree-forget making dir then)))
     t)))

(defun agent-workflow--worktree-forget (making dir then)
  "Git's note of the worktree DIR, its folder gone, dropped; then THEN.
Unlocked first: git keeps the note of a locked one.  MAKING: in the
background."
  (agent-workflow--git-do making (list "worktree" "unlock" (directory-file-name dir))
                          (lambda (_status)
                            (agent-workflow--git-do making '("worktree" "prune") (lambda (_status) (funcall then)) t))
                          t))

(defun agent-workflow-worktree-reason (&optional directory)
  "Why DIRECTORY's project (default: `default-directory''s)
can't have a worktree for an issue, or nil if it can."
  (let ((default-directory (file-name-as-directory (expand-file-name (or directory default-directory)))))
    ;; As `agent-workflow-project' finds it: a bare one isn't.
    (cond ((not (and (file-directory-p default-directory)
                     (when-let* ((common (car (agent-workflow--git-lines "rev-parse" "--path-format=absolute"
                                                                         "--git-common-dir"))))
                       (equal (file-name-nondirectory (directory-file-name common)) ".git"))))
           "not a git repository: every issue's work is done in a git worktree of its own")
          ((not (agent-workflow--git-p "rev-parse" "--verify" "--quiet" "HEAD"))
           "no commit yet: an issue's worktree branches from one"))))

(defun agent-workflow-issue-branch-made (project issue)
  "ISSUE's branch in PROJECT, made before.

ISSUE's branch in PROJECT, made before (TYPE/ISSUE-words, whatever its
words): its name, or nil."
  (let ((default-directory (file-name-as-directory project)))
    (seq-find (lambda (name) (string-match-p (format "\\`[^/]+/%s\\(?:-\\|\\'\\)" (regexp-quote issue)) name))
              (agent-workflow--git-lines "for-each-ref" "--format=%(refname:short)" "refs/heads/"))))

(defun agent-workflow-worktree-base (project issue &optional branch)
  "Where ISSUE's worktree in PROJECT would branch from, made now:
your checkout's branch (nil: detached) and its commit, (:branch B
:commit C); nil if it's there already, or its branch (BRANCH, else the
issue's) was made before."
  (let ((default-directory (file-name-as-directory project)))
    (unless (or (file-exists-p (expand-file-name ".git" (agent-workflow-worktree-directory project issue)))
                (if branch
                    (agent-workflow--git-lines "rev-parse" "--verify" "--quiet" (concat "refs/heads/" branch))
                  (agent-workflow-issue-branch-made project issue))
                (agent-workflow-worktree-reason project))
      (list :branch (let ((name (car (agent-workflow--git-lines "branch" "--show-current"))))
                      (and name (not (string-empty-p name)) name))
            :commit (agent-workflow--git "rev-parse" "HEAD")))))

(cl-defun agent-workflow-worktree (project issue &key type title branch)
  "ISSUE's worktree in PROJECT, made if it isn't there yet, on its branch.

ISSUE's worktree in PROJECT, made if it isn't there yet, on its branch
\(`agent-workflow-issue-branch' from its TYPE and TITLE, or BRANCH: a
workflow's own run's; made from your checkout's HEAD if there's none),
else reused as it is; locked with ISSUE as its reason.  Return (DIR .
BRANCH), BRANCH the one it's on."
  (let (made)
    (agent-workflow--worktree-make nil project issue (list :type type :title title :branch branch)
                                   (lambda (place) (setq made place)))
    made))

(defun agent-workflow--worktree-add-args (project issue options)
  "Git's arguments that add ISSUE's worktree in PROJECT, on its branch.
OPTIONS as `agent-workflow--worktree-make' has them.  It only reads."
  (let* ((default-directory project)
         (dir (directory-file-name (agent-workflow-worktree-directory project issue)))
         (own (plist-get options :branch))
         ;; One of its id's made before, under another name (its title
         ;; changed since): that one.  Its own: that one, if it's there.
         (made (if own
                   (and (agent-workflow--git-lines "rev-parse" "--verify" "--quiet" (concat "refs/heads/" own)) own)
                 (agent-workflow-issue-branch-made project issue))))
    (if made
        (list "worktree" "add" dir made)
      (list "worktree" "add" "-b"
            (or own (agent-workflow-issue-branch issue (plist-get options :type) (plist-get options :title)))
            dir (or (plist-get options :from) "HEAD")))))

(defun agent-workflow--worktree-make (making project issue options then)
  "ISSUE's worktree in PROJECT made if it isn't there; THEN given (DIR . BRANCH).
As `agent-workflow-worktree' says, OPTIONS its :type, :title and :branch,
and :from, the commit a branch it makes starts at (nil: HEAD).  One git
was cut off making is made again.  MAKING: in the background."
  (let* ((project (file-name-as-directory project))
         (dir (agent-workflow-worktree-directory project issue))
         (default-directory project)
         (lock (lambda ()
                 ;; As git lists it, read once (locking it doesn't change
                 ;; its branch).
                 (agent-workflow--git-read
                  making (lambda () (agent-workflow--worktree-entry project dir))
                  (lambda (entry)
                    (let ((default-directory project)
                          (place (cons dir (plist-get entry :branch))))
                      (if (plist-get entry :locked)
                          (funcall then place)
                        (agent-workflow--git-do
                         making (list "worktree" "lock" "--reason" (agent-workflow--worktree-reason project issue)
                                      (directory-file-name dir))
                         (lambda (_status) (funcall then place)))))))))
         (state (agent-workflow--worktree-state dir)))
    (if (eq state 'whole)
        (funcall lock)
      (agent-workflow--git-read
       making (lambda ()
                (when-let* ((reason (agent-workflow-worktree-reason project)))
                  (user-error "%s: %s" (file-name-nondirectory (directory-file-name project)) reason))
                (list (agent-workflow--exclude-file project)
                      (agent-workflow--worktree-add-args project issue options)))
       (pcase-lambda (`(,exclude ,args))
         (let ((default-directory project))
           (when exclude (agent-workflow--exclude exclude))
           (make-directory (file-name-directory (directory-file-name dir)) t)
           ;; Its folder gone by hand: git's note of it dropped first.
           (funcall (if (eq state 'half) #'agent-workflow--worktree-clear #'agent-workflow--worktree-forget)
                    making dir
                    (lambda ()
                      (agent-workflow--git-do making args (lambda (_status) (funcall lock)))))))))))

(defun agent-workflow-worktree-remove (project issue &optional force)
  "ISSUE's worktree in PROJECT unlocked and removed, its branch kept;
a user error if it has changes not committed (git refuses), unless FORCE
\(they're lost)."
  (let ((dir (agent-workflow-worktree-directory project issue))
        (default-directory project))
    (when-let* ((entry (agent-workflow--worktree-entry project dir)))
      (when (plist-get entry :locked)
        (agent-workflow--git "worktree" "unlock" (directory-file-name dir)))
      (apply #'agent-workflow--git "worktree" "remove"
             (append (and force (list "--force")) (list (directory-file-name dir)))))))

;; ====== A SNAPSHOT ======
;; A job that only reads (its agent can't edit, or a script) works on a
;; snapshot of the issue's branch as it was when it started: a worktree of its
;; own, detached at that commit, .agent-shell/agent-workflow/worktrees/
;; ISSUE@JOB, removed once the job's over.  Jobs that read run beside each
;; other and beside one that edits the branch.

(defun agent-workflow-snapshot-directory (project issue job)
  "Where JOB of ISSUE's snapshot is in PROJECT."
  (file-name-as-directory
   (expand-file-name (concat issue "@" job)
                     (expand-file-name "worktrees" (expand-file-name agent-workflow-local-directory project)))))

(cl-defun agent-workflow-snapshot (project issue job &key type title branch from)
  "A snapshot for JOB of ISSUE in PROJECT:
a worktree detached at the issue's branch's commit now (the issue's
worktree made if it isn't there, on its branch from TYPE and TITLE, or
BRANCH).  FROM: (DIR . BRANCH), where its commit is instead (your
checkout, for a run there).  One there from before is replaced.  Return
\(DIR BRANCH COMMIT)."
  (let (made)
    (agent-workflow--snapshot-make nil project issue job
                                   (or from (agent-workflow-worktree project issue :type type :title title
                                                                     :branch branch))
                                   (lambda (snapshot) (setq made snapshot)))
    made))

(defun agent-workflow--snapshot-make (making project issue job from then)
  "JOB of ISSUE's snapshot in PROJECT made; THEN given (DIR BRANCH COMMIT).
Detached at the commit FROM, (DIR . BRANCH), is at now; one there from
before replaced.  One git still has a note of, its folder gone (removed
by hand, or git cut off), is taken over (--force, twice: a locked one
too) rather than looked for: that took a git worktree list each time, for
a folder almost never there.  MAKING: in the background."
  (let ((dir (agent-workflow-snapshot-directory project issue job)))
    (agent-workflow--git-read
     making (lambda () (let ((default-directory (car from))) (agent-workflow--git "rev-parse" "HEAD")))
     (lambda (commit)
       (let* ((default-directory (file-name-as-directory project))
              (add (lambda ()
                     (agent-workflow--git-do
                      making (list "worktree" "add" "--force" "--force" "--detach" (directory-file-name dir) commit)
                      (lambda (_status) (funcall then (list dir (cdr from) commit)))))))
         (if (file-exists-p dir)
             (agent-workflow--worktree-clear making dir add)
           (funcall add)))))))

(defun agent-workflow-snapshot-remove (project issue job)
  "JOB of ISSUE's snapshot in PROJECT removed, whatever it has:
nothing of it is kept."
  (let ((dir (agent-workflow-snapshot-directory project issue job))
        (default-directory project))
    (when (or (file-exists-p dir) (agent-workflow--worktree-entry project dir))
      (agent-workflow--worktree-clear nil dir #'ignore))))

(provide 'agent-workflow-worktree)

;;; agent-workflow-worktree.el ends here
