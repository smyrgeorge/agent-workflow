;;; agent-workflow-merge-tests.el --- Tests for Agent workflow: a merge with no run  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-merge.el: `agent-workflow-merge-branch' in a repository of
;; its own, no .agent-workflow/ in it, no run: each of its results, the main
;; branch moving meanwhile, one after another, called again after it was cut
;; off.  The uses: merge step's are the steps' tests.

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
  "Wait for CONDITION, a function, 30 s at most; what it returned."
  (let ((end (+ (float-time) 30)) value)
    (while (and (not (setq value (funcall condition))) (< (float-time) end))
      (agent-workflow-test--pump 0.02))
    value))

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

(ert-deftest agent-workflow-merge/its-message-and-main-not-checked-out ()
  "Main checked out nowhere: moved, no file touched; the caller's message."
  (agent-workflow-test-merge "message"
    (agent-workflow-test-merge--git "checkout" "-q" "-b" "elsewhere")
    (should (eq (plist-get (agent-workflow-test-merge--result
                            (agent-workflow-test-merge--start "feat/x" :message "Lexer: two"))
                           :result)
                'merged))
    (should (equal (agent-workflow-test-merge--git "log" "-1" "--format=%s" "main") "Lexer: two"))
    (should (equal (agent-workflow-test-merge--git "show" "main:lexer.el") "two"))
    (should (equal (agent-workflow-test-merge--git "show" "HEAD:lexer.el") "one"))))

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

(ert-deftest agent-workflow-merge/waiting-main-elsewhere ()
  "Main checked out in another worktree: it waits, saying where."
  (agent-workflow-test-merge "elsewhere"
    (agent-workflow-test-merge--git "checkout" "-q" "-b" "mine")
    (let ((other (agent-workflow-test-tmp-file "merge/elsewhere-main"))
          (result nil))
      (agent-workflow-test-merge--git "worktree" "add" "-q" other "main")
      (let ((started (agent-workflow-test-merge--start "feat/x")))
        (should (agent-workflow-test-merge--wait (cdr started)))
        (setq result (car (funcall (cdr started)))))
      (should (eq (plist-get result :result) 'waiting))
      (should-not (plist-get result :files))
      (should (string-prefix-p "main is checked out in " (plist-get result :why))))))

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
      ;; While git makes its worktree.
      (let ((fourth (agent-workflow-test-merge--start "feat/x")))
        (should (agent-workflow-test-merge--wait (lambda () (agent-workflow--merging-process (car fourth)))))
        (should (agent-workflow-merge-stop (car fourth)))
        (should (eq (plist-get (agent-workflow-test-merge--result fourth) :result) 'stopped)))
      (agent-workflow-test-merge--as-it-was main))))

(ert-deftest agent-workflow-merge/broken ()
  "No such branch, no repository, a merge a hook refuses: broken, saying
why; the callback's own error keeps no merge after it from starting."
  (agent-workflow-test-merge "broken"
    (let ((main (agent-workflow-test-merge--git "rev-parse" "main"))
          (result (agent-workflow-test-merge--result (agent-workflow-test-merge--start "feat/none"))))
      (should (eq (plist-get result :result) 'broken))
      (should (string-prefix-p "no branch feat/none in " (plist-get result :why)))
      (make-directory ".git/hooks" t)
      (write-region "#!/bin/sh\necho not today >&2\nexit 1\n" nil ".git/hooks/commit-msg" nil 'silent)
      (set-file-modes ".git/hooks/commit-msg" #o755)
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

(ert-deftest agent-workflow-merge/main-moved-while-its-suite-ran ()
  "Main moved while its suite ran: tried again on it, its suite too."
  (agent-workflow-test-merge "moved"
    (let* ((runs (agent-workflow-test-tmp-file "merge/moved-runs"))
           (started (agent-workflow-test-merge--start
                     "feat/x" :suite (format "echo run >> %s; test -f go || sleep 1" (shell-quote-argument runs)))))
      (agent-workflow-test-merge--suite-runs started)
      (agent-workflow-test-merge--commit "go" "yours\n")
      (let ((yours (agent-workflow-test-merge--git "rev-parse" "main"))
            (result (agent-workflow-test-merge--result started)))
        (should (eq (plist-get result :result) 'merged))
        (should (equal (agent-workflow-test-merge--git "rev-parse" "main^1") yours))
        (agent-workflow-test-merge--as-it-was (plist-get result :commit))
        (should (equal (with-temp-buffer (insert-file-contents runs) (buffer-string)) "run\nrun\n"))))))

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
    ;; As it lands, git slow: held by a hook once it has moved.
    (make-directory ".git/hooks" t)
    (write-region "#!/bin/sh\nsleep 1\necho > .git/landed\n" nil ".git/hooks/post-merge" nil 'silent)
    (let* ((started (agent-workflow-test-merge--start "feat/x"))
           (merging (car started)))
      (should (agent-workflow-test-merge--wait
               (lambda ()
                 ;; Not in the merge it tries: only your checkout's.
                 (set-file-modes ".git/hooks/post-merge"
                                 (if (eq (agent-workflow--merging-state merging) 'landing) #o755 #o644))
                 (eq (agent-workflow--merging-state merging) 'landing))))
      (should-not (agent-workflow-merge-stop merging))
      (should (memq #'agent-workflow--merge-kill-emacs-h kill-emacs-hook))
      (agent-workflow--merge-kill-emacs-h)
      (should-not (agent-workflow--merging-process merging))
      (should (eq (plist-get (agent-workflow-test-merge--result started) :result) 'merged)))))

(provide 'agent-workflow-merge-tests)

;;; agent-workflow-merge-tests.el ends here
