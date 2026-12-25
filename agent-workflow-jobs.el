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

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)

(defconst agent-workflow--jobs-reason-width 40
  "The columns a reason has on its arrow; the checklist has it whole.")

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

(defun agent-workflow--jobs-edges (jobs)
  "The arrows between JOBS, as `agent-workflow--jobs-rounds' gives them.
From each job's needs to it: a need with several rounds, its last before
the job, else its first after.  From one that sent the work back to the
round that did it again (not there: to the round it sent back), why on it;
nothing else goes to a round begun so."
  (let* ((places (make-hash-table :test #'equal))
         (again nil)
         (around (lambda (name place)
                   ;; NAME's jobs' places: the last before PLACE, the first after.
                   (let ((all (gethash name places)))
                     (cons (car (last (seq-take-while (lambda (p) (< p place)) all)))
                           (seq-find (lambda (p) (> p place)) all)))))
         (id (lambda (place) (plist-get (nth place jobs) :id))))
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
                                       for near = (funcall around need place)
                                       for from = (or (car near) (cdr near))
                                       when from collect (list (funcall id from) (plist-get job :id))))
              back))))

;; ====== BOTH ======

(defun agent-workflow-jobs-components (jobs)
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

A job there several times, in the order it happened: each is a round, a
node and a line of its own.

  (agent-workflow-jobs-components
   \\='((:name \"build\" :status done :who \"ken\")
     (:name \"review\" :status back :needs (\"build\")
            :to \"build\" :reason \"misses the escapes\")
     (:name \"build\" :status running :who \"ken\")
     (:name \"review\" :needs (\"build\"))))

gives build ✓, review ↩, build r2 ● and review r2 ○, misses the escapes
on the arrow from review to build r2."
  (let ((jobs (agent-workflow--jobs-rounds jobs)))
    (list (list :id "jobs" :type "steps" :close :false :steps (mapcar #'agent-workflow--jobs-item jobs))
          (list :id "graph" :type "graph"
                :nodes (mapcar #'agent-workflow--jobs-node jobs)
                :edges (agent-workflow--jobs-edges jobs)))))

(provide 'agent-workflow-jobs)

;;; agent-workflow-jobs.el ends here
