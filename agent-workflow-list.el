;;; agent-workflow-list.el --- Every run of a project, as a list  -*- lexical-binding: t; -*-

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

;; Every run of a project, a list: M-x agent-workflow-list.
;;
;; A line per run, the latest first: when it started (its date and time),
;; its issue, which run of it, its workflow, its state, how long it ran,
;; what it spent, what it waits for or which jobs work.  Those this Emacs runs (started from here
;; or the shell), and those over, read from their folders.  RET opens a run's
;; pane (made if it has none: pane.el); g reads them again; it follows the
;; runs as they change.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-runs)
(require 'agent-workflow-queue)
(require 'agent-workflow-resume)
(require 'agent-workflow-budget)
(require 'agent-workflow-pane)
(require 'tabulated-list)

(defvar-keymap agent-workflow-list-mode-map
  :doc "Keys of the runs' list."
  :parent tabulated-list-mode-map
  "RET" #'agent-workflow-list-open)

(defvar-local agent-workflow--list-project nil "In the runs' list: its project.")

(defvar agent-workflow--read-runs (make-hash-table :test #'equal)
  "Runs over read from their folders, by folder: read once, the pane kept.")

(define-derived-mode agent-workflow-list-mode tabulated-list-mode "Workflow runs"
  "A project's runs of its workflows: RET opens one's pane.

\\{agent-workflow-list-mode-map}"
  (setq tabulated-list-format [("Started" 16 t) ("Issue" 14 t) ("#" 3 t :right-align t) ("Workflow" 10 t)
                               ("State" 10 t) ("Time" 8 nil :right-align t) ("Spent" 8 nil :right-align t)
                               ("What" 0 nil)]
        tabulated-list-padding 1
        tabulated-list-sort-key nil)
  (tabulated-list-init-header)
  (add-hook 'tabulated-list-revert-hook #'agent-workflow--list-entries nil t))

(defun agent-workflow-project-runs (project)
  "PROJECT's runs:
this Emacs's, and those over read from their folders, the latest started
first (`agent-workflow--run-started'), of two started together the later
run of its issue."
  (let* ((live (agent-workflow-runs-of project))
         (dirs (mapcar (lambda (run) (file-name-as-directory (agent-workflow-run-dir run))) live))
         (root (agent-workflow--runs-directory project))
         (read (when (file-directory-p root)
                 (delq nil
                       (mapcar (lambda (dir)
                                 (let ((dir (file-name-as-directory dir)))
                                   (unless (member dir dirs)
                                     (or (gethash dir agent-workflow--read-runs)
                                         (when-let* ((run (ignore-error (json-error file-error) (agent-workflow--read-run dir))))
                                           (puthash dir run agent-workflow--read-runs))))))
                               ;; Its folders (ISSUE/N): "*/*/" matches none on Emacs 29.
                               (seq-filter #'file-directory-p
                                           (file-expand-wildcards (expand-file-name "*/*" root))))))))
    (sort (append live read)
          (lambda (a b)
            (let ((started-a (agent-workflow--run-started a))
                  (started-b (agent-workflow--run-started b)))
              (if (= started-a started-b)
                  (> (or (agent-workflow-run-n a) 0) (or (agent-workflow-run-n b) 0))
                (> started-a started-b)))))))

(defvar agent-workflow--runs-started (make-hash-table :test #'equal)
  "When each run started, by its folder: read once from its journal.")

(defun agent-workflow--run-started (run)
  "When RUN started, in seconds: its journal's first event's time.
Read once (its journal's first line), kept by its folder; a run with no
journal yet, its folder's time, else 0 (last in the list)."
  (let ((dir (file-name-as-directory (agent-workflow-run-dir run))))
    (or (gethash dir agent-workflow--runs-started)
        (let* ((file (expand-file-name "journal.jsonl" dir))
               (event (when (file-readable-p file)
                        (with-temp-buffer
                          (let ((coding-system-for-read 'utf-8))
                            (insert-file-contents file nil 0 8192))
                          (ignore-error json-error
                            (json-parse-string (buffer-substring (point-min) (line-end-position 1))
                                               :object-type 'plist :null-object nil :false-object nil)))))
               (stamp (plist-get event :t)))
          (if (stringp stamp)
              (puthash dir (agent-workflow--journal-time event) agent-workflow--runs-started)
            ;; No journal yet (being made): its folder's time, not kept.
            (or (when-let* ((time (file-attribute-modification-time (file-attributes dir))))
                  (float-time time))
                0))))))

(defun agent-workflow--list-what (run)
  "What RUN waits for, or which of its jobs work."
  (pcase (agent-workflow-run-state run)
    ((or 'waiting 'queued) (or (agent-workflow-run-why run) ""))
    ('running (let ((working (mapcar #'car (agent-workflow--status-of run 'running))))
                (if working (concat (string-join working ", ") " working") "")))
    ('done "every job done")
    (_ "")))

(defun agent-workflow--list-entries ()
  "The runs' list's lines."
  (setq tabulated-list-entries
        (mapcar (lambda (run)
                  (let ((spent (agent-workflow-run-spent-now run))
                        (state (agent-workflow-run-state run)))
                    (list run
                          (vector (let ((started (agent-workflow--run-started run)))
                                    (if (> started 0)
                                        (format-time-string "%Y-%m-%d %H:%M" started)
                                      (propertize "–" 'face 'shadow)))
                                  (if (agent-workflow-run-ticket-p run)
                                      (agent-workflow-run-issue run)
                                    (propertize "–" 'face 'shadow))
                                  (number-to-string (agent-workflow-run-n run))
                                  (or (plist-get (agent-workflow-run-workflow run) :name) "")
                                  (propertize (symbol-name state)
                                              'face (pcase state
                                                      ('waiting 'warning) ('done 'success)
                                                      ('cancelled 'shadow) ('failed 'error) (_ 'default)))
                                  (agent-ui-format-duration (plist-get spent :time))
                                  (if (> (plist-get spent :cost) 0) (format "$%.2f" (plist-get spent :cost)) "")
                                  (agent-workflow--list-what run)))))
                (agent-workflow-project-runs agent-workflow--list-project))))

(defun agent-workflow-list (&optional project)
  "Every run of PROJECT (default: the current one's), a list:
RET opens a run's pane."
  (interactive)
  (let* ((project (or project (agent-workflow-project) (user-error "Not in a git repository")))
         (buffer (get-buffer-create (format "*agent-workflow runs: %s*"
                                            (file-name-nondirectory (directory-file-name project))))))
    (agent-workflow--ensure-restored project)
    (with-current-buffer buffer
      (unless (derived-mode-p 'agent-workflow-list-mode)
        (agent-workflow-list-mode))
      (setq agent-workflow--list-project project
            default-directory project)
      (revert-buffer))
    (pop-to-buffer buffer)))

(defun agent-workflow-list-open ()
  "Open the pane of the run on this line, in this window."
  (interactive)
  (let ((run (or (tabulated-list-get-id) (user-error "No run on this line"))))
    (agent-workflow-pane run 'here)))

(defvar agent-workflow--list-timer nil "The runs' lists read again, soon.")

(defun agent-workflow--list-changed (_run)
  "A run changed: the runs' lists shown read again, soon.
One of `agent-workflow--run-handlers'."
  (unless (timerp agent-workflow--list-timer)
    (setq agent-workflow--list-timer
          (run-with-timer 0.5 nil
                          (lambda ()
                            (setq agent-workflow--list-timer nil)
                            (dolist (buffer (buffer-list))
                              (when (and (eq (buffer-local-value 'major-mode buffer) 'agent-workflow-list-mode)
                                         (get-buffer-window buffer t))
                                (with-current-buffer buffer
                                  (with-demoted-errors "agent workflow runs: %S"
                                    (revert-buffer))))))))))


(provide 'agent-workflow-list)

;;; agent-workflow-list.el ends here
