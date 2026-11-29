;;; decklet-calendar-integration-test.el --- decklet-calendar against core -*- lexical-binding: t; -*-

;;; Commentary:

;; Exercises `decklet-calendar' due-date aggregation against the real
;; Decklet core via `decklet-db-select'.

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

(ert-deftest decklet-calendar-integration/groups-due-and-overdue-cards ()
  "Overdue cards fold into today; future cards bucket by review day."
  (decklet-test--with-temp-db
    (let* ((now (current-time))
           (day-start (decklet-day-start-time now))
           (today (decklet-calendar-test--cal-date day-start))
           (in-two-days (time-add day-start (days-to-time 2)))
           (future-date (decklet-calendar-test--cal-date in-two-days))
           (ts-added (decklet-test--ts (time-subtract now (seconds-to-time 7200))))
           (ts-last (decklet-test--ts (time-subtract now (seconds-to-time 1800))))
           (decklet-calendar-days-ahead 10)
           (archived
            (decklet-test--add-card-meta
             "archived-card" :added-date ts-added :last-review ts-last
             :due (decklet-test--ts (time-add day-start (seconds-to-time 3600))))))
      (decklet-archive-card archived)
      (decklet--add-card "new-unreviewed")
      (decklet-test--add-card-meta
       "overdue-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (time-subtract day-start (seconds-to-time 60))))
      (decklet-test--add-card-meta
       "today-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (time-add day-start (seconds-to-time 3600))))
      (decklet-test--add-card-meta
       "future-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (time-add in-two-days (seconds-to-time 3600))))
      (decklet-test--add-card-meta
       "past-cutoff-card" :added-date ts-added :last-review ts-last
       :due (decklet-test--ts (time-add day-start (days-to-time 30))))
      (let ((counts (decklet-calendar--get-due-cards-by-date)))
        (should (= 2 (gethash today counts)))
        (should (= 1 (gethash future-date counts)))
        (should (= 2 (hash-table-count counts)))))))

(provide 'decklet-calendar-integration-test)
;;; decklet-calendar-integration-test.el ends here
