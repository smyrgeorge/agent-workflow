;;; agent-workflow-check.el --- Every workflow and agent of a project checked  -*- lexical-binding: t; -*-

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

;; M-x agent-workflow-check: every workflow and agent of a project read
;; anew, their problems listed, each line taking you to its file and
;; line.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-agents)
(require 'agent-workflow-workflows)
(require 'agent-workflow-imports)

(defun agent-workflow--check-file (file project)
  "FILE checked alone, as a workflow (.yml, .yaml) or an agent (.md):
its problems, a workflow's against PROJECT's agents, as the project reads
it (`agent-workflow--workflow-read-with'), the workflows its jobs run
\(workflow:) the project's."
  (cond
   ((string-match-p "\\.ya?ml\\'" file)
    (pcase-let ((`(,workflow . ,problems)
                 (agent-workflow--workflow-read-with file (agent-workflow-agent-definitions project))))
      (append problems (and workflow (cdr (agent-workflow--imports-expand workflow
                                                                          (agent-workflow-workflows project)))))))
   ((string-match-p "\\.md\\'" file) (cdr (agent-workflow-definition-read file)))
   (t (user-error "%s: a workflow (.yml) or an agent (.md)" (abbreviate-file-name file)))))

(defun agent-workflow-check-problems (&optional project file)
  "The problems of PROJECT's workflows and agents.

The problems of PROJECT's workflows and agents (default: the current
project's), all read anew; FILE: only that file's, a workflow or an agent
anywhere.  Each (error|warning \"FILE:LINE: what\" FILE LINE \"what\")."
  (let ((project (or project (agent-workflow-project))))
    (remhash (or project "") agent-workflow--definitions-cache)
    (remhash (or project "") agent-workflow--workflows-cache)
    (if file
        (agent-workflow--check-file (expand-file-name file) project)
      (append (agent-workflow-definition-problems project) (agent-workflow-workflow-problems project)))))

(defun agent-workflow-check (&optional project file)
  "Check PROJECT's workflows and agents (default: the current project's).

Check PROJECT's workflows and agents (default: the current project's),
all read anew (the starters, the project's, yours); FILE: only that file.
Every problem a line FILE:LINE: error|warning: what, in a buffer whose lines
visit their file and line (RET, a click); none, said.  Return the problems."
  (interactive)
  (let* ((project (or project (agent-workflow-project)))
         (problems (agent-workflow-check-problems project file))
         (errors (seq-count (lambda (p) (eq (car p) 'error)) problems))
         (warnings (- (length problems) errors)))
    (if (not problems)
        (message "%s" (if file
                          (format "%s: no problems" (abbreviate-file-name file))
                        (format "%d workflows, %d agents, no problems"
                                (length (agent-workflow-workflows project))
                                (length (agent-workflow-agent-definitions project)))))
      (let ((buffer (get-buffer-create "*agent-workflow check*")))
        (with-current-buffer buffer
          (let ((inhibit-read-only t))
            (erase-buffer)
            (setq default-directory (or project default-directory))
            (insert (format "The workflows and agents of %s: %d error%s, %d warning%s\n\n"
                            (if project (abbreviate-file-name (directory-file-name project)) "no project")
                            errors (if (= errors 1) "" "s") warnings (if (= warnings 1) "" "s")))
            (pcase-dolist (`(,level ,_ ,file ,n ,what) problems)
              (insert (format "%s:%d: %s: %s\n"
                              (if (and project (file-in-directory-p file project))
                                  (file-relative-name file project)
                                (abbreviate-file-name file))
                              n level what))))
          (require 'compile)
          (compilation-mode)
          (goto-char (point-min)))
        (when (called-interactively-p 'any)
          (pop-to-buffer buffer))))
    problems))

(provide 'agent-workflow-check)

;;; agent-workflow-check.el ends here
