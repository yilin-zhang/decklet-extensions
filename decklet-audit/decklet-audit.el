;;; decklet-audit.el --- Audit mature Decklet cards -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "30.1") (decklet "0.1.0"))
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

;; Spot-check mature Decklet review cards, farthest due date first.
;; Each card takes one of three in-memory decisions: Forget (rate as
;; Again), Archive, or Keep (leave untouched).  Because nothing is
;; written during the session, `u' undoes freely across all three
;; choices.  Pending changes are applied after confirmation when the
;; session ends.

;;; Code:

(require 'parse-time)
(require 'seq)
(require 'subr-x)

(require 'decklet)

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
When nil, all active review cards are eligible, ordered farthest due
date first."
  :type '(choice (const :tag "No minimum" nil) number)
  :group 'decklet-audit)

(defface decklet-audit-title-face
  '((t :inherit decklet-color-tags :weight bold :height 1.2))
  "Face for the audit header title."
  :group 'decklet-audit)

(defface decklet-audit-label-face
  '((t :inherit decklet-color-hint))
  "Face for labels and separators in the audit status line."
  :group 'decklet-audit)

(defface decklet-audit-value-face
  '((t :inherit default :weight bold))
  "Face for progress and normal date values in the audit status line."
  :group 'decklet-audit)

(defface decklet-audit-recent-face
  '((t :inherit decklet-color-state-learning :weight bold))
  "Face for a recent last-review date in the audit status line."
  :group 'decklet-audit)

(defface decklet-audit-due-face
  '((t :inherit decklet-color-state-review :weight bold))
  "Face for the due date value in the audit status line."
  :group 'decklet-audit)

(defvar decklet-audit-buffer-name "*Decklet Audit*"
  "Name of the buffer used for audit sessions.")

(defvar-local decklet-audit--card-ids nil
  "Ordered card ids selected for the current audit session.")

(defvar-local decklet-audit--decisions nil
  "Hash table mapping audited card id to `forget', `archive', or `keep'.")

(defvar decklet-audit-mode)
(defvar decklet-audit-mode-map)

;; Candidate selection

(defun decklet-audit--select-card-ids ()
  "Return review card ids to audit, ordered by due date descending."
  (let* ((min-due (and decklet-audit-min-days-until-due
                       (format-time-string
                        "%FT%TZ"
                        (time-add (current-time)
                                  (* decklet-audit-min-days-until-due 86400))
                        t)))
         (cards (seq-filter
                 (lambda (card)
                   (when-let* ((due (decklet-card-meta-due
                                     (plist-get card :meta))))
                     (or (null min-due) (not (string< due min-due)))))
                 (decklet-list-cards 'review)))
         (sorted (seq-sort-by
                  (lambda (card)
                    (decklet-card-meta-due (plist-get card :meta)))
                  #'string> cards))
         (ids (mapcar (lambda (card) (plist-get card :card-id)) sorted)))
    (if decklet-audit-limit
        (seq-take ids decklet-audit-limit)
      ids)))

;; UI components

(defun decklet-audit--format-days (days)
  "Format positive integer DAYS using years, months, and days."
  (let* ((years (/ days 365))
         (rem (% days 365))
         (months (/ (* rem 12) 365))
         (rest (- rem (/ (* months 365) 12)))
         (parts nil))
    (when (> years 0) (push (format "%dy" years) parts))
    (when (> months 0) (push (format "%dmo" months) parts))
    (when (or (> rest 0) (null parts)) (push (format "%dd" rest) parts))
    (string-join (nreverse parts) " ")))

(defun decklet-audit--days-until (timestamp)
  "Return whole days from now until ISO 8601 TIMESTAMP (negative in the past)."
  (round (/ (- (float-time (parse-iso8601-time-string timestamp))
               (float-time))
            86400.0)))

(defun decklet-audit--component-title ()
  "Return the audit mode header line."
  (propertize "AUDITING" 'face 'decklet-audit-title-face))

(defun decklet-audit--component-status ()
  "Return progress and scheduling dates for the current audit card."
  (when decklet-current-card-id
    (let* ((pos (1+ (or (seq-position decklet-audit--card-ids
                                      decklet-current-card-id)
                        0)))
           (meta (decklet-get-card-meta decklet-current-card-id))
           (last-review (and meta (decklet-card-meta-last-review meta)))
           (due (and meta (decklet-card-meta-due meta)))
           (last-days (and last-review
                           (- (decklet-audit--days-until last-review))))
           (due-days (and due (decklet-audit--days-until due)))
           (dim (lambda (text)
                  (propertize text 'face 'decklet-audit-label-face))))
      (string-join
       (delq nil
             (list
              (concat
               (propertize (number-to-string pos)
                           'face 'decklet-review-counter-reviewed-face)
               (format "/%d" (length decklet-audit--card-ids)))
              (when last-days
                (let ((face (if (< last-days 14)
                                'decklet-audit-recent-face
                              'decklet-audit-value-face)))
                  (if (<= last-days 0)
                      (concat (funcall dim "last ")
                              (propertize "today" 'face face))
                    (concat (funcall dim "last ")
                            (propertize (decklet-audit--format-days last-days)
                                        'face face)
                            (funcall dim " ago")))))
              (when due-days
                (if (<= due-days 0)
                    (concat (funcall dim "due ")
                            (propertize "today" 'face 'decklet-audit-due-face))
                  (concat (funcall dim "due in ")
                          (propertize (decklet-audit--format-days due-days)
                                      'face 'decklet-audit-due-face))))))
       (funcall dim " / ")))))

(defun decklet-audit--make-option (command label decision current)
  "Return the action label for COMMAND and LABEL.
Highlights LABEL when CURRENT equals DECISION."
  (concat (when (where-is-internal command (list decklet-audit-mode-map))
            (concat (substitute-command-keys
                     (format "\\<decklet-audit-mode-map>\\[%s]" command))
                    " "))
          (if (eq current decision)
              (propertize label 'face 'decklet-review-undo-highlight-face)
            label)))

(defun decklet-audit--component-actions ()
  "Return the audit action bar."
  (let ((current (and decklet-current-card-id
                      decklet-audit--decisions
                      (gethash decklet-current-card-id
                               decklet-audit--decisions))))
    (string-join
     (list (decklet-audit--make-option
            'decklet-audit-forget "Forget" 'forget current)
           (decklet-audit--make-option
            'decklet-audit-archive "Archive" 'archive current)
           (decklet-audit--make-option
            'decklet-audit-keep "Keep" 'keep current))
     "   ")))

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
  (unless decklet-current-card-id
    (user-error "No word to audit"))
  (let ((word (decklet-get-card-word decklet-current-card-id)))
    (puthash decklet-current-card-id decision decklet-audit--decisions)
    (message "Marked \"%s\" as (%s)" word
             (pcase decision
               ('forget "Forget")
               ('archive "Archive")
               ('keep "Keep")))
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
  "Prompt to apply pending audit decisions when the audit buffer closes."
  (when decklet-audit-mode
    (let (forgotten archived kept)
      (decklet-with-db
        (dolist (id decklet-audit--card-ids)
          (when (decklet-card-exists-p id)
            (pcase (gethash id decklet-audit--decisions)
              ('forget (push id forgotten))
              ('archive (push id archived))
              ('keep (push id kept)))))
        (setq forgotten (nreverse forgotten)
              archived (nreverse archived))
        (when (and (or forgotten archived)
                   (condition-case nil
                       (y-or-n-p
                        (format "Apply audit (%d forget, %d archive, %d keep)? "
                                (length forgotten) (length archived)
                                (length kept)))
                     (quit nil)))
          (dolist (id forgotten) (decklet-rate-card id 1))
          (dolist (id archived) (decklet-archive-card id))
          (message "Audit applied: %d forgotten, %d archived"
                   (length forgotten) (length archived)))))))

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
  "Refuse starting normal review while an audit session is open."
  (when-let* ((buf (decklet-audit--review-buffer)))
    (when (buffer-local-value 'decklet-audit-mode buf)
      (user-error "Quit the active Decklet audit session before reviewing"))))

;; `decklet-review' kills any existing review buffer before hooks run,
;; so guard it up front to protect pending audit decisions.
(advice-add 'decklet-review :before #'decklet-audit--guard-review-start)

;;;###autoload
(defun decklet-audit ()
  "Audit mature review cards, farthest due date first.
Switch to an open audit session if one exists, and refuse to start while
a normal review session is active.  Decisions stay in memory until the
session closes, so `u' undoes freely across Forget, Archive, and Keep."
  (interactive)
  (if-let* ((buf (decklet-audit--review-buffer)))
      (if (buffer-local-value 'decklet-audit-mode buf)
          (switch-to-buffer buf)
        (user-error "Quit the active Decklet review session before auditing"))
    (let ((ids (decklet-with-db (decklet-audit--select-card-ids))))
      (if (null ids)
          (message "No review cards to audit")
        (let* ((decisions (make-hash-table :test #'eql))
               (queue-fn
                (lambda ()
                  (seq-remove
                   (lambda (id)
                     (or (gethash id decisions)
                         (not (decklet-card-exists-p id))))
                   ids)))
               (decklet-review-buffer-name decklet-audit-buffer-name)
               (decklet-review-queue-function queue-fn)
               (decklet-review-start-hook
                (cons (lambda ()
                        (setq decklet-audit--card-ids ids
                              decklet-audit--decisions decisions)
                        (decklet-audit-mode 1))
                      decklet-review-start-hook)))
          (decklet-review))))))

(provide 'decklet-audit)
;;; decklet-audit.el ends here
