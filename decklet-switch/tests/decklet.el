;;; decklet.el --- Minimal stub for decklet-switch tests -*- lexical-binding: t; -*-

(defvar decklet-directory "/tmp/decklet-test/")
(defvar decklet-test--session-active nil)
(defvar-local decklet-card-back-mode nil)

(defun decklet-session-active-p ()
  decklet-test--session-active)

(provide 'decklet)

;;; decklet.el ends here
