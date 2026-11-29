;;; decklet.el --- Minimal stub for decklet-fsrs-tuner tests -*- lexical-binding: t; -*-

(defvar decklet-directory "/tmp/decklet-test/")
(defun decklet-review-log-file ()
  (expand-file-name "review-log.jsonl" decklet-directory))
(defvar decklet--fsrs-scheduler nil)

(defcustom decklet-fsrs-parameters nil
  "Stub for `decklet-fsrs-parameters'."
  :type '(choice (const nil) vector)
  :set (lambda (symbol value)
         (set-default symbol value)
         (setq decklet--fsrs-scheduler nil))
  :group 'decklet)

(provide 'decklet)

;;; decklet.el ends here
