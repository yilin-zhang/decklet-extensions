# decklet-extensions

Monorepo of extensions for [Decklet](https://github.com/yilin-zhang/decklet),
an Emacs spaced-repetition system for language learners.

## Packages

| Package | Description |
|---|---|
| [`decklet-audio`](./decklet-audio/) | Audio playback layer for card pronunciation |
| [`decklet-audit`](./decklet-audit/) | Spot-check mature cards farthest in the future |
| [`decklet-calendar`](./decklet-calendar/) | Highlight due card counts in the Emacs calendar |
| [`decklet-cloze`](./decklet-cloze/) | Typing-based cloze practice during review |
| [`decklet-fsrs-tuner`](./decklet-fsrs-tuner/) | Optimize FSRS parameters from review history |
| [`decklet-icloud`](./decklet-icloud/) | Guard against sync conflicts for decks in iCloud Drive |
| [`decklet-images`](./decklet-images/) | Attach and display card images |
| [`decklet-import`](./decklet-import/) | Import vocabulary from Kindle and Kobo |
| [`decklet-skills`](./decklet-skills/) | Agent skills for generating card content |
| [`decklet-stats`](./decklet-stats/) | Per-word review history and deck-wide activity heatmap |
| [`decklet-switch`](./decklet-switch/) | Switch between multiple decks |
| [`decklet-tts-edge`](./decklet-tts-edge/) | Generate pronunciation audio with Microsoft Edge TTS |
| [`decklet-tts-kokoro`](./decklet-tts-kokoro/) | Generate local pronunciation audio with Kokoro |

## Checks

`./scripts/check-all.sh` runs indentation, byte-compile, checkdoc,
package-lint and ERT. CI runs the same script. It expects the Decklet core
checkout next to this repo (or at `DECKLET_CORE_DIR`).

Unit tests (`*-test.el`) run against a stub `decklet.el` in each package's
`tests/` directory. Integration tests (`*-integration-test.el`) run against
the real Decklet core.

## License

GPL v3. The repo-level [`LICENSE`](./LICENSE) covers every package.
