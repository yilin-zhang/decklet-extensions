;;; decklet-switch.el --- Switch between multiple Decklet decks -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0"))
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

;; Keep more than one Decklet deck (for example, one per language) and
;; switch between them inside a running Emacs.  Configure
;; `decklet-switch-decks' and run `M-x decklet-switch'.

;;; Code:

(require 'decklet)

(defgroup decklet-switch nil
  "Switch between multiple Decklet decks."
  :group 'decklet)

(defcustom decklet-switch-decks nil
  "Alist of named Decklet decks.
Each element has either the short form (NAME . DIRECTORY) or the
full form (NAME . PLIST).  PLIST must contain `:directory' and may
also contain:
  `:vars'       alist of (SYMBOL . VALUE) overrides active while on
                this deck.  Previous overrides are restored on switch.
  `:on-switch'  zero-argument function called after switching to this
                deck."
  :type '(alist :key-type (string :tag "Deck name")
                :value-type
                (choice (directory :tag "Directory")
                        (plist :tag "Deck options"
                               :options
                               ((:directory directory)
                                (:vars (alist :key-type symbol
                                              :value-type sexp))
                                (:on-switch function)))))
  :group 'decklet-switch)

(defcustom decklet-switch-after-hook nil
  "Normal hook run after switching to a Decklet deck."
  :type 'hook
  :group 'decklet-switch)

(defvar decklet-switch-current nil
  "Name of the active deck chosen via `decklet-switch', or nil.")

(defvar decklet-switch--history nil
  "Minibuffer history for `decklet-switch'.")

(defconst decklet-switch--unbound (make-symbol "decklet-switch-unbound")
  "Sentinel marking a variable that was unbound before a deck override.")

(defvar decklet-switch--applied-vars nil
  "Alist of (SYMBOL . BASE-VALUE) for variables overridden by the active deck.")

(defun decklet-switch--parse-spec (name spec)
  "Return (DIRECTORY VARS ON-SWITCH) for deck NAME's SPEC."
  (let* ((plist (and (listp spec) spec))
         (dir (if (stringp spec) spec (plist-get plist :directory)))
         (vars (plist-get plist :vars))
         (on-switch (plist-get plist :on-switch)))
    (unless (and (stringp dir) (not (string-empty-p dir)))
      (user-error "Deck %S is missing a valid :directory" name))
    (when (assq 'decklet-directory vars)
      (user-error "Deck %S: set `decklet-directory' with :directory" name))
    (list dir vars on-switch)))

(defun decklet-switch--set-var (symbol value)
  "Set SYMBOL's default value to VALUE, invoking any custom `:set' setter."
  (funcall (or (get symbol 'custom-set) #'set-default) symbol value))

(defun decklet-switch--restore-vars ()
  "Restore every variable overridden by the previous deck."
  (pcase-dolist (`(,sym . ,base) decklet-switch--applied-vars)
    (if (eq base decklet-switch--unbound)
        ;; Reset a defcustom loaded while overridden to its standard value.
        (if-let* ((std (get sym 'standard-value)))
            (decklet-switch--set-var sym (eval (car std) t))
          (makunbound sym))
      (decklet-switch--set-var sym base)))
  (setq decklet-switch--applied-vars nil))

(defun decklet-switch--apply-vars (vars)
  "Apply VARS alist, snapshotting each symbol's baseline before changing it."
  (pcase-dolist (`(,sym . ,val) vars)
    (unless (assq sym decklet-switch--applied-vars)
      (push (cons sym (if (default-boundp sym)
                          (default-value sym)
                        decklet-switch--unbound))
            decklet-switch--applied-vars))
    (decklet-switch--set-var sym val)))

(defun decklet-switch--read-name ()
  "Prompt for a deck name from `decklet-switch-decks'."
  (unless decklet-switch-decks
    (user-error "No decks configured in `decklet-switch-decks'"))
  (completing-read "Switch Decklet deck: "
                   (mapcar #'car decklet-switch-decks)
                   nil t nil 'decklet-switch--history))

;;;###autoload
(defun decklet-switch (name)
  "Switch the active Decklet deck to NAME from `decklet-switch-decks'.
Refuse to switch while a Decklet session is active."
  (interactive (list (decklet-switch--read-name)))
  (let ((entry (assoc name decklet-switch-decks)))
    (unless entry
      (user-error "Unknown Decklet deck: %S" name))
    (pcase-let ((`(,dir ,vars ,on-switch)
                 (decklet-switch--parse-spec name (cdr entry))))
      (when (decklet-session-active-p)
        (user-error "Decklet session is active; run `decklet-disconnect' first"))
      (let ((resolved-dir (file-name-as-directory (expand-file-name dir)))
            (old-dir (default-value 'decklet-directory))
            (old-current decklet-switch-current)
            (old-applied (copy-alist decklet-switch--applied-vars))
            (old-values
             (mapcar (lambda (applied)
                       (let ((sym (car applied)))
                         (cons sym (if (default-boundp sym)
                                       (default-value sym)
                                     decklet-switch--unbound))))
                     decklet-switch--applied-vars)))
        (condition-case err
            (progn
              (decklet-switch--restore-vars)
              (set-default 'decklet-directory resolved-dir)
              (decklet-switch--apply-vars vars)
              (setq decklet-switch-current name)
              (when on-switch
                (funcall on-switch)))
          (error
           (decklet-switch--restore-vars)
           (set-default 'decklet-directory old-dir)
           (setq decklet-switch-current old-current)
           (pcase-dolist (`(,sym . ,val) old-values)
             (unless (eq val decklet-switch--unbound)
               (decklet-switch--set-var sym val)))
           (setq decklet-switch--applied-vars old-applied)
           (signal (car err) (cdr err))))
        (run-hooks 'decklet-switch-after-hook)
        (when (called-interactively-p 'any)
          (message "Switched Decklet to %s (%s)" name resolved-dir))
        name))))

(provide 'decklet-switch)

;;; decklet-switch.el ends here
