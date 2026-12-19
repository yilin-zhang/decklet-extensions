;;; decklet-switch-integration-test.el --- Tests for decklet-switch -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-switch)

(defvar decklet-switch-test--setter-calls nil)

(defcustom decklet-switch-test--custom-opt 'initial
  "Test option with a custom setter."
  :type 'symbol
  :set (lambda (sym val)
         (push (cons sym val) decklet-switch-test--setter-calls)
         (set-default sym val))
  :group 'decklet-switch)

(ert-deftest decklet-switch-integration/isolates-decks-and-restores-vars ()
  "Switching isolates DBs, runs callbacks/setters, and restores overridden variables."
  (decklet-test--with-temp-db
    (let* ((root (make-temp-file "decklet-switch-int-" t))
           (dir-en (expand-file-name "en/" root))
           (dir-ja (expand-file-name "ja/" root))
           (saved-retention decklet-desired-retention)
           (saved-opt decklet-switch-test--custom-opt)
           (decklet-switch-test--setter-calls nil)
           (decklet-switch-current nil)
           (decklet-switch-after-hook nil)
           (decklet-switch--applied-vars nil)
           (switched nil)
           (hook-seen nil)
           (decklet-switch-decks
            `(("en" . ,dir-en)
              ("ja" :directory ,dir-ja
               :vars ((decklet-desired-retention . 0.85)
                      (decklet-switch-test--custom-opt . japanese))
               :on-switch ,(lambda () (setq switched decklet-directory))))))
      (unwind-protect
          (progn
            (set-default 'decklet-switch-test--custom-opt 'base)
            (setq decklet-switch-test--setter-calls nil)
            (add-hook 'decklet-switch-after-hook
                      (lambda () (push (cons decklet-switch-current decklet-directory)
                                       hook-seen)))
            (decklet-switch "en")
            (should (equal "en" decklet-switch-current))
            (decklet-with-db
              (decklet-add-card "apple"))
            (decklet-switch "ja")
            (should (equal dir-ja switched))
            (should (= 0.85 decklet-desired-retention))
            (should (= 0.85 (fsrs-scheduler-desired-retention
                             (decklet--get-fsrs-scheduler))))
            (should (eq 'japanese decklet-switch-test--custom-opt))
            (should (equal '((decklet-switch-test--custom-opt . japanese))
                           decklet-switch-test--setter-calls))
            (decklet-with-db
              (should-not (decklet-get-card-id-by-word "apple"))
              (decklet-add-card "ringo"))
            (decklet-switch "en")
            (should (= saved-retention decklet-desired-retention))
            (should (= saved-retention (fsrs-scheduler-desired-retention
                                        (decklet--get-fsrs-scheduler))))
            (should (eq 'base decklet-switch-test--custom-opt))
            (should (equal '((decklet-switch-test--custom-opt . base)
                             (decklet-switch-test--custom-opt . japanese))
                           decklet-switch-test--setter-calls))
            (should (equal (list (cons "en" dir-en)
                                 (cons "ja" dir-ja)
                                 (cons "en" dir-en))
                           hook-seen))
            (decklet-with-db
              (should (decklet-get-card-id-by-word "apple"))
              (should-not (decklet-get-card-id-by-word "ringo"))))
        (decklet-db--disconnect)
        (decklet-switch--restore-vars)
        (set-default 'decklet-desired-retention saved-retention)
        (set-default 'decklet-switch-test--custom-opt saved-opt)
        (delete-directory root t)))))

(ert-deftest decklet-switch-integration/restores-initially-unbound-vars ()
  "Unbound vars become unbound again, or reset to `standard-value' if later defined."
  (decklet-test--with-temp-db
    (let* ((root (make-temp-file "decklet-switch-unbound-" t))
           (dir-a (expand-file-name "a/" root))
           (dir-b (expand-file-name "b/" root))
           (plain-sym (make-symbol "decklet-switch-test-plain"))
           (late-sym (make-symbol "decklet-switch-test-late"))
           (decklet-switch-current nil)
           (decklet-switch-after-hook nil)
           (decklet-switch--applied-vars nil)
           (decklet-switch-decks
            `(("a" :directory ,dir-a :vars ((,plain-sym . 42) (,late-sym . custom-a)))
              ("b" . ,dir-b))))
      (unwind-protect
          (progn
            (decklet-switch "a")
            (should (eql 42 (default-value plain-sym)))
            (should (eq 'custom-a (default-value late-sym)))
            (put late-sym 'standard-value (list ''std-default))
            (decklet-switch "b")
            (should-not (default-boundp plain-sym))
            (should (eq 'std-default (default-value late-sym))))
        (decklet-switch--restore-vars)
        (delete-directory root t)))))

(ert-deftest decklet-switch-integration/rejects-invalid-specs-and-open-session ()
  "Invalid specs and active DB connections are rejected cleanly."
  (decklet-test--with-temp-db
    (let* ((root (make-temp-file "decklet-switch-err-" t))
           (dir-a (expand-file-name "a/" root))
           (dir-b (expand-file-name "b/" root))
           (decklet-switch-current nil)
           (decklet-switch-after-hook nil)
           (decklet-switch--applied-vars nil)
           (decklet-switch-decks
            `(("a" . ,dir-a)
              ("b" . ,dir-b)
              ("no-dir" :vars ((foo . 1)))
              ("bad-var" :directory ,dir-a :vars ((decklet-directory . ,dir-b))))))
      (unwind-protect
          (progn
            (should-error (decklet-switch "missing") :type 'user-error)
            (should-error (decklet-switch "no-dir") :type 'user-error)
            (should-error (decklet-switch "bad-var") :type 'user-error)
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

(ert-deftest decklet-switch-integration/rolls-back-on-error ()
  "An error in `:vars' or `:on-switch' leaves the previous deck intact."
  (decklet-test--with-temp-db
    (let* ((root (make-temp-file "decklet-switch-rollback-" t))
           (dir-a (expand-file-name "a/" root))
           (dir-b (expand-file-name "b/" root))
           (saved-retention decklet-desired-retention)
           (decklet-switch-current nil)
           (decklet-switch-after-hook nil)
           (decklet-switch--applied-vars nil)
           (decklet-switch-decks
            `(("a" :directory ,dir-a :vars ((decklet-desired-retention . 0.85)))
              ("b" :directory ,dir-b
               :vars ((decklet-desired-retention . 0.95))
               :on-switch ,(lambda () (error "Boom"))))))
      (unwind-protect
          (progn
            (decklet-switch "a")
            (should-error (decklet-switch "b"))
            (should (equal "a" decklet-switch-current))
            (should (equal dir-a (default-value 'decklet-directory)))
            (should (= 0.85 decklet-desired-retention)))
        (decklet-switch--restore-vars)
        (set-default 'decklet-desired-retention saved-retention)
        (delete-directory root t)))))

(provide 'decklet-switch-integration-test)
;;; decklet-switch-integration-test.el ends here
