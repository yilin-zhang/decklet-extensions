;;; decklet-tts-kokoro-test.el --- Tests for Decklet Kokoro TTS -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(let ((test-dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path (expand-file-name ".." test-dir))
  (add-to-list 'load-path test-dir))

(require 'decklet-tts-kokoro)

(defmacro decklet-tts-kokoro-test--with-sidecar (&rest body)
  "Run BODY with a temp manifest and audio dir bound.
Provides `manifest-file' and `audio-dir'; both are cleaned up."
  (declare (indent 0) (debug t))
  `(let* ((dir (make-temp-file "decklet-kokoro-test-" t))
          (manifest-file (expand-file-name "kokoro.json" dir))
          (audio-dir (expand-file-name "audio" dir))
          (decklet-tts-kokoro-manifest-file manifest-file)
          (decklet-tts-kokoro-audio-directory audio-dir)
          (trash-dir (expand-file-name "trash" dir)))
     (ignore manifest-file audio-dir)
     (make-directory audio-dir t)
     (make-directory trash-dir t)
     ;; `decklet-tts-kokoro--trash-audio' really trashes.  On macOS
     ;; `move-file-to-trash' prefers `system-move-file-to-trash' over
     ;; `trash-directory', so binding the latter is not enough to keep
     ;; test files out of the user's Trash; stub the whole function.
     (cl-letf (((symbol-function 'move-file-to-trash)
                (lambda (file)
                  (rename-file file (expand-file-name
                                     (file-name-nondirectory file) trash-dir)
                               t))))
       (unwind-protect
           (progn ,@body)
         (delete-directory dir t)))))

(ert-deftest hooks/trash-only-affected-card-audio ()
  (decklet-tts-kokoro-test--with-sidecar
    (with-temp-file (decklet-tts-kokoro-audio-path 1) (insert "mp3"))
    (with-temp-file (decklet-tts-kokoro-audio-path 2) (insert "mp3"))
    (decklet-tts-kokoro--trash-cards '((:card-id 1)))
    (should-not (file-exists-p (decklet-tts-kokoro-audio-path 1)))
    (should (file-exists-p (decklet-tts-kokoro-audio-path 2)))))

(ert-deftest hooks/missing-audio-is-a-noop ()
  (decklet-tts-kokoro-test--with-sidecar
    (decklet-tts-kokoro--trash-cards '((:card-id 7)))
    (should-not (file-exists-p (decklet-tts-kokoro-audio-path 7)))))

(ert-deftest sync/passes-paths-runtime-and-dry-run ()
  "Sync runs offline from the existing venv and gets every setting."
  (let ((decklet-directory "/deck/")
        captured)
    (cl-letf (((symbol-function 'decklet-tts-kokoro--start)
               (lambda (_name args _message &optional _show-log)
                 (setq captured args))))
      (decklet-tts-kokoro-sync t))
    (should (equal '("run" "--no-sync" "--offline" "decklet-tts-kokoro" "sync")
                   (seq-take captured 5)))
    (should (equal "/deck/decklet.sqlite" (cadr (member "--db" captured))))
    (should (equal "/deck/audio/tts-kokoro/manifest.json"
                   (cadr (member "--manifest" captured))))
    (should (equal "/deck/audio/tts-kokoro" (cadr (member "--out-dir" captured))))
    (should (member "--model-dir" captured))
    (should (member "--trim-threshold=-55dB" captured))
    (should (member "--dry-run" captured))))

(provide 'decklet-tts-kokoro-test)

;;; decklet-tts-kokoro-test.el ends here
