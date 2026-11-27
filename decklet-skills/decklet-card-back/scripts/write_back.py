#!/usr/bin/env python3
"""Clean generated card-back files and write backs/hints into Decklet's DB."""

from __future__ import annotations

import argparse
import glob
import os
import re
import sqlite3


def normalize_word(word: str) -> str:
    """Normalize a word/phrase to its card-backs filename stem."""
    word = word.lower().replace("\u2013", "-").replace("\u2014", "-")
    word = re.sub(r"\s*/\s*", "-", word)
    return word.replace(" ", "-")


def clean_org_files(card_backs_dir: str) -> int:
    """Collapse multi-space padding before parenthetical sense tags."""
    fixed = 0
    for path in glob.glob(os.path.join(card_backs_dir, "*.org")):
        with open(path, encoding="utf-8") as f:
            content = f.read()
        updated = re.sub(r" {2,}\(", " (", content)
        if updated != content:
            with open(path, "w", encoding="utf-8") as f:
                f.write(updated)
            fixed += 1
    return fixed


def read_words(words_file: str) -> list[str]:
    """Read non-empty target words from a newline-separated file."""
    with open(words_file, encoding="utf-8") as f:
        return [line.strip() for line in f if line.strip()]


def write_back(decklet_dir: str, db_path: str, words: list[str]) -> tuple[int, int]:
    """Write generated .org backs and .hint files into empty DB columns."""
    card_backs_dir = os.path.join(decklet_dir, "card-backs")
    conn = sqlite3.connect(db_path, timeout=30)
    backs = 0
    hints = 0
    try:
        for word in words:
            stem = os.path.join(card_backs_dir, normalize_word(word))

            org_path = stem + ".org"
            if os.path.exists(org_path):
                with open(org_path, encoding="utf-8") as f:
                    content = f.read()
                cur = conn.execute(
                    "UPDATE cards SET back = ? "
                    "WHERE word = ? AND archived_at IS NULL "
                    "AND (back IS NULL OR back = '')",
                    (content, word),
                )
                backs += cur.rowcount

            hint_path = stem + ".hint"
            if os.path.exists(hint_path):
                with open(hint_path, encoding="utf-8") as f:
                    hint = f.read().strip()
                if hint:
                    cur = conn.execute(
                        "UPDATE cards SET hint = ? "
                        "WHERE word = ? AND archived_at IS NULL "
                        "AND (hint IS NULL OR trim(hint) = '')",
                        (hint, word),
                    )
                    hints += cur.rowcount

        conn.commit()
    finally:
        conn.close()
    return backs, hints


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--decklet-dir", required=True, help="Decklet data directory")
    parser.add_argument("--db", help="Path to Decklet SQLite database")
    parser.add_argument("--words-file", help="Newline-separated list of target words")
    parser.add_argument(
        "--cleanup-only",
        action="store_true",
        help="Only normalize spacing in card-backs/*.org without touching the DB",
    )
    args = parser.parse_args()

    card_backs_dir = os.path.join(args.decklet_dir, "card-backs")
    fixed = clean_org_files(card_backs_dir)

    if args.cleanup_only:
        print(f"cleaned {fixed} org files")
        return

    if not args.db or not args.words_file:
        parser.error("--db and --words-file are required unless --cleanup-only is set")

    words = read_words(args.words_file)
    backs, hints = write_back(args.decklet_dir, args.db, words)
    print(f"cleaned {fixed} org files; updated {backs} backs, {hints} hints")


if __name__ == "__main__":
    main()
