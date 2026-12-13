;;; decklet-images.el --- Per-card image sidecar for Decklet -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0"))
;; Keywords: multimedia, tools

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

;; Per-card images for Decklet.  Each card has at most one image file,
;; named by card id, so renames need no handling.  Deleting a card
;; deletes its image.  `decklet-images-mode' binds `i' to show the image
;; in a popup, and `I' and `M-i' to set it from a URL or a file.

;;; Code:

(require 'ansi-color)
(require 'cl-lib)
(require 'seq)
(require 'url)

(declare-function clear-image-cache "image.c" (&optional filter animation-cache))
(declare-function image-size "image.c" (spec &optional pixels frame))

(require 'decklet)

(defgroup decklet-images nil
  "Per-card image sidecar for Decklet."
  :group 'decklet)

(defcustom decklet-images-directory "images"
  "Directory for per-card images.
A relative name is resolved against `decklet-directory'."
  :type 'directory
  :group 'decklet-images)

(defcustom decklet-images-extensions
  '("png" "jpg" "jpeg" "gif" "webp")
  "Image file extensions recognized by `decklet-images'.
When multiple files exist for the same card, the earliest match in
this list wins."
  :type '(repeat string)
  :group 'decklet-images)

(defcustom decklet-images-default-extension "png"
  "Fallback file extension used when a download URL does not carry one."
  :type 'string
  :group 'decklet-images)

(defcustom decklet-images-review-indicator "[IMAGE]"
  "Indicator shown in review buffers for cards with images, or nil to hide."
  :type '(choice (const :tag "Hide indicator" nil)
                 string)
  :group 'decklet-images)

(defcustom decklet-images-edit-indicator "♣"
  "Indicator shown in the edit table's Image column, or nil to hide."
  :type '(choice (const :tag "Hide indicator" nil)
                 string)
  :group 'decklet-images)

(defface decklet-images-indicator-face
  '((t :inherit ansi-color-green :background reset :weight bold))
  "Face used for the review and edit indicators."
  :group 'decklet-images)

;; Storage paths

(defun decklet-images--directory ()
  "Return the absolute directory used for per-card image storage."
  (expand-file-name decklet-images-directory decklet-directory))

(defun decklet-images--target-path (card-id ext)
  "Return the target path for CARD-ID's image with extension EXT."
  (expand-file-name (format "%d.%s" card-id ext) (decklet-images--directory)))

(defun decklet-images-card-file (card-id)
  "Return the image file path for CARD-ID, or nil when no image exists.
When multiple extensions exist for the same card, the earliest
match in `decklet-images-extensions' wins."
  (seq-some (lambda (ext)
              (let ((path (decklet-images--target-path card-id ext)))
                (and (file-exists-p path) path)))
            decklet-images-extensions))

(defun decklet-images-file (word)
  "Return the image file path for WORD's card, or nil.
Nil when WORD has no card or the card has no image."
  (when-let* ((card-id (decklet-with-db
                         (decklet-get-card-id-by-word word))))
    (decklet-images-card-file card-id)))

(defun decklet-images--delete (card-id)
  "Delete CARD-ID's image files and close any popup showing them."
  (dolist (buffer (buffer-list))
    (when (eql card-id (buffer-local-value 'decklet-images--card-id buffer))
      (when-let* ((window (get-buffer-window buffer)))
        (delete-window window))
      (kill-buffer buffer)))
  (dolist (ext decklet-images-extensions)
    (delete-file (decklet-images--target-path card-id ext))))

;; Saving

(defun decklet-images--extension (path)
  "Return PATH's extension when it is a known image one, else the default."
  (let ((ext (downcase (or (file-name-extension path) ""))))
    (if (member ext decklet-images-extensions)
        ext
      decklet-images-default-extension)))

(defun decklet-images--install (card-id ext writer)
  "Install CARD-ID's EXT image by calling WRITER with the target path."
  (let* ((dir (decklet-images--directory))
         (target (decklet-images--target-path card-id ext)))
    (make-directory dir t)
    (funcall writer target)
    (when (fboundp 'clear-image-cache)
      (clear-image-cache target))
    (dolist (other-ext decklet-images-extensions)
      (unless (equal other-ext ext)
        (delete-file (decklet-images--target-path card-id other-ext))))
    (decklet-fire-one-card-event 'decklet-cards-field-updated-functions
                                 :card-id card-id :field 'image)
    target))

(defvar url-http-end-of-headers)
(defvar url-http-response-status)

(defun decklet-images--download (url file)
  "Write the body of a successful GET of URL to FILE.
Signal a `user-error' unless the server answers with a 2xx status."
  ;; Use `url-retrieve-synchronously' so non-2xx error pages are rejected.
  (let ((buffer (condition-case err
                    (url-retrieve-synchronously url t)
                  (error
                   (user-error "Failed to download image: %s"
                               (error-message-string err))))))
    (unless buffer
      (user-error "Failed to download image: no response from %s" url))
    (unwind-protect
        (with-current-buffer buffer
          (let ((status url-http-response-status))
            (unless (and (integerp status) (<= 200 status 299))
              (user-error "Failed to download image: HTTP status %s"
                          (or status "unknown"))))
          ;; `url-http' leaves the marker just before the newline that
          ;; ends the header block, so the body starts one byte later.
          ;; Writing that newline too would corrupt the image header.
          (let ((coding-system-for-write 'binary))
            (write-region (1+ url-http-end-of-headers)
                          (point-max) file nil 'silent)))
      (kill-buffer buffer))))

(defun decklet-images--maybe-delete (card-id word)
  "Confirm and delete CARD-ID's image, naming the card WORD in prompts."
  (cond
   ((not (decklet-images-card-file card-id))
    (message "No image to delete for \"%s\"" word))
   ((yes-or-no-p (format "Delete image for \"%s\"? " word))
    (decklet-images--delete card-id)
    (decklet-fire-one-card-event 'decklet-cards-field-updated-functions
                                 :card-id card-id :field 'image)
    (message "Deleted image for \"%s\"" word))
   (t
    (message "Cancelled"))))

(defun decklet-images--require-card-id (word)
  "Return WORD's card id, or signal a `user-error' when it has no card."
  (decklet-with-db
    (or (decklet-get-card-id-by-word word)
        (user-error "No Decklet card for \"%s\"" word))))

;;;###autoload
(defun decklet-images-set-url (&optional word url)
  "Download URL as WORD's image.
An empty URL offers to delete the existing image."
  (interactive)
  (let* ((word (or word (decklet-prompt-word "Set image URL for word: ")))
         (url (or url
                  (read-string
                   (format "Image URL for \"%s\" (empty to delete): " word))))
         (card-id (decklet-images--require-card-id word)))
    (cond
     ((string-empty-p url)
      (decklet-images--maybe-delete card-id word))
     ((not (string-match-p "\\`https?://" url))
      (user-error "Not an http(s) URL: %s" url))
     (t
      (decklet-images--install
       card-id
       (decklet-images--extension (car (url-path-and-query
                                        (url-generic-parse-url url))))
       (lambda (target) (decklet-images--download url target)))
      (message "Downloaded image for \"%s\"" word)))))

;;;###autoload
(defun decklet-images-set-file (&optional word file)
  "Copy local FILE in as WORD's image.
An empty FILE offers to delete the existing image."
  (interactive)
  (let* ((word (or word (decklet-prompt-word "Set image file for word: ")))
         (file (or file
                   (read-file-name
                    (format "Image file for \"%s\" (empty to delete): " word)
                    nil "" nil)))
         (card-id (decklet-images--require-card-id word)))
    (if (string-empty-p file)
        (decklet-images--maybe-delete card-id word)
      (decklet-images--install
       card-id (decklet-images--extension file)
       (lambda (target) (copy-file file target t)))
      (message "Saved image for \"%s\"" word))))

;; Popup display

(defvar-local decklet-images--card-id nil
  "Card id whose image this view buffer displays.")

(define-derived-mode decklet-images-view-mode special-mode "Decklet-Image"
  "Major mode for viewing a Decklet card image."
  (buffer-disable-undo)
  (setq-local cursor-type nil
              cursor-in-non-selected-windows nil
              quit-window-kill-buffer t)
  (when (boundp 'global-hl-line-mode)
    (setq-local global-hl-line-mode nil)))

(defun decklet-images--show-in-popup (word card-id path)
  "Display the image at PATH for WORD and CARD-ID in a centered popup."
  (let ((buffer (get-buffer-create (format "*Decklet Image: %s*" word))))
    (with-current-buffer buffer
      (decklet-images-view-mode)
      (setq decklet-images--card-id card-id))
    (pop-to-buffer buffer '(display-buffer-pop-up-window))
    (let* ((window (or (get-buffer-window buffer) (selected-window)))
           (win-w (window-body-width window t))
           (win-h (window-text-height window t))
           (image (create-image path nil nil
                                :max-width (max 1 (- win-w 16))
                                :max-height (max 1 (- win-h 16))))
           (top (max 0 (/ (- win-h (cdr (image-size image t))) 2))))
      (with-current-buffer buffer
        (let ((inhibit-read-only t))
          (erase-buffer)
          (when (> top 0)
            (insert (propertize " " 'display `(space :height (,top))) "\n"))
          (insert (propertize " " 'display `(space :align-to (- center (0.5 . ,image)))))
          (insert-image image)
          (goto-char (point-min)))))))

;;;###autoload
(defun decklet-images-show (&optional word)
  "Show the image for WORD in a popup window.
Interactively, resolve WORD via `decklet-prompt-word'."
  (interactive)
  (if (not (display-graphic-p))
      (message "Decklet-images popup requires a graphical frame")
    (let* ((word (or word (decklet-prompt-word "Show image for word: ")))
           (card-id (decklet-images--require-card-id word))
           (path (decklet-images-card-file card-id)))
      (if path
          (decklet-images--show-in-popup word card-id path)
        (message "No image for \"%s\"" word)))))

;; Review UI indicator

(defun decklet-images-component-indicator ()
  "Review UI component reporting whether the current card has an image.
Return an indicator line when an image exists, nil otherwise."
  (when (and decklet-images-review-indicator
             decklet-current-card-id
             (decklet-images-card-file decklet-current-card-id))
    (propertize decklet-images-review-indicator 'face 'decklet-images-indicator-face)))

(defun decklet-images--register-indicator ()
  "Show the image indicator on the same line as the card back indicator.
Without a card back indicator, append it to
`decklet-review-floating-components'.  Do nothing when it is already
registered."
  (let* ((indicator 'decklet-images-component-indicator)
         (back 'decklet-review-component-card-back-indicator)
         (vars '(decklet-review-fixed-components
                 decklet-review-floating-components))
         (already-registered
          (seq-some (lambda (var)
                      (memq indicator (flatten-tree (default-value var))))
                    vars)))
    (unless already-registered
      ;; Pair with the card-back indicator if present, otherwise append.
      (if-let* ((var (seq-find (lambda (var) (memq back (default-value var)))
                               vars)))
          (set-default var (cl-substitute
                            (list back 'decklet-review-component-space indicator)
                            back (default-value var) :count 1))
        (set-default 'decklet-review-floating-components
                     (append (default-value 'decklet-review-floating-components)
                             (list indicator)))))))

(defun decklet-images-edit-column-value (row)
  "Return the edit-view image indicator cell for ROW.
Nil when `decklet-images-edit-indicator' is nil or ROW's card has no
image."
  (when (and decklet-images-edit-indicator
             (decklet-images-card-file (plist-get row :card-id)))
    (propertize decklet-images-edit-indicator 'face 'decklet-images-indicator-face)))

(defconst decklet-images-edit-column
  (list :name "Image"
        :width 5
        :value #'decklet-images-edit-column-value)
  "Edit-table column descriptor for image presence.")

(defun decklet-images--register-edit-column ()
  "Insert `decklet-images-edit-column' after \"Back\" in `decklet-edit-columns'.
Append it at the end when \"Back\" is absent.  No-op if already present."
  (let ((cols (default-value 'decklet-edit-columns)))
    (unless (member decklet-images-edit-column cols)
      (let ((pos (seq-position cols "Back"
                               (lambda (col name)
                                 (equal (plist-get col :name) name)))))
        (set-default
         'decklet-edit-columns
         (if pos
             (append (seq-take cols (1+ pos))
                     (list decklet-images-edit-column)
                     (seq-drop cols (1+ pos)))
           (append cols (list decklet-images-edit-column))))))))

;; Lifecycle hook handlers

(defun decklet-images--on-cards-deleted (events)
  "Remove image files for each deleted card in EVENTS."
  (dolist (event events)
    (decklet-images--delete (plist-get event :card-id))))

;; Minor mode

(defvar-keymap decklet-images-mode-map
  :doc "Keymap for `decklet-images-mode'."
  "i"   #'decklet-images-show
  "I"   #'decklet-images-set-url
  "M-i" #'decklet-images-set-file)

;;;###autoload
(define-minor-mode decklet-images-mode
  "Bind keys to show, set and delete the current card's image.
Enable it from `decklet-review-mode-hook' and `decklet-edit-mode-hook'."
  :keymap decklet-images-mode-map)

;; Registered at load time so deleting a card removes its image even
;; when `decklet-images-mode' is off.

(add-hook 'decklet-cards-deleted-functions #'decklet-images--on-cards-deleted)
(decklet-images--register-edit-column)
(decklet-images--register-indicator)

(provide 'decklet-images)

;;; decklet-images.el ends here
