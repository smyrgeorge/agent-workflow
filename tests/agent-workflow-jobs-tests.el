;;; agent-workflow-jobs-tests.el --- Tests of jobs drawn from data  -*- lexical-binding: t; -*-

;; agent-workflow-jobs.el: jobs as data drawn as a checklist and a graph, no
;; run needed: each status's mark, its times, its words; a job there several
;; times a node a round, one that sent the work back ↩, why on its arrow;
;; the arrows; a run's pane's, as it always was.

;;; Code:

(require 'agent-workflow-test-helper)

;; ====== HELPERS ======

(defconst agent-workflow-test-jobs-sent-back
  '((:name "build" :status done :who "ken" :started 100.0 :ended 160.0)
    (:name "review" :status back :who "ada" :needs ("build") :started 160.0 :ended 190.0
           :to "build" :reason "misses the\n escapes")
    (:name "build" :status done :who "ken" :started 200.0 :ended 230.0)
    (:name "review" :status waiting :who "ada" :needs ("build") :started 230.0 :detail "$0.42")
    (:name "merge" :needs ("review")))
  "A change built, reviewed, sent back, built again, its review waiting.")

(defun agent-workflow-test-jobs--steps (jobs)
  "The checklist's steps of JOBS."
  (plist-get (car (agent-workflow-jobs-components jobs)) :steps))

(defun agent-workflow-test-jobs--edges (jobs)
  "The graph's edges of JOBS."
  (plist-get (cadr (agent-workflow-jobs-components jobs)) :edges))

;; ====== ONCE EACH ======

(ert-deftest agent-workflow-jobs/each-status ()
  "Each status, its mark and colour in the graph, its status in the checklist;
none, or one not known: to come."
  (cl-loop for (status label colour step)
           in '((pending "a ○" nil "pending") (nil "a ○" nil "pending") (odd "a ○" nil "pending")
                (queued "a ●" "active" "pending") (running "a ●" "active" "running")
                (waiting "a ◆" "warning" "waiting") (done "a ✓" "ok" "done") (back "a ↩" "warning" "done")
                (skipped "a –" nil "skipped") (failed "a ✗" "error" "failed") (cancelled "a ⊘" nil "skipped"))
           do (pcase-let* ((`(,checklist ,graph) (agent-workflow-jobs-components `((:name "a" :status ,status))))
                           (node (car (plist-get graph :nodes))))
                (should (equal (list status (plist-get node :label) (plist-get node :status)
                                     (plist-get (car (plist-get checklist :steps)) :status))
                               (list status label colour step))))))

(ert-deftest agent-workflow-jobs/words-and-times ()
  "Who, the round past 1, then the rest; one skipped, why first. Its time as
it runs, once done or failed, never to come; its own steps under it, theirs too."
  (should (equal (agent-workflow-test-jobs--steps
                  '((:name "a" :status done :who "ken" :round 2 :detail "$1.20" :body "- one" :started 10.0 :ended 15.0)
                    (:name "b" :status running :round 1 :started 20.0
                           :steps ((:name "x" :status done :started 20.0 :ended 21.0)
                                   (:name "z" :status failed :started 21.0 :ended 24.0) (:name "y" :detail "run: y")))
                    (:name "c" :status skipped :round 2 :detail "its if: no")
                    (:name "d" :status queued :started 20.0 :detail "waits: a free agent")))
                 '((:name "a" :status "done" :detail "ken · round 2 · $1.20" :body "- one" :seconds 5.0)
                   (:name "b" :status "running" :started 20.0
                          :steps ((:name "x" :status "done" :seconds 1.0) (:name "z" :status "failed" :seconds 3.0)
                                  (:name "y" :status "pending" :detail "run: y")))
                   (:name "c" :status "skipped" :detail "its if: no · round 2")
                   (:name "d" :status "pending" :detail "waits: a free agent")))))

(ert-deftest agent-workflow-jobs/one-node-a-job ()
  "A job there once: one node, its round after its mark; its arrows from what
it needs, wherever that is; none from a job not there."
  (let ((graph (cadr (agent-workflow-jobs-components
                      '((:name "a" :status running :round 3 :needs ("b" "gone")) (:name "b"))))))
    (should (equal (plist-get graph :nodes)
                   '((:id "a" :label "a ● r3" :status "active") (:id "b" :label "b ○"))))
    (should (equal (plist-get graph :edges) '(("b" "a"))))))

;; ====== ROUNDS ======

(ert-deftest agent-workflow-jobs/a-node-a-round ()
  "Sent back: a node a round, ↩ in the warning colour, why on its arrow to
the round it began, which nothing else goes to; a line a round too."
  (pcase-let ((`(,checklist ,graph) (agent-workflow-jobs-components agent-workflow-test-jobs-sent-back)))
    (should (equal (plist-get graph :nodes)
                   '((:id "build" :label "build ✓" :status "ok")
                     (:id "review" :label "review ↩" :status "warning")
                     (:id "build r2" :label "build r2 ✓" :status "ok")
                     (:id "review r2" :label "review r2 ◆" :status "warning")
                     (:id "merge" :label "merge ○"))))
    (should (equal (plist-get graph :edges)
                   '(("build" "review") ("build r2" "review r2") ("review r2" "merge")
                     (:from "review" :to "build r2" :label "misses the escapes"))))
    (should (equal (plist-get checklist :steps)
                   '((:name "build" :status "done" :detail "ken" :seconds 60.0)
                     (:name "review" :status "done" :detail "ada · ↩ build: misses the escapes" :seconds 30.0)
                     (:name "build r2" :status "done" :detail "ken" :seconds 30.0)
                     (:name "review r2" :status "waiting" :detail "ada · $0.42" :started 230.0)
                     (:name "merge" :status "pending"))))))

(ert-deftest agent-workflow-jobs/its-next-round-not-there ()
  "The round that does it again not in the data: the arrow goes to the one
sent back. No job said, or one not there: no arrow, ↩ all the same."
  (should (equal (agent-workflow-test-jobs--edges (seq-take agent-workflow-test-jobs-sent-back 2))
                 '(("build" "review") (:from "review" :to "build" :label "misses the escapes"))))
  (should-not (agent-workflow-test-jobs--edges '((:name "a" :status back))))
  (should-not (agent-workflow-test-jobs--edges '((:name "a" :status back :to "gone" :reason "why"))))
  (should (equal (plist-get (car (agent-workflow-test-jobs--steps '((:name "a" :status back)))) :detail) "↩")))

(ert-deftest agent-workflow-jobs/a-long-reason ()
  "A reason too long for an arrow: cut there, whole in the checklist. None: a
plain arrow."
  (let* ((reason (string-join (make-list 20 "escapes") " "))
         (jobs (lambda (reason) `((:name "a" :status done) (:name "b" :status back :to "a" :reason ,reason) (:name "a"))))
         (label (plist-get (car (agent-workflow-test-jobs--edges (funcall jobs reason))) :label)))
    (should (= (string-width label) 40))
    (should (string-suffix-p "…" label))
    (should (string-suffix-p reason (plist-get (nth 1 (agent-workflow-test-jobs--steps (funcall jobs reason))) :detail)))
    (should (equal (agent-workflow-test-jobs--edges (funcall jobs " ")) '((:from "b" :to "a r2"))))))

(ert-deftest agent-workflow-jobs/rounds-numbered ()
  "Rounds numbered in their order, from the first's own (the earlier ones not
known), never two the same: each a node of its own."
  (cl-flet ((ids (&rest rounds)
              (mapcar (lambda (node) (plist-get node :id))
                      (plist-get (cadr (agent-workflow-jobs-components
                                        (mapcar (lambda (round) (list :name "a" :round round)) rounds)))
                                 :nodes))))
    (should (equal (ids nil nil nil) '("a" "a r2" "a r3")))
    (should (equal (ids 3 4) '("a r3" "a r4")))
    (should (equal (ids 2 2) '("a r2" "a r3")))))

(ert-deftest agent-workflow-jobs/drawn ()
  "Agent UI takes both and draws them, a round and a reason in words."
  (let ((canvas (agent-ui-canvas "jobs-drawn"))
        (agent-ui-display-function #'ignore))
    (unwind-protect
        (progn
          (agent-ui-show (list :id "flow" :type "panel"
                               :children (agent-workflow-jobs-components agent-workflow-test-jobs-sent-back))
                         :canvas canvas)
          (with-current-buffer canvas
            (dolist (text '("build r2" "review ↩" "misses the escapes"))
              (should (string-search text (buffer-string))))))
      (kill-buffer canvas))))

;; ====== GROUPS ======

(defconst agent-workflow-test-jobs-groups
  '((:name "leaks" :needs ("check")) (:name "leaks.deep" :group "leaks" :needs ("leaks.audit"))
    (:name "github" :needs ("leaks")))
  "Two workflows a run imports, one of them importing another.")

(defconst agent-workflow-test-jobs-grouped
  '((:name "check" :status done)
    (:name "leaks.audit" :group "leaks" :status done :started 10.0 :ended 20.0)
    (:name "leaks.deep.fix" :group "leaks.deep" :status skipped)
    (:name "leaks.deep.ask" :group "leaks.deep" :status waiting :needs ("leaks.deep.fix") :started 30.0)
    (:name "github.push" :group "github" :steps ((:name "a") (:name "b")))
    (:name "after" :needs ("github" "leaks.deep.ask")))
  "Their jobs, one waiting for you.")

(ert-deftest agent-workflow-jobs/groups ()
  "A group a line and a group of the graph, its jobs inside without its name,
one in a group inside it; its state, count and time its jobs'; a need on a
group one arrow from it, a group's needs an arrow to it."
  (pcase-let ((`(,checklist ,graph)
               (agent-workflow-jobs-components agent-workflow-test-jobs-grouped agent-workflow-test-jobs-groups)))
    (should (equal (plist-get checklist :steps)
                   '((:name "check" :status "done")
                     (:name "leaks" :status "waiting" :detail "1 of 3 done · 1 skipped" :started 10.0
                      :steps ((:name "audit" :status "done" :seconds 10.0)
                              (:name "deep" :status "waiting" :detail "0 of 2 done · 1 skipped" :started 30.0
                               :steps ((:name "fix" :status "skipped") (:name "ask" :status "waiting" :started 30.0)))))
                     (:name "github" :status "pending" :detail "0 of 1 done"
                      :steps ((:name "push" :status "pending"
                               :steps ((:name "a" :status "pending") (:name "b" :status "pending")))))
                     (:name "after" :status "pending"))))
    (should (equal (plist-get graph :nodes) '((:id "check" :label "check ✓" :status "ok") (:id "after" :label "after ○"))))
    (should (equal (plist-get graph :groups)
                   '((:id "leaks" :label "leaks ◆" :status "warning" :count 3
                      :nodes ((:id "leaks.audit" :label "audit ✓" :status "ok"))
                      :groups ((:id "leaks.deep" :label "deep ◆" :status "warning" :count 2
                                :nodes ((:id "leaks.deep.fix" :label "fix –")
                                        (:id "leaks.deep.ask" :label "ask ◆" :status "warning")))))
                     (:id "github" :label "github ○" :count 1 :nodes ((:id "github.push" :label "push ○"))))))
    (should (equal (plist-get graph :edges)
                   '(("leaks.deep.fix" "leaks.deep.ask") ("github" "after") ("leaks.deep.ask" "after")
                     ("check" "leaks") ("leaks.audit" "leaks.deep") ("leaks" "github"))))))

(ert-deftest agent-workflow-jobs/a-group-s-state ()
  "What matters most of its jobs': one waiting for you, failed, running,
cancelled; between two, at its turn; done with some skipped, done."
  (cl-loop for (statuses state) in '(((pending pending) pending) ((nil) pending) ((skipped pending) pending)
                                     ((done pending) queued) ((back pending) queued) ((queued pending) queued)
                                     ((done running pending) running) ((queued running) running)
                                     ((running waiting failed) waiting) ((running failed cancelled) failed)
                                     ((done cancelled skipped) cancelled) ((done skipped) done) ((back done) done)
                                     ((skipped skipped) skipped))
           do (should (equal (list statuses (agent-workflow--jobs-group-status
                                             (mapcar (lambda (status) (list :status status)) statuses)))
                             (list statuses state)))))

(ert-deftest agent-workflow-jobs/groups-the-same-name-inside ()
  "Two jobs whose names inside their groups are the same: whole on their
lines, as a line unfolded is known by its name; short in the graph."
  (pcase-let ((`(,checklist ,graph)
               (agent-workflow-jobs-components
                '((:name "a.check" :group "a") (:name "a.fix" :group "a") (:name "b.check" :group "b"))
                '((:name "a") (:name "b")))))
    (should (equal (mapcar (lambda (group) (mapcar (lambda (step) (plist-get step :name)) (plist-get group :steps)))
                           (plist-get checklist :steps))
                   '(("a.check" "fix") ("b.check"))))
    (should (equal (mapcar (lambda (group) (mapcar (lambda (node) (plist-get node :label)) (plist-get group :nodes)))
                           (plist-get graph :groups))
                   '(("check ○" "fix ○") ("check ○"))))))

(ert-deftest agent-workflow-jobs/groups-rounds-and-unknown ()
  "A round in a group: its name inside too.  A group not in GROUPS: none; one
with no job: not drawn, nor an arrow from it."
  (let ((graph (cadr (agent-workflow-jobs-components
                      '((:name "g.a" :group "g" :status done) (:name "g.a" :group "g" :needs ("empty"))
                        (:name "x.b" :group "x" :needs ("g")))
                      '((:name "g" :needs ("empty")) (:name "empty"))))))
    (should (equal (plist-get graph :nodes) '((:id "x.b" :label "x.b ○"))))
    (should (equal (plist-get graph :groups)
                   '((:id "g" :label "g ●" :status "active" :count 2
                      :nodes ((:id "g.a" :label "a ✓" :status "ok") (:id "g.a r2" :label "a r2 ○"))))))
    (should (equal (plist-get graph :edges) '(("g" "x.b"))))))

(ert-deftest agent-workflow-jobs/groups-too-deep ()
  "Deeper than Agent UI nests them: the jobs in the last group there, their
names saying the rest; both drawn."
  (let* ((names '("a" "a.b" "a.b.c" "a.b.c.d" "a.b.c.d.e"))
         (groups (cl-loop for name in names for in = nil then group for group = name
                          collect (list :name name :group in)))
         (components (agent-workflow-jobs-components
                      '((:name "a.b.c.d.e.job" :group "a.b.c.d.e" :steps ((:name "x") (:name "y")))) groups))
         (canvas (agent-ui-canvas "jobs-deep"))
         (agent-ui-display-function #'ignore))
    (unwind-protect
        (progn
          (dolist (component components)
            (agent-ui-show component :canvas canvas))
          (with-current-buffer canvas
            (should (string-search "c.d.e.job" (buffer-string)))
            (should (string-search " e.job ○" (buffer-string)))))
      (kill-buffer canvas))))

(ert-deftest agent-workflow-jobs/groups-drawn ()
  "Agent UI takes groups and draws them; one folded still says its state, and
how many jobs it holds."
  (let ((canvas (agent-ui-canvas "jobs-groups"))
        (agent-ui-display-function #'ignore))
    (unwind-protect
        (progn
          (dolist (component (agent-workflow-jobs-components agent-workflow-test-jobs-grouped
                                                             agent-workflow-test-jobs-groups))
            (agent-ui-show component :canvas canvas))
          (agent-ui-update "graph" (list :folded '("leaks")) :canvas canvas)
          (agent-ui-canvas-redraw canvas)
          (with-current-buffer canvas
            (dolist (text '("▾ github ○" "▸ leaks ◆  3" "1 of 3 done · 1 skipped"))
              (should (string-search text (buffer-string))))))
      (kill-buffer canvas))))

;; ====== A RUN'S ======

(ert-deftest agent-workflow-jobs/a-run-s ()
  "A run's jobs drawn as they always were: a node a job, whatever its round,
its arrows its needs; one waiting for a free agent at its turn in the graph,
to come in the checklist."
  (let* ((agent '((:kind agent :agent "coder")))
         (workflow `(:name "feature"
                     :jobs (("build" :name "build" :steps ,agent)
                            ("ci" :name "ci" :needs ("build")
                             :steps ((:kind run :run "a.sh" :name "lint") (:kind run :run "b.sh")))
                            ("review" :name "review" :needs ("build") :steps ,agent)
                            ("merge" :name "merge" :needs ("ci" "review") :steps ((:kind run :run "m.sh"))))))
         (run (agent-workflow-run--make
               :project "/p/" :issue "demo-1" :state 'running :workflow workflow :spent '(:cost 0 :tokens 0)
               :jobs (list (list "build" :status 'done :round 2 :step 0)
                           (list "ci" :status 'running :round 2 :step 1)
                           (list "review" :status 'running :round 2 :step 0 :pool t :why "a free agent")
                           (list "merge" :status 'pending :step 0)))))
    (with-temp-buffer
      (setq-local agent-workflow--pane-times (make-hash-table :test #'equal))
      (puthash "build" '(:started 10.0 :ended 12.0) agent-workflow--pane-times)
      (puthash "ci" '(:started 12.0 :steps ((0 :started 12.0 :ended 13.0) (1 :started 13.0))) agent-workflow--pane-times)
      (should (equal (agent-workflow--pane-jobs run)
                     '((:id "jobs" :type "steps" :close :false
                        :steps ((:name "build" :status "done" :detail "agent coder · round 2" :seconds 2.0)
                                (:name "ci" :status "running" :detail "round 2" :started 12.0
                                       :steps ((:name "lint" :status "done" :detail "run: a.sh" :seconds 1.0)
                                               (:name "run: b.sh" :status "running" :started 13.0)))
                                (:name "review" :status "pending" :detail "agent coder · round 2 · waits: a free agent")
                                (:name "merge" :status "pending")))
                       (:id "graph" :type "graph"
                        :nodes ((:id "build" :label "build ✓ r2" :status "ok")
                                (:id "ci" :label "ci ● r2" :status "active")
                                (:id "review" :label "review ● r2" :status "active")
                                (:id "merge" :label "merge ○"))
                        :edges (("build" "ci") ("build" "review") ("ci" "merge") ("review" "merge")))))))))

(provide 'agent-workflow-jobs-tests)

;;; agent-workflow-jobs-tests.el ends here
