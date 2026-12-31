;;; agent-workflow-place-tests.el --- Where a job works, made in the background  -*- lexical-binding: t; -*-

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

;; A job's worktree and snapshot, made with git in the background before its
;; first step (agent-workflow-place.el): Emacs free meanwhile, whatever the
;; repository's post-checkout hook does; stopped, paused, failing, cut off.

;;; Code:

(require 'agent-workflow-test-helper)

(defconst agent-workflow-test-place--reads "description: x
ticket: true
for: [feature]
jobs:
  look:
    steps:
      - run: git rev-parse HEAD
  see:
    steps:
      - run: git rev-parse HEAD
"
  "A workflow of two jobs that only read, neither needing the other.")

(defun agent-workflow-test-place--workflow (project text)
  "PROJECT's workflow feature is TEXT."
  (write-region text nil (expand-file-name ".agent-workflow/workflows/feature.yml" project) nil 'silent))

(defun agent-workflow-test-place--hook (project script)
  "PROJECT's post-checkout hook runs SCRIPT, sh's."
  (let ((file (expand-file-name ".git/hooks/post-checkout" project)))
    (make-directory (file-name-directory file) t)
    (write-region (concat "#!/bin/sh\n" script "\n") nil file nil 'silent)
    (set-file-modes file #o755)))

(defun agent-workflow-test-place--held-hook (project &optional where)
  "PROJECT's post-checkout hook notes it ran, then waits for a file.
Only in a folder WHERE matches, a pattern of sh's (nil: any).  A list:
the file it notes it in, a line each time, and the one it waits for."
  (let ((ran (expand-file-name ".git/hook-ran" project))
        (go (expand-file-name ".git/hook-go" project)))
    (agent-workflow-test-place--hook
     project (format "case \"$PWD\" in %s) ;; *) exit 0 ;; esac\necho x >> '%s'\nwhile [ ! -e '%s' ]; do sleep 0.05; done"
                     (or where "*") ran go))
    (list ran go)))

(defun agent-workflow-test-place--lines (file)
  "How many lines FILE has; 0 if it isn't there."
  (if (file-exists-p file)
      (with-temp-buffer (insert-file-contents file) (count-lines (point-min) (point-max)))
    0))

(defun agent-workflow-test-place--git (directory &rest args)
  "What git prints for ARGS in DIRECTORY."
  (let ((default-directory directory))
    (string-trim (with-temp-buffer (apply #'call-process "git" nil t nil args) (buffer-string)))))

(defun agent-workflow-test-place--idle-p (project)
  "Whether nothing holds a worktree's folder of PROJECT any more."
  (not (seq-some (lambda (dir) (string-prefix-p project dir)) (hash-table-keys agent-workflow--place-held))))

(defun agent-workflow-test-place--started (run)
  "How many jobs of RUN started, as its journal says."
  (seq-count (lambda (event) (equal event "job-started")) (agent-workflow-test-awr--journal run)))

(ert-deftest agent-workflow-place/git-asked-in-the-background ()
  "A job that edits, then one that reads: no `process-file' nor
`call-process' for their worktree, their snapshot or their branch; each
starts at the commit it records."
  (agent-workflow-test-awr "place-background"
    (write-region "---\ndescription: reads\ndeny: Edit, Write\n---\nRead it.\n" nil
                  (expand-file-name ".agent-workflow/agents/review.md" project))
    (let ((calls nil)
          (file (symbol-function 'process-file))
          (call (symbol-function 'call-process))
          (issue (agent-workflow-test-awr--issue project "Place"))
          (starting nil))
      (cl-letf* (((symbol-function 'process-file)
                  (lambda (program &rest args) (when starting (push (nthcdr 3 args) calls)) (apply file program args)))
                 ((symbol-function 'call-process)
                  (lambda (program &rest args) (when starting (push (nthcdr 3 args) calls)) (apply call program args)))
                 ;; Its prompt's, a script's: not asked for its place.
                 ((symbol-function 'agent-workflow-main-branch) (lambda (_project) "main"))
                 (start (symbol-function 'agent-workflow--place-make))
                 (placed (symbol-function 'agent-workflow--job-placed))
                 (agent (symbol-function 'agent-workflow-start-agent))
                 ((symbol-function 'agent-workflow--place-make)
                  (lambda (&rest args) (setq starting t) (apply start args)))
                 ((symbol-function 'agent-workflow--job-placed)
                  (lambda (run job where &rest args)
                    (should (equal (agent-workflow-test-place--git (car where) "rev-parse" "HEAD") (nth 2 where)))
                    (setq calls (seq-remove (lambda (args) (equal args '("rev-parse" "HEAD"))) calls))
                    (apply placed run job where args)))
                 ((symbol-function 'agent-workflow-start-agent)
                  (lambda (&rest args) (prog1 (apply agent args) (setq starting nil)))))
        (let ((run (agent-workflow-start-run project issue)))
          (should (agent-workflow-test-awr--agent run "build"))
          (should (equal (plist-get (agent-workflow--job run "build") :dir)
                         (agent-workflow-worktree-directory project issue)))
          (agent-workflow-test-awr--finish run "build")
          (should (agent-workflow-test-awr--agent run "review"))
          (should (equal (plist-get (agent-workflow--job run "review") :dir)
                         (agent-workflow-snapshot-directory project issue "review")))
          ;; Asked of git, Emacs waiting: nothing of where they work.
          (should-not (seq-filter (lambda (args) (or (member "worktree" args) (member "rev-parse" args)
                                                     (member "for-each-ref" args) (member "branch" args)))
                                  calls)))))))

(ert-deftest agent-workflow-place/emacs-free-while-a-hook-runs ()
  "The post-checkout hook held: timers fire; two jobs starting at once are
started once each, looked at again or not, their worktree made once;
nothing of theirs runs until it's there."
  (agent-workflow-test-awr "place-hook"
    (agent-workflow-test-place--workflow project agent-workflow-test-place--reads)
    (pcase-let* ((`(,ran ,go) (agent-workflow-test-place--held-hook project))
                 (issue (agent-workflow-test-awr--issue project "Hook"))
                 (run (agent-workflow-start-run project issue))
                 (fired 0)
                 (timer (run-at-time 0 0.05 (lambda () (cl-incf fired)))))
      (unwind-protect
          (progn
            (should (agent-workflow-test-awr--wait (lambda () (file-exists-p ran))))
            (setq fired 0)
            (agent-workflow-test-sleep 0.5)
            (should (>= fired 3))
            (dotimes (_ 3) (agent-workflow-tick))
            (agent-workflow-test-sleep 0.2)
            (should (= (agent-workflow-test-place--lines ran) 1))
            (should (equal (mapcar (lambda (job) (plist-get (cdr job) :status)) (agent-workflow-run-jobs run))
                           '(running running)))
            (should (equal (agent-workflow-run-why run) "look: waiting for its worktree"))
            (should (= (agent-workflow-test-place--started run) 0))
            (write-region "" nil go nil 'silent)
            (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
            ;; Its worktree, and a snapshot each.
            (should (= (agent-workflow-test-place--lines ran) 3))
            (should (= (agent-workflow-test-place--started run) 2))
            (should (agent-workflow-test-place--idle-p project)))
        (cancel-timer timer)))))

(ert-deftest agent-workflow-place/counted-while-it-s-made ()
  "A job whose worktree is being made counts: for the pool, for its job's
and its workflow's limits, and holds the branch if it edits."
  (agent-workflow-test-awr "place-counted"
    (agent-workflow-test-place--workflow project "description: x
ticket: true
for: [feature]
jobs:
  build:
    agent: build
    concurrency: 1
  docs:
    agent: build
")
    (pcase-let* ((`(,ran ,go) (agent-workflow-test-place--held-hook project))
                 (agent-workflow-pool 5)
                 (one (agent-workflow-start-run project (agent-workflow-test-awr--issue project "One"))))
      (should (agent-workflow-test-awr--wait (lambda () (file-exists-p ran))))
      (should (= (agent-workflow-pool-used) 1))
      (should (= (agent-workflow--working-for "feature") 1))
      (should (equal (plist-get (agent-workflow--job one "docs") :why)
                     "docs: waiting for build, which edits the branch"))
      (let ((two (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Two")))
            (three nil))
        ;; Its job's limit; its other job takes the branch.
        (should (agent-workflow-test-awr--wait
                 (lambda () (equal (plist-get (agent-workflow--job two "build") :why)
                                   "build: waiting: build at its limit, 1 of 1"))))
        (should (eq (agent-workflow-test-awr--job two "docs") 'running))
        (should (= (agent-workflow-pool-used) 2))
        ;; The pool's.
        (let ((agent-workflow-pool 2))
          (setq three (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Three")))
          (should (agent-workflow-test-awr--wait
                   (lambda () (equal (agent-workflow-run-why three) "build: waiting for an agent: 2 of 2 work"))))
          (write-region "" nil go nil 'silent)
          (should (agent-workflow-test-awr--agent one "build"))
          (should (agent-workflow-test-awr--agent two "docs"))
          (should (= (agent-workflow-pool-used) 2)))
        (dolist (run (list one two three)) (agent-workflow--cancel run))))))

(ert-deftest agent-workflow-place/cancelled-while-it-s-made ()
  "Cancelled as the hook runs, for its worktree, then for its snapshot: git
and its hook stopped, no step started, no snapshot left."
  (agent-workflow-test-awr "place-cancel"
    (agent-workflow-test-place--workflow project agent-workflow-test-place--reads)
    (dolist (where '("*" "*@*"))
      (pcase-let ((`(,ran ,_go) (agent-workflow-test-place--held-hook project where)))
        (when (file-exists-p ran) (delete-file ran))
        (let* ((issue (agent-workflow-test-awr--issue project "Cancel"))
               (run (agent-workflow-start-run project issue)))
          (should (agent-workflow-test-awr--wait (lambda () (file-exists-p ran))))
          (agent-workflow--cancel run)
          (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-place--idle-p project))))
          (should (eq (agent-workflow-run-state run) 'cancelled))
          (should (= (agent-workflow-test-place--started run) 0))
          (dolist (job '("look" "see"))
            ;; It never started.
            (should (eq (agent-workflow-test-awr--job run job) 'pending))
            (should-not (file-exists-p (agent-workflow-snapshot-directory project issue job))))
          (should-not (string-match-p "@" (agent-workflow-test-place--git project "worktree" "list"))))))))

(ert-deftest agent-workflow-place/paused-while-it-s-made ()
  "Paused, git goes on but no step starts, no snapshot left; on again, it
starts.  Paused at once: interrupted, and continued from there."
  (agent-workflow-test-awr "place-pause"
    (agent-workflow-test-place--workflow project agent-workflow-test-place--reads)
    (pcase-let* ((`(,ran ,go) (agent-workflow-test-place--held-hook project))
                 (issue (agent-workflow-test-awr--issue project "Pause"))
                 (run (agent-workflow-start-run project issue))
                 (snapshots (lambda () (seq-filter (lambda (job) (file-exists-p (agent-workflow-snapshot-directory
                                                                                 project issue job)))
                                                   '("look" "see")))))
      (unwind-protect
          (progn
            (should (agent-workflow-test-awr--wait (lambda () (file-exists-p ran))))
            (agent-workflow-pause)
            (write-region "" nil go nil 'silent)
            (should (agent-workflow-test-awr--wait
                     (lambda () (and (agent-workflow-test-place--idle-p project)
                                     (null (agent-workflow--status-of run 'running))))))
            (should (equal (agent-workflow-run-why run) "look: waiting: runs are paused"))
            (should (= (agent-workflow-test-place--started run) 0))
            (should-not (funcall snapshots))
            ;; On again, then paused at once.
            (delete-file go)
            (delete-file ran)
            (agent-workflow-unpause)
            (should (agent-workflow-test-awr--wait (lambda () (file-exists-p ran))))
            (agent-workflow-pause t)
            (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-place--idle-p project))))
            (should (equal (agent-workflow--interrupted run) '("look" "see")))
            (should-not (funcall snapshots))
            (should (= (agent-workflow-test-place--started run) 0))
            (write-region "" nil go nil 'silent)
            (agent-workflow-unpause)
            (agent-workflow--continue run)
            (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
            (should (= (agent-workflow-test-place--started run) 2)))
        (setq agent-workflow--paused nil)))))

(ert-deftest agent-workflow-place/git-failing-asks-you ()
  "Git refusing the worktree: what it said, its run asking you; gone on once
it's put right, its job starts."
  (agent-workflow-test-awr "place-fails"
    (agent-workflow-test-place--workflow project agent-workflow-test-place--reads)
    (let* ((issue (agent-workflow-test-awr--issue project "Fails"))
           (dir (agent-workflow-worktree-directory project issue)))
      ;; Files in its way.
      (make-directory dir t)
      (write-region "mine\n" nil (expand-file-name "mine" dir) nil 'silent)
      (let ((run (agent-workflow-start-run project issue)))
        (should (agent-workflow-test-awr--wait (lambda () (= (length (agent-workflow--status-of run 'waiting)) 2))))
        (should (eq (agent-workflow-run-state run) 'waiting))
        (should (string-match-p "\\`look: git worktree: .*already exists.*: run it again, skip it, or stop\\?\\'"
                                (agent-workflow-run-why run)))
        (should (file-exists-p (expand-file-name "mine" dir)))
        (should (= (agent-workflow-test-place--started run) 0))
        (delete-directory dir t)
        (agent-workflow-confirm run "go")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-test-awr--job run "look") 'done))))
        ;; Skipped, the other: nothing of it needed its place.
        (agent-workflow-confirm run "skip")
        (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))))))

(defun agent-workflow-test-place--cut-off (project dir branch)
  "The worktree DIR of PROJECT, on BRANCH, as git killed making it leaves it."
  (agent-workflow-test-place--git project "worktree" "add" "-b" branch (directory-file-name dir) "HEAD")
  (let ((own (agent-workflow-test-place--git dir "rev-parse" "--absolute-git-dir")))
    (delete-file (expand-file-name "README" dir))
    (delete-file (expand-file-name "index" own))
    (write-region "initializing" nil (expand-file-name "locked" own) nil 'silent)))

(ert-deftest agent-workflow-place/emacs-stopped-meanwhile ()
  "Read back, its job is interrupted; continued, a worktree git was cut off
making doesn't block it: made again.  Cancelled instead, it's cleared,
its branch with it."
  (agent-workflow-test-awr "place-restore"
    (agent-workflow-test-place--workflow project agent-workflow-test-place--reads)
    (dolist (choice '(continue cancel))
      (pcase-let* ((`(,ran ,go) (agent-workflow-test-place--held-hook project))
                   (issue (agent-workflow-test-awr--issue project "Restore"))
                   (dir (agent-workflow-worktree-directory project issue))
                   (run (agent-workflow-start-run project issue)))
        (should (agent-workflow-test-awr--wait (lambda () (file-exists-p ran))))
        ;; Emacs gone: its git too, its run as saved.
        (dolist (job (agent-workflow-run-jobs run))
          (agent-workflow--making-stop (plist-get (cdr job) :making)))
        (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-place--idle-p project))))
        (setq agent-workflow--runs nil)
        (write-region "" nil go nil 'silent)
        (agent-workflow-worktree-remove project issue t)
        (agent-workflow-test-place--git project "branch" "-D" (agent-workflow-issue-branch issue "feature" "Restore"))
        (agent-workflow-test-place--cut-off project dir (agent-workflow-issue-branch issue "feature" "Restore"))
        (should (eq (agent-workflow--worktree-state dir) 'half))
        (delete-file ran)
        (let ((run (car (agent-workflow-restore project))))
          (should (equal (agent-workflow--interrupted run) '("look" "see")))
          (pcase choice
            ('continue
             (agent-workflow--continue run)
             (should (agent-workflow-test-awr--wait (lambda () (eq (agent-workflow-run-state run) 'done))))
             (should (= (agent-workflow-test-place--started run) 2)))
            ('cancel
             (agent-workflow--cancel run)
             (should (agent-workflow-test-awr--wait (lambda () (agent-workflow-test-place--idle-p project))))
             (should-not (file-exists-p dir))
             (should-not (agent-workflow-issue-branch-made project issue)))))
        (delete-file go)
        (when (file-exists-p ran) (delete-file ran))
        (setq agent-workflow--runs nil)))))

(ert-deftest agent-workflow-place/a-worktree-s-state ()
  "Whole, cut off, or none; one of ours whose index is gone is whole: its
work is never taken for git's leftovers."
  (agent-workflow-test-awr "place-state"
    (let ((dir (car (agent-workflow-worktree project "demo-1"))))
      (should (eq (agent-workflow--worktree-state project) 'whole))
      (should (eq (agent-workflow--worktree-state dir) 'whole))
      (should-not (agent-workflow--worktree-state (expand-file-name "none/" project)))
      (delete-file (expand-file-name "index" (agent-workflow-test-place--git dir "rev-parse" "--absolute-git-dir")))
      (should (eq (agent-workflow--worktree-state dir) 'whole))
      (agent-workflow-test-place--cut-off project (agent-workflow-worktree-directory project "demo-2") "feat/demo-2")
      (should (eq (agent-workflow--worktree-state (agent-workflow-worktree-directory project "demo-2")) 'half))
      ;; Made again, Emacs waiting: on its branch, whole.
      (should (equal (cdr (agent-workflow-worktree project "demo-2")) "feat/demo-2"))
      (should (file-exists-p (expand-file-name "README" (agent-workflow-worktree-directory project "demo-2"))))
      ;; Its folder gone by hand, git's note of it locked: made again.
      (delete-directory (agent-workflow-worktree-directory project "demo-2") t)
      (should (equal (cdr (agent-workflow-worktree project "demo-2")) "feat/demo-2")))))

(provide 'agent-workflow-place-tests)

;;; agent-workflow-place-tests.el ends here
