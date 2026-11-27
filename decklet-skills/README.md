# decklet-skills

Agent skills for [Decklet](https://github.com/yilin-zhang/decklet).

## Setup

To install a skill in Claude Code, symlink its directory into
`~/.claude/skills/`:

```bash
ln -s "$(pwd)/decklet-card-back" ~/.claude/skills/decklet-card-back
```

## Skills

| Skill | Description |
|---|---|
| [`decklet-card-back`](./decklet-card-back/) | Generate Org-mode card backs and hints for Decklet cards |
| [`decklet-card-image`](./decklet-card-image/) | Generate consistent square vocabulary illustrations for Decklet cards |

## License

GPL v3. See the repo-level [`LICENSE`](../LICENSE).
