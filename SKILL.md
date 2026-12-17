---
name: investigation
description: Use this FIRST whenever answering a question about how code in a repository works, by reading that code — e.g. "look into how X is implemented", "how does X work?", "check whether X really has no Y", "what is the blast radius of X?", "will X be billed?" (「〜の実装について調べて」「〜はどうなっている？」「〜が本当にないか確認して」). Covers every code-grounded investigation, verification, or true/false check, including plain explanations. Never skip it for high-stakes topics such as billing, feature shutdowns, authentication, or security. Answers in six sections (conclusion, evidence, verified scope, unverified scope, counter-evidence check, assumptions outside the code) and opens the cited code as tabs in a Neovim pane beside the agent. Not for requests to write or change code.
---

# Investigation: answers the reader can check

The goal is that the reader can check every cited line of code while reading the answer, and judge for themselves how far to trust the conclusion.
This procedure exists so that the agent's conclusion is not taken on faith. Do not skip steps.

Write the answer and the manifest's `role` / `why` in the language the user is writing in.

## 1. While investigating: record evidence candidates

- As soon as you find a location that shapes the conclusion, note it: file, line range, symbol, and what it proves.
  Typical targets: the function or branch that makes the decision, batch scripts, schema definitions, the relevant config keys.
- **Only cite code you actually opened and read in this session.** Never guess file names or line numbers.
- Take line numbers from the working tree as it is now, using the line numbers your file-reading tool shows.
- Keep each range to 30 lines or fewer. For long functions, point at the core branch and put the function name in `symbol` (it may appear up to 80 lines above the range).

## 2. Before concluding: look for counter-evidence

List **at least three** ways the conclusion could be wrong, and actually search for each (grep, callers, config, migrations, batch jobs, tests, ...).
If you find nothing, still write what you looked for, how, and that nothing turned up.

## 3. Write the evidence manifest

Save to `~/.local/state/evidence-tabs/manifests/<YYYYmmdd-HHMMSS>-<short-lowercase-slug>.json`.
Never write it inside the repository being investigated.

```json
{
  "question": "The question that was investigated",
  "generated_at": "2026-12-14T10:30:00+09:00",
  "repo_root": "/abs/path/to/repo",
  "evidence": [
    {
      "id": "E1",
      "role": "Branch deciding billing",
      "file": "src/billing/state.ts",
      "start_line": 120,
      "end_line": 145,
      "symbol": "resolveBillingState",
      "importance": "core",
      "why": "Core of the conclusion: the only branch that decides billability from contract state"
    }
  ]
}
```

- `generated_at`: get it with `python3 -c 'import datetime;print(datetime.datetime.now().astimezone().isoformat(timespec="seconds"))'`.
- `id`: `E1`, `E2`, ... matching the `[E1]` markers in the answer. List core first, most important first (this is the tab order).
- `role`: a short label of what this location proves (shown in the winbar and the supporting list, not in the tab title; the tab shows `E1 <file name>`). At most about 40 columns (20 full-width characters).
- `file`: path relative to `repo_root`.
- `symbol`: always include it when one exists (used to re-locate the range if lines shift).
- `importance`: `core` (the heart of the conclusion, max 8) or `supporting` (context and corroboration, max 12).
  If you have more than 8 core items, narrow them down and move the rest to "unverified scope" or a note in the answer.
- `why`: one sentence on why this location matters.

## 4. Validate and open

Run the script in this skill's directory (normally `~/.claude/skills/investigation`):

```sh
<skill dir>/scripts/open_evidence.sh <manifest.json>
```

- Exit 1 means validation failed and no pane was opened. Read the `NG:` lines, fix the manifest, and run it again.
  If a file or line range does not match, re-open the file and check; never "fix" it by guessing.
- `WARN:` lines do not block opening, but fix them if you can.
- Exit 3 (manual) or 4 (backend error): pass the printed message on to the reader as-is.
- On later investigations the existing evidence pane is reloaded; no new pane is created.
- Do not build Rex or tmux commands yourself; leave pane handling to this script.

## 5. The answer

Always write these six sections, in this order, with headings in the user's language
(Japanese: 結論 / 根拠 / 確認済み範囲 / 未確認範囲 / 反証チェック / コード外の前提).

```markdown
## Conclusion
<answer to the question> (confidence: high / medium / low — one-line reason)

## Evidence
- <fact> [E1] (`state.ts:105-110`)
- <fact> [E2][E3] (`schema.sql:1-5`, `state.ts:2`)

## Verified scope
- <what was actually checked in code, config, or data>

## Unverified scope
- <what was not checked> (if nothing, write "None". Never leave it empty.)

## Counter-evidence check
1. <case that would break the conclusion> — <how you searched> → <result>
2. ...
3. ...

## Assumptions outside the code
- <assumption> (shape of existing data, other services' behavior, operational procedures, batch ordering, ...)
  — if it breaks: <how the conclusion changes>
```

- Every evidence bullet carries evidence IDs that match the manifest `id`s, followed by the file name (basename) and line range of each, so the reader can match the bullet to the Neovim tab (`E1 state.ts`).
- Confidence: high = searched for counter-evidence and found none, and outside assumptions are weak / medium = an assumption or unverified area could change the conclusion / low = the core part is unverified.
- End with one line: "In the evidence pane, `:EvidenceGo E2` jumps to a tab and `:EvidenceList` shows supporting evidence."
