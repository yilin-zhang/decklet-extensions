# decklet-audit

Review mature [Decklet](https://github.com/yilin-zhang/decklet) cards
scheduled far in the future, so you can catch words you forgot and archive
words you have learned.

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

Run `M-x decklet-audit` to open an audit session in `*Decklet Audit*`, or
switch to it if one is already open. Selection is controlled by
`decklet-audit-limit` and `decklet-audit-min-days-until-due`, ordered farthest
due date first.

Audit and normal review cannot run at the same time. Review hooks and UI
extensions work in `*Decklet Audit*` as in normal review.

| Key | Action |
|---|---|
| `1` | Mark as forgotten (rated `Again` on commit) |
| `2` | Mark to archive |
| `n` | Keep unchanged |
| `u` | Go back to the previous card and change its mark |
| `q` | End the session |

Changes are held until the session closes, so `u` can change any earlier mark.
On exit, Decklet asks to confirm with a summary (such as
`Apply audit (2 forget, 4 archive, 14 keep)?`). Answering `y` applies the
marks, and answering `n` discards them.

With Evil, add `*Decklet Audit*` to `evil-buffer-regexps`:

```emacs-lisp
(with-eval-after-load 'evil
  (add-to-list 'evil-buffer-regexps '("\\`\\*Decklet Audit\\*\\'" . nil)))
```

## License

GPL v3. See the repo-level [`LICENSE`](../LICENSE).
