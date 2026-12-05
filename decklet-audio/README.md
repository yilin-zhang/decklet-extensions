# decklet-audio

Plays a [Decklet](https://github.com/yilin-zhang/decklet) card's pronunciation
with `s`. It only plays audio files. Generator packages tell it where each
card's file is.

## Setup

The default player runs [mpv](https://mpv.io/) over a Unix socket (macOS and
Linux), so `mpv` must be on `PATH` (for example `brew install mpv` or your
Linux package manager). On Windows, replace `decklet-audio-player-function`
with another player.

```emacs-lisp
(use-package decklet-audio
  :vc (:url "https://github.com/yilin-zhang/decklet-extensions"
       :lisp-dir "decklet-audio"
       :rev :newest)
  :custom
  ;; Seconds without playback before mpv stops; nil keeps it running
  ;; until review and edit close.
  ;; (decklet-audio-mpv-idle-timeout 60)
  ;; Function that plays one file; replace it to use another player.
  ;; (decklet-audio-player-function #'decklet-audio-mpv-player)
  :commands (decklet-audio-play-file decklet-audio-stop-daemon)
  :hook ((decklet-review-mode . decklet-audio-mode)
         (decklet-edit-mode   . decklet-audio-mode)))
```

## Usage

| Key or command | Description |
|---|---|
| `s` | Play the current word's audio |
| `M-x decklet-audio-stop-daemon` | Stop the background mpv process now, for example to free Bluetooth headphones |

One mpv process stays running between plays, so quick plays do not cut in and
out on Bluetooth headphones. It stops after `decklet-audio-mpv-idle-timeout`
seconds without playback and starts again on the next play.

To play your own sounds, call `decklet-audio-play-file` from a Decklet hook,
for example a chime on `decklet-review-daily-goal-reached-hook`.

## For generator authors

A generator keeps its own audio folder and adds a function to
`decklet-audio-resolver-functions` that takes `(CARD-ID WORD)` and returns a
file path or nil. Resolvers are tried in hook order, and the first file that
exists is played. Use the `add-hook` depth to order your resolver against
others.

## License

GPL v3. See the repo-level [`LICENSE`](../LICENSE).
