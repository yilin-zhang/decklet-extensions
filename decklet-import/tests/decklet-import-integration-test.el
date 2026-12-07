;;; decklet-import-integration-test.el --- Tests for decklet-import -*- lexical-binding: t; -*-

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-import)

(ert-deftest decklet-import-integration/kindle-rows-to-batch-lines ()
  "Each stem gets deduplicated highlighted usages when enabled, or words only."
  (let ((rows '(("lucid" "lucid" "A lucid dream")
                ("dirt" "dirt" "Dirt road")
                ("lucid" "lucid" "Lucid writing")
                ("lucid" "lucid" "A lucid dream")
                ("iphone" "iPhone" "Iphone iPhone IPHONE")
                ("bare" "bare" ""))))
    (let ((decklet-import-kindle-usage t))
      (should
       (equal (decklet-import--kindle-rows->batch-lines rows)
              '("lucid"
                "# A *lucid* dream"
                "# *Lucid* writing"
                "dirt"
                "# *Dirt* road"
                "iphone"
                "# Iphone *iPhone* IPHONE"
                "bare"))))
    (let ((decklet-import-kindle-usage nil))
      (should
       (equal (decklet-import--kindle-rows->batch-lines rows)
              '("lucid" "dirt" "iphone" "bare"))))))

(ert-deftest decklet-import-integration/kindle-read-rows-either-delimiter ()
  "Some sqlite3 builds print char(31) raw, others as caret notation."
  (dolist (sep (list (string 31) "^_"))
    (cl-letf (((symbol-function 'decklet-import--sqlite-call)
               (lambda (&rest _)
                 (concat "lunge" sep "lunge" sep "example one\n"
                         "parry" sep "parry" sep "example two\n"))))
      (should (equal (decklet-import--kindle-read-rows "dummy.db")
                     '(("lunge" "lunge" "example one")
                       ("parry" "parry" "example two")))))))

(ert-deftest decklet-import-integration/kindle-imports-and-clears-through-core ()
  "Calling `decklet-import-kindle' opens the batch buffer, imports cards, and runs cleanup."
  (decklet-test--with-temp-db
    (let* ((decklet-import-kindle-usage t)
           (fake-db (expand-file-name "vocab.db" decklet-directory))
           (cleared nil))
      (with-temp-file fake-db)
      (cl-letf (((symbol-function 'decklet-import--check-db)
                 (lambda (path) path))
                ((symbol-function 'decklet-import--sqlite-call)
                 (lambda (_file sql _ctx)
                   (if (string-prefix-p "SELECT " sql)
                       (let ((sep (string 31)))
                         (concat "lucid" sep "lucid" sep "A lucid dream\n"
                                 "dirt" sep "dirt" sep "\n"))
                     (setq cleared sql)
                     "")))
                ((symbol-function 'pop-to-buffer) #'ignore)
                ((symbol-function 'quit-window) #'ignore)
                ((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
        (decklet-import-kindle fake-db)
        (let ((buf (get-buffer decklet-import-kindle-buffer-name)))
          (should buf)
          (unwind-protect
              (with-current-buffer buf
                (decklet-batch-add-confirm))
            (when (buffer-live-p buf)
              (kill-buffer buf)))))
      (should cleared)
      (should (equal '("dirt" "lucid") (decklet-test--list-words)))
      (should (equal "A *lucid* dream"
                     (decklet-get-card-hint (decklet-get-card-id-by-word "lucid"))))
      (should-not (decklet-get-card-hint (decklet-get-card-id-by-word "dirt"))))))

(provide 'decklet-import-integration-test)
;;; decklet-import-integration-test.el ends here
