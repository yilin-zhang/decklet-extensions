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
  "Deleting or renaming a real card trashes its Kokoro audio."
  (decklet-test--with-temp-db
    (let* ((deleted (plist-get (decklet-add-card "lucid") :card-id))
           (renamed (plist-get (decklet-add-card "colour") :card-id))
           (trash-dir (expand-file-name "trash" decklet-directory))
           (deleted-audio (decklet-tts-kokoro-audio-path deleted))
           (renamed-audio (decklet-tts-kokoro-audio-path renamed)))
      (make-directory (file-name-directory deleted-audio) t)
      (with-temp-file deleted-audio (insert "mp3"))
      (with-temp-file renamed-audio (insert "mp3"))
      (decklet-tts-kokoro-integration-test--with-fake-trash trash-dir
        (decklet-delete-card deleted)
        (decklet-set-card-word renamed "color")
        (should-not (file-exists-p deleted-audio))
        (should-not (file-exists-p renamed-audio))
        (should (file-exists-p (expand-file-name (format "%d.mp3" deleted) trash-dir)))
        (should (file-exists-p (expand-file-name (format "%d.mp3" renamed) trash-dir)))))))

(provide 'decklet-tts-kokoro-integration-test)
;;; decklet-tts-kokoro-integration-test.el ends here
