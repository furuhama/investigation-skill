#!/usr/bin/env bash
# Validate an evidence manifest and open it in an evidence pane (Neovim) on the right.
#
# Usage:
#   open_evidence.sh <manifest.json>     validate, then open (or reload the existing evidence pane)
#   open_evidence.sh --go E3             jump to tab E3 in the evidence pane
#   open_evidence.sh --close             close all evidence tabs (the pane stays)
#   open_evidence.sh --backend NAME ...  force a backend: rex | tmux | zellij | manual
#
# Exit status: 0 ok / 1 validation failed / 2 usage error / 3 manual step needed / 4 backend error
#
# The script talks to the evidence pane's Neovim over its RPC socket (nvim --listen).
# It never types keys into the pane, so Neovim's current mode does not matter.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_RTP="$(cd "$SCRIPT_DIR/../nvim" && pwd)"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/evidence-tabs"
PANE_LABEL="evidence"

die() { local code=$1; shift; echo "evidence: $*" >&2; exit "$code"; }

command -v nvim >/dev/null || die 4 "nvim not found in PATH"
command -v python3 >/dev/null || die 4 "python3 not found in PATH"

# ---------------------------------------------------------------- arguments
BACKEND=""
MODE="open"
ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --backend) BACKEND="${2:?--backend needs a value}"; shift 2 ;;
    --go) MODE="go"; ARG="${2:?--go needs an evidence ID}"; shift 2 ;;
    --close) MODE="close"; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    -*) die 2 "unknown option: $1" ;;
    *) [[ -z "$ARG" ]] || die 2 "too many arguments"; ARG="$1"; shift ;;
  esac
done

# ---------------------------------------------------------------- backend
if [[ -z "$BACKEND" ]]; then
  if [[ -n "${REX_BLOCK:-}" ]] && command -v rex >/dev/null; then BACKEND=rex
  elif [[ -n "${TMUX:-}" ]]; then BACKEND=tmux
  elif [[ -n "${ZELLIJ:-}" ]]; then BACKEND=zellij
  else BACKEND=manual
  fi
fi

# One Neovim socket per multiplexer session; later runs reuse the pane through it.
case "$BACKEND" in
  rex)
    SESSION_ID="$(rex whoami --json 2>/dev/null \
      | python3 -c 'import json,sys; print(json.load(sys.stdin).get("session_id") or "")' 2>/dev/null || true)"
    [[ -n "$SESSION_ID" ]] || die 4 "could not determine the Rex session (rex whoami --json)"
    SESSION_KEY="rex-$(printf '%s' "$SESSION_ID" | tr -dc 'A-Za-z0-9' | tail -c 12)" ;;
  tmux)   SESSION_KEY="tmux-$(tmux display-message -p '#{session_id}' | tr -dc 'A-Za-z0-9')" ;;
  zellij) SESSION_KEY="zellij-$(printf '%s' "${ZELLIJ_SESSION_NAME:-default}" | tr -dc 'A-Za-z0-9_-')" ;;
  manual) SESSION_KEY="manual" ;;
  *) die 2 "unknown backend: $BACKEND" ;;
esac
mkdir -p "$STATE_DIR"
SOCK="$STATE_DIR/nvim-$SESSION_KEY.sock"
if (( ${#SOCK} > 100 )); then # Unix socket paths are limited to 104 bytes on macOS
  SOCK="${TMPDIR:-/tmp}/evidence-tabs-$SESSION_KEY.sock"
fi

sock_alive() { [[ -S "$SOCK" ]] && nvim --server "$SOCK" --remote-expr '1' >/dev/null 2>&1; }

vim_str() { printf "'%s'" "${1//\'/\'\'}"; } # Vim script single-quoted string

# Call Lua in the running Neovim. Arguments travel through _A and are never spliced into code.
remote_call() {
  local body="$1" a1="$2"
  local expr="luaeval(\"(function(a) vim.opt.rtp:prepend(a[1]) vim.cmd.runtime('plugin/evidence_tabs.lua') ${body} return 'ok' end)(_A)\", [$(vim_str "$PLUGIN_RTP"), $(vim_str "$a1")])"
  nvim --server "$SOCK" --remote-expr "$expr"
}

# ---------------------------------------------------------------- --go / --close
if [[ "$MODE" != "open" ]]; then
  sock_alive || die 4 "no evidence pane is running ($SOCK); open a manifest first"
  if [[ "$MODE" == "go" ]]; then
    remote_call "require('evidence_tabs').go(a[2])" "$ARG" >/dev/null
  else
    remote_call "require('evidence_tabs').close()" "" >/dev/null
  fi
  exit 0
fi

# ---------------------------------------------------------------- validate (never open on failure)
[[ -n "$ARG" ]] || die 2 "usage: open_evidence.sh <manifest.json>"
[[ -f "$ARG" ]] || die 1 "manifest not found: $ARG"
MANIFEST="$(cd "$(dirname "$ARG")" && pwd)/$(basename "$ARG")"
if ! python3 "$SCRIPT_DIR/validate_manifest.py" "$MANIFEST"; then
  echo "evidence: validation failed, so the pane was not opened" >&2
  exit 1
fi
REPO_ROOT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["repo_root"])' "$MANIFEST")"

# ---------------------------------------------------------------- stale Neovim
# Closing the pane in Rex can leave its Neovim running, still answering on the socket.
# Reloading it would show nothing, so quit it and open a fresh pane below.
stop_stale_nvim() {
  local pid
  pid="$(nvim --server "$SOCK" --remote-expr 'getpid()' 2>/dev/null || true)"
  nvim --server "$SOCK" --remote-expr "execute('qa!')" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do sock_alive || break; sleep 0.1; done
  if sock_alive && [[ "$pid" =~ ^[0-9]+$ ]]; then
    kill -TERM "$pid" 2>/dev/null || true
    for _ in $(seq 1 30); do sock_alive || break; sleep 0.1; done
  fi
  sock_alive && die 4 "a leftover evidence Neovim (pid ${pid:-unknown}) did not exit; stop it and run again"
  echo "stopped a leftover evidence Neovim whose pane was closed (pid ${pid:-unknown})"
}

if [[ "$BACKEND" == rex ]] && sock_alive && ! rex block inspect "$PANE_LABEL" >/dev/null 2>&1; then
  stop_stale_nvim
fi

# ---------------------------------------------------------------- reuse
if sock_alive; then
  remote_call "require('evidence_tabs').open(a[2])" "$MANIFEST" >/dev/null \
    || die 4 "failed to reload the existing evidence pane"
  echo "reloaded the evidence pane ($BACKEND)"
  exit 0
fi
rm -f "$SOCK" # leftover from a Neovim that is gone

# New pane. Paths are passed as environment variables, not spliced into the command.
BOOT="lua vim.opt.rtp:prepend(vim.env.EVIDENCE_TABS_RTP) vim.cmd.runtime('plugin/evidence_tabs.lua') require('evidence_tabs').open(vim.env.EVIDENCE_MANIFEST)"
NVIM_ARGV=(nvim --listen "$SOCK" -c "$BOOT")
ENV_PAIRS=("EVIDENCE_MANIFEST=$MANIFEST" "EVIDENCE_TABS_RTP=$PLUGIN_RTP")

wait_sock() {
  for _ in $(seq 1 50); do sock_alive && return 0; sleep 0.1; done
  return 1
}

case "$BACKEND" in
  rex)
    if rex block inspect "$PANE_LABEL" >/dev/null 2>&1; then
      die 4 "a pane labeled '$PANE_LABEL' exists but its Neovim socket does not answer.
  Close it and run again: rex block close $PANE_LABEL"
    fi
    env_args=(); for p in "${ENV_PAIRS[@]}"; do env_args+=(--env "$p"); done
    rex run -b "$REX_BLOCK" --split right --focus=false --label "$PANE_LABEL" \
      --cwd "$REPO_ROOT" "${env_args[@]}" -- "${NVIM_ARGV[@]}" >/dev/null \
      || die 4 "rex run failed"
    ;;
  tmux)
    cmd="env"; for p in "${ENV_PAIRS[@]}" "${NVIM_ARGV[@]}"; do cmd+=" $(printf '%q' "$p")"; done
    tmux split-window -h -d -c "$REPO_ROOT" "$cmd" || die 4 "tmux split-window failed"
    ;;
  zellij)
    # new-pane takes focus, so move it back to the original pane.
    zellij action new-pane --direction right --cwd "$REPO_ROOT" -- env "${ENV_PAIRS[@]}" "${NVIM_ARGV[@]}" \
      || die 4 "zellij action new-pane failed"
    zellij action move-focus left || true
    ;;
  manual)
    {
      echo "No supported multiplexer (Rex, tmux, zellij) detected. Run this in another pane:"
      printf '  cd %q &&' "$REPO_ROOT"
      for p in "${ENV_PAIRS[@]}" "${NVIM_ARGV[@]}"; do printf ' %q' "$p"; done
      echo
    } >&2
    exit 3
    ;;
esac

wait_sock || die 4 "the evidence pane was created but its Neovim socket never came up ($SOCK)"
echo "opened the evidence pane ($BACKEND)"
