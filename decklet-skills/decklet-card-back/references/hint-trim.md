# Trimming overlong existing hints

Cards imported from Kindle arrive with the highlighted passage as their hint,
and the target word is already wrapped in asterisks.  A highlight can run to
several sentences or one very long sentence, most of it unrelated to the word.
A hand-written hint looks the same in the DB, so the agent cannot tell which
hints came from Kindle.  It may flag candidates, but it must ask before
changing any of them.

## 1. Flag

Run the audit over the words in scope:

```bash
python3 <skill-dir>/scripts/hint_audit.py list \
  --db <db-file> \
  --words-file /tmp/decklet-batches/<ts>/audit-words.txt
```

A hint is flagged when it is a single paragraph and has more than one sentence,
runs longer than 180 characters, or contains a URL.  Hints with a blank line are
skipped, because that is the deliberate two-sense format from `hint-spec.md`.
Read every flagged hint and drop false positives, such as a long sentence that is
tight around the word.  Keep the hints where most of the text is context that
does not help recall the word.

## 2. Ask

Ask once, in the user's language, listing the flagged words, for example:

> 我发现 wheat、rectitude、boardroom 这几个词的 hint 非常长，前后有很多和这个词
> 关联不大的上下文，是否要我帮你去掉，精简到对应的那一句话？

Show each proposed trim next to the original so the user can judge it.  Act
only on what the user approves, whether that is all of the words or a few.
Treat silence or "no" as no, and leave those hints unchanged.

## 3. Trim

- Keep the sentence that contains the `*target*`, and delete the sentences
  around it.
- If that sentence is still long, you may cut a leading or trailing clause or
  parenthetical that does not bear on the word.  Do not cut from the middle.
- Never reword.  The result must be a contiguous excerpt of the original, with
  only the end punctuation adjusted (for example, a closing period after a cut
  clause).  Mark a cut start with a leading `…` and keep the original case.
- Keep the asterisks exactly as they are, and keep any `(AmE)`/`(BrE)` label.
- Drop URLs and trailing source junk.

## 4. Apply

Make a backup first with `emacsclient --eval '(decklet-db-backup)'`.  Then write
the approved trims as a JSON list of `{"word", "old", "new"}` objects and apply
them:

```bash
python3 <skill-dir>/scripts/hint_audit.py apply \
  --db <db-file> \
  --trims-file /tmp/decklet-batches/<ts>/trims.json
```

The script updates a row only while its stored hint still equals `old`, and only
when `new` is an excerpt of `old`.  It reports every skipped word.  This is the
only case where the skill overwrites a non-empty hint.
