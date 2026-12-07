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
(require 'subr-x)

(require 'decklet)

(defgroup decklet-fsrs-tuner nil
  "Fine-tune Decklet FSRS parameters from the review log."
  :group 'decklet)

(defcustom decklet-fsrs-tuner-project-directory
  (file-name-directory
   (or load-file-name (locate-library "decklet-fsrs-tuner") default-directory))
  "Directory containing the decklet-fsrs-tuner project."
  :type 'directory
  :group 'decklet-fsrs-tuner)

(defcustom decklet-fsrs-tuner-output-file "fsrs-tuner/parameters.json"
  "File the tuned parameters are written to.
A relative name is resolved against `decklet-directory'."
  :type 'file
  :group 'decklet-fsrs-tuner)

(defcustom decklet-fsrs-tuner-min-reviews 400
  "Minimum effective (non-voided) reviews required before tuning runs.
Passed through to the Python tool as `--min-reviews'.  py-fsrs
recommends at least a few hundred reviews before tuning produces
meaningful results."
  :type 'integer
  :group 'decklet-fsrs-tuner)

(defcustom decklet-fsrs-tuner-command "uv"
  "Command used to invoke the Python CLI."
  :type 'string
  :group 'decklet-fsrs-tuner)

(defcustom decklet-fsrs-tuner-cli-name "decklet-fsrs-tuner"
  "CLI entrypoint name used with `decklet-fsrs-tuner-command'."
  :type 'string
  :group 'decklet-fsrs-tuner)

(defcustom decklet-fsrs-tuner-auto-apply t
  "When non-nil, apply the cached parameters on load if the output file exists.
Set to nil to require an explicit `M-x decklet-fsrs-tuner-apply'."
  :type 'boolean
  :group 'decklet-fsrs-tuner)

(defvar decklet-fsrs-tuner--run-buffer-name "*Decklet FSRS Tuner*"
  "Buffer used to capture tuner output.")

(defconst decklet-fsrs-tuner--parameter-count (length fsrs-lower-bounds-parameters)
  "Number of floats in an FSRS-6 parameter vector.
The tuner output is rejected unless the `parameters' array has
exactly this length.")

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

(defun decklet-fsrs-tuner--out-of-bounds (params)
  "Return the first (INDEX VALUE LOWER UPPER) in PARAMS outside FSRS bounds.
Return nil when all are inside.  The scheduler checks the bounds
when it is built, so a bad weight would break the first review."
  (cl-loop for value across params
           for lower across fsrs-lower-bounds-parameters
           for upper across fsrs-upper-bounds-parameters
           for index from 0
           unless (and (numberp value) (<= lower value upper))
           return (list index value lower upper)))

(defun decklet-fsrs-tuner--read-parameters (file)
  "Return the parameter vector saved in FILE, or nil.
A missing FILE returns nil quietly.  A malformed file, a wrong
number of weights or a weight out of bounds is reported, and
nil is returned."
  (when-let* ((parsed
               (condition-case err
                   (with-temp-buffer
                     (insert-file-contents file)
                     (json-parse-buffer :object-type 'alist
                                        :array-type 'array))
                 (file-missing nil)
                 ((file-error json-error)
                  (message "Decklet FSRS tuner: failed to parse %s: %s"
                           file (error-message-string err))
                  nil))))
    (let ((params (and (listp parsed) (alist-get 'parameters parsed))))
      (if (not (and (vectorp params)
                    (= decklet-fsrs-tuner--parameter-count (length params))))
          (progn
            (message "Decklet FSRS tuner: %s does not hold %d parameters"
                     file decklet-fsrs-tuner--parameter-count)
            nil)
        (if-let* ((oob (decklet-fsrs-tuner--out-of-bounds params)))
            (pcase-let ((`(,index ,value ,lower ,upper) oob))
              (message "Decklet FSRS tuner: parameter %d in %s is %S, outside [%s, %s]"
                       index file value lower upper)
              nil)
          (cl-map 'vector #'float params))))))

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
On success, offer to apply the new parameters immediately."
  (interactive)
  (let* ((default-directory (file-name-as-directory
                             (expand-file-name decklet-fsrs-tuner-project-directory)))
         (buffer (get-buffer-create decklet-fsrs-tuner--run-buffer-name))
         (active-process (get-process "decklet-fsrs-tuner"))
         (args (list "run" decklet-fsrs-tuner-cli-name
                     "--log" (decklet-review-log-file)
                     "--output" (decklet-fsrs-tuner--output-file)
                     "--min-reviews" (number-to-string
                                      decklet-fsrs-tuner-min-reviews))))
    (when (and active-process (process-live-p active-process))
      (user-error "Decklet FSRS tuner is already running"))
    (decklet-fsrs-tuner--append-log
     (format "Start: %s %s" decklet-fsrs-tuner-command (string-join args " ")))
    (let ((process (apply #'start-process
                          "decklet-fsrs-tuner" buffer
                          decklet-fsrs-tuner-command args)))
      (set-process-query-on-exit-flag process nil)
      (set-process-sentinel
       process
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (let ((exit-code (process-exit-status proc)))
             (decklet-fsrs-tuner--append-log
              (format "Done: exit code %d" exit-code))
             (if (= 0 exit-code)
                 (when (y-or-n-p "Decklet FSRS tuner finished.  Apply new parameters now? ")
                   (decklet-fsrs-tuner-apply))
               (message "Decklet FSRS tuner failed (exit %d); see %s"
                        exit-code decklet-fsrs-tuner--run-buffer-name)
               (display-buffer (process-buffer proc)))))))
      (message "Decklet FSRS tuner started..."))))

;; Auto-apply cached parameters on load and when switching decks.
;; A missing or bad file only shows a message, so loading still works.

(add-hook 'decklet-db-pre-connect-hook #'decklet-fsrs-tuner--sync-for-deck)
(decklet-fsrs-tuner--sync-for-deck)

(provide 'decklet-fsrs-tuner)

;;; decklet-fsrs-tuner.el ends here
