from __future__ import annotations

import argparse
import fcntl
import hashlib
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from collections.abc import Iterable
from contextlib import contextmanager
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from send2trash import send2trash


MANIFEST_VERSION = 1
REPO_ID = "hexgrad/Kokoro-82M"
ACCENT_LANG_CODES = {"en-us": "a", "en-gb": "b"}
ACCENTS = tuple(ACCENT_LANG_CODES)
SAVE_EVERY = 250
CONFIDENCE_VALUES = {"high", "medium", "low", "approved"}
CARDS_SQL = """
SELECT card_id, word, COALESCE(hint, '') AS hint, COALESCE(back, '') AS back
FROM cards
WHERE archived_at IS NULL
ORDER BY word COLLATE NOCASE
"""


def now_iso() -> str:
    return datetime.now(UTC).replace(microsecond=0).isoformat()


def load_manifest(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {"version": MANIFEST_VERSION, "cards": {}}
    with path.open(encoding="utf-8") as handle:
        manifest = json.load(handle)
    if manifest.get("version") != MANIFEST_VERSION or not isinstance(manifest.get("cards"), dict):
        raise ValueError(f"Unsupported manifest format: {path}")
    return manifest


def save_manifest(path: Path, manifest: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        shutil.copy2(path, path.with_suffix(path.suffix + ".bak"))
    temp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            prefix=f".{path.name}.",
            dir=path.parent,
            delete=False,
        ) as handle:
            temp_path = Path(handle.name)
            json.dump(manifest, handle, ensure_ascii=False, indent=2, sort_keys=True)
            handle.write("\n")
        temp_path.replace(path)
        temp_path = None
    finally:
        if temp_path is not None:
            temp_path.unlink(missing_ok=True)


@contextmanager
def manifest_lock(path: Path):
    digest = hashlib.sha256(str(path.resolve()).encode()).hexdigest()[:16]
    lock_path = Path(tempfile.gettempdir()) / f"decklet-kokoro-{digest}.lock"
    with lock_path.open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def fetch_cards(db_path: Path) -> list[dict[str, Any]]:
    uri = f"file:{db_path.resolve()}?mode=ro"
    with sqlite3.connect(uri, uri=True) as connection:
        connection.row_factory = sqlite3.Row
        rows = connection.execute(CARDS_SQL).fetchall()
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
    import torch
    from kokoro import KModel, KPipeline

    config = model_dir / "config.json"
    weights = model_dir / "kokoro-v1_0.pth"
    for path in (config, weights):
        if not path.exists():
            raise FileNotFoundError(f"Missing Kokoro model file: {path}")
    if device == "mps":
        os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
        if not torch.backends.mps.is_available():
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
        sf.write(wav_path, audio.numpy(), 24000)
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
    chunks = list(results)
    if len(chunks) != 1 or chunks[0].audio is None:
        raise RuntimeError(f"Expected one audio chunk for {word!r}, got {len(chunks)}")
    write_mp3(chunks[0].audio, destination, ffmpeg, trim_threshold, trim_keep)
    return chunks[0].phonemes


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
    record["previous_word"] = record["word"]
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
    print(f"SCAN_RESULT candidates={count}", file=sys.stderr)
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
            raw_pronunciation = item["pronunciation"]
            confidence = item["confidence"]
            accent = item.get("accent", args.accent)
            source = item["source"]
            if not isinstance(raw_pronunciation, str) or not raw_pronunciation.strip():
                raise ValueError(f"Line {line_number}: pronunciation must be a non-empty string")
            if not isinstance(confidence, str) or confidence not in CONFIDENCE_VALUES:
                raise ValueError(f"Line {line_number}: invalid confidence {confidence!r}")
            if not isinstance(accent, str) or accent not in ACCENT_LANG_CODES:
                raise ValueError(f"Line {line_number}: invalid accent {accent!r}")
            if not isinstance(source, str) or not source.strip():
                raise ValueError(f"Line {line_number}: source must be a non-empty string")
            manifest["cards"][str(card["card_id"])] = make_record(
                word=card["word"],
                accent=accent,
                pronunciation=raw_pronunciation.strip(),
                source=source,
                confidence=confidence,
            )
            updated_count += 1
    if updated_count:
        save_manifest(args.manifest, manifest)
    print(f"SET_BATCH_RESULT updated={updated_count}")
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
    print(f"GENERATE_RESULT card_id={card['card_id']} word={json.dumps(card['word'])}")
    return 0


def run_batch(
    args: argparse.Namespace,
    *,
    overwrite: bool,
    auto_missing: bool,
    cards: list[dict[str, Any]] | None = None,
    manifest: dict[str, Any] | None = None,
) -> int:
    if cards is None:
        cards = fetch_cards(args.db)
    if manifest is None:
        manifest = load_manifest(args.manifest)
    pending_jobs = []
    for card in cards:
        record = manifest["cards"].get(str(card["card_id"]))
        output = audio_path(args.out_dir, card["card_id"])
        usable = valid_record(record, card["word"], args.accent)
        if (usable and (overwrite or not output.exists())) or (auto_missing and not usable):
            pending_jobs.append((card, record, output, usable))
    if args.dry_run:
        for card, _, output, _ in pending_jobs:
            print(json.dumps({"card_id": card["card_id"], "word": card["word"], "audio_path": str(output)},
                             ensure_ascii=False))
        print(f"BATCH_RESULT planned={len(pending_jobs)} generated=0 failed=0 dry_run=1")
        return 0
    if not pending_jobs:
        print("BATCH_RESULT planned=0 generated=0 failed=0 dry_run=0")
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
            if unsaved_records >= SAVE_EVERY:
                save_manifest(args.manifest, manifest)
                unsaved_records = 0
        except Exception as error:  # noqa: BLE001
            failed_count += 1
            print(f"[{index}/{len(pending_jobs)}] fail: {card['word']} ({error})", file=sys.stderr)
    if unsaved_records:
        save_manifest(args.manifest, manifest)
    print(
        f"BATCH_RESULT planned={len(pending_jobs)} generated={generated_count} "
        f"failed={failed_count} dry_run=0"
    )
    return 1 if failed_count else 0


def command_batch(args: argparse.Namespace) -> int:
    return run_batch(args, overwrite=args.overwrite, auto_missing=args.auto_missing)


def trash_paths(paths: Iterable[Path]) -> int:
    count = 0
    for path in paths:
        if path.exists():
            send2trash(str(path))
            count += 1
    return count


def command_sync(args: argparse.Namespace) -> int:
    cards = fetch_cards(args.db)
    cards_by_id = {card["card_id"]: card for card in cards}
    manifest = load_manifest(args.manifest)
    records = manifest["cards"]
    removed_count = 0
    stale_count = 0
    paths_to_trash = []
    for key in list(records):
        card_id = int(key)
        card = cards_by_id.get(card_id)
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
    missing_audio_count = sum(
        1
        for card_id, card in cards_by_id.items()
        if valid_record(records.get(str(card_id)), card["word"])
        and not audio_path(args.out_dir, card_id).exists()
    )
    print(
        f"SYNC_RESULT removed={removed_count} stale={stale_count} "
        f"trashed={trashed_count} missing_audio={missing_audio_count}"
    )
    return run_batch(args, overwrite=False, auto_missing=True, cards=cards, manifest=manifest)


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
    set_command.add_argument("--confidence", choices=sorted(CONFIDENCE_VALUES), required=True)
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

    batch = subparsers.add_parser("batch")
    add_common_paths(batch)
    add_runtime(batch)
    batch.add_argument("--overwrite", action="store_true")
    batch.add_argument("--auto-missing", action="store_true")
    batch.add_argument("--dry-run", action="store_true")
    batch.set_defaults(handler=command_batch)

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
    # Progress is only useful as it happens.  Python block-buffers stdout
    # whenever it is not a terminal, so a caller reading the pipe would
    # otherwise receive the per-card lines in 4 KiB bursts.
    if isinstance(sys.stdout, io.TextIOWrapper):
        sys.stdout.reconfigure(line_buffering=True)
    args = parse_args()
    manifest = getattr(args, "manifest", None)
    if manifest is None:
        return args.handler(args)
    with manifest_lock(manifest):
        return args.handler(args)


if __name__ == "__main__":
    raise SystemExit(main())
