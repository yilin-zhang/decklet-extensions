;;; decklet-cloze-integration-test.el --- Tests for decklet-cloze -*- lexical-binding: t; -*-

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'decklet-test-helpers)
(require 'decklet-cloze)

(ert-deftest decklet-cloze-integration/prepare-masks-marked-spans ()
  "Only marked answers are masked, custom markers preserve delimiters, and empty matches fail."
  (pcase-dolist (`(,regexp ,word ,hint ,masked ,answers)
                 '(("\\*\\([^*\n]+\\)\\*"
                    "throng" "/THrôNG/\nA *throng* filled the square."
                    "/THrôNG/\nA *______* filled the square." ("throng"))
                   ("\\*\\([^*\n]+\\)\\*"
                    "Façade²" "The *facade* hid a FAÇADE and another FACADE."
                    "The *______* hid a FAÇADE and another FACADE."
                    ("Façade²" "facade"))
                   ("{{\\([^}\n]+\\)}}"
                    "choose" "{{chose}} or {{chosen}}"
                    "{{_____}} or {{______}}"
                    ("choose" "chose" "chosen"))))
    (let* ((decklet-cloze-marker-regexp regexp)
           (prepared (decklet-cloze--prepare word hint)))
      (should (equal masked (plist-get prepared :hint)))
      (should (equal answers (plist-get prepared :answers)))))
  (should-error
   (let ((decklet-cloze-marker-regexp "\\(\\)"))
     (decklet-cloze--prepare "word" "word"))
   :type 'user-error))

(ert-deftest decklet-cloze-integration/eligibility-and-seen-tracking ()
  "Auto cloze honors stability, markers, custom predicates, and seen cards; retry re-arms."
  (decklet-test--with-temp-db
    (let ((at-bar (decklet-test--add-card-meta "lucid" :stability 21.0 :difficulty 5.0))
          (below-bar (decklet-test--add-card-meta "vivid" :stability 20.0 :difficulty 5.0))
          (unmarked (decklet-test--add-card-meta "plain" :stability 99.0 :difficulty 5.0))
          (no-hint (decklet-test--add-card-meta "bare" :stability 99.0 :difficulty 5.0))
          (fresh (plist-get (decklet-add-card "fresh") :card-id)))
      (decklet-set-card-hint at-bar "clear, *lucid* prose")
      (decklet-set-card-hint below-bar "bright, *vivid* color")
      (decklet-set-card-hint unmarked "a wading bird")
      (decklet-set-card-hint fresh "a *fresh* start")
      (cl-letf (((symbol-function 'decklet-cloze--schedule-prompt) #'ignore)
                ((symbol-function 'decklet-review-refresh) #'ignore))
        (pcase-dolist (`(,card-id ,armed)
                       `((,at-bar t)
                         (,below-bar nil)
                         (,unmarked nil)
                         (,no-hint nil)
                         (,fresh nil)))
          (let ((decklet-cloze--seen-card-ids nil)
                (decklet-cloze--presentation nil)
                (decklet-current-card-id card-id))
            (decklet-cloze--on-next-card)
            (should (eq armed (and decklet-cloze--presentation t)))))
        ;; Custom predicate overrides default stability threshold.
        (let ((decklet-cloze--seen-card-ids nil)
              (decklet-cloze--presentation nil)
              (decklet-cloze-predicate (lambda (_card) t))
              (decklet-current-card-id below-bar))
          (decklet-cloze--on-next-card)
          (should decklet-cloze--presentation))
        ;; A card seen once is not auto-armed again, while manual retry re-arms it.
        (let ((decklet-cloze--seen-card-ids nil)
              (decklet-cloze--presentation nil)
              (decklet-current-card-id at-bar)
              (prompts 0))
          (cl-letf (((symbol-function 'decklet-cloze--schedule-prompt)
                     (lambda (&optional _delay) (setq prompts (1+ prompts)))))
            (decklet-cloze--on-next-card)
            (should (= prompts 1))
            (decklet-cloze--on-next-card)
            (should (= prompts 1))
            (should-not decklet-cloze--presentation)
            (decklet-cloze-retry)
            (should (= prompts 2))
            (should decklet-cloze--presentation)))
        ;; Manual retry also works on an ineligible card with no hint.
        (let ((decklet-cloze--presentation nil)
              (decklet-current-card-id no-hint))
          (decklet-cloze-retry)
          (should (equal decklet-cloze--presentation
                         '(:word "____" :hint "" :answers ("bare")))))))))

(ert-deftest decklet-cloze-integration/default-comparison ()
  "Default comparison folds diacritics, scripts, and hyphen/space variants."
  (pcase-dolist (`(,input ,answer ,expected)
                 '(("facade" "façade" t)
                   ("FACADE" "façade" t)
                   ("façade" "façade" t)
                   ("strasse" "straße" t)
                   ("test" "ᵀᴱˢᵀ" t)
                   ("facade" "façade²" t)
                   ("ratio" "ratio½" nil)
                   ("topsy-turvy" "topsy-turvy" t)
                   ("topsy–turvy" "topsy-turvy" t)
                   ("topsy⸺turvy" "topsy-turvy" t)
                   ("topsy−turvy" "topsy-turvy" t)
                   ("topsy turvy" "topsy-turvy" t)
                   ("topsyturvy" "topsy-turvy" t)
                   ("  TOPSY TURVY  " "topsy-turvy" t)
                   ("secret ed" "secreted" nil)))
    (should (eq expected (and (decklet-cloze-default-compare input answer) t)))))

(ert-deftest decklet-cloze-integration/read-answer-attempts-and-stale-guard ()
  "Reading answers enforces attempt limits, give-ups, and stale-card isolation."
  (pcase-dolist (`(,attempts ,inputs ,expected-result ,expected-prompts)
                 '((2 ("wrong" "secreted") correct 2)
                   (0 ("wrong" "still wrong" "secrete") correct 3)
                   (1 ("wrong") incorrect 1)
                   (2 ("  ") gave-up 1)
                   (2 (:quit) gave-up 1)))
    (let ((decklet-current-card-id 7)
          (decklet-cloze--presentation
           '(:word "_______" :hint "a clue" :answers ("secrete" "secreted")))
          (decklet-cloze-attempts attempts)
          (remaining (copy-sequence inputs))
          (prompts 0))
      (cl-letf (((symbol-function 'read-string)
                 (lambda (_prompt)
                   (setq prompts (1+ prompts))
                   (let ((next (pop remaining)))
                     (if (eq next :quit)
                         (signal 'quit nil)
                       next))))
                ((symbol-function 'decklet-review-refresh) #'ignore)
                ((symbol-function 'message) #'ignore))
        (should (eq expected-result (decklet-cloze--read-answer 7))))
      (should (= prompts expected-prompts))
      (should-not decklet-cloze--presentation)))
  ;; A stale answer arriving after advancing must not clear the new card.
  (let* ((decklet-current-card-id 7)
         (new-presentation '(:word "___" :hint "a new clue" :answers ("new")))
         (decklet-cloze--presentation
          '(:word "_______" :hint "an old clue" :answers ("secrete")))
         (decklet-cloze-attempts 1)
         (refreshes 0))
    (cl-letf (((symbol-function 'read-string)
               (lambda (_prompt)
                 (setq decklet-current-card-id 8
                       decklet-cloze--presentation new-presentation)
                 "wrong"))
              ((symbol-function 'decklet-review-refresh)
               (lambda () (cl-incf refreshes))))
      (let ((inhibit-message t))
        (should (eq (decklet-cloze--read-answer 7) 'incorrect))))
    (should (eq decklet-cloze--presentation new-presentation))
    (should (= refreshes 0))))

(ert-deftest decklet-cloze-integration/mode-preserves-local-components-when-disabled ()
  "Disabling `decklet-cloze-mode' restores buffer-local component lists."
  (let ((decklet-current-card-id nil)
        (fixed decklet-review-fixed-components)
        (floating decklet-review-floating-components))
    (with-temp-buffer
      (decklet-review-mode)
      (setq-local decklet-review-fixed-components
                  '(before (decklet-review-component-word after)))
      (setq-local decklet-review-floating-components
                  '(decklet-review-component-hint extra))
      (cl-letf (((symbol-function 'decklet-review-refresh) #'ignore))
        (decklet-cloze-mode 1)
        (setq decklet-cloze--presentation
              '(:word "_____" :hint "a clue" :answers ("word")))
        (should (equal (funcall (car (nth 1 decklet-review-fixed-components)))
                       "_____"))
        (decklet-cloze-mode -1))
      (should (equal decklet-review-fixed-components
                     '(before (decklet-review-component-word after))))
      (should (equal decklet-review-floating-components
                     '(decklet-review-component-hint extra))))
    (should (equal decklet-review-fixed-components fixed))
    (should (equal decklet-review-floating-components floating))))

(provide 'decklet-cloze-integration-test)
;;; decklet-cloze-integration-test.el ends here
