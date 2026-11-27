;;; decklet-switch-test.el --- Unit tests for decklet-switch -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)

(let ((test-dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path (expand-file-name ".." test-dir))
  (add-to-list 'load-path test-dir))

(require 'decklet-switch)

(defvar decklet-switch-test--setter-calls nil)

(defcustom decklet-switch-test--custom-opt 'initial
  "Test option with a custom setter."
  :type 'symbol
  :set (lambda (sym val)
         (push (cons sym val) decklet-switch-test--setter-calls)
         (set-default sym val))
  :group 'decklet-switch)

(defmacro decklet-switch-test--with-state (&rest body)
  "Run BODY with isolated `decklet-switch' state."
  (declare (indent 0) (debug t))
  `(let ((decklet-directory "/tmp/decklet-default/")
         (decklet-test--session-active nil)
         (decklet-switch-decks nil)
         (decklet-switch-current nil)
         (decklet-switch-after-hook nil)
         (decklet-switch--base-values (make-hash-table :test #'eq))
         (decklet-switch--applied-vars nil)
         (decklet-switch-test--setter-calls nil)
         (saved-opt decklet-switch-test--custom-opt))
     (unwind-protect
         (progn ,@body)
       (set-default 'decklet-switch-test--custom-opt saved-opt))))

(ert-deftest decklet-switch-test/short-and-full-specs ()
  "Both (NAME . DIR) and plist specs update `decklet-directory' and current."
  (decklet-switch-test--with-state
    (let ((switched nil)
          (hook-seen nil))
      (setq decklet-switch-decks
            `(("en" . "/tmp/deck-en")
              ("ja" :directory "/tmp/deck-ja/"
               :on-switch ,(lambda () (setq switched decklet-directory)))))
      (add-hook 'decklet-switch-after-hook
                (lambda () (push (cons decklet-switch-current decklet-directory)
                                 hook-seen)))
      (decklet-switch "en")
      (should (equal "/tmp/deck-en/" decklet-directory))
      (should (equal "en" decklet-switch-current))
      (decklet-switch "ja")
      (should (equal "/tmp/deck-ja/" decklet-directory))
      (should (equal "/tmp/deck-ja/" switched))
      (should (equal "ja" decklet-switch-current))
      (should (equal '(("ja" . "/tmp/deck-ja/") ("en" . "/tmp/deck-en/"))
                     hook-seen)))))

(ert-deftest decklet-switch-test/vars-invoke-setter-and-restore-baseline ()
  "Per-deck `:vars' invoke custom `:set' setters and restore on switch away."
  (decklet-switch-test--with-state
    (set-default 'decklet-switch-test--custom-opt 'base)
    (setq decklet-switch-test--setter-calls nil
          decklet-switch-decks
          '(("ja" :directory "/tmp/deck-ja/"
             :vars ((decklet-switch-test--custom-opt . japanese)))
            ("en" . "/tmp/deck-en/")))
    (decklet-switch "ja")
    (should (eq 'japanese decklet-switch-test--custom-opt))
    (should (equal '((decklet-switch-test--custom-opt . japanese))
                   decklet-switch-test--setter-calls))
    (decklet-switch "en")
    (should (eq 'base decklet-switch-test--custom-opt))
    (should (equal '((decklet-switch-test--custom-opt . base)
                     (decklet-switch-test--custom-opt . japanese))
                   decklet-switch-test--setter-calls))))

(ert-deftest decklet-switch-test/unbound-var-restored-cleanly ()
  "Variables unbound before a deck override become unbound again on switch away."
  (decklet-switch-test--with-state
    (let ((sym (make-symbol "decklet-switch-test-late-var")))
      (should-not (default-boundp sym))
      (setq decklet-switch-decks
            `(("ja" :directory "/tmp/deck-ja/" :vars ((,sym . 42)))
              ("en" . "/tmp/deck-en/")))
      (decklet-switch "ja")
      (should (eql 42 (default-value sym)))
      (decklet-switch "en")
      (should-not (default-boundp sym)))))

(ert-deftest decklet-switch-test/late-defcustom-restored-to-standard-value ()
  "If a defcustom loads while overridden, switching away resets to its default."
  (decklet-switch-test--with-state
    (let ((sym (make-symbol "decklet-switch-test-late-custom")))
      (setq decklet-switch-decks
            `(("ja" :directory "/tmp/deck-ja/" :vars ((,sym . custom-ja)))
              ("en" . "/tmp/deck-en/")))
      (decklet-switch "ja")
      (should (eq 'custom-ja (default-value sym)))
      ;; Simulate a package defining the option after the override was applied.
      (put sym 'standard-value (list ''std-default))
      (decklet-switch "en")
      (should (eq 'std-default (default-value sym))))))

(ert-deftest decklet-switch-test/refuses-active-session ()
  "Switching refuses without changing state when a Decklet session is active."
  (decklet-switch-test--with-state
    (setq decklet-test--session-active t
          decklet-switch-decks '(("en" . "/tmp/deck-en/")))
    (should-error (decklet-switch "en") :type 'user-error)
    (should (equal "/tmp/decklet-default/" decklet-directory))
    (should-not decklet-switch-current)))

(ert-deftest decklet-switch-test/card-back-popup-guard ()
  "Modified card backs block switching; unmodified ones are closed."
  (decklet-switch-test--with-state
    (setq decklet-switch-decks '(("en" . "/tmp/deck-en/")))
    (let ((buf (generate-new-buffer " *test-card-back*")))
      (unwind-protect
          (progn
            (with-current-buffer buf
              (setq-local decklet-card-back-mode t)
              (insert "draft")
              (set-buffer-modified-p t))
            (should-error (decklet-switch "en") :type 'user-error)
            (should (buffer-live-p buf))
            (should (equal "/tmp/decklet-default/" decklet-directory))
            (with-current-buffer buf
              (set-buffer-modified-p nil))
            (decklet-switch "en")
            (should-not (buffer-live-p buf))
            (should (equal "/tmp/deck-en/" decklet-directory)))
        (when (buffer-live-p buf)
          (with-current-buffer buf (set-buffer-modified-p nil))
          (kill-buffer buf))))))

(ert-deftest decklet-switch-test/rejects-invalid-specs ()
  "Unknown decks, missing :directory, and decklet-directory in :vars fail cleanly."
  (decklet-switch-test--with-state
    (setq decklet-switch-decks
          '(("no-dir" :vars ((foo . 1)))
            ("bad-var" :directory "/tmp/x" :vars ((decklet-directory . "/tmp/y")))))
    (should-error (decklet-switch "missing") :type 'user-error)
    (should-error (decklet-switch "no-dir") :type 'user-error)
    (should-error (decklet-switch "bad-var") :type 'user-error)
    (should (equal "/tmp/decklet-default/" decklet-directory))))

(provide 'decklet-switch-test)

;;; decklet-switch-test.el ends here
