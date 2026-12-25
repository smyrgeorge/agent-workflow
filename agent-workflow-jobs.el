;;; agent-workflow-jobs.el --- Jobs as a checklist and a graph, drawn from data  -*- lexical-binding: t; -*-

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

;; Jobs drawn as a run's pane draws them, from plain data: a checklist and
;; a graph, two Agent UI components, shown side by side or as you like.  A
;; run's pane (pane.el) gives its jobs; other code gives what it has (an
;; issue's steps in a flow, done by a crew's agents: no run).
;;
;; A job given once is one node, its round past 1 after its mark.  Given
;; several times, each is a round, with a node and a line of its own:
;;
;;   build ✓ ─▶ review ↩ ─(misses the escapes)▶ build r2 ✓ ─▶ review r2 ●
;;
;; Jobs may be in groups, a workflow's jobs in a run that imports it: a
;; line with them under it, and a group of the graph, which folds.  Inside,
;; a job's name is without its group's: leaks.audit in leaks is audit.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)

(defconst agent-workflow--jobs-reason-width 40
  "The columns a reason has on its arrow; the checklist has it whole.")

(defconst agent-workflow--jobs-graph-depth 4
  "How deep Agent UI's graph nests groups.")

(defconst agent-workflow--jobs-list-depth 4
  "How deep Agent UI's checklist nests steps, the first level counted.")

(defun agent-workflow--jobs-rounds (jobs)
  "JOBS, each with its :id and :title.
A job given once: both its name.  One given again: its rounds, numbered in
their order (their :round, if it's higher than the last's), build then
build r2; :numbered on each, its round said by its title."
  (let ((times (make-hash-table :test #'equal))
        (last (make-hash-table :test #'equal)))
    (dolist (job jobs)
      (cl-incf (gethash (plist-get job :name) times 0)))
    (mapcar
     (lambda (job)
       (let ((name (plist-get job :name)))
         (if (= (gethash name times) 1)
             (append (list :id name :title name) job)
           (let* ((round (max (or (plist-get job :round) 1) (1+ (gethash name last 0))))
                  (title (if (> round 1) (format "%s r%d" name round) name)))
             (puthash name round last)
             (append (list :id title :title title :numbered t) job)))))
     jobs)))

(defun agent-workflow--jobs-reason (job)
  "Why JOB sent the work back, on one line, or nil."
  (when-let* ((reason (plist-get job :reason))
              (line (string-join (split-string reason) " "))
              ((not (string-empty-p line))))
    line))

;; ====== GROUPS ======

(defun agent-workflow--jobs-group (name groups)
  "The group NAME of GROUPS, or nil."
  (and name (seq-find (lambda (group) (equal (plist-get group :name) name)) groups)))

(defun agent-workflow--jobs-path (item groups)
  "The names of the GROUPS that ITEM, a job or a group, is in, outermost first."
  (let ((path nil) (group item))
    (while (and (setq group (agent-workflow--jobs-group (plist-get group :group) groups))
                (not (member (plist-get group :name) path)))
      (push (plist-get group :name) path))
    path))

(defun agent-workflow--jobs-inside (title group)
  "TITLE as it reads in GROUP (a name, or nil: in none).
\"leaks.audit\" in \"leaks\": \"audit\"."
  (if group (string-remove-prefix (concat group ".") title) title))

(defun agent-workflow--jobs-tree (jobs groups depth)
  "JOBS (`agent-workflow--jobs-rounds' gives them) as a tree of GROUPS.
In their order: a job, its :title as it reads where it is, or a group,
where its first job is, with its :title and its :jobs, a tree.  A group
more than DEPTH deep isn't there: its jobs are in the one around it."
  (cl-labels ((tree (placed in)
                ;; PLACED: (PATH . JOB)..., PATH the groups left to enter.
                (let ((seen nil) (items nil))
                  (pcase-dolist (`(,path . ,job) placed)
                    (let ((name (car path)))
                      (cond
                       ((not path)
                        (push (plist-put (copy-sequence job) :title
                                         (agent-workflow--jobs-inside (plist-get job :title) in))
                              items))
                       ((not (member name seen))
                        (push name seen)
                        (push (append
                               (list :title (agent-workflow--jobs-inside name in)
                                     :jobs (tree (cl-loop for (path . job) in placed
                                                          when (equal (car path) name)
                                                          collect (cons (cdr path) job))
                                                 name))
                               (agent-workflow--jobs-group name groups))
                              items)))))
                  (nreverse items))))
    (tree (mapcar (lambda (job) (cons (seq-take (agent-workflow--jobs-path job groups) depth) job)) jobs)
          nil)))

(defun agent-workflow--jobs-within (group)
  "The jobs of GROUP, one of `agent-workflow--jobs-tree', its groups' too."
  (seq-mapcat (lambda (item) (if (plist-get item :jobs) (agent-workflow--jobs-within item) (list item)))
              (plist-get group :jobs)))

(defun agent-workflow--jobs-group-status (jobs)
  "The status of a group of JOBS: what matters most among theirs.
One waits for you; else one failed; one runs; one was cancelled; one is
queued, or some are done and others to come (between two); all of them
skipped, or done; else to come."
  (let ((all (mapcar (lambda (job) (plist-get job :status)) jobs)))
    (cl-flet ((some (&rest statuses) (seq-some (lambda (status) (memq status statuses)) all))
              (every (&rest statuses) (seq-every-p (lambda (status) (memq status statuses)) all)))
      (cond ((some 'waiting) 'waiting)
            ((some 'failed) 'failed)
            ((some 'running) 'running)
            ((some 'cancelled) 'cancelled)
            ((every 'skipped) 'skipped)
            ((every 'done 'back 'skipped) 'done)
            ((some 'queued 'done 'back) 'queued)
            (t 'pending)))))

(defun agent-workflow--jobs-as-job (group)
  "GROUP, one of `agent-workflow--jobs-tree', as a job, for its line and mark.
Its status its jobs' (`agent-workflow--jobs-group-status'), its time from
their first start to their last end, its detail how many are done, and
skipped."
  (let* ((jobs (agent-workflow--jobs-within group))
         (skipped (cl-count 'skipped jobs :key (lambda (job) (plist-get job :status))))
         (started (delq nil (mapcar (lambda (job) (plist-get job :started)) jobs)))
         (ended (delq nil (mapcar (lambda (job) (plist-get job :ended)) jobs))))
    (list :id (plist-get group :name)
          :title (plist-get group :title)
          :status (agent-workflow--jobs-group-status jobs)
          :started (and started (apply #'min started))
          :ended (and ended (apply #'max ended))
          :detail (concat (format "%d of %d done"
                                  (cl-count-if (lambda (job) (memq (plist-get job :status) '(done back))) jobs)
                                  (length jobs))
                          (if (> skipped 0) (format " · %d skipped" skipped) "")))))

;; ====== THE CHECKLIST ======

(defun agent-workflow--jobs-status (status)
  "A job's STATUS as a checklist's.
Waiting for you, ◆; cancelled, as skipped (–, grey: no spinner); sent
back, done (its detail says it); queued, to come."
  (pcase status
    ((or 'running 'waiting 'done 'skipped 'failed) (symbol-name status))
    ('cancelled "skipped")
    ('back "done")
    (_ "pending")))

(defun agent-workflow--jobs-detail (job)
  "JOB's detail in the checklist: who, its round, what's said of it.
ada · round 2 · needs you; one skipped, why first; one that sent the work
back, ↩, to which job and why.  nil if there's nothing to say."
  (let* ((status (plist-get job :status))
         (round (plist-get job :round))
         (round (and (not (plist-get job :numbered)) (numberp round) (> round 1) (format "round %d" round)))
         (detail (plist-get job :detail))
         (parts (delq nil (append (list (plist-get job :who))
                                  (if (eq status 'skipped) (list detail round) (list round detail))
                                  (and (eq status 'back)
                                       (list (string-join
                                              (delq nil (list (if (plist-get job :to) (format "↩ %s" (plist-get job :to)) "↩")
                                                              (agent-workflow--jobs-reason job)))
                                              ": ")))))))
    (and parts (string-join parts " · "))))

(defun agent-workflow--jobs-item (job)
  "JOB as a step of the checklist, its own steps under it.
Its time: since it started while it runs or waits, how long it took once
done or failed."
  (let* ((status (agent-workflow--jobs-status (plist-get job :status)))
         (detail (agent-workflow--jobs-detail job))
         (started (plist-get job :started))
         (ended (plist-get job :ended)))
    (append (list :name (or (plist-get job :title) (plist-get job :name)) :status status)
            (and detail (list :detail detail))
            (and (plist-get job :body) (list :body (plist-get job :body)))
            (cond ((and started (member status '("running" "waiting"))) (list :started started))
                  ((and started ended (member status '("done" "failed"))) (list :seconds (max 0 (- ended started)))))
            (and (plist-get job :steps)
                 (list :steps (mapcar #'agent-workflow--jobs-item (plist-get job :steps)))))))

(defun agent-workflow--jobs-height (jobs)
  "How many levels JOBS take in the checklist, their own steps' counted."
  (if jobs
      (1+ (apply #'max (mapcar (lambda (job) (agent-workflow--jobs-height (plist-get job :steps))) jobs)))
    0))

(defun agent-workflow--jobs-lines (items twice)
  "ITEMS (`agent-workflow--jobs-tree') as steps of the checklist.
A group a line, its jobs under it.  A job whose title is in TWICE keeps
its whole name: a line unfolded is known by its name."
  (mapcar (lambda (item)
            (cond ((plist-get item :jobs)
                   (append (agent-workflow--jobs-item (agent-workflow--jobs-as-job item))
                           (list :steps (agent-workflow--jobs-lines (plist-get item :jobs) twice))))
                  ((member (plist-get item :title) twice)
                   (agent-workflow--jobs-item (plist-put (copy-sequence item) :title (plist-get item :id))))
                  (t (agent-workflow--jobs-item item))))
          items))

(defun agent-workflow--jobs-checklist (jobs groups)
  "The steps of the checklist of JOBS, in GROUPS as deep as it nests them."
  (let* ((depth (max 0 (- agent-workflow--jobs-list-depth (agent-workflow--jobs-height jobs))))
         (tree (agent-workflow--jobs-tree jobs groups depth))
         (titles (mapcar (lambda (job) (plist-get job :title)) (agent-workflow--jobs-within (list :jobs tree)))))
    (agent-workflow--jobs-lines
     tree (seq-filter (lambda (title) (> (cl-count title titles :test #'equal) 1)) titles))))

;; ====== THE GRAPH ======

(defun agent-workflow--jobs-node (job)
  "JOB as a node of the graph, marked and coloured by its status."
  (let ((round (plist-get job :round)))
    (pcase-let ((`(,mark ,status)
                 (pcase (plist-get job :status)
                   ('done '("✓" "ok")) ((or 'running 'queued) '("●" "active")) ('waiting '("◆" "warning"))
                   ('back '("↩" "warning")) ('failed '("✗" "error")) ('skipped '("–")) ('cancelled '("⊘"))
                   (_ '("○")))))
      (append (list :id (plist-get job :id)
                    :label (concat (plist-get job :title) " " mark
                                   (if (and (not (plist-get job :numbered)) (numberp round) (> round 1))
                                       (format " r%d" round)
                                     "")))
              (and status (list :status status))))))

(defun agent-workflow--jobs-held (items)
  "ITEMS (`agent-workflow--jobs-tree') as the graph has them.
\(:nodes NODES :groups GROUPS), a key only if there are some; a group
marked and coloured as a job, its count how many jobs it holds."
  (let ((groups (seq-filter (lambda (item) (plist-get item :jobs)) items))
        (jobs (seq-remove (lambda (item) (plist-get item :jobs)) items)))
    (append (and jobs (list :nodes (mapcar #'agent-workflow--jobs-node jobs)))
            (and groups
                 (list :groups (mapcar (lambda (group)
                                         (append (agent-workflow--jobs-node (agent-workflow--jobs-as-job group))
                                                 (list :count (length (agent-workflow--jobs-within group)))
                                                 (agent-workflow--jobs-held (plist-get group :jobs))))
                                       groups))))))

(defun agent-workflow--jobs-edges (jobs &optional groups)
  "The arrows between JOBS, as `agent-workflow--jobs-rounds' gives them.
From each job's needs to it: a need with several rounds, its last before
the job, else its first after.  From one that sent the work back to the
round that did it again (not there: to the round it sent back), why on it;
nothing else goes to a round begun so.  GROUPS, those drawn: a need may be
one, its arrow from it; one's own needs, an arrow each to it."
  (let* ((places (make-hash-table :test #'equal))
         (again nil)
         (around (lambda (name place)
                   ;; NAME's jobs' places: the last before PLACE, the first after.
                   (let ((all (gethash name places)))
                     (cons (car (last (seq-take-while (lambda (p) (< p place)) all)))
                           (seq-find (lambda (p) (> p place)) all)))))
         (id (lambda (place) (plist-get (nth place jobs) :id)))
         (end (lambda (need place)
                ;; What the arrow of NEED, to PLACE, leaves: a group, or a job's round.
                (if (agent-workflow--jobs-group need groups)
                    need
                  (when-let* ((near (funcall around need place))
                              (from (or (car near) (cdr near))))
                    (funcall id from))))))
    (cl-loop for job in jobs for place from 0
             do (push place (gethash (plist-get job :name) places)))
    (maphash (lambda (name all) (puthash name (nreverse all) places)) places)
    (let ((back (cl-loop for job in jobs for place from 0
                         for near = (and (eq (plist-get job :status) 'back)
                                         (funcall around (plist-get job :to) place))
                         for to = (or (cdr near) (car near))
                         when to
                         do (when (cdr near) (push to again))
                         and collect (append (list :from (plist-get job :id) :to (funcall id to))
                                             (when-let* ((reason (agent-workflow--jobs-reason job)))
                                               (list :label (agent-ui-truncate
                                                             reason agent-workflow--jobs-reason-width)))))))
      (append (cl-loop for job in jobs for place from 0
                       unless (memq place again)
                       append (cl-loop for need in (plist-get job :needs)
                                       for from = (funcall end need place)
                                       when from collect (list from (plist-get job :id))))
              (cl-loop for group in groups
                       for name = (plist-get group :name)
                       for place = (cl-position-if (lambda (job) (member name (agent-workflow--jobs-path job groups)))
                                                   jobs)
                       append (cl-loop for need in (plist-get group :needs)
                                       for from = (funcall end need place)
                                       when from collect (list from name)))
              back))))

;; ====== BOTH ======

(defun agent-workflow--jobs-drawn-groups (jobs groups)
  "Those of GROUPS the graph of JOBS draws: with a job in it, not too deep."
  (let ((paths (mapcar (lambda (job) (seq-take (agent-workflow--jobs-path job groups) agent-workflow--jobs-graph-depth))
                       jobs)))
    (seq-filter (lambda (group) (seq-some (lambda (path) (member (plist-get group :name) path)) paths)) groups)))

(defun agent-workflow-jobs-components (jobs &optional groups)
  "JOBS as a checklist and a graph: a list of the two, Agent UI components.
As a run's pane draws its jobs, from data: no run needed.  Their ids are
jobs and graph.

JOBS is a list of plists, each with its :name and what's known of it:

  :status   pending (the default), queued (its turn, nobody on it yet),
            running, waiting (for you), done, back (it sent the work
            back), skipped, failed or cancelled
  :needs    the names of the jobs it comes after
  :round    its round, a number, said past 1
  :who      who does it, words
  :started, :ended  when, in seconds (as `float-time' gives them)
  :detail   what else to say of it, words
  :body     what its line unfolds to, Markdown
  :steps    its own steps, plists like it, on the checklist only
  :to, :reason  of one that sent the work back: the job it went back to,
            and why, words
  :group    the name of the group it's in, of GROUPS

A job there several times, in the order it happened: each is a round, a
node and a line of its own.

  (agent-workflow-jobs-components
   \\='((:name \"build\" :status done :who \"ken\")
     (:name \"review\" :status back :needs (\"build\")
            :to \"build\" :reason \"misses the escapes\")
     (:name \"build\" :status running :who \"ken\")
     (:name \"review\" :needs (\"build\"))))

gives build ✓, review ↩, build r2 ● and review r2 ○, misses the escapes
on the arrow from review to build r2.

GROUPS is a list of plists, a group each, with its :name (no job's), the
:needs it comes after (jobs and groups: an arrow each to it) and the
:group it's in, if any.  It's a line with its jobs under it, and a group
of the graph, its state worked out from its jobs'.  A job's :needs may
name a group.  What's in the group leaks is drawn without leaks. before
its name: leaks.audit is audit."
  (let ((jobs (agent-workflow--jobs-rounds jobs)))
    (list (list :id "jobs" :type "steps" :close :false :steps (agent-workflow--jobs-checklist jobs groups))
          (append (list :id "graph" :type "graph")
                  (agent-workflow--jobs-held
                   (agent-workflow--jobs-tree jobs groups agent-workflow--jobs-graph-depth))
                  (list :edges (agent-workflow--jobs-edges jobs (agent-workflow--jobs-drawn-groups jobs groups)))))))

(provide 'agent-workflow-jobs)

;;; agent-workflow-jobs.el ends here
