;;; decklet-switch-integration-test.el --- decklet-switch against the real core -*- lexical-binding: t; -*-

;;; Commentary:

;; Exercises `decklet-switch' against the real Decklet core: switching
;; between two decks isolates their databases and review logs, applies
;; and restores core scheduler options (dropping the cached FSRS
;; scheduler), and respects `decklet-session-active-p'.

;;; Code:

(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-switch)

(ert-deftest decklet-switch-integration/isolates-decks-and-restores-scheduler ()
  "Switching moves DB access to the new deck and restores scheduler options."
  (decklet-test--with-temp-db
    (let* ((root (make-temp-file "decklet-switch-int-" t))
           (dir-en (expand-file-name "en/" root))
           (dir-ja (expand-file-name "ja/" root))
           (saved-retention decklet-desired-retention)
           (decklet-switch-current nil)
           (decklet-switch-after-hook nil)
           (decklet-switch--base-values (make-hash-table :test #'eq))
           (decklet-switch--applied-vars nil)
           (decklet-switch-decks
            `(("en" . ,dir-en)
              ("ja" :directory ,dir-ja
               :vars ((decklet-desired-retention . 0.85))))))
      (unwind-protect
          (progn
            (decklet-switch "en")
            (decklet-with-db
              (decklet--add-card "apple"))
            ;; Switching to ja sets retention to 0.85 and opens a fresh DB.
            (decklet-switch "ja")
            (should (= 0.85 decklet-desired-retention))
            (should-not decklet--fsrs-scheduler)
            (decklet-with-db
              (should-not (decklet-get-card-id-by-word "apple"))
              (decklet--add-card "ringo")
              ;; Trigger scheduler creation so we can verify restoration drops it.
              (should (decklet--get-fsrs-scheduler)))
            ;; Switching back to en restores retention and drops the scheduler.
            (decklet-switch "en")
            (should (= saved-retention decklet-desired-retention))
            (should-not decklet--fsrs-scheduler)
            (decklet-with-db
              (should (decklet-get-card-id-by-word "apple"))
              (should-not (decklet-get-card-id-by-word "ringo"))))
        (decklet-db--disconnect)
        (decklet-switch--restore-vars)
        (set-default 'decklet-desired-retention saved-retention)
        (setq decklet--fsrs-scheduler nil)
        (delete-directory root t)))))

(ert-deftest decklet-switch-integration/refuses-while-connected ()
  "Switching refuses while a core DB connection is open, then succeeds after disconnect."
  (decklet-test--with-temp-db
    (let* ((root (make-temp-file "decklet-switch-conn-" t))
           (dir-a (expand-file-name "a/" root))
           (dir-b (expand-file-name "b/" root))
           (decklet-switch-current nil)
           (decklet-switch-after-hook nil)
           (decklet-switch--base-values (make-hash-table :test #'eq))
           (decklet-switch--applied-vars nil)
           (decklet-switch-decks `(("a" . ,dir-a) ("b" . ,dir-b))))
      (unwind-protect
          (progn
            (decklet-switch "a")
            (decklet-db--ensure)
            (should (decklet-session-active-p))
            (should-error (decklet-switch "b") :type 'user-error)
            (should (equal "a" decklet-switch-current))
            (decklet-disconnect)
            (should-not (decklet-session-active-p))
            (decklet-switch "b")
            (should (equal "b" decklet-switch-current)))
        (decklet-db--disconnect)
        (delete-directory root t)))))

(provide 'decklet-switch-integration-test)

;;; decklet-switch-integration-test.el ends here
