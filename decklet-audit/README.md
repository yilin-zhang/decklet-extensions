# decklet-audit

Spot-check mature [Decklet](https://github.com/yilin-zhang/decklet) review
cards, farthest due date first. Each card takes one of three in-memory
decisions: mark as forgotten (`Again`), archive, or leave untouched. Nothing
writes to the database or review log until you confirm at the end of the
session, so `u` undoes freely across all three choices.

## Setup

```emacs-lisp
(use-package decklet-audit
  :vc (:url "https://github.com/yilin-zhang/decklet-extensions"
       :lisp-dir "decklet-audit"
       :rev :newest)
  :commands decklet-audit
  :custom
  ;; Maximum number of cards per session. nil audits every eligible card.
  ;; (decklet-audit-limit 20)
  ;; Minimum days until due. nil includes all review cards.
  ;; (decklet-audit-min-days-until-due 365)
  )
```

## Usage

Run `M-x decklet-audit` to open an audit session in `*Decklet Audit*` (or
switch to it if one is already open). Audit and normal review cannot run at
the same time. Review extensions and hooks (audio, images, card backs, browser
lookup) work as in normal review.

With Evil, add `*Decklet Audit*` to `evil-buffer-regexps` alongside
`*Decklet Review*`:

```emacs-lisp
(with-eval-after-load 'evil
  (add-to-list 'evil-buffer-regexps '("\\`\\*Decklet Audit\\*\\'" . nil)))
```

| Key | Action |
|---|---|
| `1` | Forget (apply as `Again` on commit) |
| `2` | Archive (archive on commit) |
| `n` | Keep (leave scheduling and review log untouched) |
| `u` | Undo to the previous card and change its decision |
| `q` | End the session and prompt to apply pending decisions |

When the session closes, Decklet prompts once with the summary (for example,
`Apply audit (2 forget, 4 archive, 14 keep)?`). Answering `y` rates the
forgotten cards as `Again` and archives the archived ones; answering `n`
discards the session without modifying the database or review log.

## License

GPL v3. See the repo-level [`LICENSE`](../LICENSE).
