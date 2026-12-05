;;; decklet-cloze-test.el --- Tests for decklet-cloze -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(let ((test-dir (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path (expand-file-name ".." test-dir))
  (add-to-list 'load-path test-dir))

(require 'decklet-cloze)

(ert-deftest decklet-cloze-test/custom-marker-preserves-delimiters ()
  (let ((decklet-cloze-marker-regexp "{{\\([^}\n]+\\)}}"))
    (should
     (equal (decklet-cloze--prepare "choose" "{{chose}} or {{chosen}}")
            '(:word "______" :hint "{{_____}} or {{______}}"
                    :answers ("choose" "chose" "chosen"))))))

(ert-deftest decklet-cloze-test/only-marked-text-is-masked ()
  "Only marked answers are masked; the hint's own text is never touched.
An IPA respelling must survive even when it spells the word; masking
used to match it through char-fold and case-fold."
  (pcase-dolist (`(,word ,hint ,masked ,answers)
                 '(("throng" "/THrôNG/\nA *throng* filled the square."
                    "/THrôNG/\nA *______* filled the square." ("throng"))
                   ("Façade²" "The *facade* hid a FAÇADE and another FACADE."
                    "The *______* hid a FAÇADE and another FACADE."
                    ("Façade²" "facade"))))
    (let ((prepared (decklet-cloze--prepare word hint)))
      (should (equal masked (plist-get prepared :hint)))
      (should (equal answers (plist-get prepared :answers))))))

(ert-deftest decklet-cloze-test/only-eligible-cards-are-armed ()
  "A card is armed when its hint has a marker and the predicate accepts it.
The default predicate wants stability of at least 21 days."
  (pcase-dolist (`(,hint ,stability ,armed)
                 '(("an *egret*" 21 t)
                   ("an *egret*" 20 nil)
                   ("a wading bird" 99 nil)
                   (nil 99 nil)
                   ;; A new card has no stability yet.
                   ("an *egret*" nil nil)))
    (let ((decklet-current-card-id 7)
          (decklet-cloze--seen-card-ids nil)
          (decklet-cloze--presentation nil)
          (decklet-test-card (list :word "egret" :hint hint
                                   :meta (make-decklet-card-meta
                                          :stability stability))))
      (cl-letf (((symbol-function 'decklet-cloze--schedule-prompt) #'ignore))
        (decklet-cloze--on-next-card))
      (should (eq armed (and decklet-cloze--presentation t)))))
  (let ((decklet-current-card-id 7)
        (decklet-cloze--seen-card-ids nil)
        (decklet-cloze-predicate (lambda (_card) t))
        (decklet-test-card (list :word "egret" :hint "an *egret*"
                                 :meta (make-decklet-card-meta :stability 1))))
    (cl-letf (((symbol-function 'decklet-cloze--schedule-prompt) #'ignore))
      (decklet-cloze--on-next-card))
    (should decklet-cloze--presentation)))

(ert-deftest decklet-cloze-test/default-comparison ()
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

(ert-deftest decklet-cloze-test/empty-marker-match-is-rejected ()
  (should-error
   (let ((decklet-cloze-marker-regexp "\\(\\)"))
     (decklet-cloze--prepare "word" "word"))
   :type 'user-error))

(ert-deftest decklet-cloze-test/read-answer-attempts ()
  "Reading answers enforces attempt limits, retries, and give-up conditions."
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
                ((symbol-function 'message) #'ignore))
        (should (eq expected-result (decklet-cloze--read-answer 7))))
      (should (= prompts expected-prompts))
      (should-not decklet-cloze--presentation))))

(ert-deftest decklet-cloze-test/stale-answer-does-not-reveal-current-card ()
  (let* ((decklet-current-card-id 7)
         (new-presentation
          '(:word "___" :hint "a new clue" :answers ("new")))
         (decklet-cloze--presentation
          '(:word "_______" :hint "an old clue" :answers ("secrete")))
         (decklet-cloze-attempts 1)
         (decklet-test-render-count 0))
    (cl-letf (((symbol-function 'read-string)
               (lambda (_prompt)
                 (setq decklet-current-card-id 8
                       decklet-cloze--presentation new-presentation)
                 "wrong")))
      (let ((inhibit-message t))
        (should (eq (decklet-cloze--read-answer 7) 'incorrect))))
    (should (eq decklet-cloze--presentation new-presentation))
    (should (= decklet-test-render-count 0))))

(ert-deftest decklet-cloze-test/prompt-card-defers-or-renders ()
  "Prompting defers when a minibuffer is active, else renders before reading."
  (let ((decklet-current-card-id 7)
        rescheduled-p
        read-card-id)
    (with-temp-buffer
      (setq-local decklet-cloze--presentation
                  '(:word "____" :hint "a clue" :answers ("word")))
      (cl-letf (((symbol-function 'active-minibuffer-window) (lambda () t))
                ((symbol-function 'decklet-cloze--schedule-prompt)
                 (lambda (&optional _delay) (setq rescheduled-p t)))
                ((symbol-function 'decklet-cloze--read-answer)
                 (lambda (card-id) (setq read-card-id card-id))))
        (decklet-cloze--prompt-card (current-buffer) 7))
      (should rescheduled-p)
      (should-not read-card-id)))
  (let ((decklet-current-card-id 7)
        (decklet-test-render-count 0)
        renders-at-prompt)
    (with-temp-buffer
      (setq-local decklet-cloze--presentation
                  '(:word "____" :hint "a clue" :answers ("word")))
      (cl-letf (((symbol-function 'active-minibuffer-window) #'ignore)
                ((symbol-function 'decklet-cloze--read-answer)
                 (lambda (_card-id)
                   (setq renders-at-prompt decklet-test-render-count))))
        (decklet-cloze--prompt-card (current-buffer) 7)))
    (should (= renders-at-prompt 1))))

(ert-deftest decklet-cloze-test/same-card-is-not-armed-twice ()
  "A card seen once in the session is not quizzed again."
  (let ((decklet-current-card-id 7)
        (decklet-cloze--seen-card-ids nil)
        (decklet-cloze--presentation nil)
        (decklet-test-card
         (list :word "egret"
               :hint "an *egret*"
               :meta (make-decklet-card-meta :stability 21)))
        (prompts 0))
    (cl-letf (((symbol-function 'decklet-cloze--schedule-prompt)
               (lambda (&optional _delay) (setq prompts (1+ prompts)))))
      (decklet-cloze--on-next-card)
      (should (= prompts 1))
      (should (equal "an *_____*" (plist-get decklet-cloze--presentation :hint)))
      (decklet-cloze--on-next-card)
      (should (= prompts 1))
      (should-not decklet-cloze--presentation))))

(ert-deftest decklet-cloze-test/manual-cloze-bypasses-auto-eligibility ()
  (let ((decklet-current-card-id 7)
        (decklet-cloze--presentation nil)
        (decklet-test-card (list :word "egret" :hint nil
                                 :meta (make-decklet-card-meta :stability 1))))
    (cl-letf (((symbol-function 'decklet-cloze--schedule-prompt) #'ignore))
      (decklet-cloze-retry))
    (should (equal decklet-cloze--presentation
                   '(:word "_____" :hint "" :answers ("egret"))))))

(ert-deftest decklet-cloze-test/mode-preserves-local-components-when-disabled ()
  (let ((decklet-current-card-id nil)
        (fixed decklet-review-fixed-components)
        (floating decklet-review-floating-components))
    (with-temp-buffer
      (decklet-review-mode)
      (setq-local decklet-review-fixed-components
                  '(before (decklet-review-component-word after)))
      (setq-local decklet-review-floating-components
                  '(decklet-review-component-hint extra))
      (decklet-cloze-mode 1)
      (setq decklet-cloze--presentation
            '(:word "_____" :hint "a clue" :answers ("word")))
      (should (equal (funcall (car (nth 1 decklet-review-fixed-components)))
                     "_____"))
      (decklet-cloze-mode -1)
      (should (equal decklet-review-fixed-components
                     '(before (decklet-review-component-word after))))
      (should (equal decklet-review-floating-components
                     '(decklet-review-component-hint extra))))
    (should (equal decklet-review-fixed-components fixed))
    (should (equal decklet-review-floating-components floating))))

(provide 'decklet-cloze-test)
;;; decklet-cloze-test.el ends here
