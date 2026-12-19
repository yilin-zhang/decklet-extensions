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
                ("bare" "bare" "")
                ("" "fallback" "A fallback example")
                ("onlystem" "" "No highlight target")
                ("" "" "Orphan usage"))))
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
                "bare"
                "fallback"
                "# A *fallback* example"
                "onlystem"
                "# No highlight target"))))
    (let ((decklet-import-kindle-usage nil))
      (should
       (equal (decklet-import--kindle-rows->batch-lines rows)
              '("lucid" "dirt" "iphone" "bare" "fallback" "onlystem"))))))

(ert-deftest decklet-import-integration/kindle-imports-and-clears-through-core ()
  "Calling `decklet-import-kindle' opens the batch buffer, imports cards, and clears vocab.db."
  (decklet-test--with-temp-db
    (let* ((decklet-import-kindle-usage t)
           (vocab-db (expand-file-name "vocab.db" decklet-directory))
           (db (sqlite-open vocab-db)))
      (unwind-protect
          (progn
            (sqlite-execute db "CREATE TABLE WORDS (id TEXT, word TEXT, stem TEXT);")
            (sqlite-execute db "CREATE TABLE LOOKUPS (word_key TEXT, usage TEXT);")
            (sqlite-execute db "CREATE TABLE BOOK_INFO (id TEXT);")
            (sqlite-execute db "INSERT INTO WORDS VALUES ('en:lucid', 'lucid', 'lucid');")
            (sqlite-execute db "INSERT INTO WORDS VALUES ('en:dirt', 'dirt', 'dirt');")
            (sqlite-execute db "INSERT INTO LOOKUPS VALUES ('en:lucid', 'A lucid\ndream');")
            (sqlite-execute db "INSERT INTO BOOK_INFO VALUES ('b1');"))
        (sqlite-close db))
      (cl-letf (((symbol-function 'pop-to-buffer) #'ignore)
                ((symbol-function 'quit-window) #'ignore)
                ((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
        (decklet-import-kindle vocab-db)
        (let ((buf (get-buffer decklet-import-kindle-buffer-name)))
          (should buf)
          (unwind-protect
              (with-current-buffer buf
                (decklet-batch-add-confirm))
            (when (buffer-live-p buf)
              (kill-buffer buf)))))
      (should (equal '("dirt" "lucid") (decklet-test--list-words)))
      (should (equal "A *lucid* dream"
                     (decklet-get-card-hint (decklet-get-card-id-by-word "lucid"))))
      (should-not (decklet-get-card-hint (decklet-get-card-id-by-word "dirt")))
      (let ((check (sqlite-open vocab-db)))
        (unwind-protect
            (progn
              (should-not (sqlite-select check "SELECT * FROM WORDS;"))
              (should-not (sqlite-select check "SELECT * FROM LOOKUPS;"))
              (should-not (sqlite-select check "SELECT * FROM BOOK_INFO;")))
          (sqlite-close check))))))

(ert-deftest decklet-import-integration/kobo-normalizes-and-deduplicates-words ()
  "Kobo reader strips trailing commas, trims whitespace, and collapses newlines."
  (decklet-test--with-temp-db
    (let* ((kobo-db (expand-file-name "KoboReader.sqlite" decklet-directory))
           (db (sqlite-open kobo-db)))
      (unwind-protect
          (progn
            (sqlite-execute db "CREATE TABLE WordList (Text TEXT);")
            (sqlite-execute db "INSERT INTO WordList VALUES ('  lucid,  ');")
            (sqlite-execute db "INSERT INTO WordList VALUES ('two\nwords');")
            (sqlite-execute db "INSERT INTO WordList VALUES ('lucid');")
            (sqlite-execute db "INSERT INTO WordList VALUES (' , ');"))
        (sqlite-close db))
      (should (equal '("lucid" "two words")
                     (decklet-import--kobo-read-words kobo-db))))))

(provide 'decklet-import-integration-test)
;;; decklet-import-integration-test.el ends here
