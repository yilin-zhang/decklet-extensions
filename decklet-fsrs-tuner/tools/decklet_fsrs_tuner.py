"""Fit FSRS parameters to a Decklet review log (JSONL) with py-fsrs's Optimizer."""

from __future__ import annotations

import argparse
import json
import sys
import tempfile
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Fine-tune FSRS parameters from a Decklet review-log JSONL file",
    )
    parser.add_argument("--log", required=True, help="Path to review-log.jsonl")
    parser.add_argument("--output", required=True, help="Path to write the optimized parameters JSON")
    parser.add_argument(
        "--min-reviews",
        type=int,
        default=400,
        help="Minimum effective (non-voided) reviews required",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Parse the log and print summary stats but skip the optimizer",
    )
    return parser.parse_args()


def read_log(path: Path) -> tuple[list[dict], set[int]]:
    """Return (rated-records, voided-ids) from the JSONL log at PATH.

    Malformed lines are skipped with a warning, and other kinds are ignored.
    """
    rated_records: list[dict] = []
    voided_ids: set[int] = set()
    with path.open("r", encoding="utf-8") as fh:
        for lineno, line in enumerate(fh, start=1):
            stripped = line.strip()
            if not stripped:
                continue
            try:
                rec = json.loads(stripped)
            except json.JSONDecodeError as exc:
                print(f"{path}:{lineno}: skipped malformed line: {exc}", file=sys.stderr)
                continue
            kind = rec.get("kind")
            if kind == "rated":
                rated_records.append(rec)
            elif kind == "void":
                voided_ids.add(rec["voids"])
            # Renames are ignored because card_id is stable across them.
    return rated_records, voided_ids


def group_by_card(records: list[dict]) -> dict[int, list[dict]]:
    """Group records by `card_id`, chronologically sorted by `t`."""
    by_card: dict[int, list[dict]] = defaultdict(list)
    for rec in records:
        by_card[rec["card_id"]].append(rec)
    for recs in by_card.values():
        recs.sort(key=lambda r: r["t"])
    return by_card


def parse_iso_utc(s: str) -> datetime:
    """Parse a UTC timestamp from the review log.

    Decklet writes trailing-Z form (`2026-04-09T20:15:00Z`). Python 3.10's
    `fromisoformat` does not accept Z, so rewrite to `+00:00` first.
    """
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    return datetime.fromisoformat(s)


def build_review_logs(by_card: dict[int, list[dict]]):
    """Build a flat list of py-fsrs ReviewLog objects across all cards.

    py-fsrs 6 takes a flat list and groups by card_id itself.  fsrs is
    imported here so tests and dry runs work without it.
    """
    from fsrs import Rating, ReviewLog

    rating_map = {
        1: Rating.Again,
        2: Rating.Hard,
        3: Rating.Good,
        4: Rating.Easy,
    }

    return [
        ReviewLog(
            card_id=card_id,
            rating=rating_map[rec["grade"]],
            review_datetime=parse_iso_utc(rec["t"]),
            review_duration=None,
        )
        for card_id, records in by_card.items()
        for rec in records
    ]


def compute_parameters(review_logs) -> list[float]:
    """Run py-fsrs Optimizer and return the 21-float parameter list."""
    from fsrs import Optimizer

    optimizer = Optimizer(review_logs)
    params = optimizer.compute_optimal_parameters()
    return [float(x) for x in params]


def write_json_atomic(path: Path, payload: dict) -> None:
    """Write PAYLOAD as indented JSON to PATH atomically."""
    path.parent.mkdir(parents=True, exist_ok=True)
    temp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=path.parent,
            prefix=f".{path.name}.",
            delete=False,
        ) as fh:
            temp_path = Path(fh.name)
            json.dump(payload, fh, indent=2)
            fh.write("\n")
        temp_path.replace(path)
        temp_path = None
    finally:
        if temp_path is not None:
            temp_path.unlink(missing_ok=True)


def main() -> int:
    args = parse_args()
    log_path = Path(args.log).expanduser().resolve()
    out_path = Path(args.output).expanduser().resolve()

    if not log_path.exists():
        print(f"Log file not found: {log_path}", file=sys.stderr)
        return 2

    rated_records, voided_ids = read_log(log_path)
    effective_records = [r for r in rated_records if r["id"] not in voided_ids]
    by_card = group_by_card(effective_records)
    print(
        f"Read {len(rated_records)} rated, {len(voided_ids)} voided, "
        f"{len(effective_records)} effective across {len(by_card)} cards"
    )

    min_required = max(1, args.min_reviews)
    if len(effective_records) < min_required:
        print(
            f"Only {len(effective_records)} effective reviews; need at least "
            f"{min_required} for meaningful tuning. "
            f"Pass --min-reviews N to override.",
            file=sys.stderr,
        )
        return 3

    if args.dry_run:
        print("Dry run: skipping optimizer")
        return 0

    review_logs = build_review_logs(by_card)
    print(f"Running py-fsrs Optimizer on {len(review_logs)} ReviewLogs...")
    parameters = compute_parameters(review_logs)

    payload = {
        "parameters": parameters,
        "metrics": {
            "effective_reviews": len(effective_records),
            "cards": len(by_card),
            "voided": len(voided_ids),
        },
        "log_file": str(log_path),
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    write_json_atomic(out_path, payload)
    print(
        f"TUNE_RESULT effective={len(effective_records)} cards={len(by_card)} "
        f"voided={len(voided_ids)} output={out_path}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
