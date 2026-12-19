;;; decklet-stats.el --- Per-word review history visualizer for Decklet -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0"))
;; Keywords: tools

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

;; Review statistics for Decklet.  `decklet-stats-show' pops up one
;; card's state, grades, and review history with stability bars from
;; `decklet-review-log-file', and `decklet-stats-heatmap' draws daily
;; review counts for the whole deck.  `decklet-stats-mode' binds `S'
;; and `C-c H'.

;;; Code:

(require 'cl-lib)
(require 'seq)

(require 'decklet)

(defgroup decklet-stats nil
  "Per-word review history visualizer for Decklet."
  :group 'decklet)

;;; Customization

(defcustom decklet-stats-bar-width 20
  "Width in columns of the horizontal stability bar in the history table."
  :type 'natnum
  :group 'decklet-stats)

(defcustom decklet-stats-heatmap-weeks 52
  "Number of weeks shown by `decklet-stats-heatmap'."
  :type 'integer
  :group 'decklet-stats)

(defcustom decklet-stats-heatmap-thresholds '(50 100 150)
  "Three ascending review counts dividing non-zero heatmap days into four levels."
  :type '(list (integer :tag "low   <")
               (integer :tag "mid   <")
               (integer :tag "high  <"))
  :group 'decklet-stats)

;;; Faces

(defface decklet-stats-bar-face
  '((t :inherit ansi-color-green :background reset))
  "Face for stability bars and active heatmap cells."
  :group 'decklet-stats)

(defface decklet-stats-grade-1-face
  '((t :inherit ansi-color-magenta :background reset))
  "Face for FSRS grade 1 (Again)."
  :group 'decklet-stats)

(defface decklet-stats-grade-2-face
  '((t :inherit ansi-color-red :background reset))
  "Face for FSRS grade 2 (Hard)."
  :group 'decklet-stats)

(defface decklet-stats-grade-3-face
  '((t :inherit ansi-color-yellow :background reset))
  "Face for FSRS grade 3 (Good)."
  :group 'decklet-stats)

(defface decklet-stats-grade-4-face
  '((t :inherit ansi-color-green :background reset))
  "Face for FSRS grade 4 (Easy)."
  :group 'decklet-stats)

;;; Review log

(defun decklet-stats--read-log (&optional card-id)
  "Parse the review log file into a list of plists, oldest first.
When CARD-ID is non-nil, pre-filter lines mentioning CARD-ID or voids.
Return nil when the file is missing, and skip malformed JSON lines."
  (let* ((file (decklet-review-log-file))
         (events nil)
         (needles (if card-id
                      (list "\"kind\":\"void\""
                            (format "\"card_id\":%d" card-id))
                    (list "\"kind\":\"rated\""
                          "\"kind\":\"void\""))))
    (condition-case nil
        (with-temp-buffer
          (insert-file-contents file)
          (goto-char (point-min))
          (while (not (eobp))
            (let ((line (buffer-substring-no-properties
                         (line-beginning-position) (line-end-position))))
              (when (seq-some (lambda (n) (string-search n line)) needles)
                (condition-case nil
                    (push (json-parse-string line :object-type 'plist
                                             :null-object nil)
                          events)
                  (json-error nil))))
            (forward-line 1)))
      (file-missing nil))
    (nreverse events)))

(defun decklet-stats--voided-ids (events)
  "Return a hash table of record ids targeted by void events in EVENTS."
  (let ((voided-ids (make-hash-table :test 'eql)))
    (dolist (ev events)
      (when (equal (plist-get ev :kind) "void")
        (puthash (plist-get ev :voids) t voided-ids)))
    voided-ids))

(defun decklet-stats--effective-ratings (events card-id)
  "Return (RATINGS . VOIDED-COUNT) for CARD-ID from EVENTS, oldest first."
  (let ((voided-ids (decklet-stats--voided-ids events))
        (rated-events nil)
        (voided-count 0))
    (dolist (ev events)
      (when (and (equal (plist-get ev :kind) "rated")
                 (equal (plist-get ev :card_id) card-id))
        (if (gethash (plist-get ev :id) voided-ids)
            (cl-incf voided-count)
          (push ev rated-events))))
    (cons (nreverse rated-events) voided-count)))

(defun decklet-stats--review-counts-by-date (events)
  "Return a hash of review-day date string to count for effective EVENTS."
  (let ((voided-ids (decklet-stats--voided-ids events))
        (counts (make-hash-table :test 'equal)))
    (dolist (ev events)
      (when (and (equal (plist-get ev :kind) "rated")
                 (not (gethash (plist-get ev :id) voided-ids)))
        (let ((key (format-time-string
                    "%Y-%m-%d"
                    (decklet-day-start-time (date-to-time (plist-get ev :t))))))
          (cl-incf (gethash key counts 0)))))
    counts))

;;; Per-word history

(defun decklet-stats--bar (value max-value width)
  "Render VALUE relative to MAX-VALUE as a bar up to WIDTH columns."
  (if (or (<= width 0) (<= max-value 0) (<= value 0))
      ""
    (let* ((eighths-glyphs ["" "▏" "▎" "▍" "▌" "▋" "▊" "▉"])
           (ratio (min 1.0 (/ (float value) max-value)))
           (eighths (max 1 (round (* width 8 ratio)))))
      (concat (make-string (/ eighths 8) ?█)
              (aref eighths-glyphs (% eighths 8))))))

(defun decklet-stats--format-time (timestamp)
  "Format TIMESTAMP as YYYY-MM-DD HH:MM, or \"—\" when nil."
  (if timestamp
      (format-time-string "%Y-%m-%d %H:%M" (date-to-time timestamp))
    "—"))

(defun decklet-stats--grade-cell (grade)
  "Return GRADE rendered with its grade face."
  (propertize (number-to-string grade)
              'face (pcase grade
                      (1 'decklet-stats-grade-1-face)
                      (2 'decklet-stats-grade-2-face)
                      (3 'decklet-stats-grade-3-face)
                      (4 'decklet-stats-grade-4-face))))

(defun decklet-stats--insert-summary (word meta rating-count voided-count)
  "Insert the summary header for WORD and META.
Shows RATING-COUNT effective ratings and VOIDED-COUNT voids."
  (let* ((state (decklet-card-meta-effective-state meta))
         (state-face (pcase state
                       (:new '(decklet-color-state-new bold))
                       (:review '(decklet-color-state-review bold))
                       (_ '(decklet-color-state-learning bold))))
         (stab (decklet-card-meta-stability meta))
         (diff (decklet-card-meta-difficulty meta))
         (stab-str (propertize (if stab (format "%.2f d" stab) "—")
                               'face 'font-lock-comment-face))
         (diff-str (propertize (if diff (format "%.2f" diff) "—")
                               'face 'font-lock-comment-face))
         (last-str (decklet-stats--format-time (decklet-card-meta-last-review meta)))
         (due-str (decklet-stats--format-time (decklet-card-meta-due meta)))
         (reviews-str (if (> voided-count 0)
                          (format "%d effective (%d voided)" rating-count voided-count)
                        (format "%d effective" rating-count))))
    (insert
     (format "%-12s%s\n" "Card ID:"
             (propertize (format "%s" (decklet-card-meta-card-id meta)) 'face 'shadow))
     (format "%-12s%s\n" "Word:"
             (propertize word 'face '(decklet-color-word bold)))
     (format "%-12s%s\n" "State:"
             (propertize (decklet-state->string state) 'face state-face))
     (format "%-12s%s    Difficulty: %s\n" "Stability:" stab-str diff-str)
     (format "%-12s%s\n" "Last:"
             (propertize last-str 'face 'font-lock-comment-face))
     (format "%-12s%s\n" "Due:"
             (propertize due-str 'face 'font-lock-comment-face))
     (format "%-12s%s\n" "Reviews:" reviews-str))))

(defun decklet-stats--insert-history (ratings)
  "Insert the grade timeline and per-review history table for RATINGS."
  (let* ((max-stab (float (seq-max (mapcar (lambda (ev) (plist-get ev :post_stability))
                                           ratings))))
         (stab-cells (mapcar (lambda (ev)
                               (format "%5.2f→%5.2f"
                                       (or (plist-get ev :pre_stability) 0)
                                       (plist-get ev :post_stability)))
                             ratings))
         (stab-width (seq-max (cons (length "S (pre→post)")
                                    (mapcar #'length stab-cells))))
         (header (format "%-3s %-16s %-5s %-7s %s %-13s %s"
                         "#" "When" "Grade" "Δdays"
                         (string-pad "S (pre→post)" stab-width)
                         "D (pre→post)" "Stability"))
         (rule-len (+ (- (length header) (length "Stability"))
                      (max (length "Stability") decklet-stats-bar-width))))
    ;; Compact grade strip
    (insert "Grades: "
            (mapconcat (lambda (ev) (decklet-stats--grade-cell (plist-get ev :grade)))
                       ratings "")
            "\n\n")
    ;; Table header and rule
    (insert (propertize header 'face 'bold) "\n"
            (propertize (make-string rule-len ?─) 'face 'shadow) "\n")
    ;; One row per effective review
    (let ((index 0))
      (dolist (ev ratings)
        (setq index (1+ index))
        (let* ((when-str (decklet-stats--format-time (plist-get ev :t)))
               (grade-str (decklet-stats--grade-cell (plist-get ev :grade)))
               (delta-str (format "%.1f" (plist-get ev :elapsed_days)))
               (stab-str (string-pad (pop stab-cells) stab-width))
               (diff-str (format "%4.2f→%4.2f"
                                 (or (plist-get ev :pre_difficulty) 0)
                                 (plist-get ev :post_difficulty)))
               (bar (decklet-stats--bar (plist-get ev :post_stability)
                                        max-stab decklet-stats-bar-width)))
          (insert (format "%-3d %-16s %-5s %-7s %s %-13s %s\n"
                          index
                          (propertize when-str 'face 'font-lock-comment-face)
                          grade-str
                          delta-str
                          (propertize stab-str 'face 'font-lock-comment-face)
                          (propertize diff-str 'face 'font-lock-comment-face)
                          (propertize bar 'face 'decklet-stats-bar-face))))))))

;;; Review heatmap

(defun decklet-stats--date-offset (time days)
  "Return noon on the local calendar date DAYS after TIME's date.
Stepping by calendar date avoids the 1-hour drift across DST changes."
  (let ((dt (decode-time time)))
    (encode-time (list 0 0 12 (+ (decoded-time-day dt) days)
                       (decoded-time-month dt) (decoded-time-year dt)
                       nil -1 nil))))

(defun decklet-stats--heatmap-grid (end-time weeks counts)
  "Build the heatmap grid of WEEKS columns ending at END-TIME.
COUNTS maps dates to review counts.  Return 7 rows starting at
`calendar-week-start-day'.  Each cell is (DATE . COUNT), or nil for
days after today."
  (let* ((week-start (or (bound-and-true-p calendar-week-start-day) 0))
         (days-into-week (mod (- (decoded-time-weekday (decode-time end-time))
                                 week-start)
                              7))
         (span-days (+ (* 7 (1- weeks)) days-into-week))
         (first-day (decklet-stats--date-offset end-time (- span-days)))
         (today (format-time-string "%Y-%m-%d" end-time))
         (rows (make-vector 7 nil)))
    (dotimes (col weeks)
      (dotimes (wd 7)
        (let* ((date (decklet-stats--date-offset first-day (+ (* 7 col) wd)))
               (key (format-time-string "%Y-%m-%d" date))
               (cell (unless (string< today key)
                       (cons key (gethash key counts 0)))))
          (push cell (aref rows wd)))))
    (mapcar #'nreverse rows)))

(defun decklet-stats--heatmap-cell (count)
  "Return (GLYPH . FACE) for a heatmap day with COUNT reviews."
  (pcase-let ((`(,low ,mid ,high) decklet-stats-heatmap-thresholds))
    (cond
     ((= count 0) '(?· . shadow))
     ((< count low) '(?░ . decklet-stats-bar-face))
     ((< count mid) '(?▒ . decklet-stats-bar-face))
     ((< count high) '(?▓ . decklet-stats-bar-face))
     (t '(?█ . decklet-stats-bar-face)))))

(defun decklet-stats--heatmap-month-header (rows)
  "Return the month labels aligned over heatmap grid ROWS."
  (let* ((months ["Jan" "Feb" "Mar" "Apr" "May" "Jun"
                  "Jul" "Aug" "Sep" "Oct" "Nov" "Dec"])
         (ncols (length (car rows)))
         (line (make-string (+ 4 ncols 3) ?\s))
         (prev-month nil)
         (next-free 0))
    (dotimes (col ncols)
      ;; Column 0 uses the week's first date.  Later columns use its last date
      ;; so each month label sits over the week containing the 1st.
      (let* ((dates (delq nil (mapcar (lambda (row) (car (nth col row))) rows)))
             (date (if (= col 0) (car dates) (car (last dates))))
             (month (and date (string-to-number (substring date 5 7)))))
        (when (and month (not (eql month prev-month)) (>= col next-free))
          (store-substring line (+ 4 col) (aref months (1- month)))
          ;; Leave 3 chars for the month name plus 1 space before the next label.
          (setq next-free (+ col 4)))
        (setq prev-month month)))
    (string-trim-right line)))

(defun decklet-stats--heatmap-legend ()
  "Return the legend string matching `decklet-stats-heatmap-thresholds'."
  (pcase-let ((`(,low ,mid ,high) decklet-stats-heatmap-thresholds))
    (cl-flet ((item (glyph face label)
                (concat (propertize glyph 'face face) " " label))
              (range (lo hi)
                (if (<= hi (1+ lo))
                    (number-to-string lo)
                  (format "%d-%d" lo (1- hi)))))
      (string-join
       (list (item "·" 'shadow "0")
             (item "░" 'decklet-stats-bar-face (range 1 low))
             (item "▒" 'decklet-stats-bar-face (range low mid))
             (item "▓" 'decklet-stats-bar-face (range mid high))
             (item "█" 'decklet-stats-bar-face (format "%d+" high)))
       "  "))))

(defun decklet-stats--insert-heatmap-cell (cell)
  "Insert one heatmap CELL, where CELL is (DATE . COUNT) or nil."
  (if (null cell)
      (insert " ")
    (pcase-let* ((`(,date . ,count) cell)
                 (`(,glyph . ,face) (decklet-stats--heatmap-cell count))
                 (tip (format "%s — %d review%s"
                              date count (if (= count 1) "" "s"))))
      (insert (propertize (string glyph) 'face face 'help-echo tip)))))

(defun decklet-stats--render-heatmap (events weeks)
  "Render the global heatmap from EVENTS spanning WEEKS columns."
  (let* ((counts (decklet-stats--review-counts-by-date events))
         (end-time (decklet-day-start-time))
         (rows (decklet-stats--heatmap-grid end-time weeks counts))
         (week-start (or (bound-and-true-p calendar-week-start-day) 0))
         (weekdays ["Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat"])
         (total-reviews 0)
         (active-days 0)
         (peak-count 0)
         (peak-date nil))
    ;; Title and month header
    (insert (propertize "Decklet review heatmap\n" 'face 'outline-1)
            (format "Last %d week%s ending %s\n\n"
                    weeks (if (= weeks 1) "" "s")
                    (format-time-string "%Y-%m-%d" end-time))
            (decklet-stats--heatmap-month-header rows) "\n")

    ;; 7 weekday rows
    (let ((row-idx 0))
      (dolist (row rows)
        (insert (aref weekdays (mod (+ week-start row-idx) 7)) " ")
        (dolist (cell row)
          (decklet-stats--insert-heatmap-cell cell))
        (insert "\n")
        (setq row-idx (1+ row-idx))))

    ;; Totals and legend (scoped to the displayed window)
    (dolist (row rows)
      (dolist (cell row)
        (when cell
          (pcase-let ((`(,date . ,count) cell))
            (when (> count 0)
              (setq total-reviews (+ total-reviews count)
                    active-days (1+ active-days))
              (when (> count peak-count)
                (setq peak-count count peak-date date)))))))
    (insert "\n"
            (format "Total: %d review%s across %d active day%s"
                    total-reviews (if (= total-reviews 1) "" "s")
                    active-days (if (= active-days 1) "" "s"))
            (if peak-date
                (format ".  Peak: %d on %s.\n" peak-count peak-date)
              ".\n")
            "Legend:  " (decklet-stats--heatmap-legend) "\n")))

;;; Popup buffer and commands

(define-derived-mode decklet-stats-view-mode special-mode "Decklet-Stats"
  "Major mode for Decklet stats popup buffers."
  (setq-local truncate-lines t
              quit-window-kill-buffer t))

(defun decklet-stats--show-buffer (name revert-fn render-fn)
  "Render stats into buffer NAME with RENDER-FN and pop to it.
REVERT-FN is called on `revert-buffer'."
  (let ((buffer (get-buffer-create name)))
    (with-current-buffer buffer
      (decklet-stats-view-mode)
      (setq-local revert-buffer-function
                  (lambda (_ignore-auto _noconfirm) (funcall revert-fn)))
      (let ((inhibit-read-only t))
        (erase-buffer)
        (funcall render-fn)
        (goto-char (point-min))))
    (pop-to-buffer buffer)))

;;;###autoload
(defun decklet-stats-show (&optional word)
  "Show a review-history popup for WORD.
Interactively, resolve WORD via `decklet-prompt-word'."
  (interactive (list (decklet-prompt-word "Stats for word: ")))
  (decklet-with-db
    (let ((card-id (decklet-get-card-id-by-word word)))
      (unless card-id
        (user-error "No Decklet card for \"%s\"" word))
      (pcase-let* ((meta (decklet-get-card-meta card-id))
                   (events (decklet-stats--read-log card-id))
                   (`(,ratings . ,voided-count)
                    (decklet-stats--effective-ratings events card-id)))
        (decklet-stats--show-buffer
         "*Decklet Stats*"
         (lambda () (decklet-stats-show word))
         (lambda ()
           (decklet-stats--insert-summary word meta (length ratings) voided-count)
           (insert "\n")
           (if ratings
               (decklet-stats--insert-history ratings)
             (insert "No review history yet.\n"))))))))

;;;###autoload
(defun decklet-stats-heatmap (&optional weeks)
  "Show a calendar heatmap of review activity across the deck.
WEEKS defaults to `decklet-stats-heatmap-weeks'.  A numeric prefix
argument overrides."
  (interactive (list (when current-prefix-arg
                       (prefix-numeric-value current-prefix-arg))))
  (let ((weeks (max 1 (or weeks decklet-stats-heatmap-weeks)))
        (events (decklet-stats--read-log)))
    (decklet-stats--show-buffer
     "*Decklet Heatmap*"
     (lambda () (decklet-stats-heatmap weeks))
     (lambda () (decklet-stats--render-heatmap events weeks)))))

;;; Minor mode

(defvar-keymap decklet-stats-mode-map
  "S" #'decklet-stats-show
  "C-c H" #'decklet-stats-heatmap)

;;;###autoload
(define-minor-mode decklet-stats-mode
  "Bind `S' to `decklet-stats-show' and `C-c H' to `decklet-stats-heatmap'.
Enable it from `decklet-review-mode-hook' and `decklet-edit-mode-hook'."
  :keymap decklet-stats-mode-map)

(provide 'decklet-stats)

;;; decklet-stats.el ends here
