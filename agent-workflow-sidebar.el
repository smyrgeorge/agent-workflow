;;; agent-workflow-sidebar.el --- The runs not over, under treemacs  -*- lexical-binding: t; -*-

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

;; The open runs of the projects treemacs shows, under it.  Without
;; treemacs: nothing.
;;
;; THE RUNS UNDER TREEMACS
;; A run of a project treemacs shows (its workspace's) is open while it
;; isn't over (queued, running, waiting for you: its pane open or not, a
;; run from the shell's too), and once it's over while its pane is open: it
;; goes once you close it (q).  While a frame shows treemacs and it has open
;; runs (`agent-workflow-sidebar' on), a side window under treemacs's (as
;; wide as it, one column of side windows; under agent-workspace's crew if
;; it's there) shows them, two lines a run:
;;
;;    ● sample-ui · run 2         12s
;;      ■■□ 1/3 · second, third
;;
;; its state's mark (● running, ◆ needs you, ○ queued; over, ✓ done, ✗
;; failed, ✗ cancelled) and its name, its time at the right; then a cell a
;; job, in its workflow's order, coloured by its state (done, running,
;; needs you, failed; □ not yet), how many are done, and what it's at: its
;; jobs working, what it waits for, how it ended.  Its header line:
;; WORKFLOWS, and how many there are in each state (● 2  ◆ 1  ✓ 1).  As tall
;; as its runs, `agent-workflow-sidebar-runs' at most (then they scroll):
;; treemacs gives what it gains and takes what it frees, the crew's window
;; between them keeping its height.  Each frame its own, for the projects
;; its treemacs shows.  No open run left (each over and its pane closed),
;; treemacs hidden: gone.
;;
;; RET or a click on a run: its pane, revealed (`agent-workflow-pane',
;; `reveal'): the window showing it, else the one with it as a tab, else
;; the window of your work you were in (not treemacs's, nor a side one).  A click on its
;; header: the runs' list.  But while it waits for an agent (it asks you in
;; its session, or ended its turn without saying it's done: answered
;; there, not in the pane), what it waits for, yellow and short (needs
;; review; whole on hover),
;; opens that agent's session instead, revealed so, at its question if it
;; asks one; its name, its pane still.  What else it may wait for (a script that failed, its
;; OK, a question of the run's own): its pane.
;;
;; Drawn again as runs change and their panes close (a few times a second
;; at most), and each second while it shows a run whose time goes on
;; (running, queued: waiting for you or over, it stands still), its text
;; put again only if it changed; whether it's shown is worked out then
;; and, while there are open runs or it's shown, as a frame's windows
;; change (treemacs shown or hidden, a workspace switched): no hook nor
;; timer otherwise.  Its header line says what was drawn: redisplay reads
;; no run.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-workflow)
(require 'agent-workflow-runs)
(require 'agent-workflow-queue)
(require 'agent-workflow-budget)
(require 'agent-workflow-pane)

(require 'agent-workflow-list)

(declare-function agent-shell-jump-to-latest-permission-button-row "agent-shell")
(declare-function agent-shell-elicitation-jump-to-latest-form "agent-shell-elicitation")
(declare-function treemacs-get-local-window "ext:treemacs-scope")
(declare-function treemacs-current-workspace "ext:treemacs-scope")
(declare-function treemacs-workspace->projects "ext:treemacs-core-utils")
(declare-function treemacs-project->path "ext:treemacs-core-utils")

;; ====== VARIABLES ======

(defvar-keymap agent-workflow-sidebar-mode-map
  :doc "Keys of the runs under treemacs."
  "RET" #'agent-workflow-sidebar-open
  "<return>" #'agent-workflow-sidebar-open
  "<mouse-1>" #'agent-workflow-sidebar-click
  "<header-line> <mouse-1>" #'agent-workflow-sidebar-click)

(defconst agent-workflow--sidebar-name " *agent-workflow runs*"
  "The runs under treemacs: their buffers' name (a frame's each).")

(defvar-local agent-workflow--sidebar-frame nil
  "Under treemacs: the frame whose runs it shows.")

(defvar agent-workflow--sidebar-timer nil
  "The runs under treemacs: their next drawing.")

(defvar agent-workflow--sidebar-matches (make-hash-table :test #'equal)
  "Whether a project's runs go under treemacs, by (PROJECT . FOLDERS).
t or `no', FOLDERS those treemacs shows: drawing the runs again reads no
file name (`file-truename') while it shows the same.  Emptied once no
run is open.")

(defvar-local agent-workflow--sidebar-drawn nil
  "Under treemacs: what's drawn, (RUNS . TEXT); put again once it changes.")

(defvar-local agent-workflow--sidebar-counted nil
  "Under treemacs: the runs drawn counted by state, for its header line.")

(define-derived-mode agent-workflow-sidebar-mode special-mode "Runs"
  "The open runs, under treemacs (see THE RUNS UNDER TREEMACS)."
  (setq-local truncate-lines t
              mode-line-format nil
              tab-line-exclude t
              cursor-in-non-selected-windows nil
              header-line-format '(:eval (agent-workflow--sidebar-header))))

;; ====== ITS RUNS ======

(defun agent-workflow--sidebar-over-p (run)
  "Whether RUN is over: done, failed, cancelled."
  (memq (agent-workflow-run-state run) agent-workflow--ended))

(defun agent-workflow--sidebar-open-p (run)
  "Whether RUN is open: not over, or over with its pane open."
  (or (not (agent-workflow--sidebar-over-p run))
      (agent-workflow--pane-live run)))

(defun agent-workflow--sidebar-projects (frame)
  "The folders treemacs shows in FRAME: its workspace's projects'.
None without treemacs, or while its window shows no workspace."
  (when (fboundp 'treemacs-get-local-window)
    (with-selected-frame frame
      (when-let* ((window (treemacs-get-local-window))
                  (workspace (with-current-buffer (window-buffer window)
                               (treemacs-current-workspace))))
        (mapcar #'treemacs-project->path (treemacs-workspace->projects workspace))))))

(defun agent-workflow--sidebar-match-p (project folders)
  "Whether PROJECT (a folder) is one of FOLDERS, or holds one.
Their true names: /tmp/p/ is /private/tmp/p/ on macOS."
  (let ((project (file-name-as-directory (file-truename project))))
    (seq-some (lambda (folder)
                (let ((folder (file-name-as-directory (file-truename folder))))
                  (or (string-prefix-p folder project) (string-prefix-p project folder))))
              folders)))

(defun agent-workflow--sidebar-of-p (run folders)
  "Whether RUN's project is one of FOLDERS', or holds one.
Worked out once for its project and FOLDERS
\(`agent-workflow--sidebar-matches')."
  (let ((key (cons (agent-workflow-run-project run) folders)))
    (eq t (or (gethash key agent-workflow--sidebar-matches)
              (puthash key (if (agent-workflow--sidebar-match-p (car key) folders) t 'no)
                       agent-workflow--sidebar-matches)))))

(defun agent-workflow--sidebar-runs (&optional frame)
  "The open runs under treemacs in FRAME (default: this one's).
Those of the projects its treemacs shows, as they were started."
  (when-let* ((folders (agent-workflow--sidebar-projects (or frame (selected-frame)))))
    (seq-filter (lambda (run) (and (agent-workflow--sidebar-open-p run)
                                   (agent-workflow--sidebar-of-p run folders)))
                agent-workflow--runs)))

(defun agent-workflow--sidebar-mark (run)
  "RUN's mark and its face, by its state.
● running, ◆ needs you, ○ queued; over, ✓ done, ✗ failed, ✗ cancelled."
  (pcase (agent-workflow-run-state run)
    ('waiting (cons "◆" (agent-ui-face "warning")))
    ('queued (cons "○" (agent-ui-face "muted")))
    ('done (cons "✓" (agent-ui-face "success")))
    ('failed (cons "✗" (agent-ui-face "error")))
    ('cancelled (cons "✗" (agent-ui-face "muted")))
    (_ (cons "●" (agent-ui-face "accent")))))

(defun agent-workflow--sidebar-cell (status)
  "A job's cell, by its STATUS: ■ in its colour, □ not yet."
  (pcase status
    ((or 'done 'skipped) (propertize "■" 'face (agent-ui-face (if (eq status 'done) "success" "muted"))))
    ('running (propertize "■" 'face (agent-ui-face "accent")))
    ('waiting (propertize "■" 'face (agent-ui-face "warning")))
    ((or 'failed 'cancelled) (propertize "■" 'face (agent-ui-face "error")))
    (_ (propertize "□" 'face (agent-ui-face "muted")))))

(defun agent-workflow--sidebar-doing (run)
  "What RUN is at, in a few words.
What it waits for, its jobs working, or how it ended."
  (pcase (agent-workflow-run-state run)
    ('waiting (or (agent-workflow-run-why run) "needs you"))
    ('done "done")
    ('cancelled "cancelled")
    ('failed (or (agent-workflow-run-why run) "failed"))
    (state (let ((working (mapcar #'car (agent-workflow--status-of run 'running))))
             (cond (working (string-join working ", "))
                   ((eq state 'queued) (or (agent-workflow-run-why run) "queued"))
                   (t ""))))))

(defun agent-workflow--sidebar-agent-waits (run)
  "The job of RUN whose agent it waits for you on, answered in its session.
Its agent asks you there, or ended its turn without saying it's done
\(its job waiting, at work, no question of the run's own: `:ask'), its
session open; nil if RUN waits on none (a script that failed, its OK, a
loop's question: answered in its pane)."
  (when (eq (agent-workflow-run-state run) 'waiting)
    (seq-some (lambda (job)
                (let ((state (cdr job)))
                  (and (eq (plist-get state :status) 'waiting)
                       (equal (plist-get state :why) (agent-workflow-run-why run))
                       (not (plist-get state :ask))
                       (agent-workflow--agent-at-work-p run (car job))
                       (let ((agent (plist-get state :agent)))
                         (and (agent-workflow-agent-p agent)
                              (buffer-live-p (agent-workflow-agent-buffer agent))))
                       (car job))))
              (agent-workflow-run-jobs run))))

(defun agent-workflow--sidebar-agent-label (_run job)
  "What RUN waits for on JOB's agent, short: its button under treemacs.
Needs JOB, whatever its agent waits for (a question or a permission in
its session, its turn ended without saying it's done): said whole on
hover, the line as narrow as treemacs."
  (format "needs %s" job))

(defun agent-workflow--sidebar-tally (runs)
  "RUNS counted by state, each count after its mark: ● 2  ◆ 1  ✓ 1.
Running, needing you, queued, done, failed or cancelled; as narrow as
treemacs."
  (let* ((count (lambda (&rest states)
                  (cl-count-if (lambda (run) (memq (agent-workflow-run-state run) states)) runs)))
         (waiting (funcall count 'waiting))
         (queued (funcall count 'queued))
         (done (funcall count 'done))
         (failed (funcall count 'failed))
         (ended (funcall count 'failed 'cancelled))
         (running (- (length runs) waiting queued done ended)))
    (string-join
     (delq nil (list (and (> running 0) (propertize (format "● %d" running) 'face (agent-ui-face "accent")))
                     (and (> waiting 0) (propertize (format "◆ %d" waiting) 'face (agent-ui-face "warning")))
                     (and (> queued 0) (propertize (format "○ %d" queued) 'face (agent-ui-face "muted")))
                     (and (> done 0) (propertize (format "✓ %d" done) 'face (agent-ui-face "success")))
                     (and (> ended 0) (propertize (format "✗ %d" ended)
                                                  'face (agent-ui-face (if (> failed 0) "error" "muted"))))))
     "  ")))

;; ====== DRAWING IT ======

(defun agent-workflow--sidebar-line (left right width)
  "LEFT, then RIGHT at the right of WIDTH columns; LEFT cut to leave it room."
  (let* ((room (max 1 (- width (string-width right) 1)))
         (left (truncate-string-to-width left room nil nil "…")))
    (concat left (make-string (max 1 (- width (string-width left) (string-width right))) ?\s) right)))

(defun agent-workflow--sidebar-run-lines (run width)
  "RUN's two lines, WIDTH columns wide, RUN on each (`agent-workflow-run').
Waiting for an agent (`agent-workflow--sidebar-agent-waits'), what it
waits for, short (`agent-workflow--sidebar-agent-label'), its job on it
\(`agent-workflow-session'), highlighted on its own under the mouse: its
session.  Hovered, what it waits for or why it failed, whole."
  (let* ((mark (agent-workflow--sidebar-mark run))
         (jobs (agent-workflow-run-jobs run))
         (done (cl-count-if (lambda (job) (memq (plist-get (cdr job) :status) '(done skipped))) jobs))
         (doing (agent-workflow--sidebar-doing run))
         (agent (agent-workflow--sidebar-agent-waits run))
         (first (agent-workflow--sidebar-line
                 (concat " " (propertize (car mark) 'face (cdr mark)) " " (agent-workflow-run-name run))
                 (propertize (agent-ui-format-duration (plist-get (agent-workflow-run-spent-now run) :time))
                             'face 'shadow)
                 width))
         (second (truncate-string-to-width
                  (concat "   "
                          (mapconcat (lambda (job) (agent-workflow--sidebar-cell (plist-get (cdr job) :status)))
                                     jobs "")
                          (propertize (format " %d/%d" done (length jobs)) 'face 'shadow)
                          (if (string-empty-p doing) ""
                            (concat (propertize " · " 'face 'shadow)
                                    (pcase (agent-workflow-run-state run)
                                      ('waiting (if agent
                                                    (propertize (agent-workflow--sidebar-agent-label run agent)
                                                                'face (agent-ui-face "warning")
                                                                'agent-workflow-session agent
                                                                ;; Not eq to the line's: highlighted alone.
                                                                'mouse-face '(:inherit highlight)
                                                                'help-echo (format "%s\nRET or a click: %s's agent's \
session, where it waits for you" doing agent))
                                                  (propertize doing 'face (agent-ui-face "warning"))))
                                      ('failed (propertize doing 'face (agent-ui-face "error")))
                                      ((or 'done 'cancelled) (propertize doing 'face 'shadow))
                                      (_ doing)))))
                  width nil nil "…")))
    (mapcar (lambda (line)
              (let ((line (propertize line 'agent-workflow-run run))
                    ;; What it waits for or why it failed whole, cut on the line.
                    (help (string-join
                           (delq nil (list (and (memq (agent-workflow-run-state run) '(waiting failed))
                                                (not (string-empty-p doing))
                                                doing)
                                           (abbreviate-file-name (directory-file-name (agent-workflow-run-project run)))
                                           "RET or a click: its pane"))
                           "\n"))
                    (pos 0))
                ;; The line its pane's, but its agent's words (their own).
                (while (< pos (length line))
                  (let ((next (next-single-property-change pos 'agent-workflow-session line (length line))))
                    (unless (get-text-property pos 'agent-workflow-session line)
                      (add-text-properties pos next (list 'mouse-face 'highlight 'help-echo help) line))
                    (setq pos next)))
                line))
            (list first second))))

(defun agent-workflow--sidebar-header ()
  "The header line of the runs under treemacs: WORKFLOWS, their tally at right.
The tally of the runs drawn (`agent-workflow--sidebar-counted'): each
redisplay of its window reads no run."
  (string-replace "%" "%%"
                  (agent-workflow--sidebar-line (concat " " (propertize "WORKFLOWS" 'face 'bold))
                                                (concat agent-workflow--sidebar-counted " ")
                                                (window-total-width))))

(defun agent-workflow--sidebar-windows ()
  "The windows showing the runs under treemacs, every frame's."
  (seq-filter (lambda (window)
                (eq (buffer-local-value 'major-mode (window-buffer window)) 'agent-workflow-sidebar-mode))
              (apply #'append (mapcar (lambda (frame) (window-list frame 'nomini)) (frame-list)))))

(defun agent-workflow--sidebar-same-p (runs text)
  "Whether RUNS drawn as TEXT is what this buffer shows already.
The same runs (`eq'), the same text and properties (what a cut line
says on hover)."
  (when-let* ((drawn agent-workflow--sidebar-drawn)
              ;; The runs `eq' first: `equal' on the properties then never
              ;; walks a run.
              ((length= runs (length (car drawn))))
              ((cl-every #'eq runs (car drawn)))
              ((string= text (cdr drawn))))
    (equal (object-intervals text) (object-intervals (cdr drawn)))))

(defun agent-workflow--sidebar-draw ()
  "The runs under treemacs drawn again where they're shown.
Each window as tall as they are, its text put again only if it changed
\(`agent-workflow--sidebar-same-p').  Again in a second while a run there
counts its time (running, queued): waiting for you or over, it stands
still, and a change of the run draws it again."
  (agent-workflow--sidebar-cancel)
  (let ((going nil))
    (dolist (window (agent-workflow--sidebar-windows))
      (let* ((runs (agent-workflow--sidebar-runs (window-frame window)))
             ;; Its truncation mark's column left free (no fringes).
             (width (window-max-chars-per-line window))
             (text (mapconcat (lambda (run)
                                (concat (string-join (agent-workflow--sidebar-run-lines run width) "\n") "\n"))
                              runs "")))
        (with-current-buffer (window-buffer window)
          (unless (agent-workflow--sidebar-same-p runs text)
            (let ((at (when-let* ((run (get-text-property (window-point window) 'agent-workflow-run)))
                        (text-property-any 0 (length text) 'agent-workflow-run run text)))
                  (inhibit-read-only t))
              (erase-buffer)
              (insert text)
              (set-window-point window (+ (point-min) (or at 0)))
              (setq agent-workflow--sidebar-drawn (cons runs text)
                    agent-workflow--sidebar-counted (agent-workflow--sidebar-tally runs))))
          (agent-workflow--sidebar-fit window (length runs)))
        (when (seq-some #'agent-workflow-run-active-since runs)
          (setq going t))))
    (when going
      (setq agent-workflow--sidebar-timer (run-at-time 1 nil #'agent-workflow--sidebar-refresh)))))

(defun agent-workflow--sidebar-refresh ()
  "The runs under treemacs shown or gone in every frame, drawn again."
  (setq agent-workflow--sidebar-timer nil)
  (agent-workflow--sidebar-sync-all)
  (agent-workflow--sidebar-draw))

(defun agent-workflow--sidebar-cancel ()
  "The next drawing of the runs under treemacs, cancelled."
  (when (timerp agent-workflow--sidebar-timer)
    (cancel-timer agent-workflow--sidebar-timer))
  (setq agent-workflow--sidebar-timer nil))

;; ====== ITS WINDOW ======

(defun agent-workflow--sidebar-buffer (&optional frame)
  "The runs under treemacs in FRAME (default: this one): their buffer.
Made the first time."
  (let ((frame (or frame (selected-frame))))
    (or (seq-find (lambda (buffer)
                    (and (eq (buffer-local-value 'major-mode buffer) 'agent-workflow-sidebar-mode)
                         (eq (buffer-local-value 'agent-workflow--sidebar-frame buffer) frame)))
                  (buffer-list))
        (with-current-buffer (generate-new-buffer agent-workflow--sidebar-name)
          (agent-workflow-sidebar-mode)
          (setq agent-workflow--sidebar-frame frame)
          (current-buffer)))))

(defun agent-workflow--sidebar-wanted-p (frame)
  "The runs that go under treemacs in FRAME, or nil: none, or not there.
See THE RUNS UNDER TREEMACS."
  (and agent-workflow-sidebar
       (fboundp 'treemacs-get-local-window)
       (frame-live-p frame)
       (not (frame-parent frame))
       (agent-workflow--sidebar-runs frame)))

(defun agent-workflow--sidebar-height (runs)
  "The lines RUNS (a count) take under treemacs, its header line's too.
Two a run, `agent-workflow-sidebar-runs' runs at most."
  (1+ (* 2 (max 1 (min runs (max 1 agent-workflow-sidebar-runs))))))

(defun agent-workflow--sidebar-above-p (above window)
  "Non-nil if ABOVE is a window of WINDOW's column, above it."
  (and (window-live-p above) (not (eq above window))
       (eq (window-parent above) (window-parent window))
       (< (nth 1 (window-pixel-edges above)) (nth 1 (window-pixel-edges window)))))

(defun agent-workflow--sidebar-resize-against (window delta above)
  "WINDOW DELTA pixels taller (shorter if negative), ABOVE giving or taking it.
ABOVE, a window of its column above it (treemacs's): the windows between
keep their height, each border between moved by DELTA, top down (taller)
or bottom up (shorter).  As much as ABOVE can give, or WINDOW give back."
  (let* ((between (let (windows (next (window-next-sibling above)))
                    (while (and next (not (eq next window)))
                      (push next windows)
                      (setq next (window-next-sibling next)))
                    (nreverse windows)))
         (delta (if (> delta 0)
                    (- (window-resizable above (- delta) nil nil t))
                  (window-resizable window delta nil 'safe t)))
         (edges (cons above between)))
    (unless (zerop delta)
      (dolist (other between) (window-preserve-size other nil nil))
      ;; As small as a few runs' window may be (`window-resize''s `safe').
      (let ((window-min-height window-safe-min-height))
        (dolist (edge (if (> delta 0) edges (reverse edges)))
          (adjust-window-trailing-edge edge (- delta) nil t)))
      (dolist (other between) (window-preserve-size other nil t)))))

(defun agent-workflow--sidebar-fit (window runs)
  "WINDOW, the runs' under treemacs, as tall as RUNS (a count) are.
To the pixel: its header line, two lines a run (at most
`agent-workflow-sidebar-runs'), its divider; in whole lines, a divider
and the lines' pixels rounded cut a run's second line.  Whatever made it
otherwise (treemacs shown again, a border dragged); against treemacs's
window: treemacs gives what it gains and takes what it frees, another's
window between them (agent-workspace's crew) keeping its height; else
as the window above it can give.  Its height kept then
\(`window-preserve-size')."
  (let* ((window-resize-pixelwise t)
         (lines (1- (agent-workflow--sidebar-height runs)))
         (want (+ (window-header-line-height window)
                  (window-tab-line-height window)
                  (* lines (window-default-line-height window))
                  (window-mode-line-height window)
                  (window-scroll-bar-height window)
                  (window-bottom-divider-width window)))
         (delta (- want (window-pixel-height window))))
    (unless (zerop delta)
      (window-preserve-size window nil nil)
      (let ((treemacs (and (fboundp 'treemacs-get-local-window) (treemacs-get-local-window))))
        (if (agent-workflow--sidebar-above-p treemacs window)
            (agent-workflow--sidebar-resize-against window delta treemacs)
          (let ((ignore (and (< delta 0) 'safe)))
            ;; As much of it as it can be resized by: `window-resize' given
            ;; that never refuses.
            (setq delta (window-resizable window delta nil ignore t))
            (unless (zerop delta)
              (window-resize window delta nil ignore t))))))
    (window-preserve-size window nil t)))

(defun agent-workflow--sidebar-show (frame)
  "The runs under treemacs in FRAME: their window, new."
  (with-selected-frame frame
    (when-let* ((window (display-buffer-in-side-window
                         (agent-workflow--sidebar-buffer frame)
                         `((side . ,(or (bound-and-true-p treemacs-position) 'left))
                           ;; treemacs's is -1 or 0, agent-workspace's crew
                           ;; under it 1: under them.
                           (slot . 2)
                           (window-height . ,(agent-workflow--sidebar-height
                                              (length (agent-workflow--sidebar-runs frame))))
                           (dedicated . t)
                           (preserve-size . (nil . t))
                           (window-parameters . ((no-delete-other-windows . t)
                                                 (no-other-window . t)
                                                 (mode-line-format . none)
                                                 (tab-line-format . none)))))))
      (set-window-fringes window 0 0)
      window)))

(defun agent-workflow--sidebar-sync (&optional frame)
  "FRAME's runs under treemacs as they should be: shown, or gone.
Shown already, as tall as they are there and then: a workspace switched
back puts its window back as it was saved (half its column), a border
dragged."
  (let* ((frame (or frame (selected-frame)))
         (runs (agent-workflow--sidebar-wanted-p frame))
         (window (seq-find (lambda (window) (eq (window-frame window) frame))
                           (agent-workflow--sidebar-windows))))
    (cond ((and window (not runs))
           (let ((buffer (window-buffer window)))
             ;; Not the frame's only window (`delete-window' refuses it).
             (unless (frame-root-window-p window) (delete-window window))
             (unless (get-buffer-window buffer t) (kill-buffer buffer))))
          (window (agent-workflow--sidebar-fit window (length runs)))
          (runs
           (when (agent-workflow--sidebar-show frame)
             (agent-workflow--sidebar-draw))))))

(defun agent-workflow--sidebar-sync-all ()
  "Every frame's runs under treemacs as they should be.
Following its frames' windows only while there are runs or they're shown.
No open run left: their buffers not shown killed too, those a workspace
switched away keeps in its saved windows; switched back, their windows
go with them (`window-state-put', `set-window-configuration'), rather
than come back as they were drawn last, nothing drawing them again."
  (mapc #'agent-workflow--sidebar-sync (frame-list))
  (if (or (seq-some #'agent-workflow--sidebar-open-p agent-workflow--runs) (agent-workflow--sidebar-windows))
      (add-hook 'window-state-change-functions #'agent-workflow--sidebar-state-h)
    (remove-hook 'window-state-change-functions #'agent-workflow--sidebar-state-h)
    (agent-workflow--sidebar-cancel)
    (clrhash agent-workflow--sidebar-matches)
    (dolist (buffer (buffer-list))
      (when (eq (buffer-local-value 'major-mode buffer) 'agent-workflow-sidebar-mode)
        (kill-buffer buffer)))))

(defun agent-workflow--sidebar-state-h (frame)
  "FRAME's windows changed: its runs under treemacs as they should be.
Treemacs shown or hidden, a workspace switched (treemacs on another
project), for one: drawn again soon.  In `window-state-change-functions'
while there are open runs, or they're shown."
  (agent-workflow--sidebar-sync frame)
  (agent-workflow--sidebar-changed nil))

(defun agent-workflow--sidebar-changed (_run)
  "A run changed: the runs under treemacs shown or gone, drawn again soon.
Within 0.2 seconds, however many change.  One of
`agent-workflow--run-handlers'; its pane closed too (pane.el)."
  (unless (and (timerp agent-workflow--sidebar-timer)
               (<= (timer-until agent-workflow--sidebar-timer (current-time)) 0.2))
    (agent-workflow--sidebar-cancel)
    (setq agent-workflow--sidebar-timer (run-at-time 0.2 nil #'agent-workflow--sidebar-refresh))))

;; ====== ITS COMMANDS ======

(defun agent-workflow--sidebar-leave ()
  "Out of the runs under treemacs, back to the window of your work.
The one you were in last (`agent-workflow--last-content-window'),
selected, where what comes next is shown."
  (when-let* ((window (agent-workflow--last-content-window)))
    (select-window window)))

(defun agent-workflow--sidebar-go (run)
  "RUN's pane revealed (`agent-workflow-pane', `reveal'), its window selected."
  (when run
    (agent-workflow--sidebar-leave)
    (agent-workflow-pane run 'reveal)))

(defun agent-workflow--sidebar-go-agent (run job)
  "JOB of RUN's agent's session revealed, as a run's pane is, selected.
The window showing it, else one with it as a tab, else the window of your
work you were in; at its question if it asks you one there.  Its session
gone meanwhile: RUN's pane."
  (let* ((state (agent-workflow--job run job))
         (agent (plist-get state :agent))
         (buffer (and (agent-workflow-agent-p agent) (agent-workflow-agent-buffer agent))))
    (if (not (buffer-live-p buffer))
        (agent-workflow--sidebar-go run)
      (agent-workflow--sidebar-leave)
      (if-let* ((window (get-buffer-window buffer)))
          (select-window window)
        (when-let* ((window (agent-workflow--pane-reveal-window buffer)))
          (select-window window))
        (switch-to-buffer buffer))
      (when-let* ((asks (plist-get state :agent-asks))
                  ((eq (plist-get state :status) 'waiting)))
        (with-demoted-errors "agent workflow: its question: %S"
          (if (eq (plist-get asks :kind) 'permission)
              (agent-shell-jump-to-latest-permission-button-row)
            (agent-shell-elicitation-jump-to-latest-form)))))))

(defun agent-workflow--sidebar-go-at (pos buffer)
  "What's at POS of BUFFER (the runs under treemacs) gone to.
A run's agent's words (`agent-workflow-session'): its agent's session;
elsewhere on a run: its pane."
  (let ((run (get-text-property pos 'agent-workflow-run buffer))
        (job (get-text-property pos 'agent-workflow-session buffer)))
    (if (and run job)
        (agent-workflow--sidebar-go-agent run job)
      (agent-workflow--sidebar-go run))))

(defun agent-workflow-toggle-sidebar (&optional arg)
  "Show or hide the runs under treemacs: `agent-workflow-sidebar' switched.
With ARG, shown if it's positive, hidden otherwise."
  (interactive "P")
  (setq agent-workflow-sidebar (if arg (> (prefix-numeric-value arg) 0) (not agent-workflow-sidebar)))
  (agent-workflow--sidebar-refresh)
  (message "The runs under treemacs: %s" (if agent-workflow-sidebar "on" "off")))

(defun agent-workflow-sidebar-open ()
  "RET under treemacs: the run on this line's pane, revealed.
On what it waits for, an agent's: that agent's session."
  (interactive)
  (agent-workflow--sidebar-go-at (point) (current-buffer)))

(defun agent-workflow-sidebar-click (event)
  "A click under treemacs (EVENT): on a run, its pane.
On what it waits for, an agent's: that agent's session.  On the header
line, the runs' list."
  (interactive "e")
  (let* ((posn (event-start event))
         (window (posn-window posn)))
    (when (window-live-p window)
      (if (eq (posn-area posn) 'header-line)
          (when-let* ((run (car (agent-workflow--sidebar-runs (window-frame window)))))
            (agent-workflow--sidebar-leave)
            (agent-workflow-list (agent-workflow-run-project run)))
        (when (posn-point posn)
          (agent-workflow--sidebar-go-at (posn-point posn) (window-buffer window)))))))

(provide 'agent-workflow-sidebar)

;;; agent-workflow-sidebar.el ends here
