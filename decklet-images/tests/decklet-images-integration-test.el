;;; decklet-images-integration-test.el --- decklet-images against the real core -*- lexical-binding: t; -*-

;;; Commentary:

;; Runs without the `decklet' stub so the lifecycle hook, the component
;; registration and the card lookups are exercised against the real
;; Decklet core.

;;; Code:

(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-images)

(ert-deftest decklet-images-integration/registers-ui-components-on-load ()
  "Loading the package puts the review indicator on the card back line.
It also registers the edit column."
  (should (member '(decklet-review-component-card-back-indicator
                    decklet-review-component-space
                    decklet-images-component-indicator)
                  (default-value 'decklet-review-floating-components)))
  (let* ((cols (default-value 'decklet-edit-columns))
         (back-pos (seq-position cols "Back"
                                 (lambda (col name)
                                   (equal (plist-get col :name) name)))))
    (should (eq decklet-images-edit-column (nth (1+ back-pos) cols)))))

(ert-deftest decklet-images-integration/set-file-then-delete-card-removes-image ()
  "Installed images resolve by word/id, and deleting a card removes only its own."
  (decklet-test--with-temp-db
    (let* ((id (plist-get (decklet-add-card "lucid") :card-id))
           (kept-id (plist-get (decklet-add-card "vivid") :card-id))
           (decklet-images-directory "images")
           (source (expand-file-name "source.png" decklet-directory)))
      (should-not (decklet-images-card-file id))
      (should-not (decklet-images-file "unknown"))
      (with-temp-file source (insert "png"))
      (decklet-images-set-file "lucid" source)
      (decklet-images-set-file "vivid" source)
      (let ((installed (decklet-images-file "lucid"))
            (kept (decklet-images-file "vivid")))
        (should installed)
        (should (equal installed (decklet-images-card-file id)))
        (should (decklet-images-edit-column-value (list :card-id id)))
        (decklet-delete-card id)
        (should-not (file-exists-p installed))
        (should-not (decklet-images-card-file id))
        (should (file-exists-p kept))))))

(provide 'decklet-images-integration-test)
;;; decklet-images-integration-test.el ends here
