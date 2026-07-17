#!/usr/bin/env bash
# claude-code-auto-dream — force-enable Claude Code's hidden auto-dream feature.
#
# Subcommands:
#   on       patch the current claude binary so the auto-dream gate is always open
#   off      restore the original binary from backup
#   status   show current patch state
#   auto     (used by the SessionStart hook) fast check; re-patch in background on upgrade
#
# How it works, requirements and the disclaimer: see README.md.
set -uo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/claude-code-auto-dream"
STATE="$STATE_DIR/patched-binary"
LOG="$STATE_DIR/repatch.log"
LOCK="$STATE_DIR/repatch.lock"
mkdir -p "$STATE_DIR" 2>/dev/null || true

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >> "$LOG" 2>/dev/null; }

# Resolve the real claude binary (follow symlinks; works with both GNU and BSD readlink).
resolve_bin() {
  local b
  b=$(command -v claude 2>/dev/null) || return 1
  [ -n "$b" ] || return 1
  if readlink -f "$b" >/dev/null 2>&1; then
    readlink -f "$b"
  else
    while [ -L "$b" ]; do
      local t; t=$(readlink "$b")
      case "$t" in /*) b="$t" ;; *) b="$(dirname "$b")/$t" ;; esac
    done
    echo "$b"
  fi
}

# Locate the gate function by its logic shape and write a patched copy to "<bin>.new".
# Echoes one of: ALREADY | BAIL got=N | PATCHED <name>@<off>
do_patch() {
  python3 - "$1" <<'PY'
import sys, re
path = sys.argv[1]
data = open(path, 'rb').read()
# Already patched?
if re.search(rb'[A-Za-z0-9_$]+\(\)\{return!0;', data):
    print("ALREADY"); sys.exit(0)
# Match the gate function by its STABLE logic shape, not its volatile minified name.
# Two shapes have shipped; try the newer one first, then fall back to the older:
#   new (>= 2.1.212): XXX(){let e=YYY();return e?.enabled===!0||e?.available===!0}
#   old (<= 2.1.211): XXX(){let e=YYY();if(e?.enabled===!0||e?.available===!0)return!0;return ZZZ()}
# In 2.1.212 the single gate was split into this availability check plus an "enabled"
# wrapper that reads autoDreamEnabled; opening the availability half (below) together
# with autoDreamEnabled:true (see ensure_setting) turns the feature on either way.
SHAPES = (
    rb'([A-Za-z0-9_$]+)\(\)\{let [A-Za-z0-9_$]+=[A-Za-z0-9_$]+\(\);'
    rb'return [A-Za-z0-9_$]+\?\.enabled===!0\|\|[A-Za-z0-9_$]+\?\.available===!0\}',
    rb'([A-Za-z0-9_$]+)\(\)\{let [A-Za-z0-9_$]+=[A-Za-z0-9_$]+\(\);'
    rb'if\([A-Za-z0-9_$]+\?\.enabled===!0\|\|[A-Za-z0-9_$]+\?\.available===!0\)'
    rb'return!0;return [A-Za-z0-9_$]+\(\)\}',
)
ms = []
for pat in SHAPES:
    ms = list(re.finditer(pat, data))
    if ms: break
if len(ms) != 1:
    print(f"BAIL got={len(ms)}"); sys.exit(0)   # logic changed -> don't touch the binary
m = ms[0]; old = m.group(0); name = m.group(1)
# Equal-length replacement so every other offset in the binary stays valid.
new = name + b'(){return!0;' + b' ' * (len(old) - len(name) - len(b'(){return!0;') - 1) + b'}'
assert len(old) == len(new)
buf = bytearray(data); buf[m.start():m.end()] = new
open(path + '.new', 'wb').write(buf)
print(f"PATCHED {name.decode()}@{m.start()}"); sys.exit(0)
PY
}

# Make sure ~/.claude/settings.json has autoDreamEnabled: true (no-op if already set).
ensure_setting() {
  local s="$HOME/.claude/settings.json"
  [ -f "$s" ] && command -v python3 >/dev/null || return 0
  python3 - "$s" <<'PY'
import json, sys
p = sys.argv[1]
try: d = json.load(open(p))
except Exception: sys.exit(0)
if d.get('autoDreamEnabled') is not True:
    d['autoDreamEnabled'] = True
    json.dump(d, open(p, 'w'), indent=2)
PY
}

# Re-sign (macOS only), back up the original once, atomically replace, restore exec bit.
finalize() {
  local bin="$1"
  if [ "$(uname)" = "Darwin" ]; then
    codesign --force --sign - "$bin.new" 2>/dev/null || { echo ">> codesign failed" >&2; rm -f "$bin.new"; return 1; }
  fi
  [ -f "$bin.dream-orig.bak" ] || cp "$bin" "$bin.dream-orig.bak"
  mv "$bin.new" "$bin"
  chmod 755 "$bin"   # .new is created 644; without this the binary loses its exec bit
  echo "$bin" > "$STATE"
  ensure_setting
}

cmd_on() {
  local bin; bin=$(resolve_bin) || { echo "claude not found in PATH" >&2; exit 1; }
  echo ">> target: $bin"
  case "$(do_patch "$bin")" in
    ALREADY)  echo ">> already patched"; echo "$bin" > "$STATE"; ensure_setting ;;
    BAIL*)    echo ">> gate signature not found — Claude Code internals may have changed; binary untouched" >&2; exit 2 ;;
    PATCHED*) finalize "$bin" || exit 1
              echo ">> patched and re-signed"
              echo ">> DONE — fully quit and restart claude, then /memory shows the Auto-dream toggle." ;;
    *)        echo ">> unexpected error" >&2; rm -f "$bin.new"; exit 1 ;;
  esac
}

cmd_off() {
  local bin; bin=$(resolve_bin) || { echo "claude not found in PATH" >&2; exit 1; }
  if [ -f "$bin.dream-orig.bak" ]; then
    mv "$bin.dream-orig.bak" "$bin"; chmod 755 "$bin"; rm -f "$STATE"
    echo ">> restored original binary from backup"
  else
    echo ">> no backup at $bin.dream-orig.bak" >&2; exit 1
  fi
}

cmd_status() {
  local bin; bin=$(resolve_bin) || { echo "claude not found in PATH" >&2; exit 1; }
  echo "binary : $bin"
  echo "version: $(claude --version 2>&1 | head -1)"
  echo "backup : $([ -f "$bin.dream-orig.bak" ] && echo present || echo none)"
  if python3 - "$bin" <<'PY'
import re, sys
sys.exit(0 if re.search(rb'[A-Za-z0-9_$]+\(\)\{return!0;', open(sys.argv[1], 'rb').read()) else 1)
PY
  then echo "patch  : PATCHED"; else echo "patch  : not patched"; fi
}

# Called by the SessionStart hook. Must be fast and never block startup.
cmd_auto() {
  local bin; bin=$(resolve_bin) || exit 0
  [ "$(cat "$STATE" 2>/dev/null)" = "$bin" ] && exit 0      # fast path: unchanged
  mkdir "$LOCK" 2>/dev/null || exit 0                        # another run in progress
  trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT
  case "$(do_patch "$bin")" in
    ALREADY)  echo "$bin" > "$STATE"; log "already patched: $bin" ;;
    BAIL*)    log "BAIL — gate signature not found; manual update needed" ;;
    PATCHED*) finalize "$bin" && log "repatched: $bin" || log "finalize failed: $bin" ;;
    *)        log "unexpected error"; rm -f "$bin.new" ;;
  esac
}

case "${1:-status}" in
  on)     cmd_on ;;
  off)    cmd_off ;;
  status) cmd_status ;;
  auto)   cmd_auto ;;
  *) echo "Usage: $0 {on|off|status|auto}" >&2; exit 1 ;;
esac
