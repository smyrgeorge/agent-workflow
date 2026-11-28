;;; agent-workflow-tracker-tests.el --- Tests for Agent workflow: issue trackers, tasks  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-tracker.el: a project's tracker the first of
;; `agent-workflow-trackers' that tracks it; an issue read at its defaults,
;; none said; no tracker said, a task offered; what it writes said when it
;; fails, never raised; its writes waited for as Emacs quits; its types.
;; queue.el's tasks: a run on a task you type, in a project no tracker
;; serves (or any): its text its issue's, its id task-N, nothing written on
;; a tracker; from Lisp, from the shell (run --task), and from
;; M-x agent-workflow-run-ticket where no tracker serves the project.

;;; Code:

(require 'agent-workflow-test-helper)

;; ====== THE PROJECT'S TRACKER ======

(ert-deftest agent-workflow-tracker/the-first-that-tracks-it ()
  "A project's tracker: the first whose :detect says it tracks it; none,
nil."
  (let* ((beads (list :name "A" :detect (lambda (project) (string-suffix-p "/a/" project))))
         (other (list :name "B" :detect #'always))
         (agent-workflow-trackers (list beads other)))
    (should (eq (agent-workflow-tracker "/x/a/") beads))
    (should (eq (agent-workflow-tracker "/x/b/") other))
    (let ((agent-workflow-trackers (list beads)))
      (should-not (agent-workflow-tracker "/x/b/")))))

(ert-deftest agent-workflow-tracker/an-issue-at-its-defaults ()
  "An issue read: the keys its tracker leaves out at their defaults (a task,
open, priority 2); none: said; no tracker: said, a task offered."
  (let ((agent-workflow-trackers
         (list (list :detect #'always
                     :issue (lambda (_project id) (and (equal id "demo-1") (list :id "demo-1" :title "One")))
                     :issues (lambda (_project) (list (list :id "demo-1" :title "One" :data 'its-own)))))))
    (should (equal (agent-workflow-issue "/p/" "demo-1")
                   '(:id "demo-1" :title "One" :description "" :acceptance "" :notes "" :type "task"
                     :priority 2 :status "open" :labels nil :blockers nil)))
    (should (equal (cadr (should-error (agent-workflow-issue "/p/" "demo-2") :type 'user-error))
                   "No issue demo-2"))
    (should (eq (plist-get (car (agent-workflow-open-issues "/p/")) :data) 'its-own))
    ;; An epic's issues: none without :children.
    (should-not (agent-workflow-epic-issues "/p/" "demo-1")))
  (let ((agent-workflow-trackers nil))
    (should (string-match-p "\\`p has no issue tracker (`agent-workflow-trackers'): run on a task instead"
                            (cadr (should-error (agent-workflow-issue "/x/p/" "demo-1") :type 'user-error))))))

(ert-deftest agent-workflow-tracker/writes-said-not-raised ()
  "What a tracker writes failing: said, not raised (a run goes on); one that
doesn't write: nothing."
  (let* ((said nil)
         (agent-workflow-trackers
          (list (list :detect #'always
                      :update (lambda (&rest _) (error "Offline"))
                      :close (lambda (&rest _) (error "Offline"))))))
    (cl-letf (((symbol-function 'message) (lambda (format &rest args) (push (apply #'format format args) said))))
      (agent-workflow-tracker-write "/p/" "demo-1" '(:status "in_progress"))
      (agent-workflow-tracker-close "/p/" "demo-1" "Merged")
      (let ((agent-workflow-trackers (list (list :detect #'always))))
        (agent-workflow-tracker-write "/p/" "demo-1" '(:notes "x"))
        (agent-workflow-tracker-close "/p/" "demo-1" "Merged")))
    (should (equal (reverse said) '("agent workflow: demo-1, :status: Offline"
                                    "agent workflow: demo-1 not closed: Offline")))))

(ert-deftest agent-workflow-tracker/its-writes-waited-for-as-emacs-quits ()
  "Emacs quitting (`agent-workflow--quit-handlers'): every tracker's :wait;
non-nil once each says its writes are written."
  (should (memq 'agent-workflow--tracker-quit-h agent-workflow--quit-handlers))
  (let* ((waited nil)
         (agent-workflow-trackers
          (list (list :name "A" :wait (lambda (timeout) (push (cons 'a timeout) waited) t))
                (list :name "B")
                (list :name "C" :wait (lambda (timeout) (push (cons 'c timeout) waited) t)))))
    (should (agent-workflow--tracker-quit-h))
    (should (equal (reverse waited) '((a . 10) (c . 10))))
    (let ((agent-workflow-trackers (list (list :name "D" :wait (lambda (_) nil)))))
      (should-not (agent-workflow-tracker-wait 1)))))

(ert-deftest agent-workflow-tracker/its-types-for-workflows ()
  "A workflow's for: naming a type its project's tracker doesn't have:
warned; a tracker saying no types, or none: not."
  (agent-workflow-test-awr "types"
    (write-region "description: x\nticket: true\nfor: [saga]\njobs:\n  build:\n    agent: build\n" nil
                  (expand-file-name ".agent-workflow/workflows/saga.yml" project))
    (let ((said (lambda () (mapcar (lambda (problem) (nth 4 problem))
                                   (agent-workflow-workflow-problems project)))))
      (should (member "for saga: not one of its tracker's types (bug, feature, task, epic, chore)" (funcall said)))
      (clrhash agent-workflow--workflows-cache)
      (let ((agent-workflow-trackers (list (list :detect #'always))))
        (should-not (seq-find (lambda (text) (string-prefix-p "for saga" text)) (funcall said)))))))

(ert-deftest agent-workflow-tracker/an-epic-without-its-issues ()
  "An epic from the shell, its tracker giving no issues of epics (no
:children): refused as the picker refuses it, not said to have none."
  (agent-workflow-test-awr "epic"
    (let* ((epic (agent-workflow-test-awr--issue project "An epic" "--type" "epic"))
           (agent-workflow-trackers
            (list (cl-loop for (key value) on agent-workflow-test-tracker by #'cddr
                           unless (eq key :children) append (list key value))))
           (reply (let ((agent-workflow-from-shell t))
                    (agent-workflow--request-run project (list :issues (vector epic)) nil))))
      (should (eq (plist-get reply :ok) :false))
      (should (equal (plist-get (aref (plist-get reply :refused) 0) :error)
                     (format "%s is an epic: its issues are run, not it" epic))))))

;; ====== A TASK ======

(ert-deftest agent-workflow-tracker/a-run-on-a-task ()
  "A run on a task: its text its issue's (its first line its title, the
rest its description), its type task, its id task-N; its branch from them;
its prompt filled in; not its tracker's: nothing written there, nothing
created. Refused: no text, a workflow with no ticket. From the shell (run
--task), the next one."
  (agent-workflow-test-awr "task"
    (let* ((before (copy-tree (gethash (agent-workflow-test--project-key project) agent-workflow-test-issues)))
           (run (agent-workflow-start-task-run project "Lexer: escapes\nRead \\n and \\t in strings."
                                               :workflow "feature")))
      (should (equal (agent-workflow-run-issue run) "task-1"))
      (should (equal (agent-workflow-run-name run) "task-1 · feature"))
      (should (agent-workflow-run-ticket-p run))
      (should-not (agent-workflow-run-tracked-p run))
      (let ((info (agent-workflow-run-info run)))
        (should (equal (plist-get info :title) "Lexer: escapes"))
        (should (equal (plist-get info :description) "Read \\n and \\t in strings."))
        (should (equal (plist-get info :type) "task"))
        (should (eq (plist-get info :task) t)))
      (let ((build (agent-workflow-test-awr--agent run "build")))
        (should build)
        (should (equal (agent-workflow-agent-branch build) "task/task-1-escapes"))
        (should-not (agent-workflow-agent-tracked build))
        (should (agent-workflow-test-awr--wait
                 (lambda () (member "Build task-1: Lexer: escapes" (agent-workflow-test-awr--prompts "task"))))))
      ;; Its journal says it's a task's; the tracker's issues as they were.
      (should (eq (plist-get (car (agent-workflow--journal-events (agent-workflow-run-dir run))) :task) t))
      (should (equal (gethash (agent-workflow-test--project-key project) agent-workflow-test-issues) before))
      ;; Refused.
      (should (equal (cadr (should-error (agent-workflow-start-task-run project "  ") :type 'user-error))
                     "Which task? Its text: its title, then its description"))
      (write-region "description: x\nticket: false\njobs:\n  build:\n    agent: build\n" nil
                    (expand-file-name ".agent-workflow/workflows/solo.yml" project))
      (should (string-prefix-p "solo runs without a ticket"
                               (cadr (should-error (agent-workflow-start-task-run project "X" :workflow "solo")
                                                   :type 'user-error))))
      ;; From the shell: the next task.
      (let* ((reply (let ((agent-workflow-from-shell t))
                      (agent-workflow--request-run project (list :task "Parser: numbers" :workflow "feature") nil)))
             (next (car (last (agent-workflow-runs-of project)))))
        (should (eq (plist-get reply :ok) t))
        (should (equal (plist-get (aref (plist-get reply :started) 0) :issue) "task-2"))
        (should (equal (plist-get (agent-workflow-run-info next) :title) "Parser: numbers"))
        (agent-workflow--cancel next))
      ;; Cancelled: its issue not written on (it has none).
      (agent-workflow--cancel run)
      (should (equal (gethash (agent-workflow-test--project-key project) agent-workflow-test-issues) before)))))

(ert-deftest agent-workflow-tracker/run-ticket-asks-for-a-task-where-no-tracker-is ()
  "M-x agent-workflow-run-ticket in a project no tracker serves: a task
asked (its text, its workflow), its run started."
  (agent-workflow-test-awr "untracked"
    (let ((agent-workflow-trackers nil)
          (asked nil))
      (cl-letf (((symbol-function 'read-string) (lambda (prompt &rest _) (push prompt asked) "Docs: the README"))
                ((symbol-function 'agent-workflow--read-workflow-for)
                 (lambda (_project info) (push (plist-get info :id) asked) "feature")))
        (pcase-let ((`(,started . ,refused) (call-interactively #'agent-workflow-run-ticket)))
          (should-not refused)
          (should (equal (mapcar #'agent-workflow-run-name started) '("task-1 · feature")))
          (should (equal (reverse asked) '("Task (its title; C-q C-j, then its description): " "task-1")))
          (agent-workflow--cancel (car started)))))))

(provide 'agent-workflow-tracker-tests)

;;; agent-workflow-tracker-tests.el ends here
