#!/usr/bin/env python3
"""Validate an evidence manifest.

Usage: validate_manifest.py [--quiet] <manifest.json>

Exit status:
  0 = valid (warnings, if any, go to stderr as WARN)
  1 = invalid (reasons go to stderr as NG)
  2 = usage error

"Near" for `symbol` is shared with the Neovim plugin:
  the symbol must appear, as a whole word, somewhere from SYMBOL_LOOKBACK lines
  above start_line down to end_line. (When only the core of a long function is
  highlighted, the function name sits above the range.)

Requires Python 3.7+ and nothing outside the standard library.
"""
import datetime as dt
import json
import os
import re
import sys
import unicodedata

MAX_CORE = 8
MAX_SUPPORTING = 12
MAX_RANGE = 30
MAX_ROLE_WIDTH = 40  # display columns: full-width characters count as 2
SYMBOL_LOOKBACK = 80  # keep in sync with nvim/lua/evidence_tabs/init.lua
ID_RE = re.compile(r"^E[1-9][0-9]*$")
REQUIRED_TOP = ("question", "generated_at", "repo_root", "evidence")
REQUIRED_EVIDENCE = ("id", "role", "file", "start_line", "end_line", "importance", "why")


def symbol_regex(symbol):
    # Whole-word match, so that "id" does not match inside "valid".
    return re.compile(r"(?<![A-Za-z0-9_$])" + re.escape(symbol) + r"(?![A-Za-z0-9_$])")


def display_width(s):
    return sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in s)


def is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def nonempty_str(v):
    return isinstance(v, str) and v.strip() != ""


def parse_time(s):
    if not isinstance(s, str):
        return None
    try:
        t = dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
        return None
    return t if t.tzinfo is not None else None


def validate(manifest):
    errors, warnings = [], []
    if not isinstance(manifest, dict):
        return ["top level is not a JSON object"], warnings, 0, 0

    for key in REQUIRED_TOP:
        if key not in manifest:
            errors.append(f"missing required field: {key}")
    if errors:
        return errors, warnings, 0, 0

    if not nonempty_str(manifest["question"]):
        errors.append("question is empty")
    generated_at = parse_time(manifest["generated_at"])
    if generated_at is None:
        errors.append(f"generated_at is not ISO 8601 with a time zone: {manifest['generated_at']!r}")

    repo_root = manifest["repo_root"]
    if not (isinstance(repo_root, str) and os.path.isabs(repo_root)):
        errors.append(f"repo_root must be an absolute path: {repo_root!r}")
        repo_root = None
    elif not os.path.isdir(repo_root):
        errors.append(f"repo_root does not exist: {repo_root}")
        repo_root = None
    else:
        repo_root = os.path.realpath(repo_root)

    evidence = manifest["evidence"]
    if not isinstance(evidence, list) or not evidence:
        errors.append("evidence is empty or not an array")
        return errors, warnings, 0, 0

    n_core = n_supporting = 0
    seen_ids = set()
    file_cache = {}
    for idx, e in enumerate(evidence):
        if not isinstance(e, dict):
            errors.append(f"evidence[{idx}] is not an object")
            continue
        eid = e.get("id") if isinstance(e.get("id"), str) else f"evidence[{idx}]"

        missing = [k for k in REQUIRED_EVIDENCE if k not in e]
        if missing:
            errors.append(f"{eid}: missing required field(s): {', '.join(missing)}")
            continue

        if not ID_RE.match(str(e["id"])):
            errors.append(f"{eid}: id must look like E1, E2, ...")
        elif eid in seen_ids:
            errors.append(f"{eid}: duplicate id")
        seen_ids.add(eid)

        imp = e["importance"]
        if imp == "core":
            n_core += 1
        elif imp == "supporting":
            n_supporting += 1
        else:
            errors.append(f"{eid}: importance must be core or supporting: {imp!r}")

        if not nonempty_str(e["role"]):
            errors.append(f"{eid}: role is empty")
        elif display_width(e["role"]) > MAX_ROLE_WIDTH:
            warnings.append(f"{eid}: role is wider than {MAX_ROLE_WIDTH} columns ({display_width(e['role'])}); "
                            "the tab title will be long")
        elif e["role"] == os.path.basename(str(e["file"])):
            warnings.append(f"{eid}: role is just the file name; say what it proves instead")
        if not nonempty_str(e["why"]):
            errors.append(f"{eid}: why is empty")

        if "symbol" in e and e["symbol"] is not None and not nonempty_str(e["symbol"]):
            errors.append(f"{eid}: symbol must be a non-empty string (omit it if there is none)")

        start, end = e["start_line"], e["end_line"]
        if not (is_int(start) and is_int(end) and 1 <= start <= end):
            errors.append(f"{eid}: invalid line numbers: {start!r}-{end!r} (1-based, start <= end)")
            continue
        if end - start + 1 > MAX_RANGE:
            errors.append(f"{eid}: range too wide: {end - start + 1} lines > {MAX_RANGE}. Narrow it to the core part")

        if repo_root is None:
            continue
        rel = e["file"]
        if not nonempty_str(rel) or os.path.isabs(rel):
            errors.append(f"{eid}: file must be relative to repo_root: {rel!r}")
            continue
        fpath = os.path.realpath(os.path.join(repo_root, rel))
        if os.path.commonpath([fpath, repo_root]) != repo_root:
            errors.append(f"{eid}: file points outside repo_root: {rel}")
            continue
        if not os.path.isfile(fpath):
            errors.append(f"{eid}: file does not exist: {rel}")
            continue

        if fpath not in file_cache:
            try:
                with open(fpath, encoding="utf-8", errors="replace") as f:
                    file_cache[fpath] = f.read().splitlines()
            except OSError as ex:
                errors.append(f"{eid}: cannot read file: {rel}: {ex}")
                continue
        lines = file_cache[fpath]
        if start > len(lines):
            errors.append(f"{eid}: start_line is past the end of the file: {start} > {len(lines)} lines")
            continue
        if end > len(lines):
            errors.append(f"{eid}: end_line is past the end of the file: {end} > {len(lines)} lines")

        symbol = e.get("symbol")
        if nonempty_str(symbol):
            rx = symbol_regex(symbol)
            lo = max(0, start - 1 - SYMBOL_LOOKBACK)
            hi = min(len(lines), end)
            if not any(rx.search(l) for l in lines[lo:hi]):
                found = [i + 1 for i, l in enumerate(lines) if rx.search(l)]
                hint = (f" (it appears on line(s) {', '.join(map(str, found[:5]))})"
                        if found else " (it does not appear anywhere in the file)")
                errors.append(f"{eid}: symbol '{symbol}' not found in lines {start}-{end} "
                              f"or the {SYMBOL_LOOKBACK} lines above{hint}")
        else:
            warnings.append(f"{eid}: no symbol; the range cannot be re-located if lines shift")

        if generated_at is not None:
            mtime = dt.datetime.fromtimestamp(os.path.getmtime(fpath), tz=dt.timezone.utc)
            if mtime > generated_at:
                warnings.append(f"{eid}: {rel} was modified after generated_at; line numbers may have shifted")

    if n_core == 0:
        errors.append("no core evidence; include at least one item that the conclusion rests on")
    if n_core > MAX_CORE:
        errors.append(f"too many core items: {n_core} > {MAX_CORE}. Narrow them down and move the rest "
                      "to the answer's unverified scope or a note")
    if n_supporting > MAX_SUPPORTING:
        errors.append(f"too many supporting items: {n_supporting} > {MAX_SUPPORTING}")
    return errors, warnings, n_core, n_supporting


def main(argv):
    args = [a for a in argv[1:] if a != "--quiet"]
    quiet = "--quiet" in argv[1:]
    if len(args) != 1:
        print("usage: validate_manifest.py [--quiet] <manifest.json>", file=sys.stderr)
        return 2
    try:
        with open(args[0], encoding="utf-8") as f:
            manifest = json.load(f)
    except (OSError, json.JSONDecodeError) as ex:
        print(f"NG: cannot read manifest: {ex}", file=sys.stderr)
        return 1

    errors, warnings, n_core, n_supporting = validate(manifest)
    for w in warnings:
        print(f"WARN: {w}", file=sys.stderr)
    if errors:
        for e in errors:
            print(f"NG: {e}", file=sys.stderr)
        print(f"validation failed with {len(errors)} error(s); fix the manifest and run again", file=sys.stderr)
        return 1
    if not quiet:
        print(f"OK: {n_core} core / {n_supporting} supporting")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
