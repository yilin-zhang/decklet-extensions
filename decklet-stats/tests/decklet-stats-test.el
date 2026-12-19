;;; decklet-stats-test.el --- Tests for decklet-stats -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'decklet-stats)

;; -- Fixtures ----------------------------------------------------------------

(defun decklet-stats-test--rated (id card-id grade &optional ts)
  "Build a rated event plist for tests."
  (list :kind "rated" :id id :card_id card-id :t (or ts "2026-01-01T00:00:00Z")
        :grade grade :pre_stability 0 :post_stability (* 1.0 grade)
        :pre_difficulty 5 :post_difficulty 5 :elapsed_days 0))

(defun decklet-stats-test--void (target)
  (list :kind "void" :voids target :t "2026-01-01T00:00:00Z"))

(defun decklet-stats-test--ids (events card-id)
  "Return the rated event ids for CARD-ID after filtering."
  (mapcar (lambda (e) (plist-get e :id))
          (car (decklet-stats--effective-ratings events card-id))))

(defun decklet-stats-test--voided (events card-id)
  "Return the voided count for CARD-ID."
  (cdr (decklet-stats--effective-ratings events card-id)))

(defmacro decklet-stats-test--with-tz (tz &rest body)
  "Run BODY with the TZ environment variable set to TZ."
  (declare (indent 1))
  `(let ((old-tz (getenv "TZ")))
     (unwind-protect
         (progn (setenv "TZ" ,tz) ,@body)
       (setenv "TZ" old-tz))))

(defmacro decklet-stats-test--with-log (lines &rest body)
  "Bind `decklet-directory' to a temp dir with a review log of LINES, run BODY."
  (declare (indent 1))
  `(let ((dir (make-temp-file "decklet-stats-test-" t)))
     (unwind-protect
         (let ((decklet-directory dir))
           (with-temp-file (decklet-review-log-file)
             (dolist (line ,lines) (insert line "\n")))
           ,@body)
       (when (file-directory-p dir) (delete-directory dir t)))))

;; -- Effective ratings -------------------------------------------------------

(ert-deftest decklet-stats-test/effective-ratings ()
  "Ratings filter by card id, drop voided entries, count voids per card, ignore renames."
  (let ((events (list (list :kind "rename" :card_id 100
                            :old "foo" :new "bar" :t "2026-01-01T00:00:00Z")
                      (decklet-stats-test--rated 1 100 3)
                      (decklet-stats-test--rated 2 100 1)
                      (decklet-stats-test--void 2)
                      (decklet-stats-test--rated 3 200 4)
                      (decklet-stats-test--rated 4 200 1)
                      (decklet-stats-test--void 4)
                      (decklet-stats-test--rated 5 100 4))))
    (should (equal '(1 5) (decklet-stats-test--ids events 100)))
    (should (= 1 (decklet-stats-test--voided events 100)))
    (should (equal '(3) (decklet-stats-test--ids events 200)))
    (should (= 1 (decklet-stats-test--voided events 200)))
    (should (null (decklet-stats-test--ids events 999)))
    (should (= 0 (decklet-stats-test--voided events 999)))))

;; -- Reading the log ---------------------------------------------------------

(ert-deftest decklet-stats-test/read-log-skips-blank-and-malformed ()
  "Valid lines parse in order; blank and partial lines are skipped."
  (decklet-stats-test--with-log
      '("{\"kind\":\"rated\",\"id\":1,\"card_id\":100}"
        ""
        "this is not json"
        "{\"kind\":\"void\",\"voids\":1}"
        "{\"kind\":\"rated\",\"id\":2,\"card_id\":100")
    (let ((events (decklet-stats--read-log)))
      (should (equal '("rated" "void")
                     (mapcar (lambda (e) (plist-get e :kind)) events)))
      (should (equal 1 (plist-get (car events) :id))))))

(ert-deftest decklet-stats-test/read-log-for-card-keeps-its-voids ()
  "Reading one card's history still sees the voids of its ratings."
  (decklet-stats-test--with-log
      '("{\"kind\":\"rated\",\"id\":1,\"card_id\":100}"
        "{\"kind\":\"rated\",\"id\":2,\"card_id\":200}"
        "{\"kind\":\"void\",\"voids\":1}"
        "{\"kind\":\"rename\",\"card_id\":100,\"old\":\"a\",\"new\":\"b\"}")
    (let ((result (decklet-stats--effective-ratings
                   (decklet-stats--read-log 100) 100)))
      (should (null (car result)))
      (should (= 1 (cdr result))))))

;; -- Heatmap -----------------------------------------------------------------

(ert-deftest decklet-stats-test/reviews-by-date-follows-rollover ()
  "Reviews count toward the review day and exclude voided ratings."
  (decklet-stats-test--with-tz "UTC0"
    (let* ((decklet-day-rollover-hour 4)
           (events (list (decklet-stats-test--rated 1 100 3 "2026-04-10T10:00:00Z")
                         ;; 02:00 is before the 04:00 rollover, so it is
                         ;; still the review day of April 10.
                         (decklet-stats-test--rated 2 100 3 "2026-04-11T02:00:00Z")
                         (decklet-stats-test--rated 3 100 1 "2026-04-11T02:30:00Z")
                         (decklet-stats-test--void 3)
                         (decklet-stats-test--rated 4 200 3 "2026-04-11T09:00:00Z")))
           (counts (decklet-stats--review-counts-by-date events)))
      (should (= 2 (gethash "2026-04-10" counts)))
      (should (= 1 (gethash "2026-04-11" counts)))
      (should (= 2 (hash-table-count counts))))))

(ert-deftest decklet-stats-test/heatmap-grid-ends-today ()
  "Rows follow the week start; days after today in this week are empty."
  (decklet-stats-test--with-tz "UTC0"
    (let* ((decklet-day-rollover-hour 0)
           (calendar-week-start-day 0)
           ;; 2026-04-15 is a Wednesday, row 3 when Sunday is row 0.
           (end (decklet-day-start-time (date-to-time "2026-04-15T12:00:00Z")))
           (counts (make-hash-table :test 'equal)))
      (puthash "2026-04-15" 7 counts)
      (let ((rows (decklet-stats--heatmap-grid end 1 counts)))
        (should (= 7 (length rows)))
        (should (equal '("2026-04-12" . 0) (car (nth 0 rows))))
        (should (equal '("2026-04-15" . 7) (car (nth 3 rows))))
        (should (equal '(nil nil nil) (mapcar #'car (nthcdr 4 rows))))))))

(ert-deftest decklet-stats-test/heatmap-grid-steps-by-date-across-dst ()
  "Every grid cell is a distinct, consecutive date, even across DST."
  (decklet-stats-test--with-tz "America/Los_Angeles"
    (let* ((end (decklet-day-start-time
                 (encode-time '(0 0 12 23 10 2026 nil -1 nil))))
           (grid (decklet-stats--heatmap-grid
                  end 52 (make-hash-table :test 'equal)))
           (keys (delq nil (mapcar #'car (apply #'append grid)))))
      (should (= (length keys) (length (delete-dups (copy-sequence keys)))))
      ;; The day before spring-forward used to vanish.
      (should (member "2026-03-07" keys))
      (should (member "2026-10-23" keys))
      (should-not (member "2026-10-24" keys)))))

(ert-deftest decklet-stats-test/heatmap-totals-scope-to-window-and-legend-handles-low-one ()
  "Heatmap footer totals only count displayed weeks, and low=1 avoids inverted ranges."
  (decklet-stats-test--with-tz "UTC0"
    (let* ((decklet-day-rollover-hour 0)
           (calendar-week-start-day 0)
           (events (list (decklet-stats-test--rated 1 100 3 "2025-01-05T12:00:00Z")
                         (decklet-stats-test--rated 2 100 3 "2025-01-05T13:00:00Z")
                         (decklet-stats-test--rated 3 100 3 "2025-01-05T14:00:00Z")
                         (decklet-stats-test--rated 4 100 3 "2026-04-15T12:00:00Z"))))
      (cl-letf (((symbol-function 'decklet-day-start-time)
                 (lambda (&optional time)
                   (let ((tm (or time (date-to-time "2026-04-15T12:00:00Z"))))
                     (let ((dt (decode-time tm t)))
                       (encode-time (list 0 0 0 (decoded-time-day dt)
                                          (decoded-time-month dt)
                                          (decoded-time-year dt)
                                          nil nil t)))))))
        (let ((rendered (with-temp-buffer
                          (decklet-stats--render-heatmap events 2)
                          (buffer-string))))
          (should (string-match-p "Total: 1 review across 1 active day" rendered))
          (should (string-match-p "Peak: 1 on 2026-04-15" rendered))))))
  (let ((decklet-stats-heatmap-thresholds '(1 5 10)))
    (should-not (string-match-p "1-0" (decklet-stats--heatmap-legend)))))

(provide 'decklet-stats-test)

;;; decklet-stats-test.el ends here
