# decklet-tts-edge

Generates pronunciation audio for
[Decklet](https://github.com/yilin-zhang/decklet) cards with Microsoft Edge
TTS. Audio is generated ahead of time, so review needs no network.
[`decklet-audio`](../decklet-audio/) plays it.

## Setup

You need [`uv`](https://docs.astral.sh/uv/) on `PATH`, and `decklet-audio`
for playback.

```emacs-lisp
(use-package decklet-tts-edge
  :vc (:url "https://github.com/yilin-zhang/decklet-extensions"
       :lisp-dir "decklet-tts-edge"
       :rev :newest)
  :after decklet-audio
  :demand t
  :custom
  ;; Audio folder. A relative name is inside `decklet-directory'.
  ;; (decklet-tts-edge-audio-directory "audio/tts-edge")
  ;; Text spoken before each word.
  ;; (decklet-tts-edge-lead-in ", ")
  ;; Pop up the log during sync. It still shows when a command fails.
  ;; (decklet-tts-edge-display-log t)
  :commands (decklet-tts-edge-install
             decklet-tts-edge-sync
             decklet-tts-edge-regenerate-word))
```

Then run `M-x decklet-tts-edge-install` once to set up the Python environment.

## Usage

| Key or command | Description |
|---|---|
| `M-x decklet-tts-edge-install` | Set up or update the Python environment |
| `M-x decklet-tts-edge-sync` | Generate audio for every card that lacks it, and move audio for cards that are gone to the trash |
| `C-u M-x decklet-tts-edge-sync` | Preview what sync would do |
| `M-x decklet-tts-edge-regenerate-word` | Regenerate one word's audio, optionally with different text to speak |

Sync shows its progress in a log buffer, one line per word
(`[37/412] ok: abate`). Edge audio plays only when no other generator has a
file for the card.

Deleting or renaming a card moves its audio to the trash, and for a renamed
card the next sync records the new word. Run a sync after editing the database
by hand or restoring a backup.

## CLI

The same tool runs from a shell (with `DECK` set to your `decklet-directory`).
Generate missing audio:

```bash
uv run decklet-tts-edge \
  --db "$DECK/decklet.sqlite" \
  --out-dir "$DECK/audio/tts-edge"
```

Sync the audio folder with the database:

```bash
uv run decklet-tts-edge \
  --sync \
  --db "$DECK/decklet.sqlite" \
  --out-dir "$DECK/audio/tts-edge"
```

## License

GPL v3. See the repo-level [`LICENSE`](../LICENSE).
