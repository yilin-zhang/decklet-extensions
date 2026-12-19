;;; decklet-import.el --- E-reader vocab import for Decklet -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0"))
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

;; Imports saved words from a Kindle (vocab.db) or Kobo
;; (KoboReader.sqlite) into a Decklet batch-add buffer, where the user
;; confirms them.

;;; Code:

(require 'seq)
(require 'subr-x)

(require 'decklet)

(defgroup decklet-import nil
  "E-reader vocabulary import for Decklet."
  :group 'decklet)

(defcustom decklet-import-kindle-usage t
  "When non-nil, import Kindle usage examples as hints."
  :type 'boolean
  :group 'decklet-import)

(defvar decklet-import-kindle-buffer-name "*Decklet Import Kindle*"
  "Buffer name for Kindle vocab import.")

(defvar decklet-import-kobo-buffer-name "*Decklet Import Kobo*"
  "Buffer name for Kobo vocab import.")

(defun decklet-import--with-db (db-file fn)
  "Call FN with an open SQLite handle for DB-FILE and close it afterward."
  (let ((path (expand-file-name db-file)))
    (unless (file-exists-p path)
      (user-error "Database file does not exist: %s" path))
    (let ((db (sqlite-open path)))
      (unwind-protect
          (funcall fn db)
        (sqlite-close db)))))

(defun decklet-import--clear-db (db-file statements)
  "Execute each SQL statement in STATEMENTS against DB-FILE."
  (decklet-import--with-db
   db-file
   (lambda (db)
     (dolist (stmt statements)
       (sqlite-execute db stmt)))))

(defun decklet-import--kindle-read-rows (db-file)
  "Return Kindle rows as (STEM WORD USAGE) lists from DB-FILE."
  (let ((rows (decklet-import--with-db
               db-file
               (lambda (db)
                 (sqlite-select
                  db
                  (concat
                   "SELECT ifnull(WORDS.stem, ''), "
                   "ifnull(WORDS.word, ''), "
                   "replace(ifnull(LOOKUPS.usage, ''), char(10), ' ') "
                   "FROM WORDS "
                   "LEFT JOIN LOOKUPS ON LOOKUPS.word_key = WORDS.id "
                   "ORDER BY WORDS.rowid, LOOKUPS.rowid;"))))))
    (mapcar (lambda (row) (mapcar #'string-trim row)) rows)))

(defun decklet-import--kindle-rows->batch-lines (rows)
  "Build batch buffer lines from Kindle ROWS.
ROWS should be a list of (STEM WORD USAGE)."
  ;; Keep the order stable.  The first time a stem is seen decides where
  ;; its block goes.
  (let ((groups (make-hash-table :test #'equal))
        stems-rev)
    (dolist (row rows)
      (pcase-let* ((`(,raw-stem ,word ,usage) row)
                   (stem (if (string-empty-p raw-stem) word raw-stem)))
        (unless (string-empty-p stem)
          (when (eq (gethash stem groups :missing) :missing)
            (puthash stem nil groups)
            (push stem stems-rev))
          ;; A word looked up without context has no usage to show.
          (when (and decklet-import-kindle-usage
                     (not (string-empty-p usage)))
            (let ((hint
                   (if (string-empty-p word)
                       usage
                     ;; Wrap WORD in asterisks.  A word written in lowercase
                     ;; matches any case.  Otherwise its case must match exactly.
                     (let ((case-fold-search (string= word (downcase word))))
                       (replace-regexp-in-string
                        (format "\\b%s\\b" (regexp-quote word))
                        "*\\&*" usage t nil)))))
              (unless (member hint (gethash stem groups))
                (push hint (gethash stem groups))))))))
    (let (lines)
      (dolist (stem (nreverse stems-rev))
        (push stem lines)
        (dolist (hint (nreverse (gethash stem groups)))
          (push (concat "# " hint) lines)))
      (nreverse lines))))

;;;###autoload
(defun decklet-import-kindle (db-file)
  "Extract words from Kindle vocab DB-FILE and open a batch add buffer."
  (interactive "fKindle vocab.db file: ")
  (let* ((db-file (expand-file-name db-file))
         (lines (decklet-import--kindle-rows->batch-lines
                 (decklet-import--kindle-read-rows db-file)))
         (word-count (seq-count (lambda (line) (not (string-prefix-p "#" line))) lines))
         (message-prefix (format "Extracted %d unique words." word-count)))
    (decklet-batch-add-card
     lines
     :buffer-name decklet-import-kindle-buffer-name
     :title "Decklet Kindle Vocab Import"
     :message-prefix message-prefix
     :on-confirm
     (lambda (_words)
       (when (yes-or-no-p (format "Clear all data from %s? "
                                  (file-name-nondirectory db-file)))
         (decklet-import--clear-db
          db-file '("DELETE FROM LOOKUPS;" "DELETE FROM WORDS;"
                    "DELETE FROM BOOK_INFO;" "VACUUM;"))
         (message "Cleared %s" (file-name-nondirectory db-file)))))))

(defun decklet-import--kobo-read-words (db-file)
  "Return unique non-empty words from KoboReader DB-FILE."
  (let ((rows (decklet-import--with-db
               db-file
               (lambda (db)
                 (sqlite-select db "SELECT Text FROM WordList ORDER BY rowid;"))))
        (words nil))
    (dolist (row rows)
      ;; Kobo sometimes keeps a trailing comma, surrounding spaces, or newlines.
      (let* ((raw (replace-regexp-in-string "[\r\n]+" " " (or (car row) "")))
             (word (string-trim (string-remove-suffix "," (string-trim raw)))))
        (unless (string-empty-p word)
          (push word words))))
    (seq-uniq (nreverse words))))

;;;###autoload
(defun decklet-import-kobo (db-file)
  "Extract words from KoboReader DB-FILE and open a batch add buffer."
  (interactive "fKoboReader.sqlite file: ")
  (let* ((db-file (expand-file-name db-file))
         (words (decklet-import--kobo-read-words db-file))
         (message-prefix (format "Extracted %d unique words." (length words))))
    (decklet-batch-add-card
     words
     :buffer-name decklet-import-kobo-buffer-name
     :title "Decklet Kobo Vocab Import"
     :message-prefix message-prefix
     :on-confirm
     (lambda (_words)
       (when (yes-or-no-p (format "Clear all words from %s? "
                                  (file-name-nondirectory db-file)))
         (decklet-import--clear-db db-file '("DELETE FROM WordList;" "VACUUM;"))
         (message "Cleared %s" (file-name-nondirectory db-file)))))))

(provide 'decklet-import)
;;; decklet-import.el ends here
