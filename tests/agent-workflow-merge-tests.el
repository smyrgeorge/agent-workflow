;;; agent-workflow-merge-tests.el --- Tests for Agent workflow: a merge with no run  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-merge.el: `agent-workflow-merge-branch' in a repository of
;; its own, no .agent-workflow/ in it, no run: each of its results, the main
;; branch moving meanwhile, one after another, called again after it was cut
;; off.  `agent-workflow-merge-batch' with several branches: a merge each and
;; one suite, those that can't be merged told, all or none.
;; `agent-workflow-merge-branches' in two repositories, one in the
;; other: both merged or neither, or what landed said.  The uses: merge
;; step's are the steps' tests.

;;; Code:

(require 'agent-workflow-test-helper)

;; ====== HELPERS ======

(defun agent-workflow-test-merge--git (&rest args)
  "What git prints for ARGS in `default-directory'; it must succeed."
  (apply #'agent-workflow--git args))

(defun agent-workflow-test-merge--commit (file text)
  "FILE with TEXT committed in `default-directory'."
  (make-directory (file-name-directory (expand-file-name file)) t)
  (write-region text nil file nil 'silent)
  (agent-workflow-test-merge--git "add" file)
  (agent-workflow-test-merge--git "commit" "-q" "-m" (concat "Change " file)))

(defun agent-workflow-test-merge--branch (branch file text)
  "BRANCH made from main in `default-directory', FILE with TEXT committed on it.
Your checkout back on main after."
  (agent-workflow-test-merge--git "checkout" "-q" "-b" branch "main")
  (agent-workflow-test-merge--commit file text)
  (agent-workflow-test-merge--git "checkout" "-q" "main"))

(defun agent-workflow-test-merge--hook (name script)
  "Git's hook NAME of `default-directory', a repository: SCRIPT, sh's.
Its worktrees run it too, each in its own folder."
  (make-directory ".git/hooks" t)
  (write-region (concat "#!/bin/sh\n" script "\n") nil (concat ".git/hooks/" name) nil 'silent)
  (set-file-modes (concat ".git/hooks/" name) #o755))

(defmacro agent-workflow-test-merge (name &rest body)
  "BODY in a new repository NAME (`project', `default-directory').
Its branch main has lexer.el; feat/x changes it.  No merge before or after."
  (declare (indent 1))
  `(let* ((project (file-name-as-directory
                    (file-truename (agent-workflow-test-tmp-file (concat "merge/" ,name "/")))))
          (default-directory project)
          (agent-workflow--merges nil))
     (agent-workflow-test-merge--git "init" "-q" "-b" "main")
     (agent-workflow-test-git-user)
     (agent-workflow-test-merge--commit "lexer.el" "one\n")
     (agent-workflow-test-merge--branch "feat/x" "lexer.el" "two\n")
     ,@body))

(defun agent-workflow-test-merge--wait (condition)
  "Wait for CONDITION, a function, 30 s at most; what it returned.
Whatever the merges do meanwhile, Emacs waits on no command of theirs."
  (let ((end (+ (float-time) 30))
        (real (symbol-function 'process-file))
        (waited nil)
        (value nil))
    (while (and (not (setq value (funcall condition))) (< (float-time) end))
      (cl-letf (((symbol-function 'process-file)
                 (lambda (program &optional infile buffer display &rest args)
                   (push (cons program args) waited)
                   (apply real program infile buffer display args))))
        (agent-workflow-test--pump 0.02)))
    (should-not waited)
    value))

(defmacro agent-workflow-test-merge--asking (does &rest body)
  "BODY, DOES called with what git is asked (its arguments) as it's asked."
  (declare (indent 1))
  `(let ((real (symbol-function 'agent-workflow--git-call)))
     (cl-letf (((symbol-function 'agent-workflow--git-call)
                (lambda (args &optional errors)
                  (when agent-workflow--git-heard (funcall ,does args))
                  (funcall real args errors))))
       ,@body)))

(defun agent-workflow-test-merge--start (branch &rest args)
  "BRANCH's merge started with ARGS: (MERGE . RESULTS).
RESULTS is a function giving those its callback got so far."
  (let* ((results nil)
         (merge (apply #'agent-workflow-merge-branch default-directory branch
                       (lambda (result) (push result results)) args)))
    ;; It returns at once, its callback called later.
    (should-not results)
    (cons merge (lambda () results))))

(defun agent-workflow-test-merge--result (started)
  "The one result of STARTED, waited for; nothing of the merge left."
  (should (agent-workflow-test-merge--wait (cdr started)))
  (agent-workflow-test-timers-run)
  (should (length= (funcall (cdr started)) 1))
  (agent-workflow-test-merge--nothing-left)
  (car (funcall (cdr started))))

(defun agent-workflow-test-merge--nothing-left ()
  "No worktree in `default-directory' but your checkout, no merge at work."
  (should-not agent-workflow--merges)
  (should (length= (agent-workflow--worktrees default-directory) 1))
  (should-not (file-expand-wildcards ".agent-shell/agent-workflow/worktrees/*")))

(defun agent-workflow-test-merge--as-it-was (commit)
  "Main is at COMMIT, your checkout with no change, no merge under way."
  (should (equal (agent-workflow-test-merge--git "rev-parse" "main") commit))
  (should-not (agent-workflow--git-lines "status" "--porcelain"))
  (should-not (file-exists-p ".git/MERGE_HEAD")))

(defun agent-workflow-test-merge--suite-runs (started)
  "Wait for the suite of STARTED's merge to run."
  (should (agent-workflow-test-merge--wait
           (lambda () (when-let* ((process (agent-workflow--merging-process (car started))))
                        (process-get process 'agent-workflow-suite))))))

;; ====== ITS RESULTS ======

(ert-deftest agent-workflow-merge/merged ()
  "Merged into your checkout, its suite run on the merge with its
environment, its log kept; again: nothing to merge."
  (agent-workflow-test-merge "merged"
    (should-not (file-exists-p ".agent-workflow"))
    (let* ((head (agent-workflow-test-merge--git "rev-parse" "feat/x"))
           (result (agent-workflow-test-merge--result
                    (agent-workflow-test-merge--start
                     "feat/x" :suite "cat lexer.el\necho $BRANCH $MAIN_BRANCH $MINE\ntest \"$PWD\" = \"$WORKTREE\""
                     :name "demo-1" :environment '("MINE=yes")))))
      (should (eq (plist-get result :result) 'merged))
      (should (equal (plist-get result :branch) "feat/x"))
      (should (equal (plist-get result :into) "main"))
      (should (equal (plist-get result :commit) (agent-workflow-test-merge--git "rev-parse" "main")))
      (should (equal (agent-workflow-test-merge--git "rev-parse" "main^2") head))
      (should (equal (agent-workflow-test-merge--git "log" "-1" "--format=%s") "Merge feat/x (demo-1)"))
      (agent-workflow-test-merge--as-it-was (plist-get result :commit))
      (with-temp-buffer
        (insert-file-contents (expand-file-name ".agent-shell/agent-workflow/merges/demo-1.log" project))
        (should (equal (buffer-string) "two\nfeat/x main yes\n")))
      (should (equal (directory-files ".agent-shell/agent-workflow/merges" nil "\\`[^.]") '("demo-1.log")))
      (should (equal (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x"))
                     '(:result nothing :branch "feat/x" :into "main")))
      (agent-workflow-test-merge--as-it-was (plist-get result :commit)))))

(ert-deftest agent-workflow-merge/in-your-name ()
  "Its commit is by git's identity for the project, each of a batch's too."
  (agent-workflow-test-merge "your-name"
    (agent-workflow-test-merge--branch "feat/y" "y.el" "y\n")
    (agent-workflow-test-merge--branch "feat/z" "z.el" "z\n")
    (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result) 'merged))
    (should (equal (agent-workflow-test-git-who "main") '("T <t@t>" "T <t@t>")))
    (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-batch--start '("feat/y" "feat/z"))) :result)
                'merged))
    (dolist (commit '("main" "main^"))
      (should (equal (agent-workflow-test-git-who commit) '("T <t@t>" "T <t@t>"))))))

(ert-deftest agent-workflow-merge/in-nobody-s-name ()
  "Git has no identity: merged as agent workflow.  Part of one, in its
configuration or the environment: that, and agent workflow's for the rest."
  (pcase-dolist (`(,name ,config ,environment . ,who)
                 '(("nobody" nil nil
                    "agent workflow <agent-workflow@localhost>" "agent workflow <agent-workflow@localhost>")
                   ("name-only" ("user.name" "N") nil
                    "N <agent-workflow@localhost>" "N <agent-workflow@localhost>")
                   ("email-only" ("user.email" "n@n") nil
                    "agent workflow <n@n>" "agent workflow <n@n>")
                   ("committer" ("committer.name" "C") nil
                    "agent workflow <agent-workflow@localhost>" "C <agent-workflow@localhost>")
                   ("environment" nil ("GIT_AUTHOR_NAME=E" "GIT_AUTHOR_EMAIL=e@e" "GIT_COMMITTER_NAME=F" "GIT_COMMITTER_EMAIL=f@f")
                    "E <e@e>" "F <f@f>")
                   ("environment-email" nil ("EMAIL=m@m")
                    "agent workflow <m@m>" "agent workflow <m@m>")))
    (ert-info (name :prefix "Case: ")
      (agent-workflow-test-merge name
        (agent-workflow-test-git-nobody)
        (when config (apply #'agent-workflow-test-merge--git "config" config))
        (let ((process-environment (append environment process-environment)))
          (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result)
                      'merged)))
        (should (equal (agent-workflow-test-git-who "main") who))))))

(ert-deftest agent-workflow-merge/conflict ()
  "A conflict: its files, their names as they are; nothing changed."
  (agent-workflow-test-merge "conflict"
    (agent-workflow-test-merge--branch "feat/y" "a \"café\".el" "theirs\n")
    (agent-workflow-test-merge--commit "a \"café\".el" "yours\n")
    (let ((main (agent-workflow-test-merge--git "rev-parse" "main"))
          (result (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/y"))))
      (should (eq (plist-get result :result) 'conflict))
      (should (equal (plist-get result :files) '("a \"café\".el")))
      (agent-workflow-test-merge--as-it-was main))))

(ert-deftest agent-workflow-merge/suite-failed ()
  "Its suite failed, or ran out of time: its status, its log."
  (agent-workflow-test-merge "suite"
    (let* ((main (agent-workflow-test-merge--git "rev-parse" "main"))
           (log (agent-workflow-test-tmp-file "merge/suite.log"))
           (result (agent-workflow-test-merge--result
                    (agent-workflow-test-merge--start "feat/x" :suite "echo broken >&2; exit 7" :log log))))
      (should (eq (plist-get result :result) 'suite-failed))
      (should (eql (plist-get result :status) 7))
      (should (equal (plist-get result :output) "broken\n"))
      (should (equal (plist-get result :log) log))
      (should (equal (with-temp-buffer (insert-file-contents log) (buffer-string)) "broken\n"))
      (should (eq (plist-get (agent-workflow-test-merge--result
                              (agent-workflow-test-merge--start "feat/x" :suite "exec sleep 60" :timeout 0.2))
                             :status)
                  'timeout))
      (agent-workflow-test-merge--as-it-was main))))

(ert-deftest agent-workflow-merge/its-log-where-it-was-asked ()
  "A log's relative name is one of the folder the merge was asked from,
whatever folder Emacs is in as its suite runs."
  (agent-workflow-test-merge "log"
    (let ((from (file-name-directory (agent-workflow-test-tmp-file "merge-log/x")))
          (result nil))
      (let ((default-directory from))
        (agent-workflow-merge-branch project "feat/x" (lambda (ended) (setq result ended))
                                     :suite "exit 1" :log "suite.log"))
      (should (agent-workflow-test-merge--wait (lambda () result)))
      (should (equal (plist-get result :log) (expand-file-name "suite.log" from)))
      (should (file-exists-p (expand-file-name "suite.log" from))))))

(ert-deftest agent-workflow-merge/waiting-on-your-changes ()
  "A file it changes changed by you, or one it adds there untracked: it
waits, naming them, yours as they were; called again without them, merged."
  (agent-workflow-test-merge "waiting"
    (let ((main (agent-workflow-test-merge--git "rev-parse" "main")))
      (agent-workflow-test-merge--branch "feat/y" "new dir/b.el" "theirs\n")
      (make-directory "new dir")
      (dolist (try '(("feat/x" . "lexer.el") ("feat/y" . "new dir/b.el")))
        (write-region "mine\n" nil (cdr try) nil 'silent)
        (let ((result (agent-workflow-test-merge--result (agent-workflow-test-merge--start (car try)))))
          (should (eq (plist-get result :result) 'waiting))
          (should (equal (plist-get result :files) (list (cdr try))))
          (should (equal (plist-get result :why)
                         (format "your checkout has changes in %s: commit or stash them" (cdr try)))))
        (should (equal (with-temp-buffer (insert-file-contents (cdr try)) (buffer-string)) "mine\n"))
        (should (equal (agent-workflow-test-merge--git "rev-parse" "main") main)))
      (delete-file "new dir/b.el")
      ;; Another file of yours is no matter, and stays.
      (write-region "mine\n" nil "notes" nil 'silent)
      (agent-workflow-test-merge--git "checkout" "-q" "lexer.el")
      (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result)
                  'merged))
      (should (file-exists-p "notes")))))

(ert-deftest agent-workflow-merge/needs-a-go ()
  "The branch changes .agent-workflow/, a file moved out of it too: it needs
a go; given, merged."
  (agent-workflow-test-merge "go"
    (agent-workflow-test-merge--commit ".agent-workflow/check.sh" "a check\nof some\nlines\n")
    (agent-workflow-test-merge--git "checkout" "-q" "-b" "feat/y")
    (agent-workflow-test-merge--git "mv" ".agent-workflow/check.sh" "check.sh")
    (agent-workflow-test-merge--git "commit" "-q" "-m" "Moved")
    (agent-workflow-test-merge--git "checkout" "-q" "main")
    (let ((main (agent-workflow-test-merge--git "rev-parse" "main"))
          (result (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/y"))))
      (should (eq (plist-get result :result) 'needs-go))
      (should (equal (plist-get result :files) '(".agent-workflow/check.sh")))
      (agent-workflow-test-merge--as-it-was main))
    (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/y" :go t)) :result)
                'merged))))

(ert-deftest agent-workflow-merge/stopped ()
  "Stopped while its suite runs (the suite killed), as it starts, and while
it waits its turn: stopped, nothing changed; too late once it's over."
  (agent-workflow-test-merge "stopped"
    (let* ((main (agent-workflow-test-merge--git "rev-parse" "main"))
           (first (agent-workflow-test-merge--start "feat/x" :suite "exec sleep 60"))
           (second (agent-workflow-test-merge--start "feat/x")))
      (agent-workflow-test-merge--suite-runs first)
      (let ((suite (agent-workflow--merging-process (car first))))
        (should (agent-workflow-merge-stop (car second)))
        (should (agent-workflow-test-merge--wait (cdr second)))
        (should (process-live-p suite))
        (should (agent-workflow-merge-stop (car first)))
        (should-not (process-live-p suite)))
      (dolist (started (list first second))
        (should (eq (plist-get (agent-workflow-test-merge--result started) :result) 'stopped))
        (should-not (agent-workflow-merge-stop (car started))))
      (let ((third (agent-workflow-test-merge--start "feat/x")))
        (should (agent-workflow-merge-stop (car third)))
        (should (eq (plist-get (agent-workflow-test-merge--result third) :result) 'stopped)))
      ;; While git makes its worktree, held there by a hook: git alone can be
      ;; done between two looks.
      (agent-workflow-test-merge--hook "post-checkout" "test -d .git || sleep 10")
      (let ((fourth (agent-workflow-test-merge--start "feat/x")))
        (should (agent-workflow-test-merge--wait (lambda () (agent-workflow--merging-process (car fourth)))))
        (should (agent-workflow-merge-stop (car fourth)))
        (should (eq (plist-get (agent-workflow-test-merge--result fourth) :result) 'stopped)))
      (agent-workflow-test-merge--as-it-was main))))

(ert-deftest agent-workflow-merge/stopped-as-git-is-asked ()
  "Stopped as git is asked something, before it's tried, once it is, or as
it's about to land: git is asked nothing more, nothing changed."
  (agent-workflow-test-merge "asked"
    (let ((main (agent-workflow-test-merge--git "rev-parse" "main")))
      (dolist (at '(("for-each-ref") ("merge-base") ("check-ignore") ("rev-parse" "HEAD") ("worktree" "list") ("status")))
        (ert-info ((format "%S" at))
          (let ((started nil) (last nil))
            (agent-workflow-test-merge--asking
                (lambda (args)
                  (setq last args)
                  (when (equal (seq-take args (length at)) at)
                    (agent-workflow-merge-stop (car started))))
              (setq started (agent-workflow-test-merge--start "feat/x"))
              (should (agent-workflow-test-merge--wait (cdr started))))
            (should (eq (plist-get (agent-workflow-test-merge--result started) :result) 'stopped))
            (should (equal (seq-take last (length at)) at))
            (agent-workflow-test-merge--as-it-was main)))))))

(ert-deftest agent-workflow-merge/stopped-with-a-grace ()
  "A suite with a grace is told to end, once, and does so in its own time.
One that doesn't is killed after it, with what it started."
  (agent-workflow-test-merge "grace"
    (let* ((main (agent-workflow-test-merge--git "rev-parse" "main"))
           (began (expand-file-name ".git/began" project))
           (told (expand-file-name ".git/told" project))
           (begins (format "echo $$ >%s; while :; do sleep 0.1; done" began)))
      (cl-flet ((stopped (trap grace)
                  (let ((started (agent-workflow-test-merge--start "feat/x" :suite (concat trap "\n" begins) :grace grace)))
                    (should (agent-workflow-test-merge--wait (lambda () (file-exists-p began))))
                    (should (agent-workflow-merge-stop (car started)))
                    (agent-workflow-merge-stop (car started))
                    (should (eq (plist-get (agent-workflow-test-merge--result started) :result) 'stopped))
                    (delete-file began))))
        (stopped (format "trap 'sleep 0.5; echo told >>%s; exit 130' TERM" told) 60)
        (with-temp-buffer
          (insert-file-contents told)
          (should (equal (buffer-string) "told\n")))
        (stopped "trap '' TERM" 0.3))
      (agent-workflow-test-merge--as-it-was main))))

(ert-deftest agent-workflow-merge/broken ()
  "No such branch, no repository, a merge a hook refuses: broken, saying
why; the callback's own error keeps no merge after it from starting."
  (agent-workflow-test-merge "broken"
    (let ((main (agent-workflow-test-merge--git "rev-parse" "main"))
          (result (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/none"))))
      (should (eq (plist-get result :result) 'broken))
      (should (string-prefix-p "no branch feat/none in " (plist-get result :why)))
      (agent-workflow-test-merge--hook "commit-msg" "echo not today >&2\nexit 1")
      (agent-workflow-merge-branch project "feat/x" (lambda (_) (error "Mine")))
      (setq result (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")))
      (should (eq (plist-get result :result) 'broken))
      (should (string-match-p "not today" (plist-get result :why)))
      (agent-workflow-test-merge--as-it-was main))
    (let ((default-directory (file-name-directory (agent-workflow-test-tmp-file "merge-none/x")))
          (process-environment (cons (concat "GIT_CEILING_DIRECTORIES=" agent-workflow-test-tmp) process-environment)))
      (let ((started (agent-workflow-test-merge--start "feat/x")))
        (should (agent-workflow-test-merge--wait (cdr started)))
        (should (eq (plist-get (car (funcall (cdr started))) :result) 'broken))))))

;; ====== MEANWHILE, AND AGAIN ======

(ert-deftest agent-workflow-merge/main-moved-as-it-lands ()
  "Main moved once it was looked at, checked out or not: git doesn't move
it to the merge, tried again on it, and merged with the caller's message.
Checked out nowhere, main alone moves: no file of yours is touched."
  (pcase-dolist (`(,name ,yours ,at ,move) '(("lands-checkout" "main" "status" ("merge" "-q" "--ff-only" "other"))
                                             ("lands-branch" "mine" "worktree" ("branch" "-f" "main" "other"))))
    (ert-info (name)
      (agent-workflow-test-merge name
        (agent-workflow-test-merge--branch "other" "other.el" "other\n")
        (unless (equal yours "main")
          (agent-workflow-test-merge--git "checkout" "-q" "-b" yours))
        (let ((other (agent-workflow-test-merge--git "rev-parse" "other"))
              (started nil))
          (agent-workflow-test-merge--asking
              (lambda (args)
                (when (and move (equal (car args) at))
                  (let ((default-directory project))
                    (apply #'call-process "git" nil nil nil (prog1 move (setq move nil))))))
            (setq started (agent-workflow-test-merge--start "feat/x" :message "Lexer: two"))
            (should (agent-workflow-test-merge--wait (cdr started))))
          (should-not move)
          (should (eq (plist-get (agent-workflow-test-merge--result started) :result) 'merged))
          (should (equal (agent-workflow-test-merge--git "rev-parse" "main^1") other))
          (should (equal (agent-workflow-test-merge--git "log" "-1" "--format=%s" "main") "Lexer: two"))
          (should (equal (agent-workflow-test-merge--git "show" "main:lexer.el") "two"))
          (unless (equal yours "main")
            (should (equal (agent-workflow-test-merge--git "show" "HEAD:lexer.el") "one"))))))))

(ert-deftest agent-workflow-merge/its-place-asks-git ()
  "What a merge's place asks git, as a run's does for its suite's
environment, Emacs doesn't wait on either; its error is the merge's."
  (agent-workflow-test-merge "place"
    (cl-flet ((merge (place)
                (let ((result nil))
                  (agent-workflow--merge-start :project project :branch "feat/x" :suite "test $AT = main" :place place
                                               :callback (lambda (ended) (setq result ended)))
                  (should (agent-workflow-test-merge--wait (lambda () result)))
                  (agent-workflow-test-merge--nothing-left)
                  result)))
      (let ((result (merge (lambda (_) (agent-workflow--git "rev-parse" "--verify" "nope")))))
        (should (eq (plist-get result :result) 'broken))
        ;; With what git said.
        (should (string-match-p "\\`git rev-parse: fatal: " (plist-get result :why))))
      (should (eq (plist-get (merge (lambda (_)
                                      (list :directory (expand-file-name ".git/suite" project)
                                            :log (expand-file-name ".git/suite/log" project)
                                            :environment (list (concat "AT=" (agent-workflow--git "branch" "--show-current"))))))
                             :result)
                  'merged)))))

(ert-deftest agent-workflow-merge/again-after-it-was-cut-off ()
  "Emacs stopped in the middle, its worktree left, locked half made or not
one git knows: called again, merged, none left; cut off once merged:
nothing to merge, none left either."
  (agent-workflow-test-merge "cut-off"
    (let ((directory (directory-file-name (agent-workflow-snapshot-directory project "feat-x" "merge-try"))))
      (agent-workflow--keep-out-of-git project)
      (agent-workflow-test-merge--git "worktree" "add" "-q" "--detach" directory "main")
      (agent-workflow-test-merge--git "worktree" "lock" "--reason" "initializing" directory)
      (write-region "half" nil (expand-file-name "lexer.el" directory) nil 'silent)
      (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result)
                  'merged))
      (agent-workflow-test-merge--git "worktree" "add" "-q" "--detach" directory "main")
      (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result)
                  'nothing))
      (make-directory directory t)
      (write-region "" nil (expand-file-name "left" directory) nil 'silent)
      (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result)
                  'nothing)))))

(ert-deftest agent-workflow-merge/one-at-a-time ()
  "Two merges in one project: the second's begun once the first is over,
on the main branch it left; one in another project waits for neither."
  (agent-workflow-test-merge "one-other"
    (let ((other project))
      (agent-workflow-test-merge "one"
        (agent-workflow-test-merge--branch "feat/y" "parser.el" "new\n")
        (let* ((order nil)
               (merge (lambda (project branch &rest args)
                        (apply #'agent-workflow-merge-branch project branch
                               (lambda (result) (push (list branch (plist-get result :result)) order)) args)))
               (go (agent-workflow-test-tmp-file "merge/one-go"))
               (first (funcall merge project "feat/x"
                               :suite (format "while [ ! -f %s ]; do sleep 0.05; done" (shell-quote-argument go))))
               (second (funcall merge (directory-file-name project) "feat/y" :suite "test \"$(cat lexer.el)\" = two")))
          (agent-workflow-test-merge--suite-runs (list first))
          (funcall merge other "feat/x")
          (should (agent-workflow-test-merge--wait (lambda () order)))
          (should (equal order '(("feat/x" merged))))
          (should (eq (agent-workflow--merging-state second) 'queued))
          (write-region "" nil go nil 'silent)
          (should (agent-workflow-test-merge--wait (lambda () (length= order 3))))
          (should (equal (seq-take order 2) '(("feat/y" merged) ("feat/x" merged))))
          (agent-workflow-test-merge--nothing-left)
          (should (equal (agent-workflow-test-merge--git "show" "main:parser.el") "new")))))))

(ert-deftest agent-workflow-merge/a-merge-of-yours-under-way ()
  "Your own merge under way in your checkout: it broke, yours left alone."
  (agent-workflow-test-merge "yours"
    (agent-workflow-test-merge--branch "feat/y" "parser.el" "new\n")
    (agent-workflow-test-merge--git "merge" "-q" "--no-ff" "--no-commit" "feat/y")
    (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result)
                'broken))
    (should (file-exists-p ".git/MERGE_HEAD"))
    (should (equal (agent-workflow--git-lines "status" "--porcelain") '("A  parser.el")))))

(ert-deftest agent-workflow-merge/emacs-quits-as-it-lands ()
  "Your checkout being moved to the merge: not stopped any more, and Emacs
quitting waits for it."
  (agent-workflow-test-merge "quits"
    ;; Held by a hook once your checkout has moved, until .git/go is there (10 s
    ;; at most): git alone can be done between two looks.  Not in the merge it
    ;; tries, whose .git is a file.
    (agent-workflow-test-merge--hook
     "post-merge"
     "test -d .git || exit 0\nn=0\nwhile [ ! -e .git/go ] && [ $n -lt 200 ]; do sleep 0.05; n=$((n+1)); done")
    (let* ((started (agent-workflow-test-merge--start "feat/x"))
           (merging (car started)))
      (should (agent-workflow-test-merge--wait (lambda () (eq (agent-workflow--merging-state merging) 'landing))))
      (should-not (agent-workflow-merge-stop merging))
      (should (memq #'agent-workflow--merge-kill-emacs-h kill-emacs-hook))
      (should (agent-workflow--merging-process merging))
      (run-at-time 0.3 nil #'write-region "" nil (expand-file-name ".git/go") nil 'silent)
      (agent-workflow--merge-kill-emacs-h)
      (should-not (agent-workflow--merging-process merging))
      (should (eq (plist-get (agent-workflow-test-merge--result started) :result) 'merged)))))

;; ====== SEVERAL BRANCHES, ONE SUITE ======

(defmacro agent-workflow-test-batch (name &rest body)
  "BODY as in `agent-workflow-test-merge', NAME its repository's.
feat/y adds y.el, and feat/z z.el; `main' is main's commit, and `ran' a file:
\"echo >> RAN\" in a suite, say."
  (declare (indent 1))
  `(agent-workflow-test-merge ,name
     (agent-workflow-test-merge--branch "feat/y" "y.el" "y\n")
     (agent-workflow-test-merge--branch "feat/z" "z.el" "z\n")
     (let ((main (agent-workflow-test-merge--git "rev-parse" "main"))
           (ran (agent-workflow-test-tmp-file (concat "merge/" ,name "-ran"))))
       (ignore main ran)
       ,@body)))

(defun agent-workflow-test-batch--start (branches &rest args)
  "BRANCHES, a name or a plist each, started as a batch with ARGS.
\(MERGE . RESULTS), as `agent-workflow-test-merge--start' gives them."
  (let* ((results nil)
         (merge (apply #'agent-workflow-merge-batch default-directory
                       (mapcar (lambda (branch) (if (stringp branch) (list :branch branch) branch)) branches)
                       (lambda (result) (push result results)) args)))
    (should-not results)
    (cons merge (lambda () results))))

(defun agent-workflow-test-batch--ran (file)
  "The lines of FILE, nil if it isn't there."
  (when (file-exists-p file)
    (split-string (with-temp-buffer (insert-file-contents file) (buffer-string)) "\n" t)))

(ert-deftest agent-workflow-merge/batch-merged ()
  "Three branches: a merge commit each, in the order given, its second parent
the branch's tip, its message its own; the suite run once, on the last."
  (agent-workflow-test-batch "batch"
    (let* ((process-environment (cons "BRANCH=old" process-environment))
           (result (agent-workflow-test-merge--result
                    (agent-workflow-test-batch--start
                     '((:branch "feat/y" :name "demo-2") "feat/x" (:branch "feat/z" :message "Z: added"))
                     :suite (format "echo run >> %s\necho \"${BRANCH-unset} $MAIN_BRANCH\"\necho \"$BRANCHES\"\ncat lexer.el y.el z.el"
                                    (shell-quote-argument ran)))))
           (merges (plist-get result :merges))
           (commits (split-string (agent-workflow-test-merge--git "log" "--first-parent" "--reverse" "--format=%H" (concat main "..main")))))
      (should (eq (plist-get result :result) 'merged))
      (should (equal (plist-get result :into) "main"))
      (should (equal (agent-workflow-test-merges--each result) '(merged merged merged)))
      (should (equal (mapcar (lambda (merge) (plist-get merge :branch)) merges) '("feat/y" "feat/x" "feat/z")))
      (should (equal (mapcar (lambda (merge) (plist-get merge :commit)) merges) commits))
      (agent-workflow-test-merge--as-it-was (plist-get result :commit))
      (should (equal (plist-get result :commit) (car (last commits))))
      (dolist (merge merges)
        (should (equal (agent-workflow-test-merge--git "rev-parse" (concat (plist-get merge :commit) "^2"))
                       (agent-workflow-test-merge--git "rev-parse" (plist-get merge :branch)))))
      (should (equal (split-string (agent-workflow-test-merge--git "log" "--first-parent" "--reverse" "--format=%s" (concat main "..main")) "\n")
                     '("Merge feat/y (demo-2)" "Merge feat/x" "Z: added")))
      (should (equal (agent-workflow-test-batch--ran ran) '("run")))
      (should (equal (agent-workflow-test-batch--ran ".agent-shell/agent-workflow/merges/demo-2.log")
                     '("unset main" "feat/y" "feat/x" "feat/z" "two" "y" "z")))
      ;; Again: every one is there.
      (let ((again (agent-workflow-test-merge--result (agent-workflow-test-batch--start '("feat/y" "feat/x") :suite "exit 1"))))
        (should (eq (plist-get again :result) 'nothing))
        (should (equal (agent-workflow-test-merges--each again) '(nothing nothing)))))))

(ert-deftest agent-workflow-merge/batch-of-one ()
  "One branch: its suite has BRANCH, as a merge's does, and BRANCHES, as both."
  (agent-workflow-test-batch "batch-one"
    (let ((suite (format "echo \"$BRANCH $BRANCHES\" >> %s" (shell-quote-argument ran))))
      (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-batch--start '("feat/x") :suite suite)) :result)
                  'merged))
      (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/y" :suite suite)) :result)
                  'merged)))
    (should (equal (agent-workflow-test-batch--ran ran) '("feat/x feat/x" "feat/y feat/y")))))

(ert-deftest agent-workflow-merge/batch-nothing-of-its-own ()
  "A branch in main already, and one that an earlier one of the batch has all
of: no merge of theirs, the others merged."
  (agent-workflow-test-batch "batch-nothing"
    (agent-workflow-test-merge--git "branch" "feat/old" "main")
    (agent-workflow-test-merge--git "branch" "feat/within" "feat/x")
    (agent-workflow-test-merge--git "checkout" "-q" "feat/x")
    (agent-workflow-test-merge--commit "more.el" "more\n")
    (agent-workflow-test-merge--git "checkout" "-q" "main")
    (let ((result (agent-workflow-test-merge--result
                   (agent-workflow-test-batch--start '("feat/old" "feat/x" "feat/within" "feat/y")))))
      (should (eq (plist-get result :result) 'merged))
      (should (equal (agent-workflow-test-merges--each result) '(nothing merged nothing merged)))
      (should (= (length (split-string (agent-workflow-test-merge--git "log" "--first-parent" "--format=%H" (concat main "..main")))) 2)))))

(ert-deftest agent-workflow-merge/batch-those-that-cannot ()
  "Each that can't be merged is found before the suite runs, and told: one
that conflicts with main, one with an earlier branch, one that needs a go, one
with a file of yours in its way, one that isn't there.  None lands."
  (agent-workflow-test-batch "batch-cannot"
    (agent-workflow-test-merge--branch "feat/main" "both.el" "theirs\n")
    (agent-workflow-test-merge--branch "feat/x2" "lexer.el" "three\n")
    (agent-workflow-test-merge--branch "feat/go" ".agent-workflow/check.sh" "exit 0\n")
    (agent-workflow-test-merge--commit "both.el" "yours\n")
    (write-region "mine\n" nil "z.el" nil 'silent)
    (let* ((main (agent-workflow-test-merge--git "rev-parse" "main"))
           (result (agent-workflow-test-merge--result
                    (agent-workflow-test-batch--start
                     '("feat/y" "feat/main" "feat/x" "feat/x2" "feat/go" "feat/z" "feat/none")
                     :suite (concat "echo >> " (shell-quote-argument ran)))))
           (merges (plist-get result :merges)))
      (should (eq (plist-get result :result) 'conflict))
      (should (equal (plist-get result :branch) "feat/main"))
      (should (equal (plist-get result :files) '("both.el")))
      (should (equal (agent-workflow-test-merges--each result) '(held conflict held conflict needs-go waiting broken)))
      ;; What was merged before it may be what it conflicts with.
      (should (equal (plist-get (nth 1 merges) :with) '("feat/y")))
      (should (equal (plist-get (nth 3 merges) :with) '("feat/y" "feat/x")))
      (should (equal (plist-get (nth 3 merges) :files) '("lexer.el")))
      (should (equal (plist-get (nth 4 merges) :files) '(".agent-workflow/check.sh")))
      (should (equal (plist-get (nth 5 merges) :files) '("z.el")))
      (should (string-search "your checkout has changes in z.el" (plist-get (nth 5 merges) :why)))
      (should (string-prefix-p "no branch feat/none in " (plist-get (nth 6 merges) :why)))
      (should-not (file-exists-p ran))
      (should (equal (agent-workflow-test-merge--git "rev-parse" "main") main))
      ;; The first tried, with main alone.
      (should-not (plist-get (car (plist-get (agent-workflow-test-merge--result
                                              (agent-workflow-test-batch--start '("feat/main" "feat/y")))
                                             :merges))
                             :with))
      (should (equal (agent-workflow-test-merges--each
                      (agent-workflow-test-merge--result
                       (agent-workflow-test-batch--start '("feat/y" "feat/x" (:branch "feat/go" :go t)))))
                     '(merged merged merged))))))

(ert-deftest agent-workflow-merge/batch-refused-by-a-hook ()
  "One whose merge a hook refuses: broken, by itself, the next tried from
where the one before it left."
  (agent-workflow-test-batch "batch-hook"
    (agent-workflow-test-merge--hook "commit-msg" "grep -q feat/x \"$1\" || exit 0\necho not today >&2\nexit 1")
    (let ((result (agent-workflow-test-merge--result (agent-workflow-test-batch--start '("feat/y" "feat/x" "feat/z")))))
      (should (eq (plist-get result :result) 'broken))
      (should (equal (plist-get result :branch) "feat/x"))
      (should (string-search "not today" (plist-get result :why)))
      (should (equal (agent-workflow-test-merges--each result) '(held broken held)))
      (agent-workflow-test-merge--as-it-was main))))

(ert-deftest agent-workflow-merge/batch-main-elsewhere ()
  "Main checked out in another worktree: every branch waits, saying where,
no suite run."
  (agent-workflow-test-batch "batch-elsewhere"
    (agent-workflow-test-merge--git "checkout" "-q" "-b" "mine")
    (agent-workflow-test-merge--git "worktree" "add" "-q" (agent-workflow-test-tmp-file "merge/batch-elsewhere-main") "main")
    (let ((started (agent-workflow-test-batch--start '("feat/x" "feat/y") :suite (concat "echo >> " (shell-quote-argument ran)))))
      (should (agent-workflow-test-merge--wait (cdr started)))
      (let ((result (car (funcall (cdr started)))))
        (should (eq (plist-get result :result) 'waiting))
        (should-not (plist-get result :files))
        (should (string-prefix-p "main is checked out in " (plist-get result :why)))
        (should (equal (agent-workflow-test-merges--each result) '(waiting waiting)))
        (should-not (file-exists-p ran))))))

(ert-deftest agent-workflow-merge/batch-suite-failed ()
  "Its suite failed: main is as it was, no branch at fault told."
  (agent-workflow-test-batch "batch-suite"
    (let ((result (agent-workflow-test-merge--result
                   (agent-workflow-test-batch--start '("feat/x" "feat/y") :name "demo-1" :suite "echo broken; exit 7"))))
      (should (eq (plist-get result :result) 'suite-failed))
      (should (eql (plist-get result :status) 7))
      (should (equal (plist-get result :output) "broken\n"))
      (should (string-suffix-p "/merges/demo-1.log" (plist-get result :log)))
      (should-not (plist-get result :branch))
      (should (equal (agent-workflow-test-merges--each result) '(held held)))
      (agent-workflow-test-merge--as-it-was main))))

(ert-deftest agent-workflow-merge/batch-main-moved ()
  "Main moved while its suite ran: every branch tried again on it, its suite
too, and what moved it is kept."
  (agent-workflow-test-batch "batch-moved"
    (let ((started (agent-workflow-test-batch--start
                    '("feat/x" "feat/y") :suite (format "echo run >> %s; test -f go || sleep 1" (shell-quote-argument ran)))))
      (agent-workflow-test-merge--suite-runs started)
      (agent-workflow-test-merge--commit "go" "yours\n")
      (let ((yours (agent-workflow-test-merge--git "rev-parse" "main"))
            (result (agent-workflow-test-merge--result started)))
        (should (equal (agent-workflow-test-merges--each result) '(merged merged)))
        (should (equal (agent-workflow-test-merge--git "rev-parse" "main~2") yours))
        (agent-workflow-test-merge--as-it-was (plist-get result :commit))
        (should (equal (agent-workflow-test-batch--ran ran) '("run" "run")))))))

(ert-deftest agent-workflow-merge/batch-your-change-meanwhile ()
  "A file you change while its suite runs: the branch it's in the way of
waits, and none lands."
  (agent-workflow-test-batch "batch-mine"
    (let ((started (agent-workflow-test-batch--start '("feat/x" "feat/y") :suite "test -f \"$MAIN/y.el\" || sleep 1")))
      (agent-workflow-test-merge--suite-runs started)
      (write-region "mine\n" nil "y.el" nil 'silent)
      (let ((result (agent-workflow-test-merge--result started)))
        (should (eq (plist-get result :result) 'waiting))
        (should (equal (plist-get result :branch) "feat/y"))
        (should (equal (agent-workflow-test-merges--each result) '(held waiting)))
        (should (equal (agent-workflow-test-merge--git "rev-parse" "main") main))))))

(ert-deftest agent-workflow-merge/batch-stopped ()
  "Stopped while its suite runs: none merged, its worktree gone; the next
merge in the project begins."
  (agent-workflow-test-batch "batch-stopped"
    (let ((started (agent-workflow-test-batch--start '("feat/x" "feat/y") :suite "exec sleep 60")))
      (agent-workflow-test-merge--suite-runs started)
      (should (agent-workflow-merge-stop (car started)))
      (let ((result (agent-workflow-test-merge--result started)))
        (should (eq (plist-get result :result) 'stopped))
        (should (equal (agent-workflow-test-merges--each result) '(held held))))
      (should-not (agent-workflow-merge-stop (car started)))
      (agent-workflow-test-merge--as-it-was main)
      (should (eq (plist-get (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/x")) :result) 'merged)))))

(ert-deftest agent-workflow-merge/batch-asked-wrong ()
  "No branch, one with no :branch, or a key there isn't: an error, nothing begun."
  (agent-workflow-test-batch "batch-wrong"
    (dolist (branches '(nil ((:name "demo-1")) ((:branch "feat/x" :suite "make test"))))
      (should-error (agent-workflow-merge-batch project branches #'ignore))
      (should-not agent-workflow--merges))
    (agent-workflow-test-merge--as-it-was main)))

(ert-deftest agent-workflow-merge/batch-its-environment ()
  "A variable unset for a suite is taken out of Emacs's: no name alone is left
for Emacs, which may then lose another one that begins so."
  (let ((process-environment '("BRANCH=old" "BRANCHES=older" "HOME=/h" "BRANCH")))
    (should (equal (agent-workflow--process-environment '("BRANCH" "BRANCHES=a\nb")) '("BRANCHES=a\nb" "BRANCHES=older" "HOME=/h")))
    (should (equal (agent-workflow--process-environment '("BRANCH=a" "MAIN=/m")) (append '("BRANCH=a" "MAIN=/m") process-environment)))
    (should (equal (agent-workflow--process-environment nil) process-environment))))

(ert-deftest agent-workflow-merge/autoloaded ()
  "Every kind of merge is there with only agent-workflow.el loaded."
  (with-temp-buffer
    (should (equal (apply #'call-process (expand-file-name invocation-name invocation-directory) nil t nil "-Q" "--batch"
                          (append (seq-mapcat (lambda (dir) (list "-L" (expand-file-name dir))) (seq-filter #'stringp load-path))
                                  (list "-l" "agent-workflow" "--eval"
                                        (prin1-to-string
                                         '(dolist (fn '(agent-workflow-merge-branch agent-workflow-merge-batch
                                                        agent-workflow-merge-branches agent-workflow-merge-stop))
                                            (unless (autoloadp (symbol-function fn)) (error "%s isn't" fn)))))))
                   0))))

;; ====== SEVERAL REPOSITORIES' AS ONE ======

(defmacro agent-workflow-test-merges (name &rest body)
  "BODY with two repositories, `lib' in `project', each as NAME's
\(`agent-workflow-test-merge').  Both have a main branch and feat/x."
  (declare (indent 1))
  `(agent-workflow-test-merge ,name
     (let ((outer project))
       (agent-workflow-test-merge (concat ,name "/lib")
         (let* ((lib project)
                (project outer)
                (default-directory project))
           ,@body)))))

(defun agent-workflow-test-merges--start (&rest merges)
  "MERGES (a folder, then its keys) of feat/x started as one: (MERGE . RESULTS).
As `agent-workflow-test-merge--start' gives them."
  (let* ((results nil)
         (merge (agent-workflow-merge-branches
                 (mapcar (lambda (merge) (append (list :project (car merge)) (cdr merge) (list :branch "feat/x"))) merges)
                 (lambda (result) (push result results)))))
    (should-not results)
    (cons merge (lambda () results))))

(defun agent-workflow-test-merges--result (started &rest folders)
  "The one result of STARTED, waited for; nothing of it left in FOLDERS."
  (should (agent-workflow-test-merge--wait (cdr started)))
  (agent-workflow-test-timers-run)
  (should (length= (funcall (cdr started)) 1))
  (dolist (default-directory folders)
    (agent-workflow-test-merge--nothing-left))
  (car (funcall (cdr started))))

(defun agent-workflow-test-merges--each (result)
  "What became of each repository in RESULT, in order."
  (mapcar (lambda (merge) (plist-get merge :result)) (plist-get result :merges)))

(defun agent-workflow-test-merges--main (folder)
  "The commit FOLDER's main branch is at."
  (let ((default-directory folder)) (agent-workflow-test-merge--git "rev-parse" "main")))

(defun agent-workflow-test-merges--suite-runs (started)
  "Wait for a suite of each of STARTED's merges to run."
  (dolist (member (agent-workflow--merging-group-members (car started)))
    (agent-workflow-test-merge--suite-runs (list member))))

(defun agent-workflow-test-merges--hook (folder script)
  "SCRIPT run in FOLDER once a merge lands in its checkout, not as it's tried."
  (let ((hook (expand-file-name ".git/hooks/post-merge" folder)))
    (make-directory (file-name-directory hook) t)
    ;; Git's own variables would have a git of SCRIPT's in FOLDER.
    (write-region (format "#!/bin/sh\n[ \"$(pwd -P)\" = %s ] || exit 0\nunset $(git rev-parse --local-env-vars)\n%s\n"
                          (shell-quote-argument (directory-file-name folder)) script)
                  nil hook nil 'silent)
    (set-file-modes hook #o755)))

(ert-deftest agent-workflow-merge/several-merged ()
  "Two repositories' branches merged as one, one repository in the other:
each its own suite, in its own merge; again: nothing to merge."
  (agent-workflow-test-merges "several"
    (let* ((there "test \"$PWD\" = \"$WORKTREE\" && test \"$(cat lexer.el)\" = two && test \"$MAIN\" = ")
           (result (agent-workflow-test-merges--result
                    (agent-workflow-test-merges--start
                     (list lib :suite (concat there (shell-quote-argument (directory-file-name lib))))
                     (list project :suite (concat there (shell-quote-argument (directory-file-name project))) :name "demo-1"))
                    project lib)))
      (should (eq (plist-get result :result) 'merged))
      (should (equal (plist-get result :merges)
                     (cl-loop for folder in (list lib project)
                              collect (list :project folder :result 'merged
                                            :commit (agent-workflow-test-merges--main folder)
                                            :branch "feat/x" :into "main"))))
      (dolist (default-directory (list lib project))
        (should (equal (agent-workflow-test-merge--git "show" "main:lexer.el") "two"))
        (should (equal (with-temp-buffer (insert-file-contents "lexer.el") (buffer-string)) "two\n")))
      (should (equal (agent-workflow-test-merge--git "log" "-1" "--format=%s") "Merge feat/x (demo-1)"))
      (setq result (agent-workflow-test-merges--result
                    (agent-workflow-test-merges--start (list lib) (list project)) project lib))
      (should (eq (plist-get result :result) 'nothing))
      (should (equal (agent-workflow-test-merges--each result) '(nothing nothing))))))

(ert-deftest agent-workflow-merge/several-one-cannot ()
  "The second conflicts, fails its suite, needs a go or has no such branch:
neither main branch moves, the first's suite stopped, the result the
second's."
  (agent-workflow-test-merges "cannot"
    (let ((default-directory lib))
      (agent-workflow-test-merge--branch "feat/conflict" "new.el" "theirs\n")
      (agent-workflow-test-merge--branch "feat/go" ".agent-workflow/a.sh" "a\n")
      (agent-workflow-test-merge--commit "new.el" "yours\n"))
    (let ((mains (mapcar #'agent-workflow-test-merges--main (list project lib))))
      (pcase-dolist (`(,keys . ,said) '(((:branch "feat/conflict") :result conflict :files ("new.el"))
                                        ((:suite "echo broken; exit 7") :result suite-failed :status 7 :output "broken\n")
                                        ((:branch "feat/go") :result needs-go :files (".agent-workflow/a.sh"))
                                        ((:branch "feat/none") :result broken)))
        (ert-info ((format "%S" keys))
          (let ((result (agent-workflow-test-merges--result
                         (agent-workflow-test-merges--start (list project :suite "exec sleep 60") (cons lib keys))
                         project lib)))
            (should (equal (plist-get result :project) lib))
            (cl-loop for (key value) on said by #'cddr
                     do (should (equal (plist-get result key) value)))
            (should (equal (agent-workflow-test-merges--each result) (list 'held (plist-get said :result))))
            (should (equal (plist-get (car (plist-get result :merges)) :why)
                           (format "%s couldn't be merged" (abbreviate-file-name (directory-file-name lib)))))
            (should (equal (mapcar #'agent-workflow-test-merges--main (list project lib)) mains))))))))

(ert-deftest agent-workflow-merge/several-one-passed-first ()
  "The first passed, and waits, as the second's suite fails: it doesn't land."
  (agent-workflow-test-merges "passed"
    (let* ((mains (mapcar #'agent-workflow-test-merges--main (list project lib)))
           (go (agent-workflow-test-tmp-file "merge/passed-go"))
           (started (agent-workflow-test-merges--start
                     (list project)
                     (list lib :suite (format "while [ ! -f %s ]; do sleep 0.05; done; exit 1" (shell-quote-argument go)))))
           (first (car (agent-workflow--merging-group-members (car started)))))
      (should (agent-workflow-test-merge--wait (lambda () (eq (agent-workflow--merging-state first) 'ready))))
      (write-region "" nil go nil 'silent)
      (let ((result (agent-workflow-test-merges--result started project lib)))
        (should (eq (plist-get result :result) 'suite-failed))
        (should (equal (agent-workflow-test-merges--each result) '(held suite-failed))))
      (should (equal (mapcar #'agent-workflow-test-merges--main (list project lib)) mains)))))

(ert-deftest agent-workflow-merge/several-your-changes ()
  "Your changed file in the way in the second: neither lands, yours is as
it was.  In both: both say so.  Out of the way, they merge."
  (agent-workflow-test-merges "changes"
    (let ((mains (mapcar #'agent-workflow-test-merges--main (list project lib))))
      (pcase-dolist (`(,changed . ,each) `(((,lib) held waiting) ((,project ,lib) waiting waiting)))
        (dolist (folder changed)
          (write-region "mine\n" nil (expand-file-name "lexer.el" folder) nil 'silent))
        (let ((result (agent-workflow-test-merges--result
                       (agent-workflow-test-merges--start (list project) (list lib)) project lib)))
          (should (eq (plist-get result :result) 'waiting))
          (should (equal (plist-get result :project) (car changed)))
          (should (equal (plist-get result :files) '("lexer.el")))
          (should (equal (agent-workflow-test-merges--each result) each)))
        (should (equal (mapcar #'agent-workflow-test-merges--main (list project lib)) mains))
        (dolist (folder changed)
          (should (equal (with-temp-buffer (insert-file-contents (expand-file-name "lexer.el" folder)) (buffer-string))
                         "mine\n"))))
      (dolist (default-directory (list project lib))
        (agent-workflow-test-merge--git "checkout" "-q" "lexer.el"))
      (should (eq (plist-get (agent-workflow-test-merges--result
                              (agent-workflow-test-merges--start (list project) (list lib)) project lib)
                             :result)
                  'merged)))))

(ert-deftest agent-workflow-merge/several-main-moved ()
  "A main branch moved as the suites ran: its merge is tried and tested
again before either lands, the other's isn't."
  (agent-workflow-test-merges "several-moved"
    (let* ((runs (agent-workflow-test-tmp-file "merge/several-runs"))
           (go (agent-workflow-test-tmp-file "merge/several-go"))
           ;; Each run says where the other's main branch is.
           (suite (lambda (name other)
                    (format "echo %s $(git -C %s rev-parse main) >> %s\nwhile [ ! -f %s ]; do sleep 0.05; done" name
                            (shell-quote-argument other) (shell-quote-argument runs) (shell-quote-argument go))))
           (project-main (agent-workflow-test-merges--main project))
           (lib-main (agent-workflow-test-merges--main lib))
           (started (agent-workflow-test-merges--start (list project :suite (funcall suite "project" lib))
                                                       (list lib :suite (funcall suite "lib" project))))
           (yours nil))
      (agent-workflow-test-merges--suite-runs started)
      (should (agent-workflow-test-merge--wait
               (lambda () (and (file-exists-p runs)
                               (with-temp-buffer (insert-file-contents runs) (= (count-lines (point-min) (point-max)) 2))))))
      (let ((default-directory lib)) (agent-workflow-test-merge--commit "yours.el" "yours\n"))
      (setq yours (agent-workflow-test-merges--main lib))
      (write-region "" nil go nil 'silent)
      (should (eq (plist-get (agent-workflow-test-merges--result started project lib) :result) 'merged))
      (let ((default-directory lib))
        (should (equal (agent-workflow-test-merge--git "rev-parse" "main^1") yours)))
      (let ((lines (with-temp-buffer (insert-file-contents runs) (split-string (buffer-string) "\n" t))))
        (should (equal (sort (seq-take lines 2) #'string<) (list (concat "lib " project-main) (concat "project " lib-main))))
        ;; Once more, the first not landed yet.
        (should (equal (nthcdr 2 lines) (list (concat "lib " project-main))))))))

(ert-deftest agent-workflow-merge/several-partly ()
  "The second can't land once the first did, a file changed or its main
branch moved in between: the first stays, the third isn't tried, and the
result says so.  Again: the rest merge."
  (dolist (case '(("partly-file" waiting "echo mine > %s/lexer.el")
                  ("partly-moved" moved "git -C %s commit -q --allow-empty -m Yours")))
    (ert-info ((car case))
      (agent-workflow-test-merges (car case)
        (let ((second project)
              (lib-main (agent-workflow-test-merges--main lib)))
          (agent-workflow-test-merge (concat (car case) "-third")
            (let ((third project)
                  (third-main (agent-workflow-test-merges--main project)))
              (agent-workflow-test-merges--hook
               lib (format (nth 2 case) (shell-quote-argument (directory-file-name second))))
              (let ((result (agent-workflow-test-merges--result
                             (agent-workflow-test-merges--start (list lib) (list second) (list third)) lib second third)))
                (should (eq (plist-get result :result) 'partly))
                (should (equal (plist-get result :project) second))
                (should (equal (agent-workflow-test-merges--each result) (list 'merged (nth 1 case) 'held)))
                (should (plist-get (nth 1 (plist-get result :merges)) :why))
                (should (equal (plist-get (car (plist-get result :merges)) :commit) (agent-workflow-test-merges--main lib))))
              (should-not (equal (agent-workflow-test-merges--main lib) lib-main))
              (should (equal (agent-workflow-test-merges--main third) third-main))
              (let ((default-directory second))
                (should (equal (agent-workflow-test-merge--git "show" "main:lexer.el") "one"))
                (agent-workflow-test-merge--git "checkout" "-q" "lexer.el"))
              (let ((result (agent-workflow-test-merges--result
                             (agent-workflow-test-merges--start (list lib) (list second) (list third)) lib second third)))
                (should (eq (plist-get result :result) 'merged))
                (should (equal (agent-workflow-test-merges--each result) '(nothing merged merged)))))))))))

(ert-deftest agent-workflow-merge/several-in-turn ()
  "Two that share two repositories, in a different order, and one of a
branch alone before or after them: each begins once it's the next in all of
its repositories, and all end."
  (agent-workflow-test-merges "turn"
    (dolist (default-directory (list project lib))
      (agent-workflow-test-merge--branch "feat/y" "y.el" "y\n")
      (agent-workflow-test-merge--branch "feat/z" "z.el" "z\n"))
    (let* ((order nil)
           (go (agent-workflow-test-tmp-file "merge/turn-go"))
           (ended (lambda (name) (lambda (result) (push (list name (plist-get result :result)) order))))
           (alone (agent-workflow-merge-branch
                   lib "feat/z" (funcall ended "alone")
                   :suite (format "while [ ! -f %s ]; do sleep 0.05; done" (shell-quote-argument go))))
           (first (agent-workflow-merge-branches `((:project ,project :branch "feat/x") (:project ,lib :branch "feat/x"))
                                                 (funcall ended "first")))
           (second (agent-workflow-merge-branches `((:project ,lib :branch "feat/y") (:project ,project :branch "feat/y"))
                                                  (funcall ended "second"))))
      (agent-workflow-merge-branch project "feat/z" (funcall ended "last"))
      (agent-workflow-test-merge--suite-runs (list alone))
      ;; Next in the project, not in lib: none of it begins.
      (should (eq (agent-workflow--merging-group-state first) 'queued))
      (should (equal (mapcar #'agent-workflow--merging-state (agent-workflow--merging-group-members first)) '(queued queued)))
      (should (eq (agent-workflow--merging-group-state second) 'queued))
      (write-region "" nil go nil 'silent)
      (should (agent-workflow-test-merge--wait (lambda () (length= order 4))))
      (should (equal (reverse order) '(("alone" merged) ("first" merged) ("second" merged) ("last" merged))))
      (dolist (default-directory (list project lib))
        (agent-workflow-test-merge--nothing-left)
        (should (equal (agent-workflow-test-merge--git "show" "main:y.el") "y"))
        (should (equal (agent-workflow-test-merge--git "show" "main:z.el") "z"))))))

(ert-deftest agent-workflow-merge/several-stopped ()
  "Stopped as their suites run (both killed), or as they wait their turn:
neither lands, and the next begins; too late once it's over."
  (agent-workflow-test-merges "several-stopped"
    (let* ((mains (mapcar #'agent-workflow-test-merges--main (list project lib)))
           (first (agent-workflow-test-merges--start (list project :suite "exec sleep 60") (list lib :suite "exec sleep 60")))
           (second (agent-workflow-test-merges--start (list lib) (list project))))
      (agent-workflow-test-merges--suite-runs first)
      (let ((suites (mapcar #'agent-workflow--merging-process (agent-workflow--merging-group-members (car first)))))
        (should (agent-workflow-merge-stop (car second)))
        (should (agent-workflow-test-merge--wait (cdr second)))
        (should (seq-every-p #'process-live-p suites))
        (should (agent-workflow-merge-stop (car first)))
        (should-not (seq-some #'process-live-p suites)))
      (dolist (started (list first second))
        (let ((result (agent-workflow-test-merges--result started project lib)))
          (should (eq (plist-get result :result) 'stopped))
          (should-not (plist-get result :project))
          (should (equal (agent-workflow-test-merges--each result) '(stopped stopped))))
        (should-not (agent-workflow-merge-stop (car started))))
      (should (equal (mapcar #'agent-workflow-test-merges--main (list project lib)) mains)))
    ;; One passed already, and waits for the other.
    (let* ((started (agent-workflow-test-merges--start (list project) (list lib :suite "exec sleep 60")))
           (first (car (agent-workflow--merging-group-members (car started))))
           (next (agent-workflow-test-merges--start (list project) (list lib))))
      (should (agent-workflow-test-merge--wait (lambda () (eq (agent-workflow--merging-state first) 'ready))))
      (should (agent-workflow-merge-stop (car started)))
      (should (agent-workflow-test-merge--wait (cdr started)))
      (should (equal (agent-workflow-test-merges--each (car (funcall (cdr started)))) '(stopped stopped)))
      (should (eq (plist-get (agent-workflow-test-merges--result next project lib) :result) 'merged)))))

(ert-deftest agent-workflow-merge/several-stopped-as-looked-at ()
  "All passed, stopped as they're looked at before the first lands: neither
does, and the merge ends."
  (agent-workflow-test-merges "looked"
    (let ((mains (mapcar #'agent-workflow-test-merges--main (list project lib)))
          (started nil))
      (agent-workflow-test-merge--asking
          (lambda (args)
            (when (equal (car args) "status") (agent-workflow-merge-stop (car started))))
        (setq started (agent-workflow-test-merges--start (list project) (list lib)))
        (should (agent-workflow-test-merge--wait (cdr started))))
      (let ((result (agent-workflow-test-merges--result started project lib)))
        (should (eq (plist-get result :result) 'stopped))
        (should (equal (agent-workflow-test-merges--each result) '(stopped stopped))))
      (should (equal (mapcar #'agent-workflow-test-merges--main (list project lib)) mains)))))

(ert-deftest agent-workflow-merge/several-too-late ()
  "The first landing: not stopped any more, and Emacs quitting waits for
the second to land too."
  (agent-workflow-test-merges "late"
    (agent-workflow-test-merges--hook lib "sleep 0.5")
    (let* ((started (agent-workflow-test-merges--start (list lib) (list project)))
           (group (car started)))
      (should (agent-workflow-test-merge--wait (lambda () (eq (agent-workflow--merging-group-state group) 'landing))))
      (should-not (agent-workflow-merge-stop group))
      (agent-workflow--merge-kill-emacs-h)
      (should (eq (plist-get (car (funcall (cdr started))) :result) 'merged))
      (should (equal (agent-workflow-test-merges--each (agent-workflow-test-merges--result started project lib))
                     '(merged merged))))))

(ert-deftest agent-workflow-merge/several-asked-wrong ()
  "A repository twice, no branch or a key there isn't: an error, nothing
begun.  No merge at all: nothing."
  (agent-workflow-test-merges "wrong"
    (dolist (merges `(((:project ,project :branch "feat/x") (:project ,(directory-file-name project) :branch "feat/y"))
                      ((:project ,project))
                      ((:project ,project :branch "feat/x" :suit "make test"))))
      (should-error (agent-workflow-merge-branches merges #'ignore))
      (should-not agent-workflow--merges))
    (should (equal (agent-workflow-test-merges--result (agent-workflow-test-merges--start) project lib)
                   '(:result nothing :merges nil)))))

(provide 'agent-workflow-merge-tests)

;;; agent-workflow-merge-tests.el ends here
