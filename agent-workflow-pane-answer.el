;;; agent-workflow-pane-answer.el --- A run's pane: what it waits for you on  -*- lexical-binding: t; -*-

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

;; A run's pane's Needs you: what the run waits for you on, as a
;; question you answer there; its buttons, what pressing them does.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'map)
(require 'agent-ui-agent)
(require 'agent-workflow)
(require 'agent-workflow-core)
(require 'agent-workflow-pool)
(require 'agent-workflow-runs)
(require 'agent-workflow-where)
(require 'agent-workflow-back)
(require 'agent-workflow-answers)
(require 'agent-workflow-resume)
(require 'agent-workflow-pane)

(declare-function agent-ui-key-id "agent-ui-canvas" (key))
(declare-function agent-ui-key-section "agent-ui-canvas" (key))
(declare-function agent-ui-quit "agent-ui-pane" ())

(declare-function agent-shell-jump-to-latest-permission-button-row "agent-shell")
(declare-function agent-shell-elicitation-jump-to-latest-form "agent-shell-elicitation")
(declare-function agent-shell-elicitation--get "agent-shell-elicitation")
(declare-function agent-shell-elicitation--set-values "agent-shell-elicitation")
(declare-function agent-shell-elicitation--submit "agent-shell-elicitation")

(declare-function agent-workflow--pane-go-to-agent "agent-workflow-pane-boxes")
(declare-function agent-workflow--pane-open-session "agent-workflow-pane-boxes")
(declare-function agent-workflow--pane-show-output "agent-workflow-pane-boxes")


;; ====== NEEDS YOU ======

(defun agent-workflow--pane-question (run job ask why)
  "What RUN asks you of JOB (ASK, its question: nil, a wait with none).

What RUN asks you of JOB (ASK, its question: nil, a wait with none), WHY
in words: Agent UI components, the question first (its id ask), what to look
at with it."
  (let ((kind (plist-get ask :kind)))
    (cond
     ((and ask (null kind))
      ;; The loop guard: what now, a note for each.
      (let ((other (plist-get ask :other)))
        (list (list :id "ask" :type "form" :title "The loop guard" :question why
                    :fields (list (list :name "choice" :label "What now" :type "select" :required t
                                        :options '("go on" "accept it as it is" "stop") :value "go on")
                                  (list :name "note-job" :label (format "Note for %s (it sends it back)" job))
                                  (list :name "note-other" :label (format "Note for %s (it's sent back)" other))))
              (when-let* ((notes (append (plist-get ask :notes) nil)))
                (list :id "ask-notes" :type "text" :face "muted"
                      :text (mapconcat (lambda (note) (format "· %s" note)) notes "\n"))))))
     ((eq kind 'ask)
      ;; An ask: step's question: a choice (several picks, if it takes
      ;; several), your note beside it if it takes one.
      (let* ((step (nth (plist-get ask :step) (plist-get (agent-workflow--job-spec run job) :steps)))
             (name (or (plist-get step :name) job)))
        (list (list :id "ask" :type "choice"
                    :title (concat (upcase (substring name 0 1)) (substring name 1))
                    :question (plist-get step :ask)
                    :options (mapcar (lambda (option)
                                       (append (list :label (plist-get option :label))
                                               (and (plist-get option :detail) (list :detail (plist-get option :detail)))))
                                     (plist-get step :options))
                    :multiple (if (plist-get step :multiple) t :false)
                    :note (if (plist-get step :note) t :false)))))
     ((eq kind 'budget)
      (list (list :id "ask" :type "form" :title "Its budget" :question why
                  :fields '((:name "choice" :label "What now" :type "select" :required t
                                   :options ("go on, with more" "stop") :value "go on, with more")
                            (:name "cost" :label "More dollars" :type "number" :min 0)
                            (:name "tokens" :label "More tokens" :type "integer" :min 0)
                            (:name "time" :label "More time (45m, 1h)")))))
     (t
      ;; A line, its answers buttons; one ending in … asks its note.
      (let ((options (pcase kind
                       ('approve '("Approve" "Reject…"))
                       ('retries '("Go on" "Go on, with a note…" "Skip its step" "Stop"))
                       ((or 'broke 'interrupted) '("Go on" "Skip its step" "Stop"))
                       ((or 'merge 'moved 'protected) '("Go on" "Stop"))
                       ('closed '("Go on (the issue in progress again)" "Cancel the run"))
                       (_ '("Run its step again" "Run it again, with a note…" "Cancel the run")))))
        (cons (agent-workflow--pane-ask-line why options)
              (when (eq kind 'approve)
                (let ((look (agent-workflow-to-look-at run job)))
                  (list (list :id "look" :type "text"
                              :text (string-join
                                     (delq nil (list (format "Outcome: %s" (or (plist-get look :outcome) "done"))
                                                     (and (plist-get look :notes) (concat "Notes: " (plist-get look :notes)))
                                                     (and (plist-get look :diff) (not (string-empty-p (plist-get look :diff)))
                                                          (concat "Its changes:\n" (plist-get look :diff)))
                                                     (and (plist-get look :log) (concat "Its script's output: "
                                                                                       (abbreviate-file-name (plist-get look :log))))))
                                     "\n")))))))))))

(defconst agent-workflow--pane-go-to-it "Go to it"
  "The option of an agent's question in Needs you showing its session.")

(defun agent-workflow--pane-ask-line (text options)
  "Needs you's question:
TEXT in a line, ◆ before it, OPTIONS its buttons (each its label, as its
answer)."
  (list :id "ask" :type "text" :face "warning" :text (concat "◆ " text)
        :actions (mapcar (lambda (option) (list :label option :prompt option)) options)))

;; AN AGENT'S QUESTION, ANSWERED HERE: its form in its session (agent-shell's
;; elicitation: Claude Code's AskUserQuestion's, any agent's), as Agent UI's own: one question with
;; options a choice (several, a multi-select; a note, its free answer), more
;; a form (selects, text, numbers, yes or no); answered as its form's Submit
;; does (agent-shell's own: its required answers checked).  One it can't draw
;; (a multi-select among others): Go to it.  Go to it, always too.

(defun agent-workflow--pane-elicitation (run job asks)
  "The form JOB of RUN's agent asks (ASKS: its :request)
in its session, still waiting: (BUFFER STATE ELICITATION), or nil."
  (when-let* ((request (plist-get asks :request))
              (agent (plist-get (agent-workflow--job run job) :agent))
              (buffer (agent-workflow-agent-buffer agent))
              ((buffer-live-p buffer))
              ((fboundp 'agent-shell-elicitation--get))
              (state (buffer-local-value 'agent-shell--state buffer))
              (elicitation (agent-shell-elicitation--get state request))
              ((eq (map-elt elicitation :status) 'pending)))
    (list buffer state elicitation)))

(defun agent-workflow--pane-elicitation-fields (elicitation)
  "ELICITATION's fields asked, a free answer's own folded into its select's.
Folded by `agent-shell' (its select's :custom-key, its :folded-into: its
schema marked it); else one named as its select's free answer, KEY_custom
beside the select KEY (Claude Code's AskUserQuestion's \"Other\", sent
without that mark): its select's :custom-key it too, itself not asked."
  (let* ((fields (map-elt elicitation :fields))
         (named (delq nil (mapcar (lambda (field)
                                    (when-let* (((memq (map-elt field :type) '(single-select multi-select)))
                                                 ((not (map-elt field :custom-key)))
                                                 (key (concat (map-elt field :key) "_custom"))
                                                 ((seq-find (lambda (other)
                                                              (and (eq (map-elt other :type) 'string)
                                                                   (not (map-elt other :folded-into))
                                                                   (equal (map-elt other :key) key)))
                                                            fields)))
                                      (cons (map-elt field :key) key)))
                                  fields))))
    (delq nil (mapcar (lambda (field)
                        (cond ((map-elt field :folded-into) nil)
                              ((rassoc (map-elt field :key) named) nil)
                              ((assoc (map-elt field :key) named)
                               (cons (cons :custom-key (cdr (assoc (map-elt field :key) named))) field))
                              (t field)))
                      fields))))

(defun agent-workflow--pane-option-label (option)
  "An elicitation's OPTION as its label: its title, else its value."
  (format "%s" (or (map-elt option :title) (map-elt option :value))))

(defun agent-workflow--pane-ask-id (index)
  "The id of an agent's question's INDEXth element (from 0): ask, ask-2..."
  (if (= index 0) "ask" (format "ask-%d" (1+ index))))

(defun agent-workflow--pane-ask-index (id)
  "The index (from 0) of the question element ID (`agent-workflow--pane-ask-id')."
  (if (and (stringp id) (string-match "\\`ask-\\([0-9]+\\)\\'" id))
      (1- (string-to-number (match-string 1 id)))
    0))

(defun agent-workflow--pane-field-choice (field index count question)
  "FIELD, the INDEXth (from 0) of COUNT an agent asks, as a choice.
QUESTION its words (the first's: who asks); a yes or no, Yes and No.
Several: each its place (1 of 2), the first Go to it beside."
  (append (list :id (agent-workflow--pane-ask-id index) :type "choice")
          (and (> count 1) (list :caption (format "%d of %d" (1+ index) count)))
          (and (map-elt field :title) (list :title (map-elt field :title)))
          (list :question question
                :options (if (eq (map-elt field :type) 'boolean)
                             '((:label "Yes") (:label "No"))
                           (mapcar (lambda (option)
                                     (append (list :label (agent-workflow--pane-option-label option))
                                             (and (map-elt option :description)
                                                  (list :detail (map-elt option :description)))))
                                   (map-elt field :options)))
                :multiple (if (eq (map-elt field :type) 'multi-select) t :false)
                :note (if (map-elt field :custom-key) t :false))
          (and (= index 0)
               (list :actions (list (list :label agent-workflow--pane-go-to-it
                                          :prompt agent-workflow--pane-go-to-it))))))

(defun agent-workflow--pane-elicitation-question (run job asks)
  "JOB of RUN's agent's form (ASKS) as Agent UI's: its elements, or nil.
One question with options (or a yes or no): a choice; several, each a
select or a yes or no: a choice each, in order, answered together once
the last is; else (a text, a number among them) a form, its selects
single.  Nil if it can't be drawn."
  (when-let* ((found (agent-workflow--pane-elicitation run job asks))
              (elicitation (nth 2 found))
              (fields (agent-workflow--pane-elicitation-fields elicitation)))
    (let* ((message (or (map-elt elicitation :message) (plist-get asks :what)))
           (question (concat job " asks: " (or message "its question")))
           (actions (list (list :label agent-workflow--pane-go-to-it :prompt agent-workflow--pane-go-to-it)))
           (one (car fields)))
      (cond
       ((and (null (cdr fields)) (memq (map-elt one :type) '(single-select multi-select boolean)))
        (list (agent-workflow--pane-field-choice
               one 0 1 (if (and (map-elt one :description) (not message))
                           (concat job " asks: " (map-elt one :description))
                         question))))
       ((seq-every-p (lambda (field) (memq (map-elt field :type) '(single-select multi-select boolean))) fields)
        (cl-loop for field in fields for index from 0
                 collect (agent-workflow--pane-field-choice
                          field index (length fields)
                          (let ((words (or (map-elt field :description) (map-elt field :title)
                                           (map-elt field :key))))
                            (if (= index 0) (concat job " asks: " words) words)))))
       ((seq-every-p (lambda (field) (memq (map-elt field :type) '(single-select boolean string number integer)))
                     fields)
        (list (list :id "ask" :type "form" :question question
              :fields (mapcar (lambda (field)
                                (append (list :name (map-elt field :key)
                                              :label (or (map-elt field :title) (map-elt field :description)
                                                         (map-elt field :key))
                                              :type (pcase (map-elt field :type)
                                                      ('single-select "select") ('boolean "boolean")
                                                      ('number "number") ('integer "integer") (_ "text")))
                                        (and (eq (map-elt field :type) 'single-select)
                                             (list :options (mapcar #'agent-workflow--pane-option-label
                                                                    (map-elt field :options))))
                                        (and (map-elt field :required) (list :required t))))
                              fields)
              :actions actions)))))))

(defun agent-workflow--pane-elicitation-answer (elicitation element)
  "ELEMENT's answer (a choice's, a form's: see above)
as ELICITATION's values, ((KEY . VALUE)...); a user error if it gives
none."
  (let ((fields (agent-workflow--pane-elicitation-fields elicitation)))
    (cl-flet ((value-of (field label)
                (if-let* ((option (seq-find (lambda (option)
                                              (equal (agent-workflow--pane-option-label option) label))
                                            (map-elt field :options))))
                    (map-elt option :value)
                  label)))
      (if (equal (plist-get element :type) "choice")
          ;; Its question: the field of its place (ask, ask-2...).
          (let* ((field (or (nth (agent-workflow--pane-ask-index (plist-get element :id)) fields)
                            (car fields)))
                 (selected (plist-get element :selected))
                 (note (let ((note (plist-get element :note-text)))
                         (and (stringp note) (not (string-blank-p note)) (string-trim note)))))
            (cond ((and note (map-elt field :custom-key)) (list (cons (map-elt field :custom-key) note)))
                  (selected
                   (let ((values (mapcar (lambda (label) (value-of field label)) selected)))
                     (list (cons (map-elt field :key)
                                 (pcase (map-elt field :type)
                                   ('multi-select values)
                                   ('boolean (if (equal (car selected) "Yes") t :false))
                                   (_ (car values)))))))
                  (t (user-error "Choose one first"))))
        (let ((values (plist-get element :values)))
          (or (delq nil
                    (mapcar (lambda (field)
                              (let ((value (plist-get values (intern (concat ":" (map-elt field :key))))))
                                (unless (or (null value) (equal value ""))
                                  (cons (map-elt field :key)
                                        (pcase (map-elt field :type)
                                          ('single-select (value-of field value))
                                          ('boolean (if (memq value '(nil :false)) :false t))
                                          (_ value))))))
                            fields))
              (user-error "Answer it first")))))))

(defun agent-workflow--pane-answer-elicitation (run job asks answer)
  "JOB of RUN's agent's form (ASKS)
answered with ANSWER (its values), as its Submit does (agent-shell's:
its required answers checked)."
  (pcase-let ((`(,buffer ,state ,elicitation) (or (agent-workflow--pane-elicitation run job asks)
                                                  (user-error "%s's agent no longer asks that" job))))
    (with-current-buffer buffer
      (let ((id (plist-get asks :request)))
        (agent-shell-elicitation--set-values
         state id
         ;; agent-shell before its 2026-12-10 forms: an option picked
         ;; clears the answer typed in its place, and the other way
         ;; round (its --clearing, not declared: agent-shell's file no
         ;; longer has it).  Since, both are sent, an answer and its
         ;; note: the one of the two the pane's answer lacks cleared,
         ;; nothing picked or typed before it sent.
         (if (fboundp 'agent-shell-elicitation--clearing)
             (seq-mapcat (pcase-lambda (`(,key . ,value))
                           (agent-shell-elicitation--clearing elicitation key value))
                         answer)
           (append answer
                   (seq-keep (lambda (field)
                               (when-let* ((other (or (map-elt field :custom-key) (map-elt field :folded-into)))
                                           ((assoc (map-elt field :key) answer))
                                           ((not (assoc other answer))))
                                 (list other)))
                             (map-elt elicitation :fields)))))
        (agent-shell-elicitation--submit :state state :id id)))))

(defun agent-workflow--pane-agent-answer-action (run job element pressed)
  "What answering JOB of RUN's agent's question with ELEMENT.

What answering JOB of RUN's agent's question with ELEMENT (PRESSED: the
label of its button pressed, or its answer) does: a function of no
argument (see `agent-workflow--pane-answer-action')."
  (let ((asks (plist-get (agent-workflow--job run job) :agent-asks)))
    (if (and (member (plist-get element :type) '("choice" "form"))
             (not (equal pressed agent-workflow--pane-go-to-it)))
        (let* ((found (or (agent-workflow--pane-elicitation run job asks)
                          (user-error "%s's agent no longer asks that" job)))
               (answer (agent-workflow--pane-elicitation-answer (nth 2 found) element))
               (choices (seq-filter (lambda (ask) (equal (plist-get ask :type) "choice"))
                                    agent-workflow--pane-asks)))
          (if (not (cdr choices))
              (lambda () (agent-workflow--pane-answer-elicitation run job asks answer))
            ;; Several, each its choice: kept until the last is answered,
            ;; then all sent together.
            (setf (alist-get (plist-get element :id) agent-workflow--pane-answers nil nil #'equal) answer)
            (if (seq-every-p (lambda (ask) (assoc (plist-get ask :id) agent-workflow--pane-answers)) choices)
                (let ((all (mapcan (lambda (ask) (copy-sequence (cdr (assoc (plist-get ask :id) agent-workflow--pane-answers))))
                                   choices)))
                  (lambda () (agent-workflow--pane-answer-elicitation run job asks all)))
              'kept)))
      (lambda () (agent-workflow--pane-answer-agent run job (plist-get asks :kind) pressed)))))

(defun agent-workflow--pane-agent-question (run job asks why)
  "What JOB of RUN's agent asks you in its session.

What JOB of RUN's agent asks you in its session (ASKS, as
`agent-workflow-agent-asking' has it), WHY in words: its form as Agent
UI's own (see above); else a line, a permission's options agent-shell's
own buttons, and Go to it."
  (ignore why)
  (or (agent-workflow--pane-elicitation-question run job asks)
      (let* ((agent (plist-get (agent-workflow--job run job) :agent))
           (buffer (and agent (agent-workflow-agent-buffer agent)))
           (what (plist-get asks :what))
           (buttons (and (eq (plist-get asks :kind) 'permission)
                         (buffer-live-p buffer)
                         (mapcar #'car (agent-ui-permission-buttons buffer)))))
        (list (agent-workflow--pane-ask-line
               (concat job (if (eq (plist-get asks :kind) 'permission) " asks for your permission" " asks you")
                       (if what (concat ": " what) ""))
               (append buttons (list agent-workflow--pane-go-to-it)))))))

(defun agent-workflow--pane-answer-agent (run job kind picked)
  "JOB of RUN's agent's question (KIND: permission, question)
answered in its pane with PICKED: a permission's button pressed, or its
session shown at the question (asked again here: it still is)."
  (let* ((agent (plist-get (agent-workflow--job run job) :agent))
         (buffer (and agent (agent-workflow-agent-buffer agent))))
    (unless (buffer-live-p buffer)
      (user-error "%s has no agent working now" job))
    (if (equal picked agent-workflow--pane-go-to-it)
        (progn
          (agent-workflow--pane-open-session run job)
          (with-current-buffer buffer
            (if (eq kind 'permission)
                (agent-shell-jump-to-latest-permission-button-row)
              (agent-shell-elicitation-jump-to-latest-form)))
          (agent-workflow--pane-changed run))
      (unless (agent-ui-press-permission buffer picked)
        (user-error "%s's agent no longer asks that" job)))))

(defun agent-workflow--pane-asks-now (pane)
  "What PANE's run asks you, as its jobs' box shows it now.
What you chose or typed in it kept (its choice's selection, its form's
values): `agent-workflow--pane-asks', each as Agent UI has it."
  (with-current-buffer pane
    (mapcar (lambda (element)
              ;; Not there (yet): as it was asked.
              (or (ignore-error agent-ui-error
                    (agent-ui-get (plist-get element :id) :canvas pane :section "run"))
                  element))
            agent-workflow--pane-asks)))

(defun agent-workflow--pane-needs (run pane)
  "What RUN asks you, for PANE's jobs' box, or nil while it waits for nothing.
Its elements (`agent-workflow--pane-question', an agent's
`agent-workflow--pane-agent-question'), the question first under its
caption (needs you · JOB); built again only when it's another question,
else as shown (`agent-workflow--pane-asks-now').  A pane drawn before: its
Needs you's section gone."
  (with-current-buffer pane
    (when (agent-workflow--pane-section-p pane "needs-you")
      (agent-ui-remove-section pane "needs-you"))
    (let* ((waiting (eq (agent-workflow-run-state run) 'waiting))
           (asking (agent-workflow-asking run))
           (agent-asking (and (not asking) (agent-workflow-agent-asking run)))
           (job (or (car asking)
                    (car agent-asking)
                    (car (seq-find (lambda (job) (eq (plist-get (cdr job) :status) 'waiting))
                                   (agent-workflow-run-jobs run)))))
           (ask (cdr asking))
           (why (or (and job (plist-get (agent-workflow--job run job) :why)) (agent-workflow-run-why run)))
           (asked (and waiting job (list job (cond (ask (or (plist-get ask :kind) 'guard))
                                                   (agent-asking 'agent))
                                         why))))
      (cond
       ((not asked)
        (setq agent-workflow--pane-asked nil
              agent-workflow--pane-asks nil
              agent-workflow--pane-answers nil))
       ((not (equal asked agent-workflow--pane-asked))
        (let* ((elements (if agent-asking
                             (agent-workflow--pane-agent-question run job (cdr agent-asking) why)
                           (agent-workflow--pane-question run job ask why)))
               (first (car elements))
               (caption (concat "needs you · " job
                                (if-let* ((place (plist-get first :caption))) (concat " · " place) ""))))
          (setq agent-workflow--pane-asked asked
                agent-workflow--pane-answers nil
                agent-workflow--pane-asks (cons (plist-put (copy-sequence first) :caption caption)
                                                (cdr elements)))))
       (t (setq agent-workflow--pane-asks (agent-workflow--pane-asks-now pane))))
      agent-workflow--pane-asks)))

(defun agent-workflow--pane-answer (prompt _submit key)
  "A button of a run's pane pressed (`agent-ui-answer-function'):
its header's Cancel (asked first), a job's live box's Show session or
Show output, git's (PROMPT worktree, magit: its worktree opened), or a
question's answer (PROMPT the button's label; a form's, read from its
element, KEY's), given to the run (approved, rejected, confirmed, sent
back, cancelled) once the button's own command is done.  An answer that
can't be given: said, the question left as it was."
  (let* ((run agent-workflow--pane-run)
         (pane (current-buffer)))
    (cond ((equal key "git") (agent-workflow--pane-open-worktree run prompt))
          ((equal key "run") (if (equal prompt "close")
                                 (agent-workflow--pane-close run pane)
                               (agent-workflow--pane-cancel run)))
          ((equal key "commits") (agent-workflow--pane-show-commit run prompt))
          ((equal key "removal") (agent-workflow-keep-worktree run))
          ;; A job's live box: Show session, Show output (PROMPT: what, its job).
          ((string-prefix-p "now-" (agent-ui-key-id key))
           (pcase (split-string prompt " ")
             (`("session" ,job) (agent-workflow--pane-go-to-agent run job))
             (`("output" ,job) (agent-workflow--pane-show-output run job))))
          (t (agent-workflow--pane-answer-question run pane prompt key)))))

(defun agent-workflow--pane-show-commit (run commit)
  "COMMIT (a hash) of RUN shown, from its pane's commits:
magit's, else git show's, read where its work is (its worktree, else its
project)."
  (let* ((where (agent-workflow-run-where run))
         (worktree (plist-get where :worktree))
         (default-directory (file-name-as-directory
                             (if (and worktree (file-directory-p worktree))
                                 worktree
                               (agent-workflow-run-project run)))))
    (unless (and (stringp commit) (string-match-p "\\`[0-9a-f]+\\'" commit))
      (user-error "Not a commit: %s" commit))
    (if (fboundp 'magit-show-commit)
        (magit-show-commit commit)
      (let ((buffer (get-buffer-create (format "*git show %s*" commit))))
        (with-current-buffer buffer
          (let ((inhibit-read-only t))
            (erase-buffer)
            (call-process "git" nil t nil "show" commit))
          (goto-char (point-min))
          (diff-mode)
          (view-mode 1))
        (pop-to-buffer buffer)))))

(defun agent-workflow--pane-cancel (run)
  "RUN cancelled from its pane's Cancel, asked first; over already: said."
  (when (memq (agent-workflow-run-state run) agent-workflow--ended)
    (user-error "%s is over already" (agent-workflow-run-name run)))
  (agent-workflow-cancel-asked run :by "you, in its pane"))

(defun agent-workflow--pane-close (run pane)
  "RUN's PANE closed from its Close, RUN over: as q (`agent-ui-quit') does.
Once the button's own command is done (it draws in its buffer still).
Nothing stops; its branch, worktree and folder stay.  Not over: said."
  (unless (memq (agent-workflow-run-state run) agent-workflow--ended)
    (user-error "%s is not over: Cancel it first" (agent-workflow-run-name run)))
  (run-at-time 0 nil (lambda ()
                       (when (buffer-live-p pane)
                         (if-let* ((window (get-buffer-window pane)))
                             (with-selected-window window (agent-ui-quit))
                           (kill-buffer pane))))))

(defun agent-workflow--pane-open-worktree (run how)
  "RUN's worktree opened, HOW: worktree (Dired), magit (its status);
or removed, remove (a run over: `agent-workflow-remove-worktree', asked
first)."
  (let ((dir (plist-get (agent-workflow-run-where run) :worktree)))
    (unless (and dir (file-directory-p dir))
      (user-error "%s has no worktree now" (agent-workflow-run-name run)))
    (cond ((equal how "remove") (agent-workflow-remove-worktree run))
          ((and (equal how "magit") (fboundp 'magit-status)) (magit-status dir))
          (t (pop-to-buffer (dired-noselect dir))))))

(defun agent-workflow--pane-answer-question (run pane prompt key)
  "RUN's question in PANE answered with PROMPT.

RUN's question in PANE answered with PROMPT, its button pressed on KEY's
element (see `agent-workflow--pane-answer')."
  (let* ((asked agent-workflow--pane-asked)
         (job (car asked))
         (kind (nth 1 asked))
         (by "you, in its pane")
         (give (progn
                 (unless (and run asked (string-match-p "\\`ask\\(-[0-9]+\\)?\\'" (or (agent-ui-key-id key) "")))
                   (user-error "This run asks nothing here"))
                 (agent-workflow--pane-answer-action run job kind (agent-ui-get key :canvas pane) by prompt))))
    (unless (eq give 'kept)
      ;; Answered: the next question shown, even if it's the same again.
      ;; One of several kept: the others still asked, as they are.
      (setq agent-workflow--pane-asked nil)
      (run-at-time 0 nil (lambda ()
                         (condition-case err
                             (funcall give)
                           (error (message "%s: %s" (agent-workflow-run-name run) (error-message-string err))
                                  (when (buffer-live-p pane)
                                    (agent-workflow--pane-changed run)))))))))

(defun agent-workflow--pane-answer-action (run job kind element by &optional pressed)
  "What answering RUN's question on JOB.

What answering RUN's question on JOB (KIND: its :ask's, `guard' for the
loop guard's, `agent' for its agent's, nil for a wait with no question) with
ELEMENT (the question, answered; a line's: the label of the button
PRESSED, one ending in … asking its note) does: a function of no argument,
BY you.  A user error if the answer can't be given (nothing chosen, a
rejection without a note)."
  (cond
   ((eq kind 'agent) (agent-workflow--pane-agent-answer-action run job element pressed))
   ((eq kind 'ask)
    ;; Its choice: what you picked, your note.
    (let ((picks (plist-get element :selected))
          (note (plist-get element :note-text)))
      (unless picks
        (user-error "Choose one first"))
      (lambda () (agent-workflow--answer run job picks :note note :by by))))
   ((equal (plist-get element :type) "form")
    (let* ((values (plist-get element :values))
           (choice (plist-get values :choice))
           (text (lambda (key) (let ((value (plist-get values key)))
                                 (and (stringp value) (not (string-blank-p value)) (string-trim value))))))
      (if (eq kind 'budget)
          (let ((more (list :cost (let ((n (plist-get values :cost))) (and (numberp n) n))
                            :tokens (let ((n (plist-get values :tokens))) (and (numberp n) n))
                            :time (let ((time (funcall text :time)))
                                    (and time (agent-workflow--duration time))))))
            (if (equal choice "stop")
                (lambda () (agent-workflow--confirm run "stop" :by by))
              (lambda () (agent-workflow--confirm run "go" :by by :more more))))
        (let* ((other (plist-get (cdr (agent-workflow-asking run)) :other))
               (notes (delq nil (list (and (funcall text :note-job) (cons job (funcall text :note-job)))
                                      (and (funcall text :note-other) (cons other (funcall text :note-other))))))
               (choice (pcase choice ("accept it as it is" "accept") ("stop" "stop") (_ "go"))))
          (lambda () (agent-workflow--confirm run choice :by by :notes notes))))))
   (t
    (let* ((line (equal (plist-get element :type) "text"))
           (picked (if line pressed (car (plist-get element :selected))))
           (note (let ((note (if (and line picked (string-suffix-p "…" picked))
                                 (read-string (if (eq kind 'approve)
                                                  (format "Why (%s's agent is told it): " job)
                                                (format "Your note for %s: " job)))
                               (plist-get element :note-text))))
                   (and (stringp note) (not (string-blank-p note)) (string-trim note)))))
      (unless picked
        (user-error "Choose one first"))
      (when (and line (string-suffix-p "…" picked) (not note))
        (user-error "No note: nothing answered"))
      (pcase kind
        ('approve
         (if (equal picked "Approve")
             (lambda () (agent-workflow--approve run :by by))
           (unless note (user-error "Say why in a note: the agent's told it"))
           (lambda () (agent-workflow--reject run note :by by))))
        ('nil
         (if (string-prefix-p "Cancel" picked)
             (lambda () (agent-workflow--cancel run :by by))
           (lambda () (agent-workflow--back run job :step (or (plist-get (agent-workflow--job run job) :step) 0)
                                           :note note :by by))))
        (_
         (let ((choice (cond ((string-prefix-p "Go on" picked) "go")
                             ((string-prefix-p "Skip" picked) "skip")
                             ((string-prefix-p "Cancel" picked) "cancel")
                             (t "stop"))))
           (lambda () (agent-workflow--confirm run choice :by by :notes (and note (list (cons job note))))))))))))

;; ====== A SESSION'S PERMISSION BUTTONS ======
;; A session's permission request answered from its run's pane:
;; agent-shell's own buttons (Allow, Always allow, Reject...), read from
;; its buffer and pressed as they are.

(provide 'agent-workflow-pane-answer)

;;; agent-workflow-pane-answer.el ends here
