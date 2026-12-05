;;; decklet-tts-kokoro-integration-test.el --- decklet-tts-kokoro against the real core -*- lexical-binding: t; -*-

;;; Commentary:

;; Runs without the `decklet' and `decklet-audio' stubs.  The resolver is
;; registered on the real `decklet-audio' hook and the delete hook is
;; driven by a real card deletion.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-tts-kokoro)

(defmacro decklet-tts-kokoro-integration-test--with-fake-trash (var &rest body)
  "Run BODY with `move-file-to-trash' renaming into the directory bound to VAR.
On macOS `move-file-to-trash' prefers `system-move-file-to-trash' over
`trash-directory', so binding the latter would still put test files in
the user's Trash; the function is stubbed instead."
  (declare (indent 1) (debug t))
  `(progn
     (make-directory ,var t)
     (cl-letf (((symbol-function 'move-file-to-trash)
                (lambda (file)
                  (rename-file file (expand-file-name
                                     (file-name-nondirectory file) ,var)
                               t))))
       ,@body)))

(ert-deftest decklet-tts-kokoro-integration/audio-finds-kokoro-file ()
  "`decklet-audio-file' finds a card's Kokoro file through the resolver."
  (decklet-test--with-temp-db
    (let* ((id (plist-get (decklet-add-card "lucid") :card-id))
           (decklet-tts-kokoro-audio-directory "audio/tts-kokoro")
           (kokoro (expand-file-name (format "audio/tts-kokoro/%d.mp3" id)
                                     decklet-directory)))
      (should-not (decklet-audio-file id))
      (make-directory (file-name-directory kokoro) t)
      (with-temp-file kokoro (insert "mp3"))
      (should (equal kokoro (decklet-audio-file id))))))

(ert-deftest decklet-tts-kokoro-integration/delete-and-rename-trash-audio ()
  "Deleting or renaming a card trashes only that card's Kokoro audio."
  (decklet-test--with-temp-db
    (let* ((deleted (plist-get (decklet-add-card "lucid") :card-id))
           (renamed (plist-get (decklet-add-card "colour") :card-id))
           (kept (plist-get (decklet-add-card "vivid") :card-id))
           (trash-dir (expand-file-name "trash" decklet-directory))
           (deleted-audio (decklet-tts-kokoro-audio-path deleted))
           (renamed-audio (decklet-tts-kokoro-audio-path renamed))
           (kept-audio (decklet-tts-kokoro-audio-path kept)))
      (make-directory (file-name-directory deleted-audio) t)
      (dolist (path (list deleted-audio renamed-audio kept-audio))
        (with-temp-file path (insert "mp3")))
      (decklet-tts-kokoro-integration-test--with-fake-trash trash-dir
        (decklet-delete-card deleted)
        (decklet-set-card-word renamed "color")
        (should-not (file-exists-p deleted-audio))
        (should-not (file-exists-p renamed-audio))
        (should (file-exists-p kept-audio))
        (should (file-exists-p (expand-file-name (format "%d.mp3" deleted) trash-dir)))
        (should (file-exists-p (expand-file-name (format "%d.mp3" renamed) trash-dir)))))))

(ert-deftest decklet-tts-kokoro-integration/sync-args-follow-core-paths ()
  "Sync runs offline against core paths and passes --dry-run only when asked."
  (decklet-test--with-temp-db
    (let ((out-dir (expand-file-name "audio/tts-kokoro" decklet-directory))
          (decklet-tts-kokoro-display-log nil)
          calls)
      (cl-letf (((symbol-function 'start-process)
                 (lambda (name buffer _program &rest args)
                   (push args calls)
                   (let ((proc (make-process :name name :buffer buffer
                                             :command '("true"))))
                     (while (process-live-p proc)
                       (accept-process-output proc 0.05))
                     proc))))
        (decklet-tts-kokoro-sync t)
        (decklet-tts-kokoro-sync))
      (pcase-let ((`(,real ,dry) calls))
        (dolist (args (list dry real))
          (should (member "--no-sync" args))
          (should (member "--offline" args))
          (should (equal (decklet-db-file) (cadr (member "--db" args))))
          (should (equal (expand-file-name "manifest.json" out-dir)
                         (cadr (member "--manifest" args))))
          (should (equal out-dir (cadr (member "--out-dir" args)))))
        (should (member "--dry-run" dry))
        (should-not (member "--dry-run" real))))))

(provide 'decklet-tts-kokoro-integration-test)
;;; decklet-tts-kokoro-integration-test.el ends here
