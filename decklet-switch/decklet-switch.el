;;; decklet-switch.el --- Switch between multiple Decklet decks -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "30.1") (decklet "0.1.0"))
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

;; Lets you keep more than one Decklet deck (for example, one per
;; language) and switch between them inside a running Emacs.
;;
;; Configure `decklet-switch-decks' with deck names, directories, and
;; optional per-deck variable overrides or `:on-switch' callbacks, then
;; run `M-x decklet-switch'.  Switching refuses while a Decklet
;; session is active or any card back buffer has unsaved edits, closes
;; unmodified card back popups, restores any variables overridden by
;; the previous deck, updates `decklet-directory', applies the new
;; deck's overrides, and runs `decklet-switch-after-hook'.

;;; Code:

(require 'seq)
(require 'subr-x)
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
                this deck; previous overrides are restored on switch.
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

(defvar decklet-switch--base-values (make-hash-table :test #'eq)
  "Map from overridden variable symbols to their pre-override defaults.")

(defvar decklet-switch--applied-vars nil
  "List of variable symbols currently overridden by the active deck.")

(defun decklet-switch--parse-spec (name spec)
  "Validate SPEC for deck NAME and return (DIRECTORY VARS ON-SWITCH)."
  (cond
   ((stringp spec)
    (when (string-empty-p spec)
      (user-error "Deck %S has an empty directory" name))
    (list spec nil nil))
   ((and (listp spec) (keywordp (car spec)))
    (let ((dir (plist-get spec :directory))
          (vars (plist-get spec :vars))
          (on-switch (plist-get spec :on-switch)))
      (unless (and (stringp dir) (not (string-empty-p dir)))
        (user-error "Deck %S is missing a valid :directory" name))
      (unless (listp vars)
        (user-error "Deck %S :vars must be an alist of (SYMBOL . VALUE)" name))
      (dolist (item vars)
        (unless (and (consp item) (symbolp (car item)))
          (user-error "Deck %S :vars entry must be (SYMBOL . VALUE), got %S"
                      name item)))
      (when (assq 'decklet-directory vars)
        (user-error "Deck %S: use :directory instead of :vars for `decklet-directory'"
                    name))
      (when (and on-switch (not (functionp on-switch)))
        (user-error "Deck %S :on-switch must be a function" name))
      (list dir vars on-switch)))
   (t
    (user-error "Invalid deck spec for %S" name))))

(defun decklet-switch--set-var (symbol value)
  "Set SYMBOL's default value to VALUE, invoking any custom `:set' setter."
  (funcall (or (get symbol 'custom-set) #'set-default) symbol value))

(defun decklet-switch--restore-vars ()
  "Restore every variable overridden by the previous deck."
  (dolist (sym decklet-switch--applied-vars)
    (let ((base (gethash sym decklet-switch--base-values decklet-switch--unbound)))
      (remhash sym decklet-switch--base-values)
      (if (eq base decklet-switch--unbound)
          ;; If a defcustom loaded while the override was active, reset to
          ;; its standard value rather than leaving a loaded option void.
          (if-let* ((std (get sym 'standard-value)))
              (decklet-switch--set-var sym (eval (car std) t))
            (makunbound sym))
        (decklet-switch--set-var sym base))))
  (setq decklet-switch--applied-vars nil))

(defun decklet-switch--apply-vars (vars)
  "Apply VARS alist, snapshotting each symbol's baseline before changing it."
  (dolist (entry vars)
    (let ((sym (car entry))
          (val (cdr entry)))
      (unless (memq sym decklet-switch--applied-vars)
        (puthash sym
                 (if (default-boundp sym)
                     (default-value sym)
                   decklet-switch--unbound)
                 decklet-switch--base-values)
        (push sym decklet-switch--applied-vars))
      (decklet-switch--set-var sym val))))

(defun decklet-switch--card-back-buffers ()
  "Return live buffers with `decklet-card-back-mode' enabled."
  (seq-filter (lambda (buf)
                (with-current-buffer buf
                  (bound-and-true-p decklet-card-back-mode)))
              (buffer-list)))

(defun decklet-switch--check-ready ()
  "Signal a `user-error' unless Decklet is idle and safe to switch.
Close any unmodified card back popups so they do not stay bound to
the previous deck."
  (when (decklet-session-active-p)
    (user-error "Decklet session is active; run `decklet-disconnect' first"))
  (let ((popups (decklet-switch--card-back-buffers)))
    (when (seq-some #'buffer-modified-p popups)
      (user-error
       "Unsaved card back buffers exist; save or discard them first"))
    (dolist (buf popups)
      (kill-buffer buf))))

(defun decklet-switch--read-name ()
  "Prompt for a deck name from `decklet-switch-decks'."
  (unless decklet-switch-decks
    (user-error "No decks configured in `decklet-switch-decks'"))
  (completing-read "Switch Decklet deck: "
                   (mapcar #'car decklet-switch-decks)
                   nil t nil 'decklet-switch--history))

;;;###autoload
(defun decklet-switch (name)
  "Switch the active Decklet deck to NAME.
NAME must match a key in `decklet-switch-decks'.  Refuse to switch
while a Decklet session is active or any card back buffer has
unsaved edits.  Restore variables overridden by the previous deck,
update `decklet-directory', apply the new deck's `:vars', call its
`:on-switch' function if given, and run `decklet-switch-after-hook'."
  (interactive (list (decklet-switch--read-name)))
  (let ((entry (assoc name decklet-switch-decks)))
    (unless entry
      (user-error "Unknown Decklet deck: %S" name))
    (pcase-let ((`(,dir ,vars ,on-switch)
                 (decklet-switch--parse-spec name (cdr entry))))
      (decklet-switch--check-ready)
      (let ((resolved-dir (file-name-as-directory (expand-file-name dir))))
        (decklet-switch--restore-vars)
        (setq decklet-directory resolved-dir)
        (decklet-switch--apply-vars vars)
        (setq decklet-switch-current name)
        (when on-switch
          (funcall on-switch))
        (run-hooks 'decklet-switch-after-hook)
        (when (called-interactively-p 'any)
          (message "Switched Decklet to %s (%s)" name resolved-dir))
        name))))

(provide 'decklet-switch)

;;; decklet-switch.el ends here
