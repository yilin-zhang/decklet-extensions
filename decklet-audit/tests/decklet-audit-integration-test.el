;;; decklet-audit-integration-test.el --- decklet-audit against the real core -*- lexical-binding: t; -*-

;;; Commentary:

;; Exercises `decklet-audit' end to end against the real Decklet core:
;; candidate ordering, deferred in-memory decisions, undo across all
;; three choices, confirmation commit, and cancel without side effects.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-audit)

(defun decklet-audit-test--due-days (days)
  "Return a timestamp string DAYS from now."
  (decklet-test--ts (time-add (current-time) (* days 86400))))

(ert-deftest decklet-audit-integration/deferred-commit-and-undo-across-choices ()
  "Audit picks review cards due at least a year out, supports undo, and commits on quit."
  (decklet-test--with-temp-db
    (let* ((far (decklet-test--add-card-meta
                 "far" :state :review :stability 600.0
                 :due (decklet-audit-test--due-days 600)))
           (mid (decklet-test--add-card-meta
                 "mid" :state :review :stability 500.0
                 :due (decklet-audit-test--due-days 500)))
           (near (decklet-test--add-card-meta
                  "near" :state :review :stability 400.0
                  :due (decklet-audit-test--due-days 400)))
           (too-soon (decklet-test--add-card-meta
                      "too-soon" :state :review :stability 100.0
                      :due (decklet-audit-test--due-days 100)))
           (archived (decklet-test--add-card-meta
                      "already-archived" :state :review
                      :due (decklet-audit-test--due-days 700)))
           (decklet-audit-limit 20)
           (decklet-audit-min-days-until-due 365))
      (decklet-add-card "fresh")
      (decklet-archive-card archived)
      (decklet-audit)
      (with-current-buffer decklet-audit-buffer-name
        (should decklet-audit-mode)
        (should (eql far decklet-current-card-id))
        ;; Calling `decklet-audit' again switches to the open session, and
        ;; `decklet-review' refuses to start while audit is open.
        (should-error (decklet-review) :type 'user-error)
        (with-temp-buffer
          (decklet-audit)
          (should (equal (buffer-name) decklet-audit-buffer-name)))
        ;; Mark FAR as forget, MID as archive, then undo MID and change to keep.
        (decklet-audit-forget)
        (should (eql mid decklet-current-card-id))
        (decklet-audit-archive)
        (should (eql near decklet-current-card-id))
        ;; Nothing has been written to SQLite or the review log yet.
        (should-not (decklet-test--read-log))
        (should (equal (mapcar #'car
                               (decklet-db-select
                                "SELECT card_id FROM cards WHERE archived_at IS NOT NULL ORDER BY word;"))
                       (list archived)))
        ;; Undo back to MID, switch archive -> keep, then mark NEAR as archive.
        (decklet-review-undo)
        (should (eql mid decklet-current-card-id))
        (decklet-audit-keep)
        (should (eql near decklet-current-card-id))
        ;; Finish and confirm both quit and apply prompts.
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
          (decklet-audit-archive)))
      (should-not (get-buffer decklet-audit-buffer-name))
      ;; FAR was rated Again (enters relearning, logged once).
      (let ((log (decklet-test--read-log)))
        (should (= 1 (length log)))
        (should (eql far (plist-get (car log) :card_id)))
        (should (= 1 (plist-get (car log) :grade))))
      (should (eq :relearning (decklet-card-meta-state (decklet-get-card-meta far))))
      ;; MID was kept and TOO-SOON was below the 1-year threshold: both untouched.
      (should (eq :review (decklet-card-meta-state (decklet-get-card-meta mid))))
      (should (= 500.0 (decklet-card-meta-stability (decklet-get-card-meta mid))))
      (should (= 100.0 (decklet-card-meta-stability (decklet-get-card-meta too-soon))))
      ;; NEAR was archived alongside ALREADY-ARCHIVED.
      (should (equal (mapcar #'car
                             (decklet-db-select
                              "SELECT card_id FROM cards WHERE archived_at IS NOT NULL ORDER BY word;"))
                     (list archived near))))))

(ert-deftest decklet-audit-integration/cancel-leaves-db-and-log-untouched ()
  "Declining the apply prompt discards every pending decision."
  (decklet-test--with-temp-db
    (let* ((far (decklet-test--add-card-meta
                 "far" :state :review :stability 400.0
                 :due (decklet-audit-test--due-days 400)))
           (decklet-audit-limit 20)
           (decklet-audit-min-days-until-due 365))
      (decklet-audit)
      (with-current-buffer decklet-audit-buffer-name
        (let ((prompts nil))
          (cl-letf (((symbol-function 'y-or-n-p)
                     (lambda (prompt)
                       (push prompt prompts)
                       ;; Confirm quit, decline apply.
                       (string-search "Quit" prompt))))
            (decklet-audit-forget))
          (should (= 2 (length prompts)))))
      (should-not (decklet-test--read-log))
      (should (eq :review (decklet-card-meta-state (decklet-get-card-meta far))))
      (should (= 400.0 (decklet-card-meta-stability (decklet-get-card-meta far))))
      ;; Audit also refuses to start while a normal review session is active.
      (decklet-add-card "due-now")
      (unwind-protect
          (progn
            (decklet-review)
            (should-error (decklet-audit) :type 'user-error))
        (decklet-review-quit)))))

(ert-deftest decklet-audit-integration/disables-cloze-mode-on-start ()
  "Audit disables `decklet-cloze-mode' hooked onto `decklet-review-mode-hook'."
  (require 'decklet-cloze)
  (decklet-test--with-temp-db
    (let* ((far (decklet-test--add-card-meta
                 "far" :state :review :stability 400.0
                 :due (decklet-audit-test--due-days 400)))
           (decklet-audit-limit 20)
           (decklet-audit-min-days-until-due 365)
           (decklet-review-mode-hook
            (cons #'decklet-cloze-mode decklet-review-mode-hook)))
      (decklet-set-card-hint far "a *far* horizon")
      (unwind-protect
          (progn
            (decklet-audit)
            (with-current-buffer decklet-audit-buffer-name
              (should decklet-audit-mode)
              (should-not decklet-cloze-mode)
              (should-not decklet-cloze--presentation)))
        (decklet-review-quit)))))

(provide 'decklet-audit-integration-test)
;;; decklet-audit-integration-test.el ends here
