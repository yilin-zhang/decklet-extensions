;;; decklet-calendar.el --- Calendar integration for Decklet -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0"))
;; Keywords: calendar, tools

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

;; Colors dates on the Emacs calendar by how many Decklet cards fall
;; due, and shows the count for the date at point.
;; `decklet-calendar-mode' adds the marking to the calendar hooks.

;;; Code:

(require 'ansi-color)
(require 'calendar)

(require 'decklet)

;; Set by `calendar-generate' in the calendar buffer.
(defvar displayed-month)

(defgroup decklet-calendar nil
  "Calendar integration for Decklet."
  :group 'decklet)

(defcustom decklet-calendar-days-ahead 90
  "Number of days ahead to calculate due cards for calendar display."
  :type 'integer
  :group 'decklet-calendar)

(defcustom decklet-calendar-thresholds
  '(25 50 75)
  "Three ascending due counts dividing non-zero dates into four levels."
  :type '(list (integer :tag "level 1 <")
               (integer :tag "level 2 <")
               (integer :tag "level 3 <"))
  :group 'decklet-calendar)

;; Level faces draw a colored block.  The color comes from
;; `ansi-color', so it follows the theme, and `:inverse-video' turns
;; it into the background.

(defface decklet-calendar-level-1-face
  '((t :inherit ansi-color-green :background reset
       :inverse-video t :weight bold))
  "Face for dates with few due cards (level 1)."
  :group 'decklet-calendar)

(defface decklet-calendar-level-2-face
  '((t :inherit ansi-color-yellow :background reset
       :inverse-video t :weight bold))
  "Face for dates with some due cards (level 2)."
  :group 'decklet-calendar)

(defface decklet-calendar-level-3-face
  '((t :inherit ansi-color-red :background reset
       :inverse-video t :weight bold))
  "Face for dates with many due cards (level 3)."
  :group 'decklet-calendar)

(defface decklet-calendar-level-4-face
  '((t :inherit ansi-color-magenta :background reset
       :inverse-video t :weight bold))
  "Face for dates with very many due cards (level 4)."
  :group 'decklet-calendar)

(defvar-local decklet-calendar--due-counts nil
  "Cached due-card counts for this calendar buffer, keyed by calendar date.")

;; Internal functions

(defun decklet-calendar--get-face-for-count (count)
  "Return the appropriate face for COUNT due cards."
  (pcase-let ((`(,low ,mid ,high) decklet-calendar-thresholds))
    (cond
     ((< count low) 'decklet-calendar-level-1-face)
     ((< count mid) 'decklet-calendar-level-2-face)
     ((< count high) 'decklet-calendar-level-3-face)
     (t 'decklet-calendar-level-4-face))))

(defun decklet-calendar--add-days (time days)
  "Return TIME shifted forward by DAYS calendar days at the same local clock."
  (let ((dt (decode-time time)))
    (encode-time (list (decoded-time-second dt)
                       (decoded-time-minute dt)
                       (decoded-time-hour dt)
                       (+ (decoded-time-day dt) days)
                       (decoded-time-month dt)
                       (decoded-time-year dt)
                       nil -1 nil))))

(defun decklet-calendar--due-counts-by-date ()
  "Get a hash table mapping due dates to card counts.
Dates follow the review day defined by `decklet-day-rollover-hour'.
Overdue cards fold into today so they remain visible."
  (let* ((due-counts (make-hash-table :test 'equal))
         (day-start (decklet-day-start-time))
         (cutoff (decklet-calendar--add-days day-start decklet-calendar-days-ahead))
         (day-start-ts (format-time-string "%FT%TZ" day-start t))
         (cutoff-ts (format-time-string "%FT%TZ" cutoff t))
         (offset (format "%+d hours" (- decklet-day-rollover-hour)))
         ;; Clamp due timestamps up to today's start so overdue cards land on today.
         (rows (decklet-with-db
                 (decklet-db-select
                  "SELECT date(MAX(due, ?), 'localtime', ?) AS due_date, COUNT(*)
                     FROM cards
                    WHERE archived_at IS NULL
                      AND last_review IS NOT NULL
                      AND due < ?
                    GROUP BY due_date;"
                  (list day-start-ts offset cutoff-ts)))))
    ;; Rows hold one YYYY-MM-DD local date each.  Calendar dates are
    ;; (MONTH DAY YEAR).
    (pcase-dolist (`(,date-string ,count) rows)
      (pcase-let ((`(,year ,month ,day)
                   (mapcar #'string-to-number (split-string date-string "-"))))
        (puthash (list month day year) count due-counts)))
    due-counts))

(defconst decklet-calendar--level-faces
  '(decklet-calendar-level-1-face
    decklet-calendar-level-2-face
    decklet-calendar-level-3-face
    decklet-calendar-level-4-face)
  "Faces this package marks calendar dates with.")

;;;###autoload
(defun decklet-calendar-mark-due-dates ()
  "Mark dates with due cards on the calendar."
  (interactive)
  (let ((interactive-p (called-interactively-p 'any)))
    (if-let* ((buffer (get-buffer calendar-buffer)))
        (when-let* ((counts
                     (if interactive-p
                         (decklet-calendar--due-counts-by-date)
                       ;; Avoid creating an empty DB or breaking `calendar'
                       ;; when a pre-connect hook (such as iCloud sync) refuses.
                       (when (file-exists-p (decklet-db-file))
                         (condition-case err
                             (decklet-calendar--due-counts-by-date)
                           (error
                            (message "Decklet calendar: %s"
                                     (error-message-string err))
                            nil))))))
          (with-current-buffer buffer
            (setq decklet-calendar--due-counts counts)
            ;; Remove only this package's overlays so holiday and diary marks stay.
            (dolist (overlay (overlays-in (point-min) (point-max)))
              (when (memq (overlay-get overlay 'face) decklet-calendar--level-faces)
                (delete-overlay overlay)))
            (when (boundp 'displayed-month)
              (maphash (lambda (date count)
                         (when (calendar-date-is-visible-p date)
                           (calendar-mark-visible-date
                            date (decklet-calendar--get-face-for-count count))))
                       counts)))
          (when interactive-p
            (message "Marked dates with due cards")))
      (when interactive-p
        (user-error "Calendar buffer is not open")))))

;;;###autoload
(defun decklet-calendar-show-due-count-at-date ()
  "Show the number of cards due on the selected date."
  (interactive)
  (let* ((date (calendar-cursor-to-date))
         (count (if decklet-calendar--due-counts
                    (gethash date decklet-calendar--due-counts 0)
                  0)))
    (if (> count 0)
        (message "%d card%s due on %s"
                 count
                 (if (= count 1) "" "s")
                 (calendar-date-string date))
      ;; Clear the echo area so a count from a previously visited date
      ;; does not linger and read as belonging to the current one.
      (message nil))))

;;;###autoload
(define-minor-mode decklet-calendar-mode
  "Toggle Decklet calendar integration.
When enabled, dates with due cards are highlighted in the calendar."
  :global t
  :lighter nil
  :group 'decklet-calendar
  (if decklet-calendar-mode
      (progn
        (add-hook 'calendar-today-visible-hook #'decklet-calendar-mark-due-dates)
        (add-hook 'calendar-today-invisible-hook #'decklet-calendar-mark-due-dates)
        (add-hook 'calendar-move-hook #'decklet-calendar-show-due-count-at-date))
    (remove-hook 'calendar-today-visible-hook #'decklet-calendar-mark-due-dates)
    (remove-hook 'calendar-today-invisible-hook #'decklet-calendar-mark-due-dates)
    (remove-hook 'calendar-move-hook #'decklet-calendar-show-due-count-at-date)))

(provide 'decklet-calendar)
;;; decklet-calendar.el ends here
