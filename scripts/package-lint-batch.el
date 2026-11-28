;;; package-lint-batch.el --- package-lint, Agent UI taken as installable  -*- lexical-binding: t -*-
;; Agent UI (github.com/smyrgeorge/agent-ui), which Agent workflow is built
;; on, isn't on MELPA yet: package-lint would say it's "not installable".
;; Its other checks of the dependency (its version) still run; the rest of
;; Package-Requires is checked against MELPA's index.  Gone once Agent UI is
;; on MELPA.
(require 'package-lint)
(advice-add 'package-lint--check-packages-installable :filter-args
            (lambda (args)
              (list (seq-remove (lambda (dep) (eq (car dep) 'agent-ui)) (car args)))))
