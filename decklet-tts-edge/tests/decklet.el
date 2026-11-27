;;; decklet.el --- Minimal stub for decklet-tts-edge tests -*- lexical-binding: t; -*-

(defvar decklet-directory "/tmp/decklet-test/")
(defun decklet-db-file ()
  (expand-file-name "decklet.sqlite" decklet-directory))
(defvar decklet-cards-deleted-functions nil)
(defvar decklet-cards-renamed-functions nil)
(defun decklet-card-sidecar-file (directory card-id extension)
  (expand-file-name (format "%d.%s" card-id extension) directory))
(defmacro decklet-with-db (&rest body)
  (declare (indent 0))
  `(progn ,@body))
(defun decklet-prompt-word (&rest _) "test-word")
(defun decklet-get-card-id-by-word (_word) 7)

(provide 'decklet)

;;; decklet.el ends here
