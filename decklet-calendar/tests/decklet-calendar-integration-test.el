;;; decklet-calendar-integration-test.el --- decklet-calendar against the real core -*- lexical-binding: t; -*-

;;; Commentary:

;; Exercises `decklet-calendar--due-counts-by-date' against the real
;; Decklet SQLite schema, rollover rules, and archive semantics.

;;; Code:

(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-calendar)

(defun decklet-calendar-test--cal-date (time)
  "Return the (MONTH DAY YEAR) calendar date for TIME."
  (let ((decoded (decode-time time)))
    (list (decoded-time-month decoded)
          (decoded-time-day decoded)
          (decoded-time-year decoded))))

(defun decklet-calendar-test--local-time (base-time day-offset hour)
  "Return local time HOUR:00 on BASE-TIME's calendar date plus DAY-OFFSET."
  (let ((dt (decode-time base-time)))
    (encode-time (list 0 0 hour
                       (+ (decoded-time-day dt) day-offset)
                       (decoded-time-month dt)
                       (decoded-time-year dt)
                       nil -1 nil))))

(ert-deftest decklet-calendar-integration/groups-due-and-overdue-cards ()
  "Overdue cards fold into today, and future cards bucket by review day."
  (decklet-test--with-temp-db
    (let* ((decklet-day-rollover-hour 4)
           (now (current-time))
           (day-start (decklet-day-start-time now))
           (today (decklet-calendar-test--cal-date day-start))
           (day-plus-1 (decklet-calendar-test--cal-date
                        (decklet-calendar-test--local-time day-start 1 12)))
           (day-plus-2-pre-rollover
            (decklet-calendar-test--local-time day-start 2 2))
           (day-plus-2 (decklet-calendar-test--cal-date
                        (decklet-calendar-test--local-time day-start 2 12)))
           (ts-added (decklet-test--ts (time-subtract now (seconds-to-time 7200))))
           (ts-last (decklet-test--ts (time-subtract now (seconds-to-time 1800))))
           (decklet-calendar-days-ahead 10)
           (archived
            (decklet-test--add-card-meta
             "archived-card" :added-date ts-added :last-review ts-last
             :due (decklet-test--ts (time-add day-start (seconds-to-time 3600))))))
      (decklet-archive-card archived)
      (decklet-add-card "new-unreviewed")
      (decklet-test--add-card-meta
       "overdue-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (time-subtract day-start (seconds-to-time 60))))
      (decklet-test--add-card-meta
       "today-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (time-add day-start (seconds-to-time 3600))))
      ;; 02:00 local on day+2 is before the 04:00 rollover, so it buckets into day+1.
      (decklet-test--add-card-meta
       "pre-rollover-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts day-plus-2-pre-rollover))
      (decklet-test--add-card-meta
       "future-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (decklet-calendar-test--local-time day-start 2 5)))
      (decklet-test--add-card-meta
       "past-cutoff-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (decklet-calendar-test--local-time day-start 30 12)))
      (let ((counts (decklet-calendar--due-counts-by-date)))
        (should (= 2 (gethash today counts)))
        (should (= 1 (gethash day-plus-1 counts)))
        (should (= 1 (gethash day-plus-2 counts)))
        (should (= 3 (hash-table-count counts)))))))

(ert-deftest decklet-calendar-integration/cutoff-stays-at-rollover-across-dst ()
  "Adding calendar days keeps the cutoff at `decklet-day-rollover-hour' across DST."
  (let ((old-tz (getenv "TZ")))
    (unwind-protect
        (progn
          (setenv "TZ" "America/Los_Angeles")
          (let* ((before-dst (encode-time '(0 0 4 1 3 2026 nil -1 nil)))
                 (cutoff (decklet-calendar--add-days before-dst 10))
                 (dt (decode-time cutoff)))
            (should (= 11 (decoded-time-day dt)))
            (should (= 4 (decoded-time-hour dt)))))
      (setenv "TZ" old-tz))))

(ert-deftest decklet-calendar-integration/non-interactive-mark-tolerates-missing-db-and-errors ()
  "Hook calls do not create a DB or abort calendar on pre-connect errors."
  (decklet-test--with-temp-db
    (let ((cal-buf (get-buffer-create calendar-buffer)))
      (unwind-protect
          (progn
            ;; Missing DB is skipped without creating one.
            (decklet-calendar-mark-due-dates)
            (should-not (file-exists-p (decklet-db-file)))
            ;; Pre-connect refusal does not signal out of the hook.
            (decklet-with-db (decklet-add-card "lucid"))
            (let ((decklet-db-pre-connect-hook
                   (list (lambda () (user-error "iCloud busy")))))
              (decklet-calendar-mark-due-dates)))
        (when (buffer-live-p cal-buf)
          (kill-buffer cal-buf))))))

(provide 'decklet-calendar-integration-test)
;;; decklet-calendar-integration-test.el ends here
