#!/usr/bin/env python3
"""Flag overlong existing hints and apply user-approved trims.

Hints imported from Kindle highlights often carry a whole passage around the
target word.  The ``list`` command flags such hints for the user to review;
the ``apply`` command writes trimmed hints back, but only for words the user
approved and only when the stored hint still matches what was flagged.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sqlite3

# A sentence boundary: terminal punctuation, optional closing quote/bracket,
# whitespace, then an opening quote or capital letter.  A trailing
# "(AmE)"/"(BrE)" label is not a new sentence.
SENTENCE_BREAK = re.compile(r"[.!?][\"'”’)\]]?\s+(?=[\"“‘A-Z])")
URL = re.compile(r"https?://|www\.")
TARGET_SPAN = re.compile(r"\*[^*]+\*")


def read_words(words_file: Path) -> list[str]:
    """Read non-empty target words from a newline-separated file."""
    lines = words_file.read_text(encoding="utf-8").splitlines()
    return [line.strip() for line in lines if line.strip()]


def flag_reasons(hint: str, max_chars: int) -> list[str]:
    """Return the reasons HINT looks like an untrimmed passage, if any."""
    # Hints with a blank line are the deliberate two-sense format.
    if "\n\n" in hint:
        return []
    reasons = []
    sentences = len(SENTENCE_BREAK.split(hint.strip()))
    if sentences > 1:
        reasons.append(f"{sentences} sentences")
    if len(hint) > max_chars:
        reasons.append(f"{len(hint)} chars")
    if URL.search(hint):
        reasons.append("contains URL")
    return reasons


def list_long_hints(db_path: Path, words: list[str], max_chars: int) -> list[dict]:
    """Return flagged hints for WORDS as dicts with word, hint, reasons."""
    conn = sqlite3.connect(db_path, timeout=30)
    flagged = []
    try:
        for word in words:
            row = conn.execute(
                "SELECT hint FROM cards WHERE word = ? AND archived_at IS NULL",
                (word,),
            ).fetchone()
            if not row or not row[0]:
                continue
            reasons = flag_reasons(row[0], max_chars)
            if reasons:
                flagged.append({"word": word, "hint": row[0], "reasons": reasons})
    finally:
        conn.close()
    return flagged


def plain(text: str) -> str:
    """Strip asterisks and edge punctuation/whitespace for comparison."""
    return text.replace("*", "").strip().strip(".,;:—–-… ").strip()


def apply_trims(db_path: Path, trims: list[dict]) -> tuple[int, list[str]]:
    """Write trimmed hints.  Each trim has word, old, and new.

    A trim is skipped unless the stored hint still equals OLD, NEW keeps an
    asterisk-wrapped target, and NEW (ignoring asterisks and edge
    punctuation) is a contiguous excerpt of OLD, so wording is cut but never
    rewritten.
    """
    conn = sqlite3.connect(db_path, timeout=30)
    updated = 0
    skipped = []
    try:
        for trim in trims:
            word, old, new = trim["word"], trim["old"], trim["new"].strip()
            plain_new = plain(new)
            if not TARGET_SPAN.search(new) or not plain_new or plain_new not in plain(old):
                skipped.append(f"{word}: new hint is not an excerpt of the old one")
                continue
            cur = conn.execute(
                "UPDATE cards SET hint = ? "
                "WHERE word = ? AND archived_at IS NULL AND hint = ?",
                (new, word, old),
            )
            if cur.rowcount:
                updated += cur.rowcount
            else:
                skipped.append(f"{word}: stored hint changed since it was flagged")
        conn.commit()
    finally:
        conn.close()
    return updated, skipped


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_list = sub.add_parser("list", help="Print flagged hints as JSON")
    p_list.add_argument("--db", type=Path, required=True)
    p_list.add_argument("--words-file", type=Path, required=True)
    p_list.add_argument("--max-chars", type=int, default=180)

    p_apply = sub.add_parser("apply", help="Write approved trims from a JSON file")
    p_apply.add_argument("--db", type=Path, required=True)
    p_apply.add_argument(
        "--trims-file",
        type=Path,
        required=True,
        help='JSON list of {"word", "old", "new"} objects',
    )

    args = parser.parse_args()
    if args.command == "list":
        words = read_words(args.words_file)
        flagged = list_long_hints(args.db, words, args.max_chars)
        print(json.dumps(flagged, ensure_ascii=False, indent=2))
    else:
        trims = json.loads(args.trims_file.read_text(encoding="utf-8"))
        updated, skipped = apply_trims(args.db, trims)
        print(f"updated {updated} hints")
        for line in skipped:
            print(f"skipped {line}")


if __name__ == "__main__":
    main()
