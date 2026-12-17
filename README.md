# investigation

A [Claude Code](https://claude.com/claude-code) skill for code investigations you can check yourself.

When you ask Claude Code how something in a codebase works, this skill makes it:

1. answer in six fixed sections — **conclusion** (with confidence), **evidence** (`[E1]`, `[E2]`, ...), **verified scope**, **unverified scope** (never left blank), **counter-evidence check** (at least three cases actually searched), and **assumptions outside the code**;
2. write an *evidence manifest* listing the exact lines it relied on;
3. open those lines in a Neovim pane beside it — one tab per piece of evidence, titled by evidence ID and file name (`E1 state.ts`), with the range highlighted and what it proves shown in a winbar.

You read the answer and flip through the tabs to check each claim against the code, instead of taking the conclusion on faith.

```
┌───────────────────────────────┬────────────────────────────────────────────┐
│ Claude Code                   │  E1 state.ts │ E2 schema.sql │ ...        │
│                               │  E1 Branch deciding billing  L105-110  ... │
│ ## Conclusion                 │  105 export function resolveBillingState(  │
│ No (confidence: high) ...     │  106   if (c.status === 'cancelled') ...   │
│ ## Evidence                   │  ...                                       │
│ - Cancelled → free [E1]       │                                            │
└───────────────────────────────┴────────────────────────────────────────────┘
```

## Requirements

- [Claude Code](https://claude.com/claude-code)
- Rex (by Superlogical) as the terminal multiplexer (tested with Rex 1.0.1). Claude Code must run inside a Rex pane (`REX_BLOCK` set).
- Neovim 0.10+ (tested with 0.13)
- Python 3.7+ (standard library only)

tmux and zellij backends are included but **untested**. Anywhere else, the script prints the command to open the pane yourself.

## Install

```sh
git clone https://github.com/furuhama/investigation-skill.git
ln -s "$PWD/investigation-skill" ~/.claude/skills/investigation
```

Restart Claude Code so it picks up the skill. Nothing needs to be installed in Neovim: the script adds `nvim/` to the runtimepath of the Neovim it starts.
To use the `:Evidence*` commands in your everyday Neovim too, add `nvim/` as a local plugin (lazy.nvim: `{ dir = "<path>/investigation-skill/nvim" }`).

## Usage

Ask Claude Code about the code as usual — "how is login implemented?", "check whether CSRF protection is really missing", "can cancelled contracts still be billed?". The skill should trigger on its own; to force it, prefix the request with `/investigation`.

> **Note:** the skill's description is deliberately assertive ("use this FIRST whenever answering a question about how code works"), so it triggers on most code-reading questions. Edit `description` in `SKILL.md` if that is too broad for you.

Answers come in the language you ask in.

### In the evidence pane

| Command | What it does |
|---|---|
| `gt` / `gT` | Next / previous tab |
| `:EvidenceGo E3` | Jump to E3 (opens supporting items as a tab). `[E3]` and `3` work too |
| `:EvidenceList` | Supporting-evidence list (`<CR>` opens an item) |
| `:EvidenceReload` | Reload the same manifest |
| `:EvidenceClose` | Close all evidence tabs; your own tabs are untouched |

From the Claude Code pane: `! ~/.claude/skills/investigation/scripts/open_evidence.sh --go E3` (focus stays where it is).
Close the pane with `rex block close evidence`.

## How it works

```
SKILL.md                         how Claude answers and writes the manifest
scripts/validate_manifest.py     checks the manifest; the pane does not open if it fails
scripts/open_evidence.sh         validate → open the pane, or reload it; --go / --close
nvim/lua/evidence_tabs/init.lua  Neovim plugin that shows the evidence
nvim/plugin/evidence_tabs.lua    :Evidence* commands
tests/                           fixtures and tests
```

- **Manifest** (`~/.local/state/evidence-tabs/manifests/*.json`): question, `repo_root`, and up to 8 `core` + 12 `supporting` items, each with `id`, `role`, `file`, `start_line`/`end_line` (≤ 30 lines), `symbol`, and `why`. See `SKILL.md` for the schema.
- **Validation** rejects missing files, out-of-range lines, ranges over 30 lines, too many items, paths outside `repo_root`, and symbols that are not near the given lines. It warns when a file changed after the manifest was written.
- **One pane per Rex session.** The pane is labeled `evidence`; its Neovim listens on `~/.local/state/evidence-tabs/nvim-<session>.sock`, and later runs reload it over RPC instead of opening another pane. No keystrokes are sent, so Neovim's mode does not matter. If the pane was closed but its Neovim kept running, the next run quits that Neovim and opens a fresh pane.
- **Non-destructive.** Buffer names are never changed (tab titles come from the tabline), highlights use a dedicated extmark namespace, and notes go in window-local winbars. Closing restores your `tabline` and unloads only the buffers the plugin loaded.
- **Shifted lines.** If `symbol` is not near the given lines, the plugin moves to the nearest occurrence in the file and marks the tab with ⚠. If it cannot find it at all, the tab stays open with a warning.

## Tests

```sh
tests/run_tests.sh
```

Runs the validator against the fixtures (`good.json` passes, every `bad_*.json` fails) and the plugin's headless tests.

## License

MIT
