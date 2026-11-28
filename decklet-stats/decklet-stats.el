;;; decklet-stats.el --- Per-word review history visualizer for Decklet -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "30.1") (decklet "0.1.0"))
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
;;
;; History follows the card id, so it survives renames, and voided
;; ratings are left out.  Lines that cannot belong to the card are
;; skipped before JSON parsing, which keeps large logs fast.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(require 'decklet)

(defgroup decklet-stats nil
  "Per-word review history visualizer for Decklet."
  :group 'decklet)

(defcustom decklet-stats-bar-width 20
  "Width in columns of the horizontal stability bar in the history table."
  :type 'integer
  :group 'decklet-stats)

(defconst decklet-stats--buffer-name "*Decklet Stats*")

(defface decklet-stats-title-face
  '((t :inherit outline-1))
  "Face for the stats buffer title."
  :group 'decklet-stats)

(defface decklet-stats-label-face
  '((t :inherit default))
  "Face for field labels.
Plain text by default, so labels stay quieter than the values they
introduce."
  :group 'decklet-stats)

(defface decklet-stats-word-face
  '((t :inherit decklet-color-word :weight bold))
  "Face for the card word in the title."
  :group 'decklet-stats)

;; It's convenient to borrow faces from decklet-edit.

(defface decklet-stats-state-new-face
  '((t :inherit decklet-edit-state-new-face))
  "Face for the new-card state label."
  :group 'decklet-stats)

(defface decklet-stats-state-learning-face
  '((t :inherit decklet-edit-state-learning-face))
  "Face for the learning-card state label."
  :group 'decklet-stats)

(defface decklet-stats-state-review-face
  '((t :inherit decklet-edit-state-review-face))
  "Face for the review-card state label."
  :group 'decklet-stats)

(defface decklet-stats-stability-face
  '((t :inherit decklet-edit-metadata-face))
  "Face for stability values."
  :group 'decklet-stats)

(defface decklet-stats-difficulty-face
  '((t :inherit decklet-edit-metadata-face))
  "Face for difficulty values."
  :group 'decklet-stats)

(defface decklet-stats-last-review-face
  '((t :inherit decklet-edit-metadata-face))
  "Face for last-review timestamps (card `Last:' and per-rating times)."
  :group 'decklet-stats)

(defface decklet-stats-due-face
  '((t :inherit decklet-edit-metadata-face))
  "Face for due timestamps."
  :group 'decklet-stats)

(defface decklet-stats-card-id-face
  '((t :inherit shadow))
  "Face for the card id, which is shown for reference."
  :group 'decklet-stats)

(defface decklet-stats-section-face
  '((t :weight bold))
  "Face for section headers and the table column header.
Bold-only, no color, so headers stand out structurally without
fighting the value colors below them."
  :group 'decklet-stats)

(defface decklet-stats-bar-face
  '((t :inherit ansi-color-green :background reset))
  "Face for horizontal stability bars in the history table."
  :group 'decklet-stats)

(defface decklet-stats-grade-1-face
  '((t :inherit ansi-color-magenta :background reset))
  "Face for FSRS grade 1 (Again) in the stats popup.
Only the foreground is inherited from `ansi-color-magenta' so the
grade digits track the user's terminal palette without picking up
unrelated attributes."
  :group 'decklet-stats)

(defface decklet-stats-grade-2-face
  '((t :inherit ansi-color-red :background reset))
  "Face for FSRS grade 2 (Hard) in the stats popup.
Only the foreground is inherited from `ansi-color-red'."
  :group 'decklet-stats)

(defface decklet-stats-grade-3-face
  '((t :inherit ansi-color-yellow :background reset))
  "Face for FSRS grade 3 (Good) in the stats popup.
Only the foreground is inherited from `ansi-color-yellow'."
  :group 'decklet-stats)

(defface decklet-stats-grade-4-face
  '((t :inherit ansi-color-green :background reset))
  "Face for FSRS grade 4 (Easy) in the stats popup.
Only the foreground is inherited from `ansi-color-green'."
  :group 'decklet-stats)

;; Log reading

(defun decklet-stats--read-log (&optional card-id)
  "Parse the review log file into a list of plists, oldest first.
When CARD-ID is non-nil, read only the lines that mention the card or
are void events, since a void can target any card.  The result may
still hold other events, so callers filter by kind and card.  Return
nil when the file is missing or unreadable; skip malformed lines."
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
              ;; Skip lines that cannot match before paying for a parse.
              ;; Callers still check each event's kind and card.
              (when (seq-some (lambda (n) (string-search n line)) needles)
                (condition-case nil
                    (push (json-parse-string line :object-type 'plist
                                             :null-object nil)
                          events)
                  (error nil))))
            (forward-line 1)))
      (file-error nil))
    (nreverse events)))

(defun decklet-stats--voided-ids (events)
  "Return a hash table of record-ids that some void in EVENTS targets.
Shared by consumers that need to skip voided rated records."
  (let ((voided (make-hash-table :test 'eql)))
    (dolist (ev events)
      (when (equal (plist-get ev :kind) "void")
        (puthash (plist-get ev :voids) t voided)))
    voided))

(defun decklet-stats--effective-ratings (events card-id)
  "Return (RATINGS . VOIDED-COUNT) for CARD-ID from EVENTS, oldest first.
RATINGS is the list of rated events for CARD-ID with any voided
records removed; VOIDED-COUNT is how many of CARD-ID's rated
records were voided."
  (let ((voided (decklet-stats--voided-ids events))
        (rated nil)
        (voided-count 0))
    (dolist (ev events)
      (when (and (equal (plist-get ev :kind) "rated")
                 (equal (plist-get ev :card_id) card-id))
        (if (gethash (plist-get ev :id) voided)
            (cl-incf voided-count)
          (push ev rated))))
    (cons (nreverse rated) voided-count)))

;; Bar helper

(defconst decklet-stats--bar-eighths
  ["" "▏" "▎" "▍" "▌" "▋" "▊" "▉"]
  "Sub-character horizontal block glyphs for 0..7 eighths of a column.")

(defun decklet-stats--bar (value max-value width)
  "Render VALUE relative to MAX-VALUE as a horizontal bar up to WIDTH cols.
Uses Unicode eighth-block characters for 8x horizontal resolution.
Positive values below half an eighth still show a hairline bar."
  (if (or (<= width 0) (<= max-value 0) (<= value 0))
      ""
    (let* ((ratio (min 1.0 (/ (float value) max-value)))
           (eighths (max 1 (round (* width 8 ratio))))
           (full (/ eighths 8))
           (rem (% eighths 8)))
      (concat (make-string full ?█)
              (aref decklet-stats--bar-eighths rem)))))

;; Rendering

(defun decklet-stats--format-time (s)
  "Format timestamp S as YYYY-MM-DD HH:MM, or \"—\" when S is nil."
  (if s
      (format-time-string "%Y-%m-%d %H:%M" (date-to-time s))
    "—"))

(defun decklet-stats--grade-cell (grade)
  "Return GRADE rendered with its semantic face."
  (propertize (format "%d" grade)
              'face (pcase grade
                      (1 'decklet-stats-grade-1-face)
                      (2 'decklet-stats-grade-2-face)
                      (3 'decklet-stats-grade-3-face)
                      (4 'decklet-stats-grade-4-face))))

(defun decklet-stats--field (label value)
  "Insert a `LABEL: VALUE' line with semantic faces."
  (insert (propertize (format "%-12s" label) 'face 'decklet-stats-label-face))
  (insert value "\n"))

(defun decklet-stats--render (word meta ratings voided-count)
  "Render the stats buffer for WORD/META using RATINGS and VOIDED-COUNT."
  (let* ((stab-series (mapcar (lambda (ev)
                                (plist-get ev :post_stability))
                              ratings))
         (effective-state (decklet-card-meta-effective-state meta))
         (state-text (decklet-fsrs-state-string effective-state))
         (state-face (pcase effective-state
                       (:new 'decklet-stats-state-new-face)
                       (:review 'decklet-stats-state-review-face)
                       (_ 'decklet-stats-state-learning-face))) ; :learning or :relearning
         (inhibit-read-only t))
    (erase-buffer)
    (decklet-stats--field
     "Card ID:" (propertize (format "%s" (decklet-card-meta-card-id meta))
                            'face 'decklet-stats-card-id-face))
    (decklet-stats--field
     "Word:" (propertize word 'face 'decklet-stats-word-face))
    (decklet-stats--field
     "State:" (propertize state-text 'face state-face))
    (decklet-stats--field
     "Stability:" (format "%s d    %s %s"
                          (if-let* ((s (decklet-card-meta-stability meta)))
                              (propertize (format "%.2f" s)
                                          'face 'decklet-stats-stability-face)
                            "—")
                          (propertize "Difficulty:" 'face 'decklet-stats-label-face)
                          (if-let* ((d (decklet-card-meta-difficulty meta)))
                              (propertize (format "%.2f" d)
                                          'face 'decklet-stats-difficulty-face)
                            "—")))
    (decklet-stats--field
     "Last:" (propertize (decklet-stats--format-time
                          (decklet-card-meta-last-review meta))
                         'face 'decklet-stats-last-review-face))
    (decklet-stats--field
     "Due:" (propertize (decklet-stats--format-time
                         (decklet-card-meta-due meta))
                        'face 'decklet-stats-due-face))
    (decklet-stats--field
     "Reviews:" (concat (format "%d effective" (length ratings))
                        (if (> voided-count 0)
                            (format " (%d voided)" voided-count)
                          "")))
    (insert "\n")
    (if (null ratings)
        (insert "No review history yet.\n")
      (let* ((max-stab (float (apply #'max (mapcar (lambda (s) (or s 0.0))
                                                   stab-series))))
             (bar-width (max 0 decklet-stats-bar-width)))
        (insert (propertize "Grades: " 'face 'decklet-stats-label-face))
        ;; Grades are single digits, so they read as a compact timeline.
        (insert (mapconcat (lambda (ev)
                             (decklet-stats--grade-cell (plist-get ev :grade)))
                           ratings "")
                "\n\n")
        (let* ((header (format "%-3s %-17s %-5s %-7s %-13s %-13s %s"
                               "#" "When" "Grade" "Δdays"
                               "S (pre→post)" "D (pre→post)" "Stability"))
               (rule-len (+ (- (length header) (length "Stability"))
                            (max (length "Stability") bar-width))))
          (insert (propertize header 'face 'decklet-stats-section-face) "\n")
          (insert (make-string rule-len ?─) "\n"))
        (let ((i 0))
          (dolist (ev ratings)
            (cl-incf i)
            (let* ((post-s (or (plist-get ev :post_stability) 0.0))
                   (bar (decklet-stats--bar post-s max-stab bar-width)))
              (insert
               (format "%-3d %-17s %-5s %-7s %-13s %-13s %s\n"
                       i
                       (propertize (decklet-stats--format-time (plist-get ev :t))
                                   'face 'decklet-stats-last-review-face)
                       (decklet-stats--grade-cell (plist-get ev :grade))
                       (format "%.1f" (plist-get ev :elapsed_days))
                       (propertize
                        (format "%5.2f→%5.2f"
                                (or (plist-get ev :pre_stability) 0)
                                post-s)
                        'face 'decklet-stats-stability-face)
                       (propertize
                        (format "%4.2f→%4.2f"
                                (or (plist-get ev :pre_difficulty) 0)
                                (plist-get ev :post_difficulty))
                        'face 'decklet-stats-difficulty-face)
                       (propertize bar 'face 'decklet-stats-bar-face))))))))
    (goto-char (point-min))))

;; Popup buffer mode

(defvar-local decklet-stats--padding-overlay nil
  "Overlay at `point-min' holding top padding lines for vertical centering.")

(defun decklet-stats--content-dimensions ()
  "Return (MAX-WIDTH . LINE-COUNT) of the current stats buffer."
  (save-excursion
    (goto-char (point-min))
    (let ((max-width 0)
          (lines 0))
      (while (not (eobp))
        (let ((w (string-width
                  (buffer-substring-no-properties
                   (line-beginning-position) (line-end-position)))))
          (when (> w max-width)
            (setq max-width w)))
        (cl-incf lines)
        (forward-line 1))
      (cons max-width lines))))

(defun decklet-stats--center-window (&optional window)
  "Center the current stats buffer horizontally and vertically in WINDOW."
  (when (derived-mode-p 'decklet-stats-view-mode)
    (let ((win (or window (get-buffer-window (current-buffer) 'visible))))
      (when (window-live-p win)
        (pcase-let* ((`(,content-w . ,content-h)
                      (decklet-stats--content-dimensions))
                     (margins (window-margins win))
                     (total-w (+ (window-body-width win)
                                 (or (car margins) 0)
                                 (or (cdr margins) 0)))
                     (left (max 0 (min (/ (- total-w content-w) 2)
                                       (/ (- total-w 2) 2))))
                     (win-h (window-body-height win))
                     (top (max 0 (/ (- win-h content-h) 2)))
                     (pad (make-string top ?\n)))
          (setq-local left-margin-width left
                      right-margin-width left)
          (unless (equal margins (cons left left))
            (set-window-margins win left left))
          (unless (and decklet-stats--padding-overlay
                       (overlay-buffer decklet-stats--padding-overlay))
            (setq decklet-stats--padding-overlay
                  (make-overlay (point-min) (point-min))))
          (move-overlay decklet-stats--padding-overlay (point-min) (point-min))
          (unless (equal (overlay-get decklet-stats--padding-overlay 'before-string)
                         pad)
            (overlay-put decklet-stats--padding-overlay 'before-string pad)))))))

(defun decklet-stats--on-window-size-change (frame)
  "Re-center visible `decklet-stats-view-mode' windows on FRAME."
  (walk-windows
   (lambda (win)
     (with-current-buffer (window-buffer win)
       (when (derived-mode-p 'decklet-stats-view-mode)
         (decklet-stats--center-window win))))
   'no-minibuf frame))

(defvar-keymap decklet-stats-view-mode-map
  :doc "Keymap for `decklet-stats-view-mode'."
  :parent special-mode-map
  "q" #'kill-buffer-and-window)

(define-derived-mode decklet-stats-view-mode special-mode "Decklet-Stats"
  "Major mode for the Decklet Stats popup buffer."
  (setq-local truncate-lines t
              fringes-outside-margins t)
  (add-hook 'window-configuration-change-hook
            #'decklet-stats--center-window nil t)
  (add-hook 'text-scale-mode-hook
            #'decklet-stats--center-window nil t)
  (add-hook 'window-size-change-functions
            #'decklet-stats--on-window-size-change))

;; Entry point

;;;###autoload
(defun decklet-stats-show (&optional word)
  "Show a review-history popup for WORD.
Interactively, resolve WORD via `decklet-prompt-word' so the
command works from review, edit, or anywhere by prompting.
Selects the popup window so `q' immediately kills the buffer."
  (interactive (list (decklet-prompt-word "Stats for word: ")))
  (decklet-with-db
    (let ((card-id (decklet-get-card-id-by-word word)))
      (unless card-id
        (user-error "Decklet stats: no card for %S" word))
      (let* ((meta (decklet-get-card-meta card-id))
             (events (decklet-stats--read-log card-id))
             (result (decklet-stats--effective-ratings events card-id))
             (buffer (get-buffer-create decklet-stats--buffer-name)))
        (with-current-buffer buffer
          (decklet-stats-view-mode)
          (decklet-stats--render word meta (car result) (cdr result)))
        (let ((win (pop-to-buffer buffer)))
          (with-current-buffer buffer
            (decklet-stats--center-window win)))))))

;; Heatmap

(defcustom decklet-stats-heatmap-weeks 52
  "Number of weeks shown by `decklet-stats-heatmap'."
  :type 'integer
  :group 'decklet-stats)

(defcustom decklet-stats-heatmap-thresholds '(50 100 150)
  "Three ascending review counts that set the heatmap shades.
A day below the first gets ░, below the second ▒, below the third
▓, and anything more █.  A day with no reviews shows a gray ·."
  :type '(list (integer :tag "low   <")
               (integer :tag "mid   <")
               (integer :tag "high  <"))
  :group 'decklet-stats)

(defconst decklet-stats--heatmap-buffer-name "*Decklet Heatmap*")

(defface decklet-stats-heatmap-zero-face
  '((t :inherit shadow))
  "Face for heatmap cells on days with no reviews."
  :group 'decklet-stats)

(defface decklet-stats-heatmap-bar-face
  '((t :inherit ansi-color-green :background reset))
  "Face for heatmap cells on days with reviews.
The shade of the block glyph shows how many."
  :group 'decklet-stats)

(defconst decklet-stats--heatmap-cells
  '((:zero ?· . decklet-stats-heatmap-zero-face)
    (:low  ?░ . decklet-stats-heatmap-bar-face)
    (:mid  ?▒ . decklet-stats-heatmap-bar-face)
    (:high ?▓ . decklet-stats-heatmap-bar-face)
    (:max  ?█ . decklet-stats-heatmap-bar-face))
  "Per-bucket glyph and face, entry shape `(KEY GLYPH . FACE)'.
Activity glyphs are the shade-block family (`░▒▓█') under a
single green face; `·' under the shadow face marks zero-review
days so they read as distinct from light activity.")

(defun decklet-stats--reviews-by-date (events)
  "Return a hash of date-string to count for effective rated EVENTS.
Voided ratings are skipped to match `decklet-stats--effective-ratings'."
  (let ((voided (decklet-stats--voided-ids events))
        (counts (make-hash-table :test 'equal)))
    (dolist (ev events)
      (when (and (equal (plist-get ev :kind) "rated")
                 (not (gethash (plist-get ev :id) voided)))
        ;; Count by review day, so late-night reviews land on the day
        ;; scheduling assigns them to.
        (let ((key (format-time-string
                    "%Y-%m-%d"
                    (decklet-day-start-time (date-to-time (plist-get ev :t))))))
          (cl-incf (gethash key counts 0)))))
    counts))

(defun decklet-stats--heatmap-bucket (count)
  "Return the bucket keyword for COUNT.
Zero is its own bucket so no-review days read as gray; non-zero
days split by `decklet-stats-heatmap-thresholds'."
  (let ((thresholds decklet-stats-heatmap-thresholds))
    (cond
     ((= count 0) :zero)
     ((< count (nth 0 thresholds)) :low)
     ((< count (nth 1 thresholds)) :mid)
     ((< count (nth 2 thresholds)) :high)
     (t :max))))

(defun decklet-stats--date-offset (time days)
  "Return noon on the local calendar date DAYS after TIME's date.
Grid cells are calendar dates, so they step by date.  A fixed
86400-second step drifts an hour at each DST change, which pushed
every cell before the change onto the previous date."
  (pcase-let ((`(,_ ,_ ,_ ,day ,month ,year . ,_) (decode-time time)))
    (encode-time (list 0 0 12 (+ day days) month year nil -1 nil))))

(defun decklet-stats--heatmap-first-day (end-time weeks)
  "Return the first grid day of a heatmap ending at END-TIME.
The grid spans WEEKS columns, the last of which holds END-TIME."
  (let ((weekday (mod (- (string-to-number (format-time-string "%w" end-time))
                         (or (bound-and-true-p calendar-week-start-day) 0))
                      7)))
    (decklet-stats--date-offset end-time (- (+ weekday (* 7 (- weeks 1)))))))

(defun decklet-stats--heatmap-grid (end-time weeks counts)
  "Build the heatmap grid of WEEKS columns ending at END-TIME.
COUNTS maps dates to review counts.  Return 7 rows starting at
`calendar-week-start-day'.  Each cell is (DATE . COUNT), or nil for
days after today."
  (let* ((first-day (decklet-stats--heatmap-first-day end-time weeks))
         (today (format-time-string "%Y-%m-%d" end-time))
         (rows (make-vector 7 nil)))
    (dotimes (col weeks)
      (dotimes (wd 7)
        (let ((key (format-time-string
                    "%Y-%m-%d"
                    (decklet-stats--date-offset first-day (+ (* 7 col) wd)))))
          (push (unless (string< today key)
                  (cons key (gethash key counts 0)))
                (aref rows wd)))))
    (mapcar #'nreverse (append rows nil))))

(defun decklet-stats--heatmap-month-header (end-time weeks prefix-width)
  "Return the month labels above the heatmap grid.
END-TIME and WEEKS define the grid, and PREFIX-WIDTH is the width
of the row labels.  Each month is labeled above the column holding
its 1st."
  (let* ((first-day (decklet-stats--heatmap-first-day end-time weeks))
         ;; Over-allocate by the label width so a month starting in the
         ;; last column can still print its 3 chars; the extra is
         ;; trimmed back below.
         (row (make-string (+ weeks 3) ?\s))
         (prev-month nil)
         ;; Next column where a fresh label is allowed, so consecutive
         ;; month labels don't overwrite each other when a month
         ;; occupies only 1-2 grid columns.
         (next-free 0)
         (total-days (* 7 weeks)))
    (dotimes (i total-days)
      (let* ((day-time (decklet-stats--date-offset first-day i))
             (month (format-time-string "%m" day-time))
             (col (/ i 7)))
        (when (and (not (equal month prev-month))
                   (>= col next-free))
          (let ((name (format-time-string "%b" day-time)))
            (dotimes (j (min 3 (length name)))
              (aset row (+ col j) (aref name j)))
            (setq next-free (+ col 3))))
        (setq prev-month month)))
    (concat (make-string prefix-width ?\s)
            (string-trim-right row))))

(defun decklet-stats--heatmap-weekday-labels ()
  "Return 7 weekday abbreviations aligned with the grid rows.
Honors `calendar-week-start-day' so the first label matches the
first grid row."
  (let ((start (or (bound-and-true-p calendar-week-start-day) 0))
        ;; 2024-01-07 is a Sunday in every timezone we care about.
        (sunday (date-to-time "2024-01-07T12:00:00Z")))
    (mapcar (lambda (i)
              (format-time-string
               "%a"
               (time-add sunday (days-to-time (mod (+ start i) 7)))))
            '(0 1 2 3 4 5 6))))

(defun decklet-stats--heatmap-range-label (bucket)
  "Return the count-range label string for BUCKET.
Derived from `decklet-stats-heatmap-thresholds' so the legend always
matches the active bucketing."
  (cl-destructuring-bind (t0 t1 t2) decklet-stats-heatmap-thresholds
    (cl-labels ((range (lo hi)
                  (if (= (1+ lo) hi)
                      (number-to-string lo)
                    (format "%d-%d" lo (1- hi)))))
      (pcase bucket
        (:zero "0")
        (:low  (range 1 t0))
        (:mid  (range t0 t1))
        (:high (range t1 t2))
        (:max  (format "%d+" t2))))))

(defun decklet-stats--render-heatmap (events weeks)
  "Render the global heatmap from EVENTS spanning WEEKS columns."
  (let* ((counts (decklet-stats--reviews-by-date events))
         (end-time (decklet-day-start-time))
         (rows (decklet-stats--heatmap-grid end-time weeks counts))
         (labels (decklet-stats--heatmap-weekday-labels))
         (label-width (apply #'max (mapcar #'length labels)))
         (prefix-width (+ label-width 1))
         (prefix-fmt (format "%%-%ds " label-width))
         (prefixes (mapcar (lambda (l) (format prefix-fmt l)) labels))
         (inhibit-read-only t))
    (erase-buffer)
    (insert (propertize "Decklet review heatmap\n"
                        'face 'decklet-stats-title-face))
    (insert (format "Last %d week%s ending %s\n\n"
                    weeks (if (= weeks 1) "" "s")
                    (format-time-string "%Y-%m-%d" end-time)))
    (insert (decklet-stats--heatmap-month-header
             end-time weeks prefix-width)
            "\n")
    (cl-loop for row in rows
             for prefix in prefixes
             do (insert prefix)
             (dolist (cell row)
               (insert
                (if (null cell)
                    " "
                  (pcase-let* ((`(,date . ,count) cell)
                               (`(,_ ,glyph . ,face)
                                (assq (decklet-stats--heatmap-bucket count)
                                      decklet-stats--heatmap-cells)))
                    (propertize (string glyph)
                                'face face
                                'help-echo (format "%s — %d review%s"
                                                   date count
                                                   (if (= count 1) "" "s")))))))
             (insert "\n"))
    (insert "\n")
    (let ((total 0) (active 0) (mx 0) (mx-date nil))
      (maphash (lambda (date count)
                 (cl-incf total count)
                 (cl-incf active)
                 (when (> count mx)
                   (setq mx count mx-date date)))
               counts)
      (insert (propertize "Total:" 'face 'decklet-stats-label-face)
              (format " %d review%s across %d active day%s"
                      total (if (= total 1) "" "s")
                      active (if (= active 1) "" "s"))
              (if mx-date
                  (format ".  Peak: %d on %s.\n" mx mx-date)
                ".\n")))
    (insert (propertize "Legend:" 'face 'decklet-stats-label-face)
            "  "
            (mapconcat (pcase-lambda (`(,bucket ,glyph . ,face))
                         (concat (propertize (string glyph) 'face face) " "
                                 (decklet-stats--heatmap-range-label bucket)))
                       decklet-stats--heatmap-cells "  ")
            "\n")
    (goto-char (point-min))))

;;;###autoload
(defun decklet-stats-heatmap (&optional weeks)
  "Show a calendar heatmap of review activity across the deck.
Counts every non-voided rated event in the review log, bucketed by
review day via `decklet-day-start-time'.  WEEKS defaults to
`decklet-stats-heatmap-weeks'; a numeric prefix argument overrides."
  (interactive (list (when current-prefix-arg
                       (prefix-numeric-value current-prefix-arg))))
  (let* ((weeks (max 1 (or weeks decklet-stats-heatmap-weeks)))
         (events (decklet-stats--read-log))
         (buffer (get-buffer-create decklet-stats--heatmap-buffer-name)))
    (with-current-buffer buffer
      (decklet-stats-view-mode)
      (decklet-stats--render-heatmap events weeks))
    (let ((win (pop-to-buffer buffer)))
      (with-current-buffer buffer
        (decklet-stats--center-window win)))))

;; Minor mode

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
