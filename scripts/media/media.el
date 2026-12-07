;;; media.el --- The README's screenshots  -*- lexical-binding: t; -*-

;;; Commentary:

;; Run by scripts/media.sh, in a GUI `emacs -Q' of its own (its own temp
;; folders: your Emacs and its settings aren't touched).  Each scene is
;; played in one frame, with a dark theme (doom-one if it's on the
;; load-path, `make media-deps' clones it; else modus-vivendi), then
;; captured with macOS's screencapture into OUT/NAME.png.
;;
;; A run's pane is drawn from a run made here, as its journal leaves it
;; (its agents' models in it, as a run journals them; a small compiler
;; project, a git repository in the temp folder, demo-1's
;; branch in its worktree): nothing runs but its test job's e2e script (a
;; real one, its output in its box), no agent, no Beads.
;;
;; Scenes (MEDIA_SCENES picks some, space-separated; default all):
;;   pane       a run's pane as it runs, in the frame's two windows: its top
;;              (its tiles, branch, flow, checklist), and beside it its live
;;              boxes (the e2e script's output, the docs agent at work),
;;              Notes and its Log: pane.png
;;   needs-you  the same run, its review done and waiting for your OK: the
;;              question in its jobs' box, under its review agent's box,
;;              answered there: needs-you.png
;;   dry-run    a dry run of the feature starter, review sending the work
;;              back once: dry-run.png
;;   sidebar    treemacs on the compiler project, a file open, and under
;;              treemacs its open runs: demo-1 as in pane.png, a
;;              workflow's own run, one waiting for you, one queued, one
;;              done (its pane still open): sidebar.png
;;   sidebar-pane  the same, demo-1 clicked there: its pane in the window
;;              of your work: sidebar-pane.png
;;
;; The sidebar scenes need treemacs on the load-path (make media-deps
;; clones it and what it needs); without it, they're skipped.
;;
;; Its progress, lines starting with "media:", go to stderr.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar media-root (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name)))
  "The repository's folder.")

(defvar media-out (or (getenv "MEDIA_OUT") (expand-file-name "docs/images/" media-root))
  "Where the screenshots go.")

(defvar media-tmp (file-name-as-directory (or (getenv "MEDIA_TMP") (make-temp-file "agent-workflow-media-" t)))
  "This run's temp folder: the user's Emacs directory, the scenes' projects.")

(defvar media-size '(1200 . 860)
  "The frame's text area in pixels: narrow, so GitHub shrinks the text little.")

(defvar agent-shell--state)
(defvar agent-workflow--pane-activity)
(defvar agent-ui--entries)
(declare-function agent-ui--flush "agent-ui-canvas")
(declare-function agent-ui--entry-start "agent-ui-canvas")
(declare-function agent-ui--component-start "agent-ui-canvas")

;; ====== TOOLS ======

(defun media--say (format-string &rest args)
  "A progress line on stderr: FORMAT-STRING with ARGS."
  (princ (concat "media: " (apply #'format format-string args) "\n") #'external-debugging-output))

(defun media--sleep (seconds)
  "Let SECONDS pass, redisplaying, timers and processes running."
  (let ((end (+ (float-time) seconds)))
    (while (< (float-time) end)
      (redisplay t)
      (accept-process-output nil (min 0.05 (max 0.001 (- end (float-time))))))))

(defun media--wait (predicate timeout)
  "Wait until PREDICATE returns non-nil, TIMEOUT seconds at most."
  (let ((end (+ (float-time) timeout)))
    (while (and (not (funcall predicate)) (< (float-time) end))
      (media--sleep 0.1))
    (funcall predicate)))

(defun media--reset ()
  "One window on *scratch*, the scenes' buffers killed, the echo area empty."
  (let ((ignore-window-parameters t))
    (delete-other-windows))
  (switch-to-buffer (get-buffer-create "*scratch*"))
  (dolist (buffer (buffer-list))
    (unless (or (not (buffer-live-p buffer))
                (eq buffer (current-buffer))
                (string-prefix-p " " (buffer-name buffer))
                (member (buffer-name buffer) '("*Messages*" "*scratch*")))
      (let ((kill-buffer-query-functions nil))
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))))
  (message nil)
  (redisplay t))

;; ====== THE LOOK ======

(defun media--setup ()
  "A dark theme, a coding font, a plain frame."
  (tool-bar-mode -1)
  (scroll-bar-mode -1)
  (menu-bar-mode -1)
  (blink-cursor-mode -1)
  (setq-default cursor-in-non-selected-windows nil)
  (setq inhibit-startup-screen t
        ring-bell-function #'ignore)
  (if (require 'doom-themes nil t)
      (load-theme 'doom-one t)
    (load-theme 'modus-vivendi t))
  (when (find-font (font-spec :family "JetBrains Mono"))
    (set-frame-font (font-spec :family "JetBrains Mono" :size 13) nil t))
  (require 'agent-ui)
  (require 'agent-ui-parts)
  (require 'agent-workflow)
  (require 'agent-workflow-parts)
  (server-start)
  (agent-ui-mode 1)
  (agent-workflow-mode 1)
  (setq agent-ui-focus-questions nil))

(defun media--place (frame &optional size)
  "FRAME at SIZE (default `media-size'), near its screen's top left, on top."
  (let ((size (or size media-size)))
    (pcase-let ((`(,x ,y ,width ,height) (frame-monitor-workarea frame)))
      (set-frame-parameter frame 'fullscreen nil)
      (set-frame-parameter frame 'z-group 'above)
      (set-frame-size frame (min (car size) (- width 80)) (min (cdr size) (- height 120)) t)
      (set-frame-position frame (+ x 40) (+ y 40))
      (select-frame-set-input-focus frame)
      (media--sleep 0.5))))

;; ====== CAPTURING ======
;; The frame's window captured (screencapture -l: its title bar too, no
;; shadow), by its macOS window number, asked of the window list (JavaScript
;; for Automation): Emacs's own `window-id' isn't it.

(defconst media--windows-script
  "ObjC.import('CoreGraphics');
function run(argv) {
  const list = ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, 0));
  const lines = [];
  for (let i = 0; i < list.count; i++) {
    const w = ObjC.deepUnwrap(list.objectAtIndex(i));
    if (w.kCGWindowOwnerPID == argv[0]) {
      const b = w.kCGWindowBounds;
      lines.push([w.kCGWindowNumber, b.X, b.Y, b.Width, b.Height].join(' '));
    }
  }
  return lines.join('\\n');
}"
  "Prints this Emacs's windows: \"NUMBER X Y WIDTH HEIGHT\" a line each.")

(defun media--window-number (frame)
  "FRAME's macOS window number, or nil."
  (pcase-let* ((`(,left ,top ,right ,bottom) (frame-edges frame 'outer-edges))
               (windows
                (with-temp-buffer
                  (and (eql 0 (call-process "osascript" nil '(t nil) nil "-l" "JavaScript"
                                            "-e" media--windows-script (number-to-string (emacs-pid))))
                       (mapcar (lambda (line) (mapcar #'string-to-number (split-string line)))
                               (split-string (buffer-string) "\n" t))))))
    (car (or (seq-find (lambda (w) (equal (cdr w) (list left top (- right left) (- bottom top)))) windows)
             (and (= (length windows) 1) (car windows))))))

(defun media--capture (frame file)
  "Capture FRAME's window into FILE."
  (let ((number (media--window-number frame)))
    (pcase-let ((`(,left ,top ,right ,bottom) (frame-edges frame 'outer-edges)))
      (redisplay t)
      (apply #'call-process "screencapture" nil nil nil
             (append '("-x" "-t" "png")
                     (if number
                         (list "-o" "-l" (number-to-string number))
                       (list "-R" (format "%d,%d,%d,%d" left top (- right left) (- bottom top))))
                     (list file)))
      (file-exists-p file))))

(defun media-still (name scene &optional size)
  "Play SCENE (it returns a predicate: ready), capture it into NAME.png."
  (media--reset)
  (media--place (selected-frame) size)
  (let ((ready (funcall scene)))
    (unless (media--wait ready 40)
      (media--say "%s: not ready after 40 s, captured as it is" name))
    (media--sleep 1.0)
    (message nil)
    (let ((file (expand-file-name (concat name ".png") media-out)))
      (if (media--capture (selected-frame) file)
          (media--say "%s" file)
        (media--say "%s: not captured (the terminal needs the Screen Recording permission)" name))))
  (media--stop)
  (media--reset))

;; ====== THE PROJECT ======

(defconst media--issue "demo-1" "The scenes' run's issue.")

(defconst media--workflow
  '(:name "feature" :budget (:cost 15 :time 10800)
    :jobs (("build" :name "build" :steps ((:kind agent :agent "build" :name "implement")))
           ("test" :name "test" :needs ("build")
            :steps ((:kind run :run "make lint" :name "lint")
                    (:kind run :run "make test" :name "unit" :retries 3 :on-fail "ci")
                    (:kind run :run "make e2e" :name "e2e")))
           ("docs" :name "docs" :needs ("build") :steps ((:kind agent :agent "docs" :name "write")))
           ("review" :name "review" :needs ("test" "docs")
            :steps ((:kind agent :agent "review" :name "review")) :approve t)
           ("merge" :name "merge" :needs ("review") :steps ((:kind uses :uses "merge")))))
  "The run's workflow, as read: build, then test and docs, review, merge.")

(defconst media--journal
  ;; Seconds ago, event, its data.
  '((1080 "run-started" :workflow "feature" :by "you")
    (1080 "job-started" :job "build" :round 1)
    (1080 "step-started" :job "build" :step 0 :kind "agent" :name "implement" :model "Opus 5.5")
    (600 "step-ended" :job "build" :step 0 :outcome "done" :model "Opus 5.5"
         :notes "Escapes in strings: \\n, \\t, \\\", \\\\ and \\u{…}, each with its test.\n\n- src/lexer.el: lex-string reads them\n- tests/test-lexer.el: 14 tests added")
    (600 "job-done" :job "build" :outcome "done")
    (598 "job-started" :job "test" :round 1)
    (598 "job-started" :job "docs" :round 1)
    (598 "step-started" :job "test" :step 0 :kind "run" :name "lint" :try 1)
    (594 "script-ended" :job "test" :step 0 :exit 0 :name "lint")
    (594 "step-started" :job "test" :step 1 :kind "run" :name "unit" :try 1)
    (494 "script-ended" :job "test" :step 1 :exit 1 :name "unit")
    (494 "fixing" :job "test" :step 1 :agent "demo-1 · test" :name "unit")
    (316 "step-ended" :job "test" :step 1 :outcome "done" :name "unit"
         :notes "Fixed: test-lexer expected the old error message for an unknown escape.")
    (316 "retry-from" :job "test" :step 1 :from 1 :from-name "unit" :name "unit")
    (316 "step-started" :job "test" :step 1 :kind "run" :name "unit" :try 2)
    (206 "script-ended" :job "test" :step 1 :exit 0 :name "unit")
    (206 "step-started" :job "test" :step 2 :kind "run" :name "e2e" :try 1))
  "The run as it goes, as its journal says it (the e2e script started last).")

(defconst media--journal-reviewed
  '((150 "script-ended" :job "test" :step 2 :exit 0 :name "e2e")
    (150 "job-done" :job "test" :outcome "done")
    (140 "step-ended" :job "docs" :step 0 :outcome "done" :model "Opus 5.5"
         :notes "docs/strings.md: escapes, with an example each.")
    (140 "job-done" :job "docs" :outcome "done")
    (138 "job-started" :job "review" :round 1)
    (138 "step-started" :job "review" :step 0 :kind "agent" :name "review" :model "Opus 5.5")
    (20 "step-ended" :job "review" :step 0 :outcome "approved" :model "Opus 5.5"
        :notes "Reads well; the escapes are tested, the docs say each.\n\n- one nit: lex-string's docstring names \\u, not \\u{…}")
    (20 "asked" :job "review" :step 0 :kind "approve" :outcome "approved"
        :notes "Reads well; the escapes are tested, the docs say each."))
  "Then: test and docs done, review approved by its agent, waiting for you.")

(defconst media--actions
  '(("read" "Read src/lexer.el") ("search" "Search \"escape\" in docs/")
    ("read" "Read docs/strings.md") ("edit" "Edit docs/strings.md")
    ("execute" "make docs") ("read" "Read docs/_build/strings.html")
    ("edit" "Edit docs/strings.md") ("execute" "make docs"))
  "The docs agent's actions, one every few seconds: (KIND TEXT).")

(defconst media--e2e
  "i=0
for t in lexer/strings lexer/escapes lexer/unicode parser/strings parser/errors repl/paste; do
  for n in 1 2 3 4 5 6 7 8; do
    i=$((i+1))
    case $i in
      9) echo \"warning: $t/$n took 1.2s (slow)\" ;;
      *) echo \"ok $i $t/case-$n ($((i * 7 % 40 + 3)) ms)\" ;;
    esac
    sleep 0.5
  done
done
echo \"48 passed\""
  "The e2e script: its output, a line every half second.")

(defconst media--session-state
  '((:config-options ((:id . "model") (:category . "model") (:current-value . "default")
                      (:options ((:value . "default") (:name . "Default (recommended)") (:description . "Opus 5.5"))))
                     ((:id . "effort") (:category . "thought_level") (:current-value . "high")
                      (:options ((:value . "default")) ((:value . "high"))))))
  "The docs agent's session's state, as agent-shell keeps it: its model, its effort.")

(defvar media--timer nil "What moves the pane's boxes on.")
(defvar media--process nil "The e2e script, running.")
(defvar agent-workflow--runs)
(declare-function treemacs-display-current-project-exclusively "ext:treemacs")
(declare-function treemacs-get-local-window "ext:treemacs-scope")

(defun media--stop ()
  "The scene's timer and script stopped, its runs forgotten."
  (when (timerp media--timer) (cancel-timer media--timer))
  (setq media--timer nil)
  (when (process-live-p media--process) (delete-process media--process))
  (setq media--process nil)
  (when agent-workflow--runs
    (setq agent-workflow--runs nil)
    (agent-workflow--sidebar-refresh)))

(defun media--write (dir file text)
  "Write TEXT to FILE in DIR, its folders made."
  (let ((file (expand-file-name file dir)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert text))))

(defun media--git (&rest args)
  "Run git ARGS in this folder; an error saying why if it failed."
  (with-temp-buffer
    (unless (eql 0 (apply #'call-process "git" nil t nil
                          "-c" "user.name=Example" "-c" "user.email=example@example.com"
                          "-c" "commit.gpgsign=false" args))
      (error "Git %s: %s" (string-join args " ") (string-trim (buffer-string))))
    (string-trim (buffer-string))))

(defun media--project (name)
  "A small compiler project NAME in the temp folder, demo-1's worktree made.
Its folder and its base commit: (DIR . BASE)."
  (let* ((dir (file-name-as-directory (expand-file-name name media-tmp)))
         (default-directory dir)
         (process-environment (append '("GIT_CONFIG_NOSYSTEM=1" "GIT_CONFIG_GLOBAL=/dev/null")
                                      process-environment)))
    (when (file-exists-p dir) (delete-directory dir t))
    (make-directory dir t)
    (media--write dir "README.md" "# A small compiler\n")
    (media--write dir "src/lexer.el" ";;; lexer.el --- the lexer -*- lexical-binding: t; -*-\n")
    (media--write dir "src/parser.el" ";;; parser.el --- the parser -*- lexical-binding: t; -*-\n")
    (media--write dir "docs/strings.md" "# Strings\n")
    (media--write dir ".gitignore" ".agent-shell/\n")
    (media--git "init" "-q" "-b" "main")
    (media--git "add" ".")
    (media--git "commit" "-q" "-m" "A small compiler")
    (let ((base (media--git "rev-parse" "HEAD"))
          (worktree (agent-workflow-worktree-directory dir media--issue)))
      (media--git "worktree" "add" "-q" "-b" "feat/demo-1-lexer-escapes" (directory-file-name worktree) "main")
      (let ((default-directory worktree))
        (media--write worktree "src/lexer.el"
                      ";;; lexer.el --- the lexer -*- lexical-binding: t; -*-\n\n(defun lex-string ())\n")
        (media--git "commit" "-q" "-am" "Lexer: string escapes")
        (media--write worktree "tests/test-lexer.el" ";;; test-lexer.el -*- lexical-binding: t; -*-\n")
        (media--git "add" "tests/test-lexer.el")
        (media--git "commit" "-q" "-m" "Lexer: escapes tested")
        (media--write worktree "docs/strings.md" "# Strings\n\nEscapes: \\n, \\t.\n"))
      (cons dir base))))

(defun media--journal-file (dir now events)
  "The run's journal in DIR: EVENTS, their times before NOW."
  (let ((coding-system-for-write 'utf-8-unix))
    (with-temp-file (expand-file-name "journal.jsonl" dir)
      (pcase-dolist (`(,ago ,event . ,data) events)
        (insert (json-serialize (append (list :t (format-time-string "%FT%T%z" (- now ago)) :ev event) data))
                "\n")))))

(defun media--run (project base jobs state &optional spent since)
  "The scenes' run of PROJECT, its branch from BASE, its JOBS and STATE.
SPENT: its cost so far (default 1.24 dollars); SINCE: when its running
stretch began (its time goes on), else none."
  (let ((dir (file-name-as-directory
              (expand-file-name (concat ".agent-shell/agent-workflow/runs/" media--issue "/1") project))))
    (make-directory dir t)
    (agent-workflow-run--make
     :project project :issue media--issue :n 1 :dir dir :state state
     :workflow media--workflow
     :info '(:title "Lexer: strings with escapes" :type "feature")
     :spent (list :cost (or spent 1.24) :tokens 0) :active 1080 :active-since since
     :base (list :branch "main" :commit base)
     :jobs jobs)))

(defun media--tick (run pane)
  "RUN's boxes in PANE moved on: the docs agent's next action, the script's output."
  (when (buffer-live-p pane)
    (let* ((docs (plist-get (agent-workflow--job run "docs") :agent))
           (activity (and docs (gethash docs agent-workflow--pane-activity)))
           (count (or (plist-get activity :count) 0)))
      (when (and docs (zerop (% (truncate (float-time)) 4))
                 (< count (length media--actions)))
        (pcase-let ((`(,kind ,text) (nth count media--actions)))
          (agent-workflow--pane-agent-event
           docs (list (cons :event 'tool-call-update)
                      (cons :data (list (cons :tool-call-id (format "t%d" (1+ count)))
                                        (cons :tool-call (list (cons :kind kind) (cons :title text))))))))))
    (agent-workflow--pane-show-boxes run pane)))

;; ====== THE SCENES ======

(defun media-pane ()
  "A run's pane as it runs, in two windows: its top; its boxes, Notes, Log."
  (pcase-let* ((`(,project . ,base) (media--project "compiler"))
               (now (float-time))
               (session (get-buffer-create "*docs agent*"))
               (process (let ((default-directory (agent-workflow-worktree-directory project media--issue)))
                          (make-process :name "media-e2e" :buffer (generate-new-buffer " *media e2e*")
                                        :command (list "sh" "-c" media--e2e)
                                        :noquery t :connection-type 'pipe)))
               (docs (agent-workflow-agent--make :project project :issue media--issue
                                                 :job "docs" :definition "docs" :buffer session))
               (run (media--run project base
                                (list (cons "build" (list :status 'done :round 1 :outcome "done"))
                                      (cons "test" (list :status 'running :step 2 :round 1 :process process
                                                         :tries '((0 . 1) (1 . 2) (2 . 1))))
                                      (cons "docs" (list :status 'running :step 0 :round 1 :agent docs))
                                      (cons "review" (list :status 'pending))
                                      (cons "merge" (list :status 'pending)))
                                'running)))
    (setq media--process process)
    (with-current-buffer session
      (setq-local agent-shell--state media--session-state))
    (puthash docs (list :turn (- now 64) :count 3
                        :actions (list '("t3" "read" "Read docs/strings.md")
                                       '("t2" "search" "Search \"escape\" in docs/")
                                       '("t1" "read" "Read src/lexer.el")))
             agent-workflow--pane-activity)
    (media--journal-file (agent-workflow-run-dir run) now media--journal)
    (let ((pane (agent-workflow--pane-make run)))
      (switch-to-buffer pane)
      (goto-char (point-min))
      ;; Beside it, the same pane from its live boxes down (in its jobs'
      ;; box, at its end).
      (let ((right (split-window-right)))
        (set-window-buffer right pane)
        (with-current-buffer pane (agent-ui--flush))
        (when-let* ((at (agent-ui--component-start pane "run/now-test"))
                    (start (with-current-buffer pane
                             (save-excursion (goto-char at) (line-beginning-position)))))
          (set-window-start right start)
          (set-window-point right start)))
      (setq media--timer (run-at-time 1 1 #'media--tick run pane))
      (lambda ()
        (when-let* ((box (condition-case nil (agent-ui-get "now-test" :canvas pane :section "run")
                           (error nil))))
          (>= (length (plist-get box :lines)) 6))))))

(defun media-needs-you ()
  "The same run, review approved by its agent, waiting for your OK.
Its agent still there (sent back to it if you reject): its box, the
question under it."
  (pcase-let* ((`(,project . ,base) (media--project "compiler-reviewed"))
               (now (float-time))
               (session (get-buffer-create "*review agent*"))
               (review (agent-workflow-agent--make :project project :issue media--issue
                                                   :job "review" :definition "review" :buffer session))
               (run (media--run project base
                                (list (cons "build" (list :status 'done :round 1 :outcome "done"))
                                      (cons "test" (list :status 'done :round 1 :outcome "done"
                                                         :tries '((0 . 1) (1 . 2) (2 . 1))))
                                      (cons "docs" (list :status 'done :round 1 :outcome "done"))
                                      (cons "review" (list :status 'waiting :step 0 :round 1 :outcome "approved"
                                                           :agent review
                                                           :why "review: its result waits for your OK: approve it, or reject it with a note"
                                                           :ask (list :kind 'approve :step 0)))
                                      (cons "merge" (list :status 'pending)))
                                'waiting 2.87)))
    (with-current-buffer session
      (setq-local agent-shell--state media--session-state))
    (puthash review (list :count 3
                          :actions (list '("t3" "execute" "agent-workflow done approved \"Reads well; …\"")
                                         '("t2" "read" "Read docs/strings.md")
                                         '("t1" "search" "Search \"escape\" in test/")))
             agent-workflow--pane-activity)
    (media--journal-file (agent-workflow-run-dir run) now (append media--journal media--journal-reviewed))
    (let ((pane (agent-workflow--pane-make run)))
      (switch-to-buffer pane)
      ;; Its jobs' box on the left, from its top: the question under
      ;; review's box, at its end; beside it, the same pane from its Notes
      ;; down.
      (let ((left (selected-window))
            (right (split-window-right)))
        (set-window-buffer right pane)
        (with-current-buffer pane
          (agent-ui--flush)
          (save-excursion
            (goto-char (point-min))
            (when (re-search-forward "Jobs ·" nil t)
              (set-window-start left (line-beginning-position))
              (set-window-point left (line-beginning-position)))
            (goto-char (point-min))
            (when (re-search-forward "Notes ·" nil t)
              (set-window-start right (line-beginning-position))
              (set-window-point right (line-beginning-position))))))
      (lambda () (ignore-errors (agent-ui-get "ask" :canvas pane :section "run"))))))

(defun media--demo-1 (project base)
  "demo-1's run of PROJECT (its branch from BASE) as in pane.png: its test
job's e2e script running, its docs agent at work.  Its run."
  (let* ((now (float-time))
         (session (get-buffer-create "*docs agent*"))
         (process (let ((default-directory (agent-workflow-worktree-directory project media--issue)))
                    (make-process :name "media-e2e" :buffer (generate-new-buffer " *media e2e*")
                                  :command (list "sh" "-c" media--e2e)
                                  :noquery t :connection-type 'pipe)))
         (docs (agent-workflow-agent--make :project project :issue media--issue
                                           :job "docs" :definition "docs" :buffer session))
         (run (media--run project base
                          (list (cons "build" (list :status 'done :round 1 :outcome "done"))
                                (cons "test" (list :status 'running :step 2 :round 1 :process process
                                                   :tries '((0 . 1) (1 . 2) (2 . 1))))
                                (cons "docs" (list :status 'running :step 0 :round 1 :agent docs))
                                (cons "review" (list :status 'pending))
                                (cons "merge" (list :status 'pending)))
                          'running nil now)))
    (setq media--process process)
    (with-current-buffer session
      (setq-local agent-shell--state media--session-state))
    (puthash docs (list :turn (- now 64) :count 3
                        :actions (list '("t3" "read" "Read docs/strings.md")
                                       '("t2" "search" "Search \"escape\" in docs/")
                                       '("t1" "read" "Read src/lexer.el")))
             agent-workflow--pane-activity)
    (media--journal-file (agent-workflow-run-dir run) now media--journal)
    run))

(defun media--other-runs (project)
  "Four more runs of PROJECT, as the sidebar shows them: a workflow's own,
running; a bug's, waiting for your OK; a chore's, queued; another done,
its pane still open."
  (let ((now (float-time)))
    (list (agent-workflow-run--make
           :project project :issue "sample-ui" :n 2 :state 'running :active 3 :active-since now
           :workflow '(:name "sample-ui" :ticketless t)
           :jobs (list (cons "first" (list :status 'done)) (cons "second" (list :status 'running))
                       (cons "third" (list :status 'running))))
          (agent-workflow-run--make
           :project project :issue "demo-2" :n 1 :state 'waiting :active 552
           :why "review: its result waits for your OK"
           :workflow '(:name "bugfix")
           :jobs (list (cons "reproduce" (list :status 'done)) (cons "fix" (list :status 'done))
                       (cons "review" (list :status 'waiting)) (cons "merge" (list :status 'pending))))
          (agent-workflow-run--make
           :project project :issue "demo-3" :n 1 :state 'queued :active 0
           :why "waiting for an agent: 3 of 3 work"
           :workflow '(:name "quick")
           :jobs (list (cons "build" (list :status 'pending)) (cons "review" (list :status 'pending))
                       (cons "merge" (list :status 'pending))))
          (agent-workflow-run--make
           :project project :issue "demo-4" :n 1 :state 'done :active 734
           :pane (get-buffer-create " *media demo-4 pane*")
           :workflow '(:name "quick")
           :jobs (list (cons "build" (list :status 'done)) (cons "review" (list :status 'done))
                       (cons "merge" (list :status 'done)))))))

(defun media--sidebar (reveal)
  "Treemacs on the compiler project, src/lexer.el open, the runs under
treemacs; REVEAL: demo-1 clicked there, its pane shown."
  (pcase-let* ((`(,project . ,base) (media--project "compiler-runs"))
               (demo (media--demo-1 project base)))
    (find-file (expand-file-name "src/lexer.el" project))
    (let ((treemacs-persist-file (expand-file-name "treemacs-persist" media-tmp)))
      (treemacs-display-current-project-exclusively))
    (select-window (get-buffer-window (get-file-buffer (expand-file-name "src/lexer.el" project))))
    (setq agent-workflow--runs (cons demo (media--other-runs project)))
    (agent-workflow--sidebar-refresh)
    (when reveal
      (with-current-buffer (agent-workflow--sidebar-buffer)
        (goto-char (point-min))
        (agent-workflow--sidebar-go demo))
      (setq media--timer (run-at-time 1 1 #'media--tick demo (agent-workflow-run-pane demo))))
    (lambda ()
      (and (agent-workflow--sidebar-windows)
           (or (not reveal)
               (when-let* ((box (condition-case nil
                                    (agent-ui-get "now-test" :canvas (agent-workflow-run-pane demo) :section "run")
                                  (error nil))))
                 (>= (length (plist-get box :lines)) 6)))))))

(defun media-sidebar ()
  "The runs under treemacs, as you edit a file."
  (media--sidebar nil))

(defun media-sidebar-pane ()
  "The runs under treemacs, demo-1 clicked: its pane in the window of your work."
  (media--sidebar t))

(defun media-dry-run ()
  "A dry run of the feature starter, review sending the work back once."
  (pcase-let* ((`(,project . ,_) (media--project "compiler-dry"))
               (default-directory project))
    (agent-workflow-dry-run "feature" nil "review=changes,approved" "")
    (switch-to-buffer "*agent-workflow dry run*")
    (goto-char (point-min))
    (lambda () t)))

;; ====== RUNNING ======

(defun media-run ()
  "Play the scenes MEDIA_SCENES names (default all), then exit: 0 if done."
  (run-at-time 900 nil #'kill-emacs 3)
  (run-at-time
   0.5 nil
   (lambda ()
     (condition-case err
         (progn
           (make-directory media-out t)
           (media--setup)
           (dolist (scene (or (split-string (or (getenv "MEDIA_SCENES") "") " " t)
                              '("pane" "needs-you" "dry-run" "sidebar" "sidebar-pane")))
             (pcase scene
               ("pane" (media-still "pane" #'media-pane))
               ("needs-you" (media-still "needs-you" #'media-needs-you '(1200 . 700)))
               ("dry-run" (media-still "dry-run" #'media-dry-run '(1200 . 620)))
               ((or "sidebar" "sidebar-pane")
                (if (not (require 'treemacs nil t))
                    (media--say "%s: skipped, no treemacs on the load-path (make media-deps)" scene)
                  (media-still scene (if (equal scene "sidebar") #'media-sidebar #'media-sidebar-pane)
                               '(1200 . 700))))
               (_ (media--say "no scene %s" scene))))
           (kill-emacs 0))
       (error (media--say "error: %s" (error-message-string err))
              (kill-emacs 1))))))

;;; media.el ends here
