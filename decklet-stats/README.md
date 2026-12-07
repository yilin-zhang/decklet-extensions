# decklet-stats

Review statistics for [Decklet](https://github.com/yilin-zhang/decklet). One
view shows a card's state, a chart of its stability over time and every
rating. The other is a GitHub-style heatmap of how many reviews you did each
day.

## Setup

```emacs-lisp
(use-package decklet-stats
  :vc (:url "https://github.com/yilin-zhang/decklet-extensions"
       :lisp-dir "decklet-stats"
       :rev :newest)
  :custom
  ;; Width in columns of the horizontal stability bar.
  ;; (decklet-stats-bar-width 20)
  ;; Weeks shown in the heatmap.
  ;; (decklet-stats-heatmap-weeks 52)
  ;; Three cut-offs that split daily counts into four shades.
  ;; (decklet-stats-heatmap-thresholds '(50 100 150))
  :hook ((decklet-review-mode . decklet-stats-mode)
         (decklet-edit-mode   . decklet-stats-mode)))
```

## Usage

| Key or command | Description |
|---|---|
| `S` | Show stats for the current card |
| `C-c H` | Show the review heatmap |
| `M-x decklet-stats-show` | Show stats for the selected text, the current card or a word you type |
| `M-x decklet-stats-heatmap` | Show the heatmap (a numeric prefix such as `C-u 12` sets the number of weeks) |

Per-word sample output:

```text
Card ID:    1736942112000123
Word:       serendipity
State:      review
Stability:  12.34 d    Difficulty: 5.67
Last:       2026-04-10 09:12
Due:        2026-04-22 09:12
Reviews:    6 effective (1 voided)

Grades: 344134

#   When              Grade Δdays  S (pre→post)  D (pre→post)  Stability
────────────────────────────────────────────────────────────────────────────────────
1   2026-01-04 09:12  3     0.0     0.00→ 1.20   5.00→5.12     ██
2   2026-01-06 08:40  4     2.0     1.20→ 3.45   5.12→4.88     █████▌
3   2026-01-12 09:05  4     6.0     3.45→ 7.80   4.88→4.65     ████████████▌
4   2026-01-21 10:18  1     9.0     7.80→ 1.95   4.65→6.10     ███▏
5   2026-01-24 09:30  3     3.0     1.95→ 5.40   6.10→5.89     ████████▋
6   2026-02-02 09:12  4     9.0     5.40→12.34   5.89→5.67     ████████████████████
```

Heatmap sample output, with `decklet-stats-heatmap-thresholds` set to
`(26 51 76)`:

```text
Decklet review heatmap
Last 52 weeks ending 2026-04-18

    Apr   Jun Jul Aug  Sep Oct Nov  Dec Jan  Feb Mar Apr
Sun ·▓▓█░░▒▒▓▓█░░▒▒▓▓█░░▒▒▓▓█░░▒▓▓█░░▒▒▓▓█░░▒▒▓▓█░░░▒▓▓█
Mon ·▒▓▓█░░▒▒▓▓█░░▒▒▓▓█░░▒▒▓▓█░░▒▓▓█░░▒▒▓▓█░░▒▒▓██░░▒▒▓▓
...

Total: 16031 reviews across 357 active days.  Peak: 89 on 2025-06-04.
Legend:  · 0  ░ 1-25  ▒ 26-50  ▓ 51-75  █ 76+
```

Days with no reviews show as a gray `·`. Hover over a cell to see its date and
count. Days start at Decklet's rollover hour, and rows follow
`calendar-week-start-day`.

## License

GPL v3. See the repo-level [`LICENSE`](../LICENSE).
