;;; decklet-images-integration-test.el --- Tests for decklet-images -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'decklet-test-helpers)
(require 'decklet-images)

(defun decklet-images-test--http-response (status body)
  "Return a buffer shaped like a `url-http' reply with STATUS and BODY."
  (let ((buffer (generate-new-buffer " *http*")))
    (with-current-buffer buffer
      (set-buffer-multibyte nil)
      (insert (format "HTTP/1.1 %d X\nContent-Type: image/png\n" status))
      (setq-local url-http-end-of-headers (point-marker))
      (insert "\n")
      (setq-local url-http-response-status status)
      (insert body))
    buffer))

(ert-deftest decklet-images-integration/file-prefers-earlier-listed-extension ()
  "When multiple extensions exist for one card, earlier-listed wins."
  (decklet-test--with-temp-db
    (let* ((decklet-images-directory "images")
           (decklet-images-extensions '("png" "jpg"))
           (id (plist-get (decklet-add-card "lucid") :card-id)))
      (make-directory (decklet-images--directory) t)
      (with-temp-file (decklet-images--target-path id "jpg"))
      (with-temp-file (decklet-images--target-path id "png"))
      (should (string-suffix-p (format "%d.png" id)
                               (decklet-images-card-file id))))))

(ert-deftest decklet-images-integration/set-file-replaces-obsolete-and-deletes-on-card-delete ()
  "Replacing an image removes old extensions, and deleting a card removes only its own."
  (decklet-test--with-temp-db
    (let* ((id (plist-get (decklet-add-card "lucid") :card-id))
           (kept-id (plist-get (decklet-add-card "vivid") :card-id))
           (decklet-images-directory "images")
           (decklet-images-extensions '("png" "jpg"))
           (png-src (expand-file-name "source.png" decklet-directory))
           (jpg-src (expand-file-name "source.jpg" decklet-directory)))
      (should-not (decklet-images-card-file id))
      (with-temp-file png-src (insert "png"))
      (with-temp-file jpg-src (insert "jpg"))
      (decklet-images-set-file "lucid" png-src)
      (decklet-images-set-file "vivid" png-src)
      (let ((old-png (decklet-images-card-file id))
            (kept (decklet-images-card-file kept-id)))
        (should (string-suffix-p (format "%d.png" id) old-png))
        (decklet-images-set-file "lucid" jpg-src)
        (let ((installed (decklet-images-card-file id)))
          (should (string-suffix-p (format "%d.jpg" id) installed))
          (should-not (file-exists-p old-png))
          (should (decklet-images-edit-column-value (list :card-id id)))
          ;; Deleting while the popup is the sole window must still delete the file.
          (let ((popup (generate-new-buffer "*Decklet Image: lucid*")))
            (with-current-buffer popup
              (setq-local decklet-images--card-id id))
            (switch-to-buffer popup)
            (delete-other-windows)
            (decklet-delete-card id)
            (should-not (buffer-live-p popup)))
          (should-not (file-exists-p installed))
          (should-not (decklet-images-card-file id))
          (should (file-exists-p kept)))))))

(ert-deftest decklet-images-integration/set-url-installs-2xx-and-rejects-errors ()
  "2xx responses save body under the path extension; errors preserve the old image."
  (decklet-test--with-temp-db
    (let* ((decklet-images-directory "images")
           (id (plist-get (decklet-add-card "lucid") :card-id)))
      (cl-letf (((symbol-function 'url-retrieve-synchronously)
                 (lambda (&rest _) (decklet-images-test--http-response 200 "JPGDATA"))))
        (decklet-images-set-url "lucid" "https://x/p.jpg?size=large"))
      (let ((path (decklet-images-card-file id)))
        (should (string-suffix-p (format "%d.jpg" id) path))
        (should (equal "JPGDATA" (with-temp-buffer
                                   (insert-file-contents-literally path)
                                   (buffer-string))))
        (cl-letf (((symbol-function 'url-retrieve-synchronously)
                   (lambda (&rest _) (decklet-images-test--http-response 404 "<html>"))))
          (should-error (decklet-images-set-url "lucid" "https://x/p.png")
                        :type 'user-error))
        (should (equal "JPGDATA" (with-temp-buffer
                                   (insert-file-contents-literally path)
                                   (buffer-string))))
        (should (equal (list path)
                       (directory-files (decklet-images--directory) t "\\`[^.]")))))))

(provide 'decklet-images-integration-test)
;;; decklet-images-integration-test.el ends here
