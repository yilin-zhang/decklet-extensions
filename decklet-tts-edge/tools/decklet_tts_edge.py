from __future__ import annotations

import argparse
import asyncio
import io
import random
import sqlite3
import sys
import tempfile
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
    parser.add_argument("--out-dir", default="", help="Output directory for audio files")
    parser.add_argument("--card-id", type=int, default=None, help="Card id of the single --word")
    parser.add_argument("--word", default="", help="Generate audio for a single word")
    parser.add_argument("--text", default="", help="Override spoken text for a single word")
    parser.add_argument("--voice", default="en-US-EmmaNeural", help="edge-tts voice")
    parser.add_argument("--rate", default="+0%", help="Speech rate, for example +0%%, -10%%")
    parser.add_argument("--pitch", default="+0Hz", help="Speech pitch, for example +0Hz, +2Hz")
    parser.add_argument("--lead-in", default=", ", help="Prefix added before each word")
    parser.add_argument("--workers", type=int, default=12, help="Parallel requests")
    parser.add_argument("--retries", type=int, default=3, help="Retries per word")
    parser.add_argument("--limit", type=int, default=0, help="Only process first N cards")
    parser.add_argument("--overwrite", action="store_true", help="Overwrite existing files")
    parser.add_argument("--sync", action="store_true", help="Sync cache to DB cards")
    parser.add_argument("--dry-run", action="store_true", help="Do not generate files")
    parser.add_argument("--list-voices", action="store_true", help="Print available voice names and exit")
    return parser.parse_args()


def fetch_cards(db_path: Path) -> list[tuple[int, str]]:
    """Return (card_id, word) pairs for every active card in the DB."""
    uri = f"file:{db_path.resolve()}?mode=ro"
    with sqlite3.connect(uri, uri=True) as conn:
        return conn.execute(CARDS_SQL).fetchall()


def card_to_filename(card_id: int) -> str:
    """Return the cache file name for CARD_ID.

    Files are keyed by card id as in ``decklet-card-sidecar-file``, because
    words differing only in case would share a file on a case-insensitive
    file system.
    """
    return f"{card_id}.mp3"


def extra_audio_files(out_dir: Path, expected_names: set[str]) -> list[Path]:
    return sorted(path for path in out_dir.glob("*.mp3") if path.is_file() and path.name not in expected_names)


def move_files_to_trash(paths: list[Path], dry_run: bool) -> int:
    moved_count = 0
    for path in paths:
        if dry_run:
            print(f"trash: {path}")
            moved_count += 1
            continue
        send2trash(str(path))
        moved_count += 1
    return moved_count


async def list_voices() -> int:
    voices = await edge_tts.list_voices()
    for voice in voices:
        print(voice["ShortName"])
    return 0


async def generate_one(*, word: str, text: str, out_path: Path, voice: str, rate: str, pitch: str, lead_in: str, retries: int, semaphore: asyncio.Semaphore) -> tuple[str, str | None]:
    last_error: str | None = None
    async with semaphore:
        for attempt in range(retries + 1):
            temp_path: Path | None = None
            try:
                communicate = edge_tts.Communicate(
                    text=f"{lead_in}{text}", voice=voice, rate=rate, pitch=pitch
                )
                with tempfile.NamedTemporaryFile(
                    dir=out_path.parent,
                    prefix=f".{out_path.stem}.",
                    suffix=".mp3",
                    delete=False,
                ) as handle:
                    temp_path = Path(handle.name)
                await communicate.save(str(temp_path))
                temp_path.replace(out_path)
                temp_path = None
                return word, None
            except Exception as exc:  # noqa: BLE001
                last_error = str(exc)
                if attempt < retries:
                    await asyncio.sleep((2**attempt) + random.uniform(0.0, 0.4))
            finally:
                if temp_path is not None:
                    temp_path.unlink(missing_ok=True)
    return word, last_error


async def run(args: argparse.Namespace) -> int:
    if args.list_voices:
        return await list_voices()

    if not args.out_dir or (not args.db and not args.word):
        print("--out-dir and either --db or --word are required unless --list-voices is used", file=sys.stderr)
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

    if args.sync and args.limit > 0:
        print("--sync cannot be used with --limit (to avoid accidentally trashing files)", file=sys.stderr)
        return 2
    if args.sync and args.word:
        print("--sync cannot be used with --word", file=sys.stderr)
        return 2
    if args.limit > 0:
        cards = cards[: args.limit]

    extra_paths: list[Path] = []
    trashed_count = 0
    if args.sync:
        expected_names = {card_to_filename(card_id) for card_id, _ in cards}
        extra_paths = extra_audio_files(out_dir, expected_names)
        print(f"Extra audio files: {len(extra_paths)}")
        trashed_count = move_files_to_trash(extra_paths, args.dry_run)
        print(f"Moved to trash: {trashed_count}")

    existing_count = 0
    pending_items: list[tuple[str, Path]] = []
    for card_id, word in cards:
        path = out_dir / card_to_filename(card_id)
        if path.exists() and not args.overwrite:
            existing_count += 1
        else:
            pending_items.append((word, path))

    print(f"Total cards: {len(cards)}")
    print(f"Already have audio: {existing_count}")
    print(f"Will generate: {len(pending_items)}")

    failure_count = 0
    generated_count = 0
    if not args.dry_run and pending_items:
        semaphore = asyncio.Semaphore(max(1, args.workers))
        override_text = args.text.strip()
        tasks = [
            generate_one(
                word=word,
                text=override_text or word,
                out_path=path,
                voice=args.voice,
                rate=args.rate,
                pitch=args.pitch,
                lead_in=args.lead_in,
                retries=max(0, args.retries),
                semaphore=semaphore,
            )
            for word, path in pending_items
        ]
        completed_count = 0
        total_tasks = len(tasks)
        for coro in asyncio.as_completed(tasks):
            word, err = await coro
            completed_count += 1
            if err is None:
                generated_count += 1
                print(f"[{completed_count}/{total_tasks}] ok: {word}")
            else:
                failure_count += 1
                print(f"[{completed_count}/{total_tasks}] fail: {word} ({err})", file=sys.stderr)

        if failure_count:
            print(f"Done with {failure_count} failures", file=sys.stderr)
        else:
            print("Done")

    if args.sync:
        print(
            "SYNC_RESULT "
            f"total={len(cards)} "
            f"existing={existing_count} "
            f"planned_generate={len(pending_items)} "
            f"generated={generated_count} "
            f"extras={len(extra_paths)} "
            f"trashed={trashed_count} "
            f"failed={failure_count} "
            f"dry_run={1 if args.dry_run else 0}"
        )
    return 1 if failure_count else 0


def main() -> int:
    # Progress is only useful as it happens.  Python block-buffers stdout
    # whenever it is not a terminal, so a caller reading the pipe would
    # otherwise receive the per-word lines in 4 KiB bursts.
    if isinstance(sys.stdout, io.TextIOWrapper):
        sys.stdout.reconfigure(line_buffering=True)
    return asyncio.run(run(parse_args()))


if __name__ == "__main__":
    raise SystemExit(main())
