;;; decklet-tts-edge-test.el --- ERT tests for decklet-tts-edge -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(let ((test-dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path (expand-file-name ".." test-dir))
  (add-to-list 'load-path test-dir))

(require 'decklet-tts-edge)

;;; Fixtures

(defmacro decklet-tts-edge-test--capturing-args (var &rest body)
  "Run BODY with `start-process' recording its program arguments in VAR.
The recorded call runs `true' instead, so nothing is generated."
  (declare (indent 1))
  `(let ((decklet-tts-edge-display-log nil)
         (process nil))
     (cl-letf (((symbol-function 'start-process)
                (lambda (name buffer _program &rest program-args)
                  (setq ,var program-args)
                  (setq process (make-process :name name :buffer buffer
                                              :command '("true"))))))
       ,@body)
     ;; Let the stand-in exit, so the next run is not "already running".
     (while (process-live-p process)
       (accept-process-output process 0.05))))

;;; Reading sync results

(ert-deftest sync-read-number/parses-result-line ()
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

;;; Commands

(ert-deftest sync/dry-run-passes-flag ()
  "A dry run must reach the CLI as --dry-run, or it would trash files."
  (let (args)
    (decklet-tts-edge-test--capturing-args args
      (decklet-tts-edge-sync t))
    (should (member "--dry-run" args))
    (decklet-tts-edge-test--capturing-args args
      (decklet-tts-edge-sync))
    (should-not (member "--dry-run" args))))

(ert-deftest regenerate-word/trims-or-omits-text ()
  "Non-empty spoken text is trimmed before reaching the CLI; blank text omits --text."
  (let (args)
    (decklet-tts-edge-test--capturing-args args
      (decklet-tts-edge-regenerate-word "pitch" " pit-ch "))
    (should (equal "pit-ch" (cadr (member "--text" args))))
    (decklet-tts-edge-test--capturing-args args
      (decklet-tts-edge-regenerate-word "pitch" ""))
    (should-not (member "--text" args))))

(provide 'decklet-tts-edge-test)

;;; decklet-tts-edge-test.el ends here
