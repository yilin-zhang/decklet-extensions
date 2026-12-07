#!/usr/bin/env python3
"""Clean generated card-back files and write backs/hints into Decklet's DB."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import sqlite3


def normalize_word(word: str) -> str:
    """Normalize a word/phrase to its card-backs filename stem."""
    word = word.lower().replace("\u2013", "-").replace("\u2014", "-")
    word = re.sub(r"\s*/\s*", "-", word)
    return word.replace(" ", "-")


def clean_org_files(card_backs_dir: Path) -> int:
    """Collapse multi-space padding before parenthetical sense tags."""
    cleaned_count = 0
    for path in card_backs_dir.glob("*.org"):
        content = path.read_text(encoding="utf-8")
        updated = re.sub(r" {2,}\(", " (", content)
        if updated != content:
            path.write_text(updated, encoding="utf-8")
            cleaned_count += 1
    return cleaned_count


def read_words(words_file: Path) -> list[str]:
    """Read non-empty target words from a newline-separated file."""
    return [line.strip() for line in words_file.read_text(encoding="utf-8").splitlines() if line.strip()]


def write_back(card_backs_dir: Path, db_path: Path, words: list[str]) -> tuple[int, int]:
    """Write generated .org backs and .hint files into empty DB columns."""
    conn = sqlite3.connect(db_path, timeout=30)
    back_count = 0
    hint_count = 0
    try:
        for word in words:
            stem = normalize_word(word)

            org_path = card_backs_dir / f"{stem}.org"
            if org_path.exists():
                content = org_path.read_text(encoding="utf-8").strip()
                if content:
                    cur = conn.execute(
                        "UPDATE cards SET back = ? "
                        "WHERE word = ? AND archived_at IS NULL AND back IS NULL",
                        (content, word),
                    )
                    back_count += cur.rowcount

            hint_path = card_backs_dir / f"{stem}.hint"
            if hint_path.exists():
                hint = hint_path.read_text(encoding="utf-8").strip()
                if hint:
                    cur = conn.execute(
                        "UPDATE cards SET hint = ? "
                        "WHERE word = ? AND archived_at IS NULL AND hint IS NULL",
                        (hint, word),
                    )
                    hint_count += cur.rowcount

        conn.commit()
    finally:
        conn.close()
    return back_count, hint_count


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--decklet-dir", type=Path, required=True, help="Decklet data directory")
    parser.add_argument("--db", type=Path, help="Path to Decklet SQLite database")
    parser.add_argument("--words-file", type=Path, help="Newline-separated list of target words")
    parser.add_argument(
        "--cleanup-only",
        action="store_true",
        help="Only normalize spacing in card-backs/*.org without touching the DB",
    )
    args = parser.parse_args()

    card_backs_dir = args.decklet_dir / "card-backs"
    cleaned_count = clean_org_files(card_backs_dir)

    if args.cleanup_only:
        print(f"cleaned {cleaned_count} org files")
        return

    if not args.db or not args.words_file:
        parser.error("--db and --words-file are required unless --cleanup-only is set")

    words = read_words(args.words_file)
    back_count, hint_count = write_back(card_backs_dir, args.db, words)
    print(f"cleaned {cleaned_count} org files; updated {back_count} backs, {hint_count} hints")


if __name__ == "__main__":
    main()
