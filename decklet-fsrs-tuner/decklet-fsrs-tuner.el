;;; decklet-fsrs-tuner.el --- Fine-tune Decklet FSRS parameters -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0") (fsrs "6.0"))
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

;; Fits `decklet-fsrs-parameters' to `decklet-review-log-file' using
;; py-fsrs's optimizer.  The bundled Python tool writes the fitted
;; weights to JSON, and `decklet-fsrs-tuner-apply' loads them into
;; Decklet.

;;; Code:

(require 'cl-lib)
(require 'fsrs)

(require 'decklet)

(defgroup decklet-fsrs-tuner nil
  "Fine-tune Decklet FSRS parameters from the review log."
  :group 'decklet)

(defcustom decklet-fsrs-tuner-output-file "fsrs-tuner/parameters.json"
  "File the tuned parameters are written to.
A relative name is resolved against `decklet-directory'."
  :type 'file
  :group 'decklet-fsrs-tuner)

(defcustom decklet-fsrs-tuner-min-reviews 400
  "Minimum effective (non-voided) reviews required before tuning runs."
  :type 'integer
  :group 'decklet-fsrs-tuner)

(defcustom decklet-fsrs-tuner-auto-apply t
  "When non-nil, apply cached tuned parameters automatically."
  :type 'boolean
  :group 'decklet-fsrs-tuner)

(defconst decklet-fsrs-tuner--project-directory
  (file-name-directory
   (or load-file-name (locate-library "decklet-fsrs-tuner") default-directory))
  "Directory containing the decklet-fsrs-tuner Python project.")

(defvar decklet-fsrs-tuner--run-buffer-name "*Decklet FSRS Tuner*"
  "Buffer used to capture tuner output.")

(defvar decklet-fsrs-tuner--applied-file nil
  "Resolved path of the parameters file last applied by this package.")

(defun decklet-fsrs-tuner--output-file ()
  "Return the resolved output parameters JSON path."
  (expand-file-name decklet-fsrs-tuner-output-file decklet-directory))

(defun decklet-fsrs-tuner--append-log (line)
  "Append LINE to the tuner output buffer with a timestamp."
  (with-current-buffer (get-buffer-create decklet-fsrs-tuner--run-buffer-name)
    (goto-char (point-max))
    (unless (bolp) (insert "\n"))
    (insert (format-time-string "[%Y-%m-%d %H:%M:%S] ") line "\n")))

(defun decklet-fsrs-tuner--valid-parameters-p (params)
  "Return non-nil when PARAMS is a valid 21-float FSRS parameter vector."
  (and (vectorp params)
       (= (length params) (length fsrs-default-parameters))
       (cl-every (lambda (v lo hi) (<= lo v hi))
                 params
                 fsrs-lower-bounds-parameters
                 fsrs-upper-bounds-parameters)))

(defun decklet-fsrs-tuner--read-parameters (file)
  "Return the validated parameter vector saved in FILE, or nil."
  (condition-case err
      (let* ((parsed (with-temp-buffer
                       (insert-file-contents file)
                       (json-parse-buffer :object-type 'alist
                                          :array-type 'array)))
             (raw (and (listp parsed) (alist-get 'parameters parsed)))
             (params (and (vectorp raw)
                          (cl-every #'numberp raw)
                          (cl-map 'vector #'float raw))))
        (unless (decklet-fsrs-tuner--valid-parameters-p params)
          (error "Invalid FSRS parameters"))
        params)
    (file-missing nil)
    (error
     (message "Decklet FSRS tuner: ignoring %s: %s"
              file (error-message-string err))
     nil)))

;;;###autoload
(defun decklet-fsrs-tuner-apply ()
  "Load the cached tuned parameters and apply them to Decklet.
Returns the parameter vector on success, nil if no output file is
available or it could not be parsed."
  (interactive)
  (let* ((file (decklet-fsrs-tuner--output-file))
         (params (decklet-fsrs-tuner--read-parameters file)))
    (if (null params)
        (when (called-interactively-p 'any)
          (message "Decklet FSRS tuner: no usable parameters at %s" file))
      (setq decklet-fsrs-parameters params
            decklet-fsrs-tuner--applied-file file)
      (when (called-interactively-p 'any)
        (message "Decklet FSRS tuner: applied %d parameters from %s"
                 (length params) file))
      params)))

(defun decklet-fsrs-tuner--sync-for-deck ()
  "Keep `decklet-fsrs-parameters' aligned with the active deck's output file."
  (when decklet-fsrs-tuner-auto-apply
    (let ((file (decklet-fsrs-tuner--output-file)))
      (unless (equal file decklet-fsrs-tuner--applied-file)
        (cond
         ((decklet-fsrs-tuner-apply) nil)
         (decklet-fsrs-tuner--applied-file
          (setq decklet-fsrs-parameters nil
                decklet-fsrs-tuner--applied-file nil)))))))

;;;###autoload
(defun decklet-fsrs-tuner-run ()
  "Run the FSRS parameter tuner asynchronously.
On success, apply the new parameters automatically when
`decklet-fsrs-tuner-auto-apply' is non-nil and the same deck is still
active."
  (interactive)
  (let* ((default-directory (file-name-as-directory
                             (expand-file-name decklet-fsrs-tuner--project-directory)))
         (buffer (get-buffer-create decklet-fsrs-tuner--run-buffer-name))
         (active-process (get-process "decklet-fsrs-tuner"))
         (output-file (decklet-fsrs-tuner--output-file))
         (args (list "run" "decklet-fsrs-tuner"
                     "--log" (decklet-review-log-file)
                     "--output" output-file
                     "--min-reviews" (number-to-string
                                      decklet-fsrs-tuner-min-reviews))))
    (when (and active-process (process-live-p active-process))
      (user-error "Decklet FSRS tuner is already running"))
    (decklet-fsrs-tuner--append-log (format "Start: uv %s" (string-join args " ")))
    (let ((process (apply #'start-process "decklet-fsrs-tuner" buffer "uv" args)))
      (set-process-query-on-exit-flag process nil)
      (set-process-sentinel
       process
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (let ((exit-code (process-exit-status proc)))
             (when (buffer-live-p buffer)
               (decklet-fsrs-tuner--append-log
                (format "Done: exit code %d" exit-code)))
             (if (= 0 exit-code)
                 (if (and decklet-fsrs-tuner-auto-apply
                          (equal output-file (decklet-fsrs-tuner--output-file))
                          (decklet-fsrs-tuner-apply))
                     (message "Decklet FSRS tuner finished; applied parameters from %s"
                              output-file)
                   (message "Decklet FSRS tuner finished; run `decklet-fsrs-tuner-apply' to apply"))
               (message "Decklet FSRS tuner failed (exit %d); see %s"
                        exit-code decklet-fsrs-tuner--run-buffer-name)
               (when (buffer-live-p buffer)
                 (display-buffer buffer)))))))
      (message "Decklet FSRS tuner started..."))))

;; Auto-apply cached parameters on load and when switching decks.
;; A missing or bad file only shows a message, so loading still works.

(add-hook 'decklet-db-pre-connect-hook #'decklet-fsrs-tuner--sync-for-deck)
(decklet-fsrs-tuner--sync-for-deck)

(provide 'decklet-fsrs-tuner)

;;; decklet-fsrs-tuner.el ends here
