#!/usr/bin/env bash
# Run the tests on a temporary copy of the fixtures with @FIXTURE_REPO@ replaced by a real path.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
cp -R "$HERE/fixtures/." "$WORK/"
for f in "$WORK"/*.json; do
  python3 - "$f" "$WORK/repo" <<'PY'
import json, sys
p, repo = sys.argv[1], sys.argv[2]
m = json.load(open(p, encoding="utf-8")); m["repo_root"] = repo
json.dump(m, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY
done

fails=0
for f in "$WORK"/*.json; do
  name="$(basename "$f")"
  case "$name" in good.json) want=0 ;; *) want=1 ;; esac
  if python3 "$ROOT/scripts/validate_manifest.py" --quiet "$f" 2>/dev/null; then got=0; else got=$?; fi
  if [[ $got == "$want" ]]; then echo "PASS validate $name (exit $got)"; else echo "FAIL validate $name (exit $got, want $want)"; fails=$((fails+1)); fi
done

EVIDENCE_FIXTURES="$WORK/" nvim --headless --clean -l "$HERE/test_plugin.lua" 2>&1 | tee "$WORK/nvim.log" | grep -E '^(PASS|FAIL|ALL|[0-9]+ FAILED)'
grep -q '^ALL PASS' "$WORK/nvim.log" || fails=$((fails+1))

[[ $fails == 0 ]] && echo "ALL TESTS PASS" || { echo "$fails FAILED"; exit 1; }
