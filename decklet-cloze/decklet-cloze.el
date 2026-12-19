;;; decklet-cloze.el --- Active-production review for Decklet -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0"))
;; Keywords: learning, tools

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;;; Commentary:

;; Masks hinted Decklet review cards and asks the user to produce an
;; acceptable answer before normal grading continues.

;;; Code:

(require 'cl-lib)
(require 'char-fold)
(require 'ucs-normalize)

(require 'decklet)

(defgroup decklet-cloze nil
  "Active-production review for Decklet."
  :group 'decklet)

(defcustom decklet-cloze-marker-regexp "\\*\\([^*\n]+\\)\\*"
  "Regexp marking acceptable answers in a hint.
Submatch 1 must capture a non-empty answer."
  :type 'regexp
  :group 'decklet-cloze)

(defun decklet-cloze-predicate-stability (card)
  "Return non-nil when CARD has at least 21 days of stability."
  (when-let* ((stability
               (decklet-card-meta-stability (plist-get card :meta))))
    (>= stability 21)))

(defcustom decklet-cloze-predicate #'decklet-cloze-predicate-stability
  "Function deciding whether CARD uses cloze.
Receives the card plist from `decklet-get-card'."
  :type 'function
  :group 'decklet-cloze)

(defun decklet-cloze--strip-accents (text)
  "Return TEXT trimmed with combining diacritical marks removed."
  (replace-regexp-in-string
   "[\u0300-\u036f]+" "" (ucs-normalize-NFD-string (string-trim text))))

(defun decklet-cloze-default-compare (input answer)
  "Return non-nil when INPUT matches ANSWER, ignoring case and accents."
  (let ((case-fold-search t)
        (norm-input (decklet-cloze--strip-accents input))
        (norm-answer (decklet-cloze--strip-accents answer)))
    (or (string-match-p
         (concat "\\`\\(?:" (char-fold-to-regexp norm-input) "\\)\\'")
         norm-answer)
        (string-match-p
         (concat "\\`\\(?:" (char-fold-to-regexp norm-answer) "\\)\\'")
         norm-input))))

(defcustom decklet-cloze-compare-function #'decklet-cloze-default-compare
  "Function used to compare user input with an acceptable answer.
Receives two strings, the user input and one answer."
  :type 'function
  :group 'decklet-cloze)

(defvar-local decklet-cloze--presentation nil
  "Masked word, hint, and answers for the current review card.")

(defvar-local decklet-cloze--prompt-timer nil
  "Pending prompt timer for the current review card.")

(defvar-local decklet-cloze--seen-card-ids nil
  "Card IDs already presented during this review session.")

;; Masking

(defun decklet-cloze--mask-text (text)
  "Replace word characters in TEXT with underscores."
  (replace-regexp-in-string "\\sw\\|\\s_" "_" text))

(defun decklet-cloze--prepare (word hint)
  "Return the cloze presentation for WORD and HINT.
The presentation has the masked :word, the :hint with every
`decklet-cloze-marker-regexp' match masked, and the acceptable
:answers.  Other markup in the hint, such as an IPA respelling between
slashes, is left alone even when it happens to spell the word."
  (let ((start 0)
        pieces
        answers)
    (while (string-match decklet-cloze-marker-regexp hint start)
      (let ((begin (match-beginning 1))
            (end (match-end 1))
            (whole-end (match-end 0)))
        ;; The regexp is user input.  An empty match would loop forever.
        (unless (and begin (< begin end))
          (user-error "Cloze regexp matched empty text: %S"
                      decklet-cloze-marker-regexp))
        (push (substring hint start begin) pieces)
        (push (decklet-cloze--mask-text (substring hint begin end)) pieces)
        (push (substring hint end whole-end) pieces)
        (push (substring hint begin end) answers)
        (setq start whole-end)))
    (push (substring hint start) pieces)
    (list :word (decklet-cloze--mask-text word)
          :hint (apply #'concat (nreverse pieces))
          :answers (delete-dups (cons word (nreverse answers))))))

;; Rendering

(defun decklet-cloze-component-word ()
  "Return the current review word, masked when cloze is active."
  (if decklet-cloze--presentation
      (propertize (plist-get decklet-cloze--presentation :word)
                  'face 'decklet-review-word-face)
    (decklet-review-component-word)))

(defun decklet-cloze-component-hint ()
  "Return the current review hint, masked when cloze is active.
Active cloze review displays its hint immediately, ignoring hint delay."
  (if decklet-cloze--presentation
      (let ((hint (plist-get decklet-cloze--presentation :hint)))
        (unless (string-empty-p hint)
          (decklet-fill-text hint decklet-review-fill-column)))
    (decklet-review-component-hint)))

;; Prompt flow

(defun decklet-cloze--cancel-prompt ()
  "Cancel the pending cloze prompt."
  (when decklet-cloze--prompt-timer
    (cancel-timer decklet-cloze--prompt-timer)
    (setq decklet-cloze--prompt-timer nil)))

(defun decklet-cloze--read-answer (card-id)
  "Prompt once for CARD-ID, reveal it, and return the result symbol."
  (let* ((answers (plist-get decklet-cloze--presentation :answers))
         (input (condition-case nil
                    (read-string "Type the word: ")
                  (quit "")))
         (result (cond
                  ((string-empty-p (string-trim input)) 'gave-up)
                  ((cl-some (lambda (answer)
                              (funcall decklet-cloze-compare-function input answer))
                            answers)
                   'correct)
                  (t 'incorrect))))
    (when (and (eql card-id decklet-current-card-id)
               decklet-cloze--presentation)
      (setq decklet-cloze--presentation nil)
      (decklet-review-redraw)
      (message "Cloze: %s"
               (pcase result
                 ('correct (propertize "correct" 'face 'success))
                 ('incorrect (propertize "incorrect" 'face 'error))
                 ('gave-up (propertize "gave up" 'face 'warning)))))
    result))

(defun decklet-cloze--prompt-card (buffer card-id)
  "Prompt for CARD-ID in review BUFFER when it is still current."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq decklet-cloze--prompt-timer nil)
      (when (and (eql card-id decklet-current-card-id)
                 decklet-cloze--presentation)
        (if (active-minibuffer-window)
            (decklet-cloze--schedule-prompt 0.1)
          (decklet-cloze--read-answer card-id))))))

(defun decklet-cloze--schedule-prompt (&optional delay)
  "Schedule a prompt for the current review card after DELAY seconds.
Without DELAY, run when Emacs becomes idle."
  (setq decklet-cloze--prompt-timer
        (if delay
            (run-at-time delay nil #'decklet-cloze--prompt-card
                         (current-buffer) decklet-current-card-id)
          ;; Use an idle timer so a `sleep-for' inside another hook
          ;; cannot trigger the prompt before the card is drawn.
          (run-with-idle-timer 0 nil #'decklet-cloze--prompt-card
                               (current-buffer) decklet-current-card-id))))

(defun decklet-cloze--arm-card (card)
  "Prepare and prompt for CARD."
  (setq decklet-cloze--presentation
        (decklet-cloze--prepare (plist-get card :word)
                                (or (plist-get card :hint) "")))
  (decklet-cloze--schedule-prompt))

(defun decklet-cloze--on-next-card ()
  "Prepare cloze state when Decklet presents a new card."
  (decklet-cloze--cancel-prompt)
  (setq decklet-cloze--presentation nil)
  (let ((card-id decklet-current-card-id))
    (unless (memql card-id decklet-cloze--seen-card-ids)
      (let* ((card (decklet-get-card card-id))
             (hint (plist-get card :hint)))
        (when (and hint
                   (string-match-p decklet-cloze-marker-regexp hint)
                   (funcall decklet-cloze-predicate card))
          (push card-id decklet-cloze--seen-card-ids)
          (decklet-cloze--arm-card card))))))

;;;###autoload
(defun decklet-cloze-retry ()
  "Force or re-arm cloze for the current review card."
  (interactive nil decklet-review-mode)
  (let ((card (decklet-get-card decklet-current-card-id)))
    (decklet-cloze--cancel-prompt)
    (decklet-cloze--arm-card card)
    (decklet-review-redraw)))

;; Minor mode

(defvar-keymap decklet-cloze-mode-map
  :doc "Keymap for `decklet-cloze-mode'."
  "C" #'decklet-cloze-retry)

(defun decklet-cloze--swap-component (variable from to)
  "Replace FROM with TO in buffer-local component list VARIABLE.
Entries that are lists of components are searched too."
  (let ((components (symbol-value variable)))
    (when (memq from (flatten-tree components))
      (set (make-local-variable variable)
           (mapcar (lambda (entry)
                     (cond
                      ((consp entry) (cl-substitute to from entry))
                      ((eq entry from) to)
                      (t entry)))
                   components)))))

;;;###autoload
(define-minor-mode decklet-cloze-mode
  "Mask hinted cards and prompt for active production during review."
  :lighter " Cloze"
  :keymap decklet-cloze-mode-map
  (if decklet-cloze-mode
      (progn
        (decklet-cloze--swap-component
         'decklet-review-fixed-components
         'decklet-review-component-word
         'decklet-cloze-component-word)
        (decklet-cloze--swap-component
         'decklet-review-floating-components
         'decklet-review-component-hint
         'decklet-cloze-component-hint)
        (setq decklet-cloze--seen-card-ids nil)
        (add-hook 'decklet-review-next-card-hook
                  #'decklet-cloze--on-next-card nil t)
        (when decklet-current-card-id
          (decklet-cloze--on-next-card)
          (decklet-review-redraw)))
    (remove-hook 'decklet-review-next-card-hook
                 #'decklet-cloze--on-next-card t)
    (decklet-cloze--cancel-prompt)
    (decklet-cloze--swap-component
     'decklet-review-fixed-components
     'decklet-cloze-component-word
     'decklet-review-component-word)
    (decklet-cloze--swap-component
     'decklet-review-floating-components
     'decklet-cloze-component-hint
     'decklet-review-component-hint)
    (setq decklet-cloze--presentation nil)
    (when decklet-current-card-id
      (decklet-review-redraw))))

(provide 'decklet-cloze)
;;; decklet-cloze.el ends here
