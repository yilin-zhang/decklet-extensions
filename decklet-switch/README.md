# decklet-switch

Switch between multiple [Decklet](https://github.com/yilin-zhang/decklet) decks
(for example, one per language) inside a running Emacs.

Decklet resolves its database, review log, backups, and extension data against
`decklet-directory` at call time. `decklet-switch` updates `decklet-directory`
and optionally overrides per-deck variables (from Decklet core or any
extension), restoring the previous deck's overrides when you switch away.

## Setup

```emacs-lisp
(use-package decklet-switch
  :vc (:url "https://github.com/yilin-zhang/decklet-extensions"
       :lisp-dir "decklet-switch"
       :rev :newest)
  :custom
  (decklet-switch-decks
   '(("english" . "~/.emacs.d/decklet/english/")
     ("japanese"
      :directory "~/.emacs.d/decklet/japanese/"
      :vars ((decklet-desired-retention . 0.85)
             (decklet-lookup-default-provider . "jisho"))
      :on-switch my-decklet-japanese-setup))))
```

Each entry in `decklet-switch-decks` uses either the short form
`(NAME . DIRECTORY)` or the full form `(NAME :directory DIR ...)`:

- `:directory`: deck directory assigned to `decklet-directory`.
- `:vars`: optional alist of `(SYMBOL . VALUE)` overrides applied while this
  deck is active. Custom `:set` setters (such as `decklet-desired-retention`
  and `decklet-fsrs-parameters`) are invoked automatically. Any variable
  overridden by the previous deck is restored to its baseline before the next
  deck is applied.
- `:on-switch`: optional zero-argument function called after `decklet-directory`
  and `:vars` take effect.

## Usage

Run `M-x decklet-switch` and pick a deck.

To keep database state and open buffers consistent, `decklet-switch` refuses to
run while a Decklet session is open (run `M-x decklet-disconnect` first) or
while any card back popup has unsaved edits. Unmodified card back popups are
closed automatically.

The active deck name is stored in `decklet-switch-current`. Add functions to
`decklet-switch-after-hook` if you want to react to every switch (for example,
re-applying per-deck tuned parameters with `decklet-fsrs-tuner-apply`).

## License

GPL v3. See the repo-level [`LICENSE`](../LICENSE).
