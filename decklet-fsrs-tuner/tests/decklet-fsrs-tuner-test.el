;;; decklet-fsrs-tuner-test.el --- ERT tests for decklet-fsrs-tuner -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(let ((test-dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path (expand-file-name ".." test-dir))
  (add-to-list 'load-path test-dir))

;; Neutralize the auto-apply-on-load behavior during test loading; we
;; test the function directly with fixtures instead.
(setq decklet-fsrs-tuner-auto-apply nil)
(require 'decklet-fsrs-tuner)

;;; Helpers ------------------------------------------------------------------

(defun decklet-fsrs-tuner-test--write (path content)
  "Write CONTENT to PATH, creating parent directories as needed."
  (make-directory (file-name-directory path) t)
  (with-temp-file path (insert content)))

(defmacro decklet-fsrs-tuner-test--with-tmp-output (var &rest body)
  "Bind VAR to a fresh temp output path and run BODY, cleaning up on exit."
  (declare (indent 1) (debug t))
  `(let* ((tmp (make-temp-file "decklet-fsrs-tuner-test-" nil ".json"))
          (,var tmp)
          (decklet-fsrs-tuner-output-file tmp)
          (decklet-fsrs-parameters nil))
     (unwind-protect
         (progn ,@body)
       (when (file-exists-p tmp) (delete-file tmp)))))

;;; apply --------------------------------------------------------------------

(ert-deftest apply/invalid-or-missing-file-leaves-parameters-alone ()
  "Output that is missing or would break scheduling is rejected cleanly."
  (dolist (content
           '(;; Missing output file.
             :missing
             ;; Too few weights, or none at all.
             "{\"parameters\":[1.0,2.0,3.0]}"
             "{\"metrics\":{}}"
             ;; A weight outside the FSRS bounds would break the first review.
             "{\"parameters\":[0.21,1.29,2.31,8.29,6.41,0.83,3.01,0.001,1.87,0.16,0.79,1.48,0.06,0.26,1.64,0.60,1.87,0.54,0.09,0.06,99.0]}"
             ;; Not JSON.
             "{not json"))
    (decklet-fsrs-tuner-test--with-tmp-output out
      (let ((decklet-fsrs-parameters :unchanged))
        (if (eq content :missing)
            (delete-file out)
          (decklet-fsrs-tuner-test--write out content))
        (should-not (decklet-fsrs-tuner-apply))
        (should (eq decklet-fsrs-parameters :unchanged))))))

(provide 'decklet-fsrs-tuner-test)

;;; decklet-fsrs-tuner-test.el ends here
