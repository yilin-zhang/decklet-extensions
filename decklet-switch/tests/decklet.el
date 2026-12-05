;;; decklet.el --- Minimal stub for decklet-switch tests -*- lexical-binding: t; -*-

(defvar decklet-directory "/tmp/decklet-test/")
(defvar decklet-test--session-active nil)
(defvar-local decklet-card-back-mode nil)

(defun decklet-session-active-p ()
  decklet-test--session-active)

(defun decklet-card-back-release ()
  (let ((popups nil))
    (dolist (buf (buffer-list))
      (when (buffer-local-value 'decklet-card-back-mode buf)
        (when (buffer-modified-p buf)
          (user-error "Save or discard the modified card backs first"))
        (push buf popups)))
    (mapc #'kill-buffer popups)))

(provide 'decklet)

;;; decklet.el ends here
