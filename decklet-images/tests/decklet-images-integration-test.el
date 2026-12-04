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
  "An installed image is found by word, and the real delete hook removes it."
  (decklet-test--with-temp-db
    (let* ((id (plist-get (decklet--add-card "lucid") :card-id))
           (decklet-images-directory "images")
           (source (expand-file-name "source.png" decklet-directory)))
      (with-temp-file source (insert "png"))
      (decklet-images-set-file "lucid" source)
      (let ((installed (decklet-images-file "lucid")))
        (should installed)
        (should (equal installed (decklet-images-card-file id)))
        (should (decklet-images-edit-column-value (list :card-id id)))
        (decklet-delete-card id)
        (should-not (file-exists-p installed))
        (should-not (decklet-images-card-file id))))))

(provide 'decklet-images-integration-test)
;;; decklet-images-integration-test.el ends here
