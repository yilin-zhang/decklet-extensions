;;; decklet-audio-integration-test.el --- Tests for decklet-audio -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'decklet-test-helpers)
(require 'decklet-audio)

(ert-deftest decklet-audio-integration/resolver-chain ()
  "Resolvers get the real card id and word, skipping missing files and errors."
  (decklet-test--with-temp-db
    (let* ((id (plist-get (decklet-add-card "lucid") :card-id))
           (file (expand-file-name "lucid.mp3" decklet-directory))
           (decklet-audio-resolver-functions nil))
      (with-temp-file file (insert "mp3"))
      (should-not (decklet-audio-file id))
      (let ((decklet-audio-resolver-functions
             (list (lambda (_id _word) "/nonexistent/42.mp3")
                   (lambda (_id _word) (error "boom"))
                   (lambda (card-id word)
                     (should (eql card-id id))
                     (should (equal word "lucid"))
                     file))))
        (cl-letf (((symbol-function 'display-warning) #'ignore))
          (should (equal file (decklet-audio-file id))))))))

(ert-deftest decklet-audio-integration/stop-daemon-kills-unresponsive-process ()
  "Stopping a daemon that ignores quit kills and forgets the process."
  (let* ((process (make-process :name "decklet-audio-test" :command '("sleep" "30")))
         (decklet-audio--mpv-process process)
         (decklet-audio--mpv-idle-timer nil)
         (decklet-audio-mpv-socket
          (expand-file-name "decklet-audio-no-such.sock" temporary-file-directory)))
    (unwind-protect
        (progn
          (let ((inhibit-message t))
            (decklet-audio-stop-daemon))
          (should-not (process-live-p process))
          (should-not decklet-audio--mpv-process))
      (when (process-live-p process)
        (delete-process process)))))

(provide 'decklet-audio-integration-test)
;;; decklet-audio-integration-test.el ends here
