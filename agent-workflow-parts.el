;;; agent-workflow-parts.el --- Agent workflow's parts, loaded together  -*- lexical-binding: t; -*-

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

;; What Agent workflow needs whenever it's used, loaded together, in the
;; order each needs the one before: reading workflows and agents, the
;; pool, runs and their queue, their steps, their panes, the shell's way
;; in.  Loaded the first time a command is used, bin/agent-workflow asks,
;; or runs come back as Emacs starts (agent-workflow.el's autoloads,
;; `agent-workflow-mode'), not with Emacs.
;;
;; Found in their own folder first, as Agent UI's parts: in a long
;; `load-path', finding each one took longer than loading some of them.

;;; Code:

(let ((load-path (cons (file-name-directory (or load-file-name buffer-file-name))
                       load-path)))
  (require 'agent-workflow)
  (require 'agent-workflow-core)
  (require 'agent-workflow-agents)
  (require 'agent-workflow-imports)
  (require 'agent-workflow-workflows)
  (require 'agent-workflow-flows)
  (require 'agent-workflow-worktree)
  (require 'agent-workflow-pool)
  (require 'agent-workflow-tracker)
  (require 'agent-workflow-trust)
  (require 'agent-workflow-runs)
  (require 'agent-workflow-queue)
  (require 'agent-workflow-place)
  (require 'agent-workflow-where)
  (require 'agent-workflow-back)
  (require 'agent-workflow-answers)
  (require 'agent-workflow-merge)
  (require 'agent-workflow-steps)
  (require 'agent-workflow-resume)
  (require 'agent-workflow-budget)
  (require 'agent-workflow-watch)
  (require 'agent-workflow-log)
  (require 'agent-workflow-jobs)
  (require 'agent-workflow-pane)
  (require 'agent-workflow-pane-answer)
  (require 'agent-workflow-pane-boxes)
  (require 'agent-workflow-list)
  (require 'agent-workflow-sidebar)
  (require 'agent-workflow-dry)
  (require 'agent-workflow-check)
  (require 'agent-workflow-request))

(provide 'agent-workflow-parts)

;;; agent-workflow-parts.el ends here
