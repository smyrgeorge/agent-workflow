;;; agent-workflow-trust.el --- A repository's workflows run once you trust it  -*- lexical-binding: t; -*-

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

;; Trust: code from a repository runs with your permissions.
;;
;; A workflow's scripts, its elisp: steps and its if: run as you, with all
;; you may do: a project's own workflows (.agent-workflow/, committed) run
;; only once you trust the project.  The trust is Agent UI's
;; (agent-ui-trust.el): the project's, the same its dashboards ask for.
;; Asked the first time from Emacs: run it (this once), trust the project
;; (confirmed with a yes typed, a stray key can't give it), or no.  From
;; the shell, refused until you trust it (M-x agent-ui-trust-project).  The
;; starters and yours (out of git) are trusted.  A project you no longer
;; trust: M-x agent-ui-forget-project.
;;
;; Agents can't change what runs them: every agent of the pool is denied
;; editing .agent-workflow/ (pool.el), and a branch that changes it is
;; merged only once you say so (steps.el), whatever the workflow's approve:
;; says.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-imports)

(defun agent-workflow--check-trust (project workflow ask)
  "A user error unless WORKFLOW (a plist) may run in PROJECT.
A starter or yours, or the project's when you trust it (or one running a
workflow of the project's: `agent-workflow--project-code-p'); ASK: asked
if you don't (run it, trust the project, no)."
  (when (and (agent-workflow--project-code-p workflow) (not (agent-ui-project-trusted-p project)))
    (let ((name (file-name-nondirectory (directory-file-name project))))
      (if (not ask)
          (agent-workflow--refuse "%s's workflows run as you, and you don't trust it yet: M-x agent-ui-trust-project in it" name)
        (pcase (car (read-multiple-choice
                     (format "%s's workflow %s runs its scripts and Lisp as you. Run it?" name (plist-get workflow :name))
                     `((?y "run it" "this once")
                       (?t "trust the project"
                           ,(format "all of %s's code from now on (M-x agent-ui-forget-project undoes it)" name))
                       (?n "no" "nothing runs"))))
          (?y nil)
          (?t (if (let ((use-short-answers nil))
                    (yes-or-no-p (format "Trust %s: let all of its code run as you, whatever its files become? "
                                         (abbreviate-file-name project))))
                  (agent-ui-trust-project project)
                (user-error "Not run: you don't trust %s" name)))
          (_ (user-error "Not run: you don't trust %s's workflows" name)))))))

(provide 'agent-workflow-trust)

;;; agent-workflow-trust.el ends here
