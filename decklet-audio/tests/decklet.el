;;; decklet.el --- Minimal stub for decklet-audio tests -*- lexical-binding: t; -*-

(defmacro decklet-with-db (&rest body)
  (declare (indent 0))
  `(progn ,@body))
(defun decklet-prompt-word (&rest _) "test-word")
(defun decklet-get-card-word (_card-id) "test-word")
(defun decklet-get-card-id-by-word (_word) 1)

(provide 'decklet)

;;; decklet.el ends here
