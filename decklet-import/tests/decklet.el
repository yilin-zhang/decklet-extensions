;;; decklet.el --- Minimal stub for decklet-import tests -*- lexical-binding: t; -*-

;; The import tests only exercise the row parsing and batch-line
;; building.  `decklet-batch-add-card' is called by the interactive
;; commands, which the tests do not run.
(defun decklet-batch-add-card (&rest _) nil)

(provide 'decklet)

;;; decklet.el ends here
