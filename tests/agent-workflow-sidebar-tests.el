;;; agent-workflow-sidebar-tests.el --- Tests for Agent workflow: the runs under treemacs  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-workflow-sidebar.el: the open runs of treemacs's projects under
;; it, two lines a run; shown only while there are some and treemacs is
;; (a run over: while its pane is open), gone after;
;; RET or a click, a run's pane revealed (pane.el's `reveal': where it is,
;; a window with it as a tab, else the frame's first window of your work);
;; on what it waits for, an agent's, that agent's session.
;; pane.el's `agent-workflow-pane-on-start': here, hidden, your own.

;;; Code:

(require 'agent-workflow-test-helper)
(require 'tab-line)

(defmacro agent-workflow-test-awt (name &rest body)
  "BODY as `agent-workflow-test-awr''s, in one window of its own, treemacs
standing in as `treemacs' (its window, when set; its projects the test's
project, or `folders'); the runs under treemacs, their timer and hook,
and every canvas gone after."
  (declare (indent 1))
  `(agent-workflow-test-awr ,name
     (let ((treemacs nil)
           (folders nil)
           (agent-workflow-sidebar t))
       (cl-letf (((symbol-function 'treemacs-get-local-window) (lambda () treemacs))
                 ((symbol-function 'agent-workflow--sidebar-projects)
                  (lambda (_frame) (and treemacs (or folders (list project))))))
         (save-window-excursion
           (delete-other-windows)
           (unwind-protect (progn ,@body)
             (agent-workflow--sidebar-cancel)
             (clrhash agent-workflow--sidebar-matches)
             (remove-hook 'window-state-change-functions #'agent-workflow--sidebar-state-h)
             (dolist (buffer (buffer-list))
               (when (eq (buffer-local-value 'major-mode buffer) 'agent-workflow-sidebar-mode)
                 (kill-buffer buffer)))
             (dolist (buffer (agent-ui-canvases)) (kill-buffer buffer))))))))

(defun agent-workflow-test-awt--treemacs ()
  "A side window on the left standing in for treemacs's: its window."
  (display-buffer-in-side-window (get-buffer-create " *treemacs stand-in*")
                                 '((side . left) (slot . 0) (window-width . 30))))

(defun agent-workflow-test-awt--shown ()
  "The window showing the runs under treemacs in this frame, or nil."
  (seq-find (lambda (window) (eq (window-frame window) (selected-frame)))
            (agent-workflow--sidebar-windows)))

;; ====== ITS LINES ======

(ert-deftest agent-workflow-sidebar/a-run-in-two-lines ()
  "A run in two lines, as wide as the window: its mark and name, its time
at the right; a cell a job, how many done, what it's at. Waiting: ◆, what
it waits for. Its tally."
  (agent-workflow-test-awt "lines"
    (let* ((issue (agent-workflow-test-awr--issue project "Lines"))
           (run (agent-workflow-start-run project issue))
           (lines (progn
                    ;; Queued as it starts (○): its first job running.
                    (should (string-prefix-p " ○" (car (agent-workflow--sidebar-run-lines run 34))))
                    (should (agent-workflow-test-awr--wait
                             (lambda () (eq (agent-workflow-test-awr--job run "build") 'running))))
                    (mapcar #'substring-no-properties (agent-workflow--sidebar-run-lines run 34)))))
      (should (= (length lines) 2))
      (should (= (string-width (car lines)) 34))
      (should (string-prefix-p (format " ● %s · feature" issue) (car lines)))
      (should (string-match-p "[0-9]+s\\'" (car lines)))
      (let ((jobs (length (agent-workflow-run-jobs run))))
        (should (string-match-p (format "\\`   [■□]\\{%d\\} 0/%d · build\\'" jobs jobs) (cadr lines))))
      (should (eq (get-text-property 0 'agent-workflow-run (car (agent-workflow--sidebar-run-lines run 34))) run))
      (should (equal (substring-no-properties (agent-workflow--sidebar-tally (list run))) "● 1"))
      (agent-workflow--set-state run 'waiting "build: its result waits for your OK")
      (let ((lines (mapcar #'substring-no-properties (agent-workflow--sidebar-run-lines run 60))))
        (should (string-prefix-p (format " ◆ %s · feature" issue) (car lines)))
        (should (string-suffix-p "· build: its result waits for your OK" (cadr lines))))
      ;; Cut on a narrow line, whole on hover.
      (let ((second (cadr (agent-workflow--sidebar-run-lines run 30))))
        (should (string-suffix-p "…" second))
        (should (string-prefix-p "build: its result waits for your OK\n" (get-text-property 3 'help-echo second))))
      (should (equal (substring-no-properties (agent-workflow--sidebar-tally (list run))) "◆ 1"))
      (agent-workflow--cancel run)
      (let ((lines (mapcar #'substring-no-properties (agent-workflow--sidebar-run-lines run 60))))
        (should (string-prefix-p (format " ✗ %s · feature" issue) (car lines)))
        (should (string-suffix-p "· cancelled" (cadr lines))))
      (should (equal (substring-no-properties (agent-workflow--sidebar-tally (list run))) "✗ 1")))))

(ert-deftest agent-workflow-sidebar/an-agent-s-wait-opens-its-session ()
  "A run waiting for an agent (it asks you in its session, or ended its turn
without saying it's done): what it waits for on its job, highlighted on
its own, RET or a click there its agent's session, revealed, selected;
elsewhere on the run, its pane.  Waiting for a script, its OK, its
agent's session gone: no agent's, its pane."
  (let* ((session (generate-new-buffer " *test agent session*"))
         (agent (agent-workflow-agent--make :issue "demo-1" :job "review" :definition "review" :buffer session))
         (why "review: its agent asks you: Which way?")
         (state (list :status 'waiting :step 0 :agent agent :why why
                      :agent-asks (list :kind 'question :what "Which way?" :why why)))
         (run (agent-workflow-run--make :project "/p/" :issue "demo-1" :n 1 :state 'waiting :why why
                                        :workflow '(:name "feature"
                                                    :jobs (("test" :name "test" :steps ((:kind run :run "make test")))
                                                           ("review" :name "review" :steps ((:kind agent :agent "review")))))
                                        :spent '(:cost 0 :tokens 0)
                                        :jobs (list (cons "test" (list :status 'done)) (cons "review" state))))
         (span (lambda (line)
                 (let ((at (text-property-not-all 0 (length line) 'agent-workflow-session nil line)))
                   (and at (list (get-text-property at 'agent-workflow-session line)
                                 (substring-no-properties line at (next-single-property-change at 'agent-workflow-session line (length line)))
                                 (get-text-property at 'mouse-face line)))))))
    (unwind-protect
        (progn
          ;; It asks: its words its session's, highlighted on their own.
          (should (equal (agent-workflow--sidebar-agent-waits run) "review"))
          (let ((lines (agent-workflow--sidebar-run-lines run 80)))
            (should-not (funcall span (car lines)))
            (should (eq (get-text-property 1 'mouse-face (car lines)) 'highlight))
            (pcase-let ((`(,job ,text ,mouse) (funcall span (cadr lines))))
              (should (equal job "review"))
              ;; Short; whole on hover.
              (should (equal text "needs review"))
              (should mouse)
              (should-not (eq mouse 'highlight)))
            (let ((at (text-property-not-all 0 (length (cadr lines)) 'agent-workflow-session nil (cadr lines))))
              (should (string-prefix-p (concat why "\nRET or a click: review's agent's session")
                                       (get-text-property at 'help-echo (cadr lines)))))
            ;; A permission asked: so.
            (plist-put state :agent-asks (list :kind 'permission :what "Bash" :why why))
            (should (equal (cadr (funcall span (cadr (agent-workflow--sidebar-run-lines run 80))))
                           "needs review"))
            (plist-put state :agent-asks (list :kind 'question :what "Which way?" :why why))
            (should (eq (get-text-property 3 'mouse-face (cadr lines)) 'highlight))
            (should (eq (get-text-property (1- (length (cadr lines))) 'agent-workflow-run (cadr lines)) run)))
          ;; It ended its turn without saying it's done: its too.
          (let ((why "review: its agent ended its turn without saying it's done"))
            (setf (agent-workflow-run-why run) why)
            (plist-put state :why why)
            (plist-put state :agent-asks nil)
            (should (equal (agent-workflow--sidebar-agent-waits run) "review"))
            (should (equal (cadr (funcall span (cadr (agent-workflow--sidebar-run-lines run 80))))
                           "needs review")))
          ;; Its OK, a question of the run's own: its pane's.
          (plist-put state :ask '(:kind approve))
          (should-not (agent-workflow--sidebar-agent-waits run))
          (should-not (funcall span (cadr (agent-workflow--sidebar-run-lines run 80))))
          (plist-put state :ask nil)
          ;; A script's step failing (not an agent's at work): its pane's.
          (setf (alist-get "test" (agent-workflow-run-jobs run) nil nil #'equal)
                (list :status 'waiting :step 0 :why (agent-workflow-run-why run)))
          (plist-put state :status 'done)
          (should-not (agent-workflow--sidebar-agent-waits run))
          (plist-put state :status 'waiting)
          (setf (alist-get "test" (agent-workflow-run-jobs run) nil nil #'equal) (list :status 'done))
          ;; Going: on its words, its session, revealed in the window of
          ;; your work, selected; elsewhere, its pane.
          (save-window-excursion
            (delete-other-windows)
            (let ((work (selected-window))
                  (went nil))
              (switch-to-buffer (get-buffer-create "*scratch*"))
              (cl-letf (((symbol-function 'agent-workflow--sidebar-go) (lambda (run) (setq went run))))
                (with-temp-buffer
                  (insert (string-join (agent-workflow--sidebar-run-lines run 80) "\n"))
                  (let ((runs (current-buffer))
                        (on (text-property-not-all (point-min) (point-max) 'agent-workflow-session nil)))
                    (agent-workflow--sidebar-go-at 2 runs)
                    (should (eq went run))
                    (setq went nil)
                    (agent-workflow--sidebar-go-at on runs)
                    (should-not went)
                    (should (eq (selected-window) work))
                    (should (eq (window-buffer work) session))
                    ;; Its session gone: its pane.
                    (kill-buffer session)
                    (agent-workflow--sidebar-go-at on runs)
                    (should (eq went run))))))))
      (when (buffer-live-p session) (kill-buffer session)))))

;; ====== SHOWN, GONE ======

(ert-deftest agent-workflow-sidebar/only-with-runs-and-treemacs ()
  "Under treemacs only while there are runs not over and treemacs is shown:
none before a run, its window as tall as its runs while one runs, gone
once it's over (its windows' hook with it); none without treemacs, nor
with the option off (M-x agent-workflow-toggle-sidebar: there and then)."
  (agent-workflow-test-awt "shown"
    (setq treemacs (agent-workflow-test-awt--treemacs))
    (agent-workflow--sidebar-refresh)
    (should-not (agent-workflow-test-awt--shown))
    (let* ((issue (agent-workflow-test-awr--issue project "Shown"))
           (run (agent-workflow-start-run project issue)))
      (agent-workflow--sidebar-refresh)
      (let ((window (agent-workflow-test-awt--shown)))
        (should window)
        (should (window-parameter window 'window-side))
        (should (= (window-total-height window) (agent-workflow--sidebar-height 1)))
        (should (string-match-p (regexp-quote (format "%s · feature" issue))
                                (with-current-buffer (window-buffer window) (buffer-string))))
        (should (memq #'agent-workflow--sidebar-state-h window-state-change-functions))
        ;; Put back taller (a workspace switched back, its windows as saved):
        ;; as tall as its runs there and then, as its frame's windows change.
        (let ((window-resize-pixelwise nil))
          (window-preserve-size window nil nil)
          (window-resize window 4 nil t))
        (should (> (window-total-height window) (agent-workflow--sidebar-height 1)))
        (agent-workflow--sidebar-state-h (selected-frame))
        (should (= (window-total-height window) (agent-workflow--sidebar-height 1))))
      ;; Treemacs hidden: gone; shown again: back.
      (let ((saved treemacs))
        (setq treemacs nil)
        (agent-workflow--sidebar-refresh)
        (should-not (agent-workflow-test-awt--shown))
        (setq treemacs saved))
      (agent-workflow--sidebar-refresh)
      (should (agent-workflow-test-awt--shown))
      (let ((agent-workflow-sidebar nil))
        (agent-workflow--sidebar-refresh)
        (should-not (agent-workflow-test-awt--shown)))
      ;; Switched off there and then, back on.
      (agent-workflow-toggle-sidebar)
      (should-not agent-workflow-sidebar)
      (should-not (agent-workflow-test-awt--shown))
      (agent-workflow-toggle-sidebar)
      (should agent-workflow-sidebar)
      (should (agent-workflow-test-awt--shown))
      ;; Over, its pane never opened: gone, no hook left.
      (agent-workflow--cancel run)
      (agent-workflow--sidebar-refresh)
      (should-not (agent-workflow-test-awt--shown))
      (should-not (memq #'agent-workflow--sidebar-state-h window-state-change-functions)))))

(ert-deftest agent-workflow-sidebar/treemacs-gives-and-takes ()
  "Under the crew's window (agent-workspace's, slot 1): a run more,
taller, a run over, shorter, treemacs's window giving and taking it; the
crew's keeping its height."
  (agent-workflow-test-awt "against"
    (setq treemacs (agent-workflow-test-awt--treemacs))
    (let ((crew (display-buffer-in-side-window (get-buffer-create " *crew stand-in*")
                                               '((side . left) (slot . 1) (window-height . 6))))
          (one (agent-workflow-start-run project (agent-workflow-test-awr--issue project "One"))))
      (agent-workflow--sidebar-refresh)
      ;; Its height kept, as the crew's window does as its frame's windows
      ;; change (`agent-workspace--sidebar-fit').
      (window-preserve-size crew nil t)
      (let* ((window (agent-workflow-test-awt--shown))
             (crew-height (window-pixel-height crew))
             (column (+ (window-pixel-height treemacs) (window-pixel-height window))))
        (should (equal (mapcar (lambda (w) (window-parameter w 'window-slot)) (list treemacs crew window)) '(0 1 2)))
        (should (= (window-total-height window) (agent-workflow--sidebar-height 1)))
        (agent-workflow-start-run project (agent-workflow-test-awr--issue project "Two"))
        (agent-workflow--sidebar-refresh)
        (should (= (window-total-height window) (agent-workflow--sidebar-height 2)))
        (should (= (window-pixel-height crew) crew-height))
        (should (= (+ (window-pixel-height treemacs) (window-pixel-height window)) column))
        (agent-workflow--cancel one)
        (agent-workflow--sidebar-refresh)
        (should (= (window-total-height window) (agent-workflow--sidebar-height 1)))
        (should (= (window-pixel-height crew) crew-height))
        (should (= (+ (window-pixel-height treemacs) (window-pixel-height window)) column))))))

(ert-deftest agent-workflow-sidebar/open-runs-of-its-project ()
  "A run over stays under treemacs while its pane is open, its end shown
(✗ cancelled); its pane closed (q), it goes, and with no run left the
window with it. A run of a project treemacs doesn't show: not there."
  (agent-workflow-test-awt "open"
    (setq treemacs (agent-workflow-test-awt--treemacs))
    (let* ((issue (agent-workflow-test-awr--issue project "Open"))
           (run (agent-workflow-start-run project issue))
           (pane (agent-workflow-pane run)))
      ;; Another project's only, under treemacs: not there.
      (setq folders (list (agent-workflow-test-tmp-file "elsewhere/")))
      (agent-workflow--sidebar-refresh)
      (should-not (agent-workflow-test-awt--shown))
      (setq folders nil)
      (agent-workflow--sidebar-refresh)
      (should (agent-workflow-test-awt--shown))
      ;; Over, its pane open: still there, as it ended.
      (agent-workflow--cancel run)
      (agent-workflow--sidebar-refresh)
      (let ((window (agent-workflow-test-awt--shown)))
        (should window)
        (should (string-match-p (regexp-quote (format "✗ %s · feature" issue))
                                (with-current-buffer (window-buffer window) (buffer-string)))))
      ;; Its pane closed: soon gone, the window with it.
      (kill-buffer pane)
      (should (timerp agent-workflow--sidebar-timer))
      (agent-workflow--sidebar-refresh)
      (should-not (agent-workflow-test-awt--shown))
      (should-not (memq #'agent-workflow--sidebar-state-h window-state-change-functions)))))

(ert-deftest agent-workflow-sidebar/a-workspace-switched-back ()
  "A workspace switched away while a run runs takes its window along, as
saved; the run over meanwhile, its pane never opened: switched back, that
window doesn't come back as it was (● running), it's gone. Its pane
opened then: the run back under treemacs, as it ended."
  (agent-workflow-test-awt "switched"
    (setq treemacs (agent-workflow-test-awt--treemacs))
    (let* ((issue (agent-workflow-test-awr--issue project "Switched"))
           (run (agent-workflow-start-run project issue))
           (sidebar-window-p (lambda (window)
                               (string-prefix-p agent-workflow--sidebar-name
                                                (buffer-name (window-buffer window))))))
      (agent-workflow--sidebar-refresh)
      (should (agent-workflow-test-awt--shown))
      ;; Switched away, as persp-mode does: its windows saved (buffers by
      ;; name), another workspace's put (treemacs on another project).
      (let ((saved (window-state-get (frame-root-window) t)))
        (delete-window (agent-workflow-test-awt--shown))
        (setq folders (list (agent-workflow-test-tmp-file "elsewhere/")))
        (run-hook-with-args 'window-state-change-functions (selected-frame))
        (agent-workflow--sidebar-refresh)
        ;; Over meanwhile, its pane never opened.
        (agent-workflow--cancel run)
        (agent-workflow--sidebar-refresh)
        ;; Switched back: its windows as saved.
        (setq folders nil)
        (window-state-put saved (frame-root-window) 'safe)
        (run-hook-with-args 'window-state-change-functions (selected-frame))
        (when (timerp agent-workflow--sidebar-timer) (agent-workflow--sidebar-refresh))
        (should-not (seq-find sidebar-window-p (window-list nil 'nomini))))
      ;; Its pane opened then: back under treemacs, as it ended.
      (setq treemacs (seq-find (lambda (window)
                                 (equal (buffer-name (window-buffer window)) " *treemacs stand-in*"))
                               (window-list nil 'nomini)))
      (agent-workflow-pane run)
      (should (timerp agent-workflow--sidebar-timer))
      (agent-workflow--sidebar-refresh)
      (let ((window (agent-workflow-test-awt--shown)))
        (should window)
        (should (string-match-p (regexp-quote (format "✗ %s · feature" issue))
                                (with-current-buffer (window-buffer window) (buffer-string))))))))

;; ====== DRAWN AGAIN ======

(defun agent-workflow-test-awt--run (project issue why)
  "A run of PROJECT on ISSUE, made by hand: waiting for you on WHY, 12s
spent.  A job, build, waiting."
  (agent-workflow-run--make
   :project project :issue issue :n 1 :state 'waiting :why why :active 12
   :workflow '(:name "feature" :jobs (("build" :name "build" :steps ((:kind run :run "make")))))
   :spent '(:cost 0 :tokens 0)
   :jobs (list (cons "build" (list :status 'waiting :step 0 :why why)))))

(ert-deftest agent-workflow-sidebar/drawn-again-as-it-changes ()
  "Each second only while a run there counts its time (running, queued),
not while they wait for you; its text put again only once it changed,
what a cut line says on hover too, point kept on its run; its header
line the tally drawn, its redisplay reading no run."
  (agent-workflow-test-awt "drawn"
    (setq treemacs (agent-workflow-test-awt--treemacs))
    (let* ((why "build: its result waits for your OK")
           (one (agent-workflow-test-awt--run project "demo-1" why))
           (two (agent-workflow-test-awt--run project "demo-2" why))
           (agent-workflow--runs (list one two)))
      (agent-workflow--sidebar-refresh)
      (let* ((window (agent-workflow-test-awt--shown))
             (buffer (window-buffer window))
             (tick (buffer-modified-tick buffer))
             (text (with-current-buffer buffer (buffer-string))))
        (should (string-match-p "◆ demo-1 · feature.*\n.*\n ◆ demo-2 · feature" text))
        ;; Waiting for you: their times stand still, nothing to draw each second.
        (should-not agent-workflow--sidebar-timer)
        (cl-letf (((symbol-function 'agent-workflow--sidebar-runs) (lambda (&rest _) (error "Runs read"))))
          (should (string-match-p "\\` WORKFLOWS +◆ 2 \\'"
                                  (substring-no-properties
                                   (with-selected-window window (agent-workflow--sidebar-header))))))
        ;; As it was: not put again.
        (agent-workflow--sidebar-refresh)
        (should (= (buffer-modified-tick buffer) tick))
        ;; What the first waits for changed past its line's cut, on hover:
        ;; put again, point still on the second.
        (set-window-point window (with-current-buffer buffer
                                   (save-excursion (goto-char (point-min)) (forward-line 3) (point))))
        (setf (agent-workflow-run-why one) (concat why ", again"))
        (agent-workflow--sidebar-refresh)
        (should (> (buffer-modified-tick buffer) tick))
        (with-current-buffer buffer
          (should (equal (buffer-string) text))
          (should (eq (get-text-property (window-point window) 'agent-workflow-run) two))
          (should (= (window-point window) (save-excursion (goto-char (point-min)) (forward-line 2) (point)))))
        ;; Running, queued: its time goes on, drawn again each second.
        (setf (agent-workflow-run-state two) 'running
              (agent-workflow-run-why two) nil
              (agent-workflow-run-active-since two) (float-time))
        (agent-workflow--sidebar-refresh)
        (should (timerp agent-workflow--sidebar-timer))
        (should (string-match-p "\\` WORKFLOWS +● 1  ◆ 1 \\'"
                                (substring-no-properties
                                 (with-selected-window window (agent-workflow--sidebar-header)))))
        (setf (agent-workflow-run-state two) 'queued)
        (agent-workflow--sidebar-refresh)
        (should (timerp agent-workflow--sidebar-timer))
        ;; Waiting for you again: none.
        (setf (agent-workflow-run-state two) 'waiting
              (agent-workflow-run-why two) why
              (agent-workflow-run-active-since two) nil)
        (agent-workflow--sidebar-refresh)
        (should-not agent-workflow--sidebar-timer)))))

(ert-deftest agent-workflow-sidebar/a-project-matched-once ()
  "A run's project matched against the folders treemacs shows once for
them: drawn again, no file name read; other folders, matched again; no
run open, forgotten."
  (agent-workflow-test-awt "matched"
    (setq treemacs (agent-workflow-test-awt--treemacs))
    (let* ((run (agent-workflow-test-awt--run project "demo-1" "build: its result waits for your OK"))
           (agent-workflow--runs (list run))
           (read 0)
           (truename (symbol-function 'file-truename)))
      (cl-letf (((symbol-function 'file-truename) (lambda (&rest args) (cl-incf read) (apply truename args))))
        (should (memq run (agent-workflow--sidebar-runs)))
        (should (> read 0))
        (setq read 0)
        (should (memq run (agent-workflow--sidebar-runs)))
        (should (= read 0))
        (setq folders (list (agent-workflow-test-tmp-file "elsewhere/")))
        (should-not (agent-workflow--sidebar-runs))
        (should (> read 0))
        (setq read 0)
        (should-not (agent-workflow--sidebar-runs))
        (should (= read 0)))
      (agent-workflow--sidebar-refresh)
      (should (> (hash-table-count agent-workflow--sidebar-matches) 0))
      (setf (agent-workflow-run-state run) 'done)
      (agent-workflow--sidebar-refresh)
      (should (= (hash-table-count agent-workflow--sidebar-matches) 0)))))

;; ====== ITS PANE, REVEALED ======

(ert-deftest agent-workflow-sidebar/its-pane-revealed ()
  "RET or a click on a run: its pane where it's shown, that window
selected; else the window with it as a tab, switched to it; else the
window you were in (not treemacs's, nor the runs': the one before them),
not the frame's first."
  (agent-workflow-test-awt "reveal"
    (let* ((issue (agent-workflow-test-awr--issue project "Reveal"))
           (run (agent-workflow-start-run project issue))
           (pane (agent-workflow-pane run))
           (first (selected-window))
           (second (split-window-right))
           (other (get-buffer-create "*awt other*"))
           (scratch (get-buffer-create "*scratch*")))
      (setq treemacs (agent-workflow-test-awt--treemacs))
      (agent-workflow--sidebar-refresh)
      (set-window-buffer first scratch)
      (set-window-buffer second other)
      ;; Hidden: in the window you were in (the second), selected; clicked
      ;; under treemacs, the runs' window selected by the click.
      (select-window second)
      (select-window (agent-workflow-test-awt--shown))
      (agent-workflow--sidebar-go run)
      (should (eq (selected-window) second))
      (should (eq (window-buffer second) pane))
      (should (eq (window-buffer first) scratch))
      ;; Shown: that window selected.
      (select-window first)
      (agent-workflow--sidebar-go run)
      (should (eq (selected-window) second))
      ;; Hidden again, you in the first, then in treemacs, then under it:
      ;; in the first.
      (set-window-buffer second other)
      (select-window first)
      (select-window treemacs)
      (select-window (agent-workflow-test-awt--shown))
      (agent-workflow--sidebar-go run)
      (should (eq (selected-window) first))
      (should (eq (window-buffer first) pane))
      (should (eq (window-buffer second) other))
      ;; A tab of the second window's: there, switched to it.
      (set-window-buffer first (get-buffer "*scratch*"))
      (set-window-prev-buffers first nil)
      (set-window-buffer second pane)
      (set-window-buffer second other)
      (with-current-buffer other (tab-line-mode 1))
      (let ((tab-line-tabs-function #'tab-line-tabs-window-buffers))
        (should (memq pane (agent-workflow--window-tabs second)))
        (should-not (agent-workflow--window-tabs first))
        (select-window first)
        (agent-workflow--sidebar-go run))
      (should (eq (selected-window) second))
      (should (eq (window-buffer second) pane))
      (should (eq (window-buffer first) (get-buffer "*scratch*")))
      (kill-buffer other)
      (agent-workflow--cancel run))))

;; ====== A RUN'S PANE AS IT STARTS ======

(ert-deftest agent-workflow-sidebar/its-pane-as-it-starts ()
  "`agent-workflow-pane-on-start': hidden, its pane made in no window, not
opening by itself (listed under treemacs); a function, called with the
run; here (the default), in the window you're in."
  (agent-workflow-test-awt "onstart"
    (let* ((agent-workflow-pane-on-start 'hidden)
           (mine (window-buffer (selected-window)))
           (issue (agent-workflow-test-awr--issue project "Hidden"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project))))
           (pane (agent-workflow-run-pane run)))
      (should (buffer-live-p pane))
      (should-not (get-buffer-window pane t))
      (should-not (buffer-local-value 'agent-workflow--pane-open pane))
      (should (eq (window-buffer (selected-window)) mine))
      (agent-workflow--cancel run))
    (let* ((called nil)
           (agent-workflow-pane-on-start (lambda (run) (push run called)))
           (issue (agent-workflow-test-awr--issue project "Own"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project)))))
      (should (equal called (list run)))
      (should-not (agent-workflow-run-pane run))
      (agent-workflow--cancel run))
    (let* ((issue (agent-workflow-test-awr--issue project "Here"))
           (run (car (car (agent-workflow-run-ticket (list issue) nil project)))))
      (should (eq (window-buffer (selected-window)) (agent-workflow-run-pane run)))
      (agent-workflow--cancel run))))

(provide 'agent-workflow-sidebar-tests)

;;; agent-workflow-sidebar-tests.el ends here
