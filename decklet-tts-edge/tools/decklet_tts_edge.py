from __future__ import annotations

import argparse
import asyncio
import io
import sqlite3
import sys
from pathlib import Path

import edge_tts
from send2trash import send2trash


CARDS_SQL = (
    "SELECT card_id, word FROM cards "
    "WHERE archived_at IS NULL "
    "ORDER BY word COLLATE NOCASE;"
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate Decklet word audio with edge-tts")
    parser.add_argument("--db", default="", help="Path to Decklet sqlite DB")
    parser.add_argument("--out-dir", required=True, help="Output directory for audio files")
    parser.add_argument("--card-id", type=int, default=None, help="Card id of the single --word")
    parser.add_argument("--word", default="", help="Generate audio for a single word")
    parser.add_argument("--text", default="", help="Override spoken text for a single word")
    parser.add_argument("--voice", default="en-US-EmmaNeural", help="edge-tts voice")
    parser.add_argument("--lead-in", default=", ", help="Prefix added before each word")
    parser.add_argument("--overwrite", action="store_true", help="Overwrite existing files")
    parser.add_argument("--sync", action="store_true", help="Sync cache to DB cards")
    parser.add_argument("--dry-run", action="store_true", help="Do not generate files")
    return parser.parse_args()


def fetch_cards(db_path: Path) -> list[tuple[int, str]]:
    uri = f"file:{db_path.resolve()}?mode=ro"
    with sqlite3.connect(uri, uri=True) as conn:
        return conn.execute(CARDS_SQL).fetchall()


async def generate_one(
    word: str,
    text: str,
    out_path: Path,
    voice: str,
    lead_in: str,
    semaphore: asyncio.Semaphore,
) -> tuple[str, str | None]:
    async with semaphore:
        tmp_path = out_path.with_name(f".{out_path.name}.part")
        try:
            communicate = edge_tts.Communicate(text=f"{lead_in}{text}", voice=voice)
            await communicate.save(str(tmp_path))
            tmp_path.replace(out_path)
            return word, None
        except Exception as exc:  # noqa: BLE001
            return word, str(exc)
        finally:
            tmp_path.unlink(missing_ok=True)


async def run(args: argparse.Namespace) -> int:
    if not args.db and not args.word:
        print("Either --db or --word is required", file=sys.stderr)
        return 2

    out_dir = Path(args.out_dir).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.word:
        if args.card_id is None:
            print("--word requires --card-id", file=sys.stderr)
            return 2
        cards = [(args.card_id, args.word.strip())]
    else:
        db_path = Path(args.db).expanduser().resolve()
        if not db_path.exists():
            print(f"DB not found: {db_path}", file=sys.stderr)
            return 2
        cards = fetch_cards(db_path)

    if args.sync and args.word:
        print("--sync cannot be used with --word", file=sys.stderr)
        return 2

    if args.sync:
        expected = {f"{card_id}.mp3" for card_id, _ in cards}
        extras = sorted(p for p in out_dir.glob("*.mp3") if p.is_file() and p.name not in expected)
        print(f"Extra audio files: {len(extras)}")
        if args.dry_run:
            for path in extras:
                print(f"trash: {path}")
            print(f"Would move to trash: {len(extras)}")
        else:
            for path in extras:
                send2trash(str(path))
            print(f"Moved to trash: {len(extras)}")

    pending = [
        (word, out_dir / f"{card_id}.mp3")
        for card_id, word in cards
        if args.overwrite or not (out_dir / f"{card_id}.mp3").exists()
    ]
    print(f"Total cards: {len(cards)}")
    print(f"Already have audio: {len(cards) - len(pending)}")
    print(f"Will generate: {len(pending)}")

    failures = 0
    if not args.dry_run and pending:
        semaphore = asyncio.Semaphore(12)
        override_text = args.text.strip()
        tasks = [
            generate_one(word, override_text or word, path, args.voice, args.lead_in, semaphore)
            for word, path in pending
        ]
        for done, coro in enumerate(asyncio.as_completed(tasks), start=1):
            word, err = await coro
            if err is None:
                print(f"[{done}/{len(tasks)}] ok: {word}")
            else:
                failures += 1
                print(f"[{done}/{len(tasks)}] fail: {word} ({err})", file=sys.stderr)
        print(f"Done with {failures} failures" if failures else "Done", file=sys.stderr if failures else sys.stdout)

    return 1 if failures else 0


def main() -> int:
    # Line-buffer piped stdout so callers see per-word progress immediately.
    if isinstance(sys.stdout, io.TextIOWrapper):
        sys.stdout.reconfigure(line_buffering=True)
    return asyncio.run(run(parse_args()))


if __name__ == "__main__":
    raise SystemExit(main())
