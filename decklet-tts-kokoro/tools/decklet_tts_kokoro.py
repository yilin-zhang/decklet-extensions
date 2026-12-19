from __future__ import annotations

import argparse
import io
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from collections.abc import Iterable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from send2trash import send2trash


REPO_ID = "hexgrad/Kokoro-82M"
ACCENT_LANG_CODES = {"en-us": "a", "en-gb": "b"}
ACCENTS = tuple(ACCENT_LANG_CODES)
CARDS_SQL = """
SELECT card_id, word, archived_at, COALESCE(hint, '') AS hint, COALESCE(back, '') AS back
FROM cards
WHERE archived_at IS NULL
ORDER BY word COLLATE NOCASE
"""

ALL_CARDS_SQL = """
SELECT card_id, word, archived_at, COALESCE(hint, '') AS hint, COALESCE(back, '') AS back
FROM cards
ORDER BY word COLLATE NOCASE
"""


def now_iso() -> str:
    return datetime.now(UTC).replace(microsecond=0).isoformat()


def load_manifest(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {"version": 1, "cards": {}}
    return json.loads(path.read_text(encoding="utf-8"))


def save_manifest(path: Path, manifest: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=path.parent,
            prefix=f".{path.name}.",
            suffix=".tmp",
            delete=False,
        ) as handle:
            tmp_path = Path(handle.name)
            handle.write(payload)
        os.replace(tmp_path, path)
        tmp_path = None
    finally:
        if tmp_path is not None:
            tmp_path.unlink(missing_ok=True)


def fetch_cards(db_path: Path, *, include_archived: bool = False) -> list[dict[str, Any]]:
    uri = f"file:{db_path.resolve()}?mode=ro"
    sql = ALL_CARDS_SQL if include_archived else CARDS_SQL
    with sqlite3.connect(uri, uri=True) as connection:
        connection.row_factory = sqlite3.Row
        rows = connection.execute(sql).fetchall()
    return [dict(row) for row in rows]


def fetch_card(db_path: Path, card_id: int | None, word: str | None) -> dict[str, Any]:
    uri = f"file:{db_path.resolve()}?mode=ro"
    if card_id is not None:
        clause = "card_id = ?"
        target_value: int | str = card_id
    else:
        clause = "word = ?"
        assert word is not None
        target_value = word
    query = f"""
        SELECT card_id, word
        FROM cards
        WHERE archived_at IS NULL AND {clause}
        ORDER BY card_id
        LIMIT 1
    """
    with sqlite3.connect(uri, uri=True) as connection:
        connection.row_factory = sqlite3.Row
        row = connection.execute(query, (target_value,)).fetchone()
    if row is None:
        target = f"card ID {card_id}" if card_id is not None else f"word {word!r}"
        raise ValueError(f"No active Decklet card for {target}")
    return dict(row)


def audio_path(out_dir: Path, card_id: int) -> Path:
    return out_dir / f"{card_id}.mp3"


def phonemize(text: str, accent: str) -> str:
    from kokoro import KPipeline

    pipeline = KPipeline(
        lang_code=ACCENT_LANG_CODES[accent],
        repo_id=REPO_ID,
        model=False,
    )
    parts = [result.phonemes for result in pipeline(text, voice=None) if result.phonemes]
    if not parts:
        raise ValueError(f"Could not phonemize {text!r}")
    return " ".join(parts)


def load_pipeline(model_dir: Path, accent: str, device: str):
    if device == "mps":
        os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
    import torch
    from kokoro import KModel, KPipeline

    config = model_dir / "config.json"
    weights = model_dir / "kokoro-v1_0.pth"
    for path in (config, weights):
        if not path.exists():
            raise FileNotFoundError(f"Missing Kokoro model file: {path}")
    if device == "mps" and not torch.backends.mps.is_available():
        raise RuntimeError("MPS requested but unavailable")
    model = KModel(
        repo_id=REPO_ID,
        config=str(config),
        model=str(weights),
    ).to(device).eval()
    return KPipeline(
        lang_code=ACCENT_LANG_CODES[accent],
        repo_id=REPO_ID,
        model=model,
    )


def resolve_voice(model_dir: Path, voice: str) -> Path:
    path = Path(voice).expanduser()
    if not path.is_absolute():
        path = model_dir / "voices" / f"{voice.removesuffix('.pt')}.pt"
    if not path.exists():
        raise FileNotFoundError(f"Missing Kokoro voice file: {path}")
    return path.resolve()


def write_mp3(audio, destination: Path, ffmpeg: str, trim_threshold: str, trim_keep: float) -> None:
    import soundfile as sf

    destination.parent.mkdir(parents=True, exist_ok=True)
    audio_filter = (
        "silenceremove=start_periods=1:start_duration=0.01:"
        f"start_threshold={trim_threshold}:start_silence={trim_keep}"
    )
    with tempfile.TemporaryDirectory(prefix="decklet-kokoro-", dir=destination.parent) as temp_dir:
        wav_path = Path(temp_dir) / "audio.wav"
        mp3_path = Path(temp_dir) / "audio.mp3"
        audio_array = audio.detach().cpu().numpy() if hasattr(audio, "detach") else audio.numpy()
        sf.write(wav_path, audio_array, 24000)
        subprocess.run(
            [
                ffmpeg,
                "-hide_banner",
                "-loglevel",
                "error",
                "-y",
                "-i",
                str(wav_path),
                "-af",
                audio_filter,
                "-codec:a",
                "libmp3lame",
                "-q:a",
                "2",
                str(mp3_path),
            ],
            check=True,
        )
        mp3_path.replace(destination)


def synthesize(
    *,
    pipeline,
    word: str,
    pronunciation: str | None,
    voice_path: Path,
    speed: float,
    destination: Path,
    ffmpeg: str,
    trim_threshold: str,
    trim_keep: float,
) -> str:
    if pronunciation:
        results = pipeline.generate_from_tokens(pronunciation, voice=str(voice_path), speed=speed)
    else:
        results = pipeline(word, voice=str(voice_path), speed=speed)
    chunks = [chunk for chunk in results if chunk.audio is not None]
    if not chunks:
        raise RuntimeError(f"No audio chunks generated for {word!r}")
    if len(chunks) == 1:
        audio = chunks[0].audio
    else:
        import torch

        audio = torch.cat([chunk.audio.detach().cpu() for chunk in chunks])
    write_mp3(audio, destination, ffmpeg, trim_threshold, trim_keep)
    return " ".join(chunk.phonemes for chunk in chunks if chunk.phonemes)


def valid_record(record: dict[str, Any] | None, word: str, accent: str | None = None) -> bool:
    return bool(
        record is not None
        and record["word"] == word
        and record["status"] == "valid"
        and (accent is None or record["accent"] == accent)
    )


def candidate_reason(
    card: dict[str, Any],
    record: dict[str, Any] | None,
    output: Path,
    accent: str,
) -> str | None:
    if record is not None and record["word"] != card["word"]:
        return "stale"
    if record is None or record["status"] != "valid":
        return "missing-manifest"
    if record["accent"] != accent:
        return "accent-changed"
    if not output.exists():
        return "missing-audio"
    return None


def mark_stale(record: dict[str, Any], word: str) -> None:
    record["word"] = word
    record["status"] = "stale"
    record["updated_at"] = now_iso()


def make_record(
    *,
    word: str,
    accent: str,
    pronunciation: str,
    source: str,
    confidence: str,
) -> dict[str, Any]:
    return {
        "word": word,
        "accent": accent,
        "pronunciation": pronunciation,
        "source": source,
        "confidence": confidence,
        "status": "valid",
        "updated_at": now_iso(),
    }


def command_scan(args: argparse.Namespace) -> int:
    cards = fetch_cards(args.db)
    manifest = load_manifest(args.manifest)
    records = manifest["cards"]
    count = 0
    for card in cards:
        key = str(card["card_id"])
        record = records.get(key)
        output = audio_path(args.out_dir, card["card_id"])
        reason = candidate_reason(card, record, output, args.accent)
        if reason is None:
            continue
        count += 1
        payload = {**card, "reason": reason, "record": record, "audio_path": str(output)}
        print(json.dumps(payload, ensure_ascii=False))
    print(f"Found {count} candidates", file=sys.stderr)
    return 0


def command_set(args: argparse.Namespace) -> int:
    card = fetch_card(args.db, args.card_id, args.word)
    pronunciation = phonemize(card["word"], args.accent) if args.auto else args.pronunciation.strip()
    if not pronunciation:
        raise ValueError("--pronunciation is required unless --auto is used")
    manifest = load_manifest(args.manifest)
    manifest["cards"][str(card["card_id"])] = make_record(
        word=card["word"],
        accent=args.accent,
        pronunciation=pronunciation,
        source=args.source,
        confidence=args.confidence,
    )
    save_manifest(args.manifest, manifest)
    print(json.dumps({"card_id": card["card_id"], "word": card["word"], "pronunciation": pronunciation},
                     ensure_ascii=False))
    return 0


def command_set_batch(args: argparse.Namespace) -> int:
    cards_by_id = {card["card_id"]: card for card in fetch_cards(args.db)}
    manifest = load_manifest(args.manifest)
    updated_count = 0
    with args.input.open(encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, start=1):
            if not line.strip():
                continue
            item = json.loads(line)
            card = cards_by_id.get(int(item["card_id"]))
            if card is None:
                raise ValueError(f"Line {line_number}: no active card ID {item['card_id']}")
            manifest["cards"][str(card["card_id"])] = make_record(
                word=card["word"],
                accent=item.get("accent", args.accent),
                pronunciation=item["pronunciation"].strip(),
                source=item["source"],
                confidence=item["confidence"],
            )
            updated_count += 1
    if updated_count:
        save_manifest(args.manifest, manifest)
    print(f"Updated {updated_count} manifest entries")
    return 0


def command_generate(args: argparse.Namespace) -> int:
    card = fetch_card(args.db, args.card_id, args.word)
    manifest = load_manifest(args.manifest)
    key = str(card["card_id"])
    record = manifest["cards"].get(key)
    explicit_pronunciation = args.pronunciation.strip() or None
    if explicit_pronunciation:
        pronunciation = explicit_pronunciation
        source = "manual"
        confidence = "approved"
    elif valid_record(record, card["word"], args.accent):
        pronunciation = record["pronunciation"]
        source = record["source"]
        confidence = record["confidence"]
    else:
        pronunciation = None
        source = "auto-g2p"
        confidence = "unreviewed"
    pipeline = load_pipeline(args.model_dir, args.accent, args.device)
    voice_path = resolve_voice(args.model_dir, args.voice)
    generated_pronunciation = synthesize(
        pipeline=pipeline,
        word=card["word"],
        pronunciation=pronunciation,
        voice_path=voice_path,
        speed=args.speed,
        destination=audio_path(args.out_dir, card["card_id"]),
        ffmpeg=args.ffmpeg,
        trim_threshold=args.trim_threshold,
        trim_keep=args.trim_keep,
    )
    manifest["cards"][key] = make_record(
        word=card["word"],
        accent=args.accent,
        pronunciation=pronunciation or generated_pronunciation,
        source=source,
        confidence=confidence,
    )
    save_manifest(args.manifest, manifest)
    print(f"Generated {card['word']} ({card['card_id']})")
    return 0


def generate_missing(
    args: argparse.Namespace,
    cards: list[dict[str, Any]],
    manifest: dict[str, Any],
) -> int:
    pending_jobs = []
    for card in cards:
        record = manifest["cards"].get(str(card["card_id"]))
        output = audio_path(args.out_dir, card["card_id"])
        usable = valid_record(record, card["word"], args.accent)
        if not usable or not output.exists():
            pending_jobs.append((card, record, output, usable))
    if args.dry_run:
        for card, _, output, _ in pending_jobs:
            print(json.dumps({"card_id": card["card_id"], "word": card["word"], "audio_path": str(output)},
                             ensure_ascii=False))
        print(f"Dry run: {len(pending_jobs)} to generate")
        return 0
    if not pending_jobs:
        print("Nothing to generate")
        return 0
    # Loading the pipeline is slow and silent, so print the batch size and phase
    # first so a warming model looks different from a hung process.
    print(f"Will generate: {len(pending_jobs)}")
    print("Loading Kokoro pipeline...")
    pipeline = load_pipeline(args.model_dir, args.accent, args.device)
    voice_path = resolve_voice(args.model_dir, args.voice)
    generated_count = 0
    failed_count = 0
    unsaved_records = 0
    try:
        for index, (card, record, output, use_record) in enumerate(pending_jobs, start=1):
            try:
                generated_pronunciation = synthesize(
                    pipeline=pipeline,
                    word=card["word"],
                    pronunciation=record["pronunciation"] if use_record else None,
                    voice_path=voice_path,
                    speed=args.speed,
                    destination=output,
                    ffmpeg=args.ffmpeg,
                    trim_threshold=args.trim_threshold,
                    trim_keep=args.trim_keep,
                )
                if not use_record:
                    manifest["cards"][str(card["card_id"])] = make_record(
                        word=card["word"],
                        accent=args.accent,
                        pronunciation=generated_pronunciation,
                        source="auto-g2p",
                        confidence="unreviewed",
                    )
                    unsaved_records += 1
                generated_count += 1
                print(f"[{index}/{len(pending_jobs)}] ok: {card['word']}")
            except Exception as error:  # noqa: BLE001
                failed_count += 1
                print(f"[{index}/{len(pending_jobs)}] fail: {card['word']} ({error})", file=sys.stderr)
    finally:
        if unsaved_records:
            save_manifest(args.manifest, manifest)
    print(f"Generated {generated_count}, failed {failed_count}")
    return 1 if failed_count else 0


def trash_paths(paths: Iterable[Path]) -> int:
    count = 0
    for path in paths:
        if path.exists():
            send2trash(str(path))
            count += 1
    return count


def command_sync(args: argparse.Namespace) -> int:
    # Include archived cards when reconciling so archiving never drops
    # curated manifest pronunciations; only active cards generate audio.
    all_cards = fetch_cards(args.db, include_archived=True)
    all_cards_by_id = {card["card_id"]: card for card in all_cards}
    active_cards = [card for card in all_cards if card["archived_at"] is None]
    manifest = load_manifest(args.manifest)
    records = manifest["cards"]
    removed_count = 0
    stale_count = 0
    paths_to_trash = []
    for key in list(records):
        card_id = int(key)
        card = all_cards_by_id.get(card_id)
        if card is None:
            records.pop(key)
            removed_count += 1
            paths_to_trash.append(audio_path(args.out_dir, card_id))
        elif records[key]["word"] != card["word"]:
            mark_stale(records[key], card["word"])
            stale_count += 1
            paths_to_trash.append(audio_path(args.out_dir, card_id))
    trashed_count = 0 if args.dry_run else trash_paths(paths_to_trash)
    if (removed_count or stale_count) and not args.dry_run:
        save_manifest(args.manifest, manifest)
    print(f"Reconciled: {removed_count} removed, {stale_count} stale, {trashed_count} trashed")
    return generate_missing(args, active_cards, manifest)


def command_phonemize(args: argparse.Namespace) -> int:
    print(phonemize(args.text, args.accent))
    return 0


def add_common_paths(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--db", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)


def add_card_target(parser: argparse.ArgumentParser) -> None:
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--card-id", type=int)
    group.add_argument("--word")


def add_runtime(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--voice", default="af_heart")
    parser.add_argument("--accent", choices=ACCENTS, default="en-us")
    parser.add_argument("--device", choices=("mps", "cpu"), default="mps")
    parser.add_argument("--speed", type=float, default=1.0)
    parser.add_argument("--ffmpeg", default="ffmpeg")
    parser.add_argument("--trim-threshold", default="-55dB")
    parser.add_argument("--trim-keep", type=float, default=0.03)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Local Kokoro TTS integration for Decklet")
    subparsers = parser.add_subparsers(dest="command", required=True)

    scan = subparsers.add_parser("scan")
    add_common_paths(scan)
    scan.add_argument("--accent", choices=ACCENTS, default="en-us")
    scan.set_defaults(handler=command_scan)

    set_command = subparsers.add_parser("set")
    add_common_paths(set_command)
    add_card_target(set_command)
    set_command.add_argument("--pronunciation", default="")
    set_command.add_argument("--auto", action="store_true")
    set_command.add_argument("--accent", choices=ACCENTS, default="en-us")
    set_command.add_argument("--source", required=True)
    set_command.add_argument("--confidence", required=True)
    set_command.set_defaults(handler=command_set)

    set_batch = subparsers.add_parser("set-batch")
    add_common_paths(set_batch)
    set_batch.add_argument("--input", type=Path, required=True)
    set_batch.add_argument("--accent", choices=ACCENTS, default="en-us")
    set_batch.set_defaults(handler=command_set_batch)

    generate = subparsers.add_parser("generate")
    add_common_paths(generate)
    add_card_target(generate)
    add_runtime(generate)
    generate.add_argument("--pronunciation", default="")
    generate.set_defaults(handler=command_generate)

    sync = subparsers.add_parser("sync")
    add_common_paths(sync)
    add_runtime(sync)
    sync.add_argument("--dry-run", action="store_true")
    sync.set_defaults(handler=command_sync)

    phonemize_command = subparsers.add_parser("phonemize")
    phonemize_command.add_argument("--text", required=True)
    phonemize_command.add_argument("--accent", choices=ACCENTS, default="en-us")
    phonemize_command.set_defaults(handler=command_phonemize)
    return parser.parse_args()


def main() -> int:
    # Line-buffer piped stdout so callers see per-card progress immediately.
    if isinstance(sys.stdout, io.TextIOWrapper):
        sys.stdout.reconfigure(line_buffering=True)
    args = parse_args()
    return args.handler(args)


if __name__ == "__main__":
    raise SystemExit(main())
