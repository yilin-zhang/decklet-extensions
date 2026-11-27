# Scheduling model and SQL queries

Read this before querying the Decklet SQLite database. Filtering on the wrong
state or due condition wastes a whole generation run.

## The `state` column vs. effective state

`cards.state` holds only `learning`, `relearning`, or `review`. There is no
`new` row value; `new` is derived at read time (`decklet-card-effective-state`
in `decklet-scheduler.el`):

| Effective state | Condition |
|---|---|
| `new` | `last_review IS NULL` (whatever `state` says) |
| `learning` | `state = 'learning' AND last_review IS NOT NULL` |
| `relearning` | `state = 'relearning' AND last_review IS NOT NULL` |
| `review` | `state = 'review'` (graduated; always has a `last_review`) |

Filtering on `state = 'learning'` alone mixes never-seen new cards with cards
mid-way through intraday learning steps.

## Review day boundaries

`decklet-day-rollover-hour` (default 4) defines the day boundary in local time,
while `due` and `last_review` are stored as UTC `YYYY-MM-DDTHH:MM:SSZ`. Resolve
the active window from Emacs instead of assuming midnight or UTC:

```bash
emacsclient --eval '(list (format-time-string "%FT%TZ" (decklet-day-start-time) t)
                          (format-time-string "%FT%TZ" (decklet--next-day-start-time) t))'
```

Call the two timestamps `<day-start>` and `<next-day-start>`.

## Due conditions per bucket

From `decklet-db--due-items` (`decklet-db.el`) and `decklet-queue--counts`
(`decklet-queue.el`):

| Bucket | Condition |
|---|---|
| `review` | `state = 'review' AND due <= '<next-day-start>'` (day granularity; `due <= now` under-reports) |
| `learning` / `relearning` | `last_review IS NOT NULL AND state IN ('learning', 'relearning') AND due <= '<now>'` (minute granularity) |
| `new` | `last_review IS NULL AND due <= '<next-day-start>'` |
| reviewed today | `last_review >= '<day-start>' AND last_review < '<next-day-start>'` |

## Queries

### Today's cards

Cards already answered today have a future `due` and are only found via
`last_review`. Take the union for the requested bucket:

- **review**:
  ```sql
  SELECT word FROM cards
  WHERE archived_at IS NULL
    AND state = 'review'
    AND (due <= '<next-day-start>'
         OR (last_review >= '<day-start>' AND last_review < '<next-day-start>'))
    AND (back IS NULL OR back = '' OR hint IS NULL OR trim(hint) = '');
  ```
- **learning / relearning**:
  ```sql
  SELECT word FROM cards
  WHERE archived_at IS NULL
    AND state IN ('learning', 'relearning')
    AND last_review IS NOT NULL
    AND (due <= '<now>' OR last_review >= '<day-start>')
    AND (back IS NULL OR back = '' OR hint IS NULL OR trim(hint) = '');
  ```
- **new**:
  ```sql
  SELECT word FROM cards
  WHERE archived_at IS NULL
    AND last_review IS NULL
    AND (back IS NULL OR back = '' OR hint IS NULL OR trim(hint) = '');
  ```

### Whole backlog

Every non-archived card missing a back or hint (optionally narrowed by state):

```sql
SELECT word FROM cards
WHERE archived_at IS NULL
  AND (back IS NULL OR back = '' OR hint IS NULL OR trim(hint) = '');
```

### Split into needs-back vs. hint-only

Run over the collected words so cards that already have a back only generate a
hint:

```sql
SELECT word,
       (back IS NULL OR back = '')       AS needs_back,
       (hint IS NULL OR trim(hint) = '') AS needs_hint
FROM cards
WHERE archived_at IS NULL AND word IN (...);
```
