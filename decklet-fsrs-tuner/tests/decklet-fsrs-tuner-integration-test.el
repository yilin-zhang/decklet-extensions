;;; decklet-fsrs-tuner-integration-test.el --- Tests for decklet-fsrs-tuner -*- lexical-binding: t; -*-

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'fsrs)
(require 'decklet-test-helpers)

(setq decklet-fsrs-tuner-auto-apply nil)
(require 'decklet-fsrs-tuner)

(ert-deftest decklet-fsrs-tuner-integration/apply-feeds-real-scheduler ()
  "Applying a tuned vector installs it and the FSRS scheduler accepts it."
  (decklet-test--with-temp-db
    (let* ((decklet-fsrs-tuner-output-file "fsrs-tuner/parameters.json")
           (file (decklet-fsrs-tuner--output-file))
           (params (let ((v (copy-sequence fsrs-default-parameters)))
                     (aset v 0 (+ (aref v 0) 0.01))
                     (append v nil))))
      (should (string-prefix-p (expand-file-name decklet-directory) file))
      (make-directory (file-name-directory file) t)
      (with-temp-file file
        (insert (json-encode `((parameters . ,(vconcat params))))))
      (let ((applied (decklet-fsrs-tuner-apply)))
        (should (= 21 (length applied)))
        (should (cl-every #'floatp applied))
        (should (equal applied decklet-fsrs-parameters))
        (should (equal applied
                       (fsrs-scheduler-parameters (decklet--get-fsrs-scheduler))))
        (let ((meta (make-decklet-card-meta :card-id 1)))
          (should (numberp (decklet--simulate-review-interval meta 3))))))))

(ert-deftest decklet-fsrs-tuner-integration/invalid-or-missing-file-leaves-parameters-alone ()
  "Output that is missing or would break scheduling is rejected cleanly."
  (decklet-test--with-temp-db
    (let* ((decklet-fsrs-tuner-output-file "fsrs-tuner/parameters.json")
           (file (decklet-fsrs-tuner--output-file)))
      (dolist (content
               '(:missing
                 "{\"parameters\":[1.0,2.0,3.0]}"
                 "{\"metrics\":{}}"
                 "{\"parameters\":[0.21,1.29,2.31,8.29,6.41,0.83,3.01,0.001,1.87,0.16,0.79,1.48,0.06,0.26,1.64,0.60,1.87,0.54,0.09,0.06,99.0]}"
                 "{not json"))
        (let ((decklet-fsrs-parameters :unchanged))
          (if (eq content :missing)
              (delete-file file)
            (make-directory (file-name-directory file) t)
            (with-temp-file file (insert content)))
          (should-not (decklet-fsrs-tuner-apply))
          (should (eq decklet-fsrs-parameters :unchanged)))))))

(ert-deftest decklet-fsrs-tuner-integration/sentinel-handles-killed-buffer-and-deck-switch ()
  "Sentinel survives a killed log buffer and skips apply after a deck switch."
  (decklet-test--with-temp-db
    (let* ((decklet-fsrs-tuner-auto-apply t)
           (decklet-fsrs-parameters :original)
           (decklet-fsrs-tuner--applied-file nil)
           (sentinel nil)
           (fake-proc 'fake-proc))
      (cl-letf (((symbol-function 'start-process)
                 (lambda (&rest _) fake-proc))
                ((symbol-function 'set-process-query-on-exit-flag) #'ignore)
                ((symbol-function 'set-process-sentinel)
                 (lambda (_proc fn) (setq sentinel fn)))
                ((symbol-function 'process-status) (lambda (_) 'exit))
                ((symbol-function 'process-exit-status) (lambda (_) 0)))
        (decklet-fsrs-tuner-run)
        (kill-buffer decklet-fsrs-tuner--run-buffer-name)
        ;; Simulate switching to another deck before tuning completes.
        (let ((decklet-directory (expand-file-name "other-deck/" tmp-dir)))
          (funcall sentinel fake-proc "finished\n")
          (should (eq decklet-fsrs-parameters :original)))))))

(provide 'decklet-fsrs-tuner-integration-test)
;;; decklet-fsrs-tuner-integration-test.el ends here
