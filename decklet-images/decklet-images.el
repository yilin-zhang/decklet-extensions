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
(require 'subr-x)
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

(defcustom decklet-images-popup-padding 1
  "Inset, in characters, between the scaled image and the window edges.
Applied symmetrically on each axis when scaling the image to fit."
  :type 'integer
  :group 'decklet-images)

(defcustom decklet-images-review-indicator "[IMAGE]"
  "When non-nil, the review UI shows this indicator for cards with images.
Takes effect on the next review render."
  :type '(choice (const :tag "Hide indicator" nil)
                 string)
  :group 'decklet-images)

(defcustom decklet-images-edit-indicator "♣"
  "When non-nil, the edit table shows this in the Image column.
Takes effect on the next edit table refresh."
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
  (decklet-card-sidecar-file (decklet-images--directory) card-id ext))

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

(defun decklet-images--stage-and-install (card-id ext writer)
  "Atomically install CARD-ID's EXT image populated by WRITER.
WRITER receives a temporary sibling path.  Existing images are
preserved if it signals, and obsolete extensions are removed only
after the replacement succeeds."
  (let* ((dir (decklet-images--directory))
         (target (decklet-images--target-path card-id ext))
         ;; Staging beside the target keeps `rename-file' an atomic swap
         ;; on one filesystem.
         (tmp (concat (make-temp-name
                       (expand-file-name ".decklet-images-tmp-" dir))
                      "." ext)))
    (make-directory dir t)
    (unwind-protect
        (progn
          (funcall writer tmp)
          (rename-file tmp target t)
          (setq tmp nil)
          ;; The image cache is keyed by the file name, so replacing an
          ;; image at the same path would otherwise keep showing the old
          ;; pixels until Emacs evicts that cache entry.
          (when (fboundp 'clear-image-cache)
            (clear-image-cache target))
          (dolist (other-ext decklet-images-extensions)
            (unless (equal other-ext ext)
              (delete-file (decklet-images--target-path card-id other-ext))))
          (decklet-fire-one-card-event 'decklet-cards-field-updated-functions
                                       :card-id card-id :field 'image)
          target)
      (when tmp
        (delete-file tmp)))))

(defvar url-http-end-of-headers)
(defvar url-http-response-status)

(defun decklet-images--download (url file)
  "Write the body of a successful GET of URL to FILE.
Signal a `user-error' unless the server answers with a 2xx status.
`url-copy-file' saves whatever body comes back, so a 404 or 403 page
would otherwise be installed as the image."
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

(defun decklet-images--require-card (word)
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
         (card-id (decklet-images--require-card word)))
    (cond
     ((string-empty-p url)
      (decklet-images--maybe-delete card-id word))
     ((not (string-match-p "\\`https?://" url))
      (user-error "Not an http(s) URL: %s" url))
     (t
      (decklet-images--stage-and-install
       card-id
       (decklet-images--extension (car (url-path-and-query
                                        (url-generic-parse-url url))))
       (lambda (tmp) (decklet-images--download url tmp)))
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
         (card-id (decklet-images--require-card word)))
    (if (string-empty-p file)
        (decklet-images--maybe-delete card-id word)
      (decklet-images--stage-and-install
       card-id (decklet-images--extension file)
       (lambda (tmp) (copy-file file tmp t)))
      (message "Saved image for \"%s\"" word))))

;; Popup display

(defun decklet-images-quit ()
  "Close the Decklet image popup and kill its buffer."
  (interactive nil decklet-images-view-mode)
  (quit-window t))

(defvar-keymap decklet-images-view-mode-map
  :doc "Keymap for `decklet-images-view-mode'."
  :parent special-mode-map
  "q" #'decklet-images-quit)

(defvar-local decklet-images--current-path nil
  "Absolute path of the image displayed in this view buffer.")

(defvar-local decklet-images--card-id nil
  "Card id whose image this view buffer displays.")

(defvar-local decklet-images--last-window-pixels nil
  "Window size (PIXEL-WIDTH . PIXEL-HEIGHT) at the last render.
A resize to the same size skips the re-render.")

(define-derived-mode decklet-images-view-mode special-mode "Decklet-Image"
  "Major mode for viewing a Decklet card image in a popup buffer."
  (buffer-disable-undo)
  (setq-local cursor-type nil))

(defun decklet-images--render-centered (buffer &optional window)
  "Render `decklet-images--current-path' centered in BUFFER's WINDOW.
The image is scaled to fit inside `decklet-images-popup-padding'
characters of margin.  Do nothing when BUFFER is not shown."
  (when-let* ((window (or window (get-buffer-window buffer))))
    (with-current-buffer buffer
      (pcase-let* ((win-w-px (window-pixel-width window))
                   (win-h-px (window-text-height window t))
                   (pad-px-w (* decklet-images-popup-padding (frame-char-width)))
                   (pad-px-h (* decklet-images-popup-padding
                                (default-line-height)))
                   (max-w (max 1 (- win-w-px (* 2 pad-px-w))))
                   (max-h (max 1 (- win-h-px (* 2 pad-px-h))))
                   (image (create-image decklet-images--current-path nil nil
                                        :max-width max-w
                                        :max-height max-h))
                   (`(,image-width . ,image-height) (image-size image t))
                   (image-lines (max 1 (ceiling image-height
                                                (default-line-height))))
                   (window-lines (window-text-height window))
                   (left-pad (max 0 (/ (- win-w-px image-width) 2)))
                   (top-pad (max 0 (/ (- window-lines image-lines) 2)))
                   (inhibit-read-only t))
        (erase-buffer)
        (dotimes (_ top-pad)
          (insert "\n"))
        (insert (propertize " " 'display `(space :width (,left-pad))))
        (insert-image image)
        (goto-char (point-min))
        (setq decklet-images--last-window-pixels (cons win-w-px win-h-px))))))

(defun decklet-images--on-window-configuration-change ()
  "Re-render the image when the window's pixel dimensions actually change.
Installed buffer-locally on `decklet-images-view-mode' buffers."
  (when-let* ((window (get-buffer-window (current-buffer))))
    (let ((dims (cons (window-pixel-width window)
                      (window-text-height window t))))
      (unless (equal dims decklet-images--last-window-pixels)
        (decklet-images--render-centered (current-buffer) window)))))

;;;###autoload
(defun decklet-images-show (&optional word)
  "Show the image for WORD in a popup window.
When called interactively, resolves WORD via `decklet-prompt-word'.
In a non-graphic frame, or when WORD has no image, report it with
`message'."
  (interactive)
  (let* ((word (or word (decklet-prompt-word "Show image for word: ")))
         (card-id (decklet-images--require-card word))
         (path (and (display-graphic-p) (decklet-images-card-file card-id))))
    (cond
     ((not (display-graphic-p))
      (message "Decklet-images popup requires a graphical frame"))
     ((not path)
      (message "No image for \"%s\"" word))
     (t
      (let ((buffer (get-buffer-create
                     (format "*Decklet Image: %s*" word))))
        (with-current-buffer buffer
          (decklet-images-view-mode)
          (setq decklet-images--current-path path
                decklet-images--card-id card-id)
          (setq-local revert-buffer-function
                      (lambda (_ignore-auto _noconfirm)
                        (decklet-images--render-centered (current-buffer))))
          (add-hook 'window-configuration-change-hook
                    #'decklet-images--on-window-configuration-change
                    nil t))
        (let ((window (pop-to-buffer buffer '(display-buffer-pop-up-window))))
          (decklet-images--render-centered buffer window)))))))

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
  (let ((indicator 'decklet-images-component-indicator)
        (back 'decklet-review-component-card-back-indicator)
        (vars '(decklet-review-fixed-components
                decklet-review-floating-components)))
    (unless (seq-some (lambda (var)
                        (memq indicator (flatten-tree (default-value var))))
                      vars)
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
