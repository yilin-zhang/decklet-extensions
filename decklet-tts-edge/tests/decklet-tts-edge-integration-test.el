;;; decklet-tts-edge-integration-test.el --- Tests for decklet-tts-edge -*- lexical-binding: t; -*-

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-tts-edge)

(defmacro decklet-tts-edge-test--with-fake-trash (var &rest body)
  "Run BODY with `move-file-to-trash' renaming into the directory bound to VAR."
  (declare (indent 1) (debug t))
  `(progn
     (make-directory ,var t)
     (cl-letf (((symbol-function 'move-file-to-trash)
                (lambda (file)
                  (rename-file file (expand-file-name
                                     (file-name-nondirectory file) ,var)
                               t))))
       ,@body)))

(defmacro decklet-tts-edge-test--capturing-args (var &rest body)
  "Run BODY with `start-process' recording its program arguments in VAR."
  (declare (indent 1))
  `(let ((decklet-tts-edge-display-log nil)
         (process nil))
     (cl-letf (((symbol-function 'start-process)
                (lambda (name buffer _program &rest program-args)
                  (setq ,var program-args)
                  (setq process (make-process :name name :buffer buffer
                                              :command '("true"))))))
       ,@body)
     (while (and process (process-live-p process))
       (accept-process-output process 0.05))))

(ert-deftest decklet-tts-edge-integration/sync-read-number-parses-result-line ()
  "Keys match full names, missing keys or lines return nil, and START is honored."
  (with-temp-buffer
    (insert "SYNC_RESULT total=5 planned_generate=4 generated=0 trashed=1\n")
    (should (= 4 (decklet-tts-edge--sync-read-number "planned_generate" (point-min))))
    (should (= 0 (decklet-tts-edge--sync-read-number "generated" (point-min))))
    (should (= 1 (decklet-tts-edge--sync-read-number "trashed" (point-min))))
    (should-not (decklet-tts-edge--sync-read-number "failed" (point-min))))
  (with-temp-buffer
    (insert "some random output\n")
    (should-not (decklet-tts-edge--sync-read-number "generated" (point-min))))
  (with-temp-buffer
    (insert "SYNC_RESULT generated=99\n")
    (let ((after (point-max)))
      (insert "SYNC_RESULT generated=3\n")
      (should (= 3 (decklet-tts-edge--sync-read-number "generated" after))))))

(ert-deftest decklet-tts-edge-integration/cli-args-follow-core-paths-and-flags ()
  "Sync and generate pass real core paths, --dry-run, and trimmed --text."
  (decklet-test--with-temp-db
    (let* ((id (plist-get (decklet-add-card "lucid") :card-id))
           (out-dir (expand-file-name "audio/tts-edge" decklet-directory))
           args)
      (decklet-tts-edge-test--capturing-args args
        (decklet-tts-edge-sync t))
      (should (member (decklet-db-file) args))
      (should (member out-dir args))
      (should (member "--dry-run" args))
      (decklet-tts-edge-test--capturing-args args
        (decklet-tts-edge-sync))
      (should-not (member "--dry-run" args))
      (decklet-tts-edge-test--capturing-args args
        (decklet-tts-edge-regenerate-word "lucid" " loo-sid "))
      (should (member (number-to-string id) args))
      (should (member out-dir args))
      (should (equal "loo-sid" (cadr (member "--text" args))))
      (decklet-tts-edge-test--capturing-args args
        (decklet-tts-edge-regenerate-word "lucid" ""))
      (should-not (member "--text" args)))))

(ert-deftest decklet-tts-edge-integration/delete-and-rename-trash-audio ()
  "Deleting or renaming a card trashes only that card's audio."
  (decklet-test--with-temp-db
    (let* ((trash-dir (expand-file-name "trash" decklet-directory))
           (deleted (plist-get (decklet-add-card "lucid") :card-id))
           (renamed (plist-get (decklet-add-card "colour") :card-id))
           (kept (plist-get (decklet-add-card "vivid") :card-id)))
      (dolist (id (list deleted renamed kept))
        (let ((path (decklet-tts-edge-audio-path id)))
          (make-directory (file-name-directory path) t)
          (with-temp-file path (insert "mp3"))))
      (decklet-tts-edge-test--with-fake-trash trash-dir
        (decklet-delete-card deleted)
        (decklet-set-card-word renamed "color")
        (should-not (file-exists-p (decklet-tts-edge-audio-path deleted)))
        (should-not (file-exists-p (decklet-tts-edge-audio-path renamed)))
        (should (file-exists-p (decklet-tts-edge-audio-path kept)))
        (should (equal (sort (list (format "%d.mp3" deleted)
                                   (format "%d.mp3" renamed))
                             #'string<)
                       (directory-files trash-dir nil "\\.mp3\\'")))))))

(ert-deftest decklet-tts-edge-integration/other-resolvers-win ()
  "A card plays its Edge file unless a resolver at the default depth has one.
This holds even when the other generator was loaded first."
  (decklet-test--with-temp-db
    (let* ((id (plist-get (decklet-add-card "lucid") :card-id))
           (edge (expand-file-name (format "audio/tts-edge/%d.mp3" id)
                                   decklet-directory))
           (other (expand-file-name "other.mp3" decklet-directory))
           (other-resolver (lambda (_id _word) other))
           (decklet-audio-resolver-functions nil))
      (make-directory (file-name-directory edge) t)
      (with-temp-file edge (insert "mp3"))
      (with-temp-file other (insert "mp3"))
      (add-hook 'decklet-audio-resolver-functions other-resolver)
      (load "decklet-tts-edge" nil t)
      (should (equal other (decklet-audio-file id)))
      (delete-file other)
      (should (equal edge (decklet-audio-file id))))))

(provide 'decklet-tts-edge-integration-test)
;;; decklet-tts-edge-integration-test.el ends here
