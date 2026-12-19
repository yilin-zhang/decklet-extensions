;;; decklet-audit.el --- Audit mature Decklet cards -*- lexical-binding: t; -*-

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

;; Review mature Decklet cards scheduled far in the future, so you can
;; catch words you forgot and archive words you have learned.

;;; Code:

(require 'cl-lib)
(require 'parse-time)
(require 'seq)

(require 'decklet)

(declare-function decklet-cloze-mode "decklet-cloze" (&optional arg))

(defgroup decklet-audit nil
  "Audit mature Decklet cards."
  :group 'decklet)

(defcustom decklet-audit-limit 20
  "Maximum number of cards to audit in one session.
Nil audits every eligible review card."
  :type '(choice (const :tag "All eligible" nil) natnum)
  :group 'decklet-audit)

(defcustom decklet-audit-min-days-until-due 365
  "Minimum number of days until due for a review card to be audited.
When nil, all active review cards are eligible."
  :type '(choice (const :tag "No minimum" nil) number)
  :group 'decklet-audit)

(defvar decklet-audit-buffer-name "*Decklet Audit*"
  "Name of the buffer used for audit sessions.")

(defvar-local decklet-audit--card-ids nil
  "Ordered card ids selected for the current audit session.")

(defvar-local decklet-audit--decisions nil
  "Hash table mapping audited card id to `forget', `archive', or `keep'.")

;; Candidate selection

(defun decklet-audit--select-card-ids ()
  "Return review card ids to audit, ordered by due date descending."
  (let ((min-due (and decklet-audit-min-days-until-due
                      (format-time-string
                       "%FT%TZ"
                       (time-add (current-time)
                                 (* decklet-audit-min-days-until-due 86400))
                       t))))
    (mapcar #'car
            (decklet-db-select
             "SELECT card_id FROM cards
               WHERE archived_at IS NULL
                 AND state = 'review'
                 AND (? IS NULL OR due >= ?)
               ORDER BY due DESC
               LIMIT ?;"
             ;; SQLite treats LIMIT -1 as no limit.
             (list min-due min-due (or decklet-audit-limit -1))))))

;; UI components

(defun decklet-audit--days-until (timestamp)
  "Return whole days from now until ISO 8601 TIMESTAMP."
  (round (/ (- (float-time (parse-iso8601-time-string timestamp))
               (float-time))
            86400.0)))

(defun decklet-audit--component-title ()
  "Return the audit mode header line."
  (propertize "AUDITING"
              'face '(:inherit decklet-color-tags :weight bold :height 1.2)))

(defun decklet-audit--component-status ()
  "Return progress and scheduling dates for the current audit card."
  (let* ((pos (1+ (seq-position decklet-audit--card-ids decklet-current-card-id)))
         (meta (decklet-get-card-meta decklet-current-card-id))
         (progress (concat (propertize (number-to-string pos)
                                       'face 'decklet-review-counter-reviewed-face)
                           (format "/%d" (length decklet-audit--card-ids))))
         (last-review (decklet-card-meta-last-review meta))
         (last-str
          (when last-review
            (let ((ago (max 0 (- (decklet-audit--days-until last-review)))))
              (propertize (if (= ago 0) "last today" (format "last %dd ago" ago))
                          'face 'decklet-color-hint))))
         (due-days (max 0 (decklet-audit--days-until (decklet-card-meta-due meta))))
         (due-str
          (propertize (if (= due-days 0) "due today" (format "due in %dd" due-days))
                      'face 'decklet-color-state-review))
         (sep (propertize " / " 'face 'decklet-color-hint)))
    (string-join (delq nil (list progress last-str due-str)) sep)))

(defun decklet-audit--component-actions ()
  "Return the audit action bar."
  (let ((decision (gethash decklet-current-card-id decklet-audit--decisions)))
    (cl-flet ((item (key label kind)
                (if (eq decision kind)
                    (concat key " " (propertize label 'face 'decklet-review-undo-highlight-face))
                  (concat key " " label))))
      (string-join (list (item "1" "Forget" 'forget)
                         (item "2" "Archive" 'archive)
                         (item "n" "Keep" 'keep))
                   "   "))))

(defconst decklet-audit--fixed-components
  '(decklet-audit--component-title
    decklet-review-component-separator
    decklet-audit--component-status
    decklet-review-component-separator
    decklet-audit--component-actions
    decklet-review-component-separator
    decklet-review-component-linebreak
    decklet-review-component-word
    decklet-review-component-linebreak
    decklet-review-component-separator)
  "Fixed review components used while `decklet-audit-mode' is active.")

;; Actions and commit

(defun decklet-audit--mark (decision)
  "Mark the current card with DECISION and move to the next card."
  (let ((word (decklet-get-card-word decklet-current-card-id)))
    (puthash decklet-current-card-id decision decklet-audit--decisions)
    (message "Marked \"%s\" as (%s)" word
             (capitalize (symbol-name decision)))
    (decklet-review-next-card)))

(defun decklet-audit-forget ()
  "Mark the current card as forgotten and move on."
  (interactive nil decklet-audit-mode)
  (decklet-audit--mark 'forget))

(defun decklet-audit-archive ()
  "Mark the current card to be archived and move on."
  (interactive nil decklet-audit-mode)
  (decklet-audit--mark 'archive))

(defun decklet-audit-keep ()
  "Keep the current card unchanged and move on."
  (interactive nil decklet-audit-mode)
  (decklet-audit--mark 'keep))

(defun decklet-audit--on-quit ()
  "Prompt to apply pending audit decisions."
  (let (forgotten-ids archived-ids kept-ids)
    (decklet-with-db
      (dolist (id decklet-audit--card-ids)
        (when (decklet-get-card-word id)
          (pcase (gethash id decklet-audit--decisions)
            ('forget (push id forgotten-ids))
            ('archive (push id archived-ids))
            ('keep (push id kept-ids)))))
      (setq forgotten-ids (nreverse forgotten-ids)
            archived-ids (nreverse archived-ids))
      (when (or forgotten-ids archived-ids)
        (if (condition-case nil
                (y-or-n-p
                 (format "Apply audit (%d forget, %d archive, %d keep)? "
                         (length forgotten-ids) (length archived-ids)
                         (length kept-ids)))
              (quit nil))
            (progn
              (decklet-with-batched-events
                (dolist (id forgotten-ids) (decklet-rate-card id 1))
                (dolist (id archived-ids) (decklet-archive-card id)))
              (message "Audit applied: %d forgotten, %d archived"
                       (length forgotten-ids) (length archived-ids)))
          (message "Audit discarded (%d forget, %d archive)"
                   (length forgotten-ids) (length archived-ids)))))))

;; Minor mode and entry point

(defvar-keymap decklet-audit-mode-map
  :doc "Keymap for `decklet-audit-mode'."
  "1" #'decklet-audit-forget
  "2" #'decklet-audit-archive
  "3" #'ignore
  "4" #'ignore
  "n" #'decklet-audit-keep)

(define-minor-mode decklet-audit-mode
  "Minor mode for auditing mature cards inside `decklet-review-mode'."
  :lighter " Audit"
  :keymap decklet-audit-mode-map
  (if decklet-audit-mode
      (progn
        ;; Audit shows the word directly without active-production masking.
        (when (bound-and-true-p decklet-cloze-mode)
          (decklet-cloze-mode -1))
        (setq-local decklet-review-fixed-components
                    decklet-audit--fixed-components)
        ;; Run before `decklet-backup-session' so the quit backup
        ;; captures applied audit changes.
        (add-hook 'decklet-review-quit-hook #'decklet-audit--on-quit -10 t))
    (remove-hook 'decklet-review-quit-hook #'decklet-audit--on-quit t)
    (kill-local-variable 'decklet-review-fixed-components)))

(defun decklet-audit--review-buffer ()
  "Return the live Decklet review buffer, or nil."
  (seq-find (lambda (buffer)
              (with-current-buffer buffer
                (derived-mode-p 'decklet-review-mode)))
            (buffer-list)))

(defun decklet-audit--guard-review-start (&rest _args)
  "Signal an error if an audit session is open."
  (when-let* ((buf (decklet-audit--review-buffer)))
    (when (buffer-local-value 'decklet-audit-mode buf)
      (user-error "Quit the active Decklet audit session before reviewing"))))

;; `decklet-review' kills any existing review buffer before hooks run,
;; so guard it up front to protect pending audit decisions.
(advice-add 'decklet-review :before #'decklet-audit--guard-review-start)

(defun decklet-audit--start (ids)
  "Open an audit session for card IDS."
  (let* ((decisions (make-hash-table :test #'eql))
         (queue-fn
          (lambda ()
            (seq-remove (lambda (id)
                          (or (gethash id decisions)
                              (not (decklet-get-card-word id))))
                        ids)))
         (decklet-review-buffer-name decklet-audit-buffer-name)
         (decklet-review-queue-function queue-fn)
         (decklet-review-start-hook
          (cons (lambda ()
                  (setq decklet-audit--card-ids ids
                        decklet-audit--decisions decisions)
                  (decklet-audit-mode 1))
                decklet-review-start-hook)))
    (decklet-review)))

;;;###autoload
(defun decklet-audit ()
  "Audit mature review cards, farthest due date first.
Switch to an open audit session if one exists, or error if a normal
review session is active."
  (interactive)
  (let ((buf (decklet-audit--review-buffer)))
    (cond
     ((and buf (buffer-local-value 'decklet-audit-mode buf))
      (switch-to-buffer buf))
     (buf
      (user-error "Quit the active Decklet review session before auditing"))
     (t
      (if-let* ((ids (decklet-with-db (decklet-audit--select-card-ids))))
          (decklet-audit--start ids)
        (message "No review cards to audit"))))))

(provide 'decklet-audit)
;;; decklet-audit.el ends here
