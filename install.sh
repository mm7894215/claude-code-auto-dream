#!/usr/bin/env bash
# Install (or remove) a SessionStart hook that keeps auto-dream patched across
# Claude Code auto-updates. Optional — the core script works fine without it.
#
#   ./install.sh             add the hook
#   ./install.sh uninstall   remove the hook
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAIN="$SCRIPT_DIR/claude-auto-dream.sh"
ACTION="${1:-install}"

[ -f "$MAIN" ] || { echo "claude-auto-dream.sh not found next to install.sh" >&2; exit 1; }

python3 - "$MAIN" "$ACTION" <<'PY'
import json, os, sys, shutil

main, action = sys.argv[1], sys.argv[2]
p = os.path.expanduser("~/.claude/settings.json")
if not os.path.exists(p):
    print("~/.claude/settings.json not found — is Claude Code installed?"); sys.exit(1)

shutil.copy(p, p + ".bak-auto-dream")
d = json.load(open(p))
ss = d.setdefault("hooks", {}).setdefault("SessionStart", [])

def is_ours(h):
    c = h.get("command", "")
    return "claude-auto-dream.sh" in c or "claude-code-auto-dream" in c

# Drop any previous copy of our hook (makes install idempotent and uninstall clean).
for grp in ss:
    grp["hooks"] = [h for h in grp.get("hooks", []) if not is_ours(h)]
d["hooks"]["SessionStart"] = [g for g in ss if g.get("hooks")]

if action == "uninstall":
    json.dump(d, open(p, "w"), indent=2)
    print("Removed the SessionStart hook.")
    sys.exit(0)

# Fast shell gate: resolve binary, compare to the cached patched-binary path; only
# spawn the patcher (in the background) when they differ. Whole group is backgrounded
# with `&`, so the main process forks and returns immediately — no startup delay.
cmd = (
    '{ B=$(readlink -f "$(command -v claude)" 2>/dev/null); '
    'S="${XDG_STATE_HOME:-$HOME/.local/state}/claude-code-auto-dream/patched-binary"; '
    '[ -n "$B" ] && [ "x$(cat "$S" 2>/dev/null)" != "x$B" ] && '
    'nohup bash "' + main + '" auto >/dev/null 2>&1 </dev/null; } &'
)
d["hooks"]["SessionStart"].append({"hooks": [{"type": "command", "command": cmd}]})
json.dump(d, open(p, "w"), indent=2)
print("Installed SessionStart hook — auto-dream will be re-applied after each Claude Code upgrade.")
print("(A backup of your settings was saved to ~/.claude/settings.json.bak-auto-dream)")
PY
