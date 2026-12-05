;;; decklet-audio-test.el --- ERT tests for decklet-audio -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(let ((test-dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path (expand-file-name ".." test-dir))
  (add-to-list 'load-path test-dir))

(require 'decklet-audio)

;;; decklet-audio-file

(defmacro decklet-audio-test--with-audio (var &rest body)
  "Run BODY with VAR bound to an existing audio file in a temp dir."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "decklet-audio-" t))
          (,var (expand-file-name "42.mp3" dir)))
     (unwind-protect
         (progn (with-temp-file ,var) ,@body)
       (delete-directory dir t))))

(ert-deftest audio-file/skips-resolver-whose-file-is-missing ()
  "A resolver path that does not exist falls through to the next resolver.
Generator resolvers return their path without checking that it exists."
  (decklet-audio-test--with-audio file
    (let ((decklet-audio-resolver-functions
           (list (lambda (_id _word) "/nonexistent/42.mp3")
                 (lambda (_id _word) file))))
      (should (equal file (decklet-audio-file 42))))))

(ert-deftest audio-file/resolver-error-does-not-block-the-next ()
  (decklet-audio-test--with-audio file
    (let ((decklet-audio-resolver-functions
           (list (lambda (_id _word) (error "boom"))
                 (lambda (_id _word) file))))
      (cl-letf (((symbol-function 'display-warning) #'ignore))
        (should (equal file (decklet-audio-file 42)))))))

;;; mpv daemon

(ert-deftest mpv-cleanup/forces-process-that-ignores-quit ()
  "A daemon that ignores the quit command is killed and forgotten."
  (let* ((process (make-process :name "decklet-audio-test" :command '("sleep" "30")))
         (decklet-audio--mpv-process process)
         (decklet-audio--mpv-idle-timer nil)
         (decklet-audio-mpv-socket
          (expand-file-name "decklet-audio-no-such.sock" temporary-file-directory)))
    (decklet-audio--mpv-cleanup)
    (should-not (process-live-p process))
    (should-not decklet-audio--mpv-process)))

(provide 'decklet-audio-test)

;;; decklet-audio-test.el ends here
