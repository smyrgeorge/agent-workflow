;;; checkdoc-batch.el --- Run checkdoc on files, fail on any finding  -*- lexical-binding: t -*-
(require 'checkdoc)
(setq checkdoc-diagnostic-buffer "*warn*")
;; Its guess at a non-imperative verb flags any verb in the first sentence
;; ("Return the run as the pane draws it"); off by default from Emacs 31.
(setq checkdoc-verb-check-experimental-flag nil)

;; Emacs 31's checkdoc no longer says "Some lines are over 80 columns wide",
;; leaving it to the byte-compiler, which measures a docstring's text: \"
;; counts 1.  Emacs 29 and 30's, which CI runs, measure a line as it is in
;; the file, \" counting 2.  Their check, added back from 31 on: each line
;; but the closing quote's within 80 columns (the first 83, its indentation
;; and quote counted), a line with \\[ \\< \\{ or in sample code aside.
;; Every such line said, where theirs says a docstring's first.
(when (>= emacs-major-version 31)
  (defun checkdoc-batch--wide-lines (&rest _)
    "Say each line of the docstring at point wider than Emacs 30 allows."
    (when (eq (following-char) ?\")
      (save-excursion
        (let ((start (point))
              (end (save-excursion (forward-sexp 1) (point)))
              (width (max 80 byte-compile-docstring-max-column))
              (first t))
          (while (< (point) end)
            (let ((bol (line-beginning-position)) (eol (line-end-position)))
              (goto-char eol)
              (when (and (< eol end)
                         (> (current-column) (+ width (if first 3 0)))
                         (not (progn (goto-char bol)
                                     (re-search-forward "\\\\\\\\[[<{]" eol t)))
                         (not (progn (goto-char bol)
                                     (checkdoc-in-sample-code-p start end))))
                (checkdoc-create-error
                 (format "Some lines are over %d columns wide" width) bol eol))
              (setq first nil)
              (goto-char eol)
              (forward-line 1)))))))
  (advice-add 'checkdoc-this-string-valid-engine :before
              #'checkdoc-batch--wide-lines))

(let((files command-line-args-left) (n 0))
  (setq command-line-args-left nil)
  ;; Each file loaded first, as melpazoid has them (installed): checkdoc then
  ;; knows what's a symbol (`agent-shell') and which macros take a docstring,
  ;; which it can't tell from the text alone.  agent-shell and Agent UI's
  ;; parts too, which Agent workflow loads only when first used.
  (require 'agent-shell)
  (require 'agent-ui)
  (require 'agent-ui-parts)
  (dolist (f files)
    (require (intern (file-name-base f)) (expand-file-name f)))
  (dolist (f files)
    (with-current-buffer (find-file-noselect f)
      (let ((checkdoc-create-error-function
             (lambda (text start _end &optional _unfixable)
               (setq n (1+ n))
               (princ (format "%s:%d: %s\n" f (line-number-at-pos start) text))
               nil)))
        (condition-case err (checkdoc-current-buffer t)
          (error (princ (format "%s: ERROR %S\n" f err)))))))
  (kill-emacs (if (> n 0) 1 0)))
