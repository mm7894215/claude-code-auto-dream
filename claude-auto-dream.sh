#!/usr/bin/env bash
# claude-code-auto-dream — force-enable Claude Code's hidden auto-dream feature.
#
# Two independent modes (see README.md for which one to use):
#
#   Flag mode  (recommended, works on every version incl. >= 2.1.246; no binary edits)
#   flag-on    freeze the local feature-flag cache with the auto-dream gate open
#   flag-off   undo flag-on
#
#   Patch mode (<= 2.1.245 only — newer builds ship bytecode, so text patches are ignored)
#   on         patch the current claude binary so the auto-dream gate is always open
#   off        restore the original binary from backup
#
#   status     show state of both modes
#   auto       (used by the SessionStart hook) re-apply whichever mode is active
#
# How it works, requirements and the disclaimer: see README.md.
set -uo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/claude-code-auto-dream"
STATE="$STATE_DIR/patched-binary"
FLAG_STATE="$STATE_DIR/flag-mode"
LOG="$STATE_DIR/repatch.log"
LOCK="$STATE_DIR/repatch.lock"
mkdir -p "$STATE_DIR" 2>/dev/null || true

GLOBAL_CONFIG="$HOME/.claude.json"
SETTINGS="$HOME/.claude/settings.json"
RC_BEGIN="# >>> claude-code-auto-dream >>>"
RC_END="# <<< claude-code-auto-dream <<<"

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

# Make sure ~/.claude/settings.json has autoDreamEnabled: true (no-op if already set).
ensure_setting() {
  [ -f "$SETTINGS" ] && command -v python3 >/dev/null || return 0
  python3 - "$SETTINGS" <<'PY'
import json, sys
p = sys.argv[1]
try: d = json.load(open(p))
except Exception: sys.exit(0)
if d.get('autoDreamEnabled') is not True:
    d['autoDreamEnabled'] = True
    json.dump(d, open(p, 'w'), indent=2)
PY
}

# ---------------------------------------------------------------------------
# Patch mode
# ---------------------------------------------------------------------------

# Locate the gate function by its logic shape and write a patched copy to "<bin>.new".
# Echoes one of: ALREADY | BYTECODE <name> | BAIL got=N | PATCHED <name>@<off>
do_patch() {
  python3 - "$1" <<'PY'
import sys, re
path = sys.argv[1]
data = open(path, 'rb').read()
IDENT = set(b'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_$')

# The binary is >200 MB: never run an unanchored regex over all of it. Locate a short
# literal with bytes.find(), then match the shape inside a small window around each hit.
def find_all(lit):
    i = data.find(lit)
    while i >= 0:
        yield i
        i = data.find(lit, i + 1)

def has_bytecode(name):
    # Since 2.1.246 the JS is shipped as JSC bytecode alongside the source text, and the
    # bytecode carries its own identifier table. An entry there looks like
    #   <(len<<2)|1 : u8> <name> <u32 0>
    # (JSC's inline StringImpl length encoding). Older builds never list the gate's
    # minified name that way, so a hit means a text patch would be ignored at runtime.
    n = len(name); tag = (n << 2) | 1
    return any(data[i-1] == tag and data[i+n:i+n+4] == b'\0\0\0\0'
               for i in find_all(name) if i >= 1)

# Already patched?  (shape: NAME(){return!0;   ...   })
for i in find_all(b'(){return!0;'):
    j = i
    while j > 0 and data[j-1] in IDENT: j -= 1
    if j < i:
        name = data[j:i]
        print("BYTECODE " + name.decode() if has_bytecode(name) else "ALREADY"); sys.exit(0)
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
ANCHOR = b'?.enabled===!0||'
windows = [(max(0, i - 120), min(len(data), i + 120)) for i in find_all(ANCHOR)]
ms = []
for pat in SHAPES:
    ms = [(m, lo) for lo, hi in windows for m in re.finditer(pat, data[lo:hi])]
    if ms: break
if len(ms) != 1:
    print(f"BAIL got={len(ms)}"); sys.exit(0)   # logic changed -> don't touch the binary
m, lo = ms[0]; old = m.group(0); name = m.group(1); start = lo + m.start()
if has_bytecode(name):
    print("BYTECODE " + name.decode()); sys.exit(0)   # text patch would be ignored at runtime
# Equal-length replacement so every other offset in the binary stays valid.
new = name + b'(){return!0;' + b' ' * (len(old) - len(name) - len(b'(){return!0;') - 1) + b'}'
assert len(old) == len(new)
buf = bytearray(data); buf[start:start + len(old)] = new
open(path + '.new', 'wb').write(buf)
print(f"PATCHED {name.decode()}@{start}"); sys.exit(0)
PY
}

BYTECODE_MSG=">> this Claude Code build runs precompiled bytecode — a text patch is ignored at runtime. Use: $0 flag-on"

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
    ALREADY)   echo ">> already patched"; echo "$bin" > "$STATE"; ensure_setting ;;
    BYTECODE*) echo "$BYTECODE_MSG" >&2; exit 3 ;;
    BAIL*)     echo ">> gate signature not found — Claude Code internals may have changed; binary untouched" >&2; exit 2 ;;
    PATCHED*)  finalize "$bin" || exit 1
               echo ">> patched and re-signed"
               echo ">> DONE — fully quit and restart claude, then /memory shows the Auto-dream toggle." ;;
    *)         echo ">> unexpected error" >&2; rm -f "$bin.new"; exit 1 ;;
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

# ---------------------------------------------------------------------------
# Flag mode
# ---------------------------------------------------------------------------
# Claude Code reads the gate from a server-side feature flag (tengu_onyx_plover) that
# it caches in ~/.claude.json. With DISABLE_TELEMETRY=1 the remote fetch is skipped,
# and CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF=1 makes it read the cached values
# instead of defaults. So: set both env vars, then write the flag into the cache.

# Write the open gate into the flag cache. Idempotent; backs up ~/.claude.json once.
# Echoes CHANGED or UNCHANGED.
write_flag() {
  python3 - "$GLOBAL_CONFIG" "$1" <<'PY'
import json, os, shutil, sys
p, mode = sys.argv[1], sys.argv[2]
try: d = json.load(open(p))
except Exception: print("UNCHANGED"); sys.exit(0)
g = d.setdefault("cachedGrowthBookFeatures", {})
old = g.get("tengu_onyx_plover")
if mode == "on":
    base = old if isinstance(old, dict) else {}
    new = {**base, "enabled": True, "available": True, "remoteEnabled": True}
    if old == new: print("UNCHANGED"); sys.exit(0)
    g["tengu_onyx_plover"] = new
else:
    if old is None: print("UNCHANGED"); sys.exit(0)
    del g["tengu_onyx_plover"]          # a real value is re-fetched once telemetry is back on
bak = p + ".bak-auto-dream"
if not os.path.exists(bak): shutil.copy(p, bak)
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False)
print("CHANGED")
PY
}

flag_is_set() {
  python3 - "$GLOBAL_CONFIG" <<'PY'
import json, sys
try: v = json.load(open(sys.argv[1])).get("cachedGrowthBookFeatures", {}).get("tengu_onyx_plover")
except Exception: sys.exit(1)
sys.exit(0 if isinstance(v, dict) and (v.get("enabled") is True or v.get("available") is True) else 1)
PY
}

# Shell rc file that the user's login shell actually reads.
rc_file() {
  case "$(basename "${SHELL:-}")" in
    zsh)  echo "$HOME/.zshrc" ;;
    bash) [ "$(uname)" = "Darwin" ] && echo "$HOME/.bash_profile" || echo "$HOME/.bashrc" ;;
    *)    return 1 ;;
  esac
}

rc_has_block() { [ -f "$1" ] && grep -qF "$RC_BEGIN" "$1"; }

rc_add_block() {
  rc_has_block "$1" && return 0
  cat >> "$1" <<EOF

$RC_BEGIN
# Keep Claude Code's auto-dream gate open: skip remote feature-flag fetches and read
# the (frozen) local cache instead. Managed by claude-auto-dream.sh — remove with flag-off.
export DISABLE_TELEMETRY=1
export CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF=1
$RC_END
EOF
}

rc_remove_block() {
  rc_has_block "$1" || return 0
  python3 - "$1" "$RC_BEGIN" "$RC_END" <<'PY'
import sys
p, b, e = sys.argv[1:4]
lines = open(p).read().split("\n"); out = []; skip = False
for ln in lines:
    if ln.strip() == b: skip = True; (out and out[-1] == "" and out.pop()); continue
    if ln.strip() == e: skip = False; continue
    if not skip: out.append(ln)
open(p, "w").write("\n".join(out))
PY
}

env_is_set() { [ -n "${DISABLE_TELEMETRY:-}" ] && [ -n "${CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF:-}" ]; }

cmd_flag_on() {
  [ -f "$GLOBAL_CONFIG" ] || { echo "$GLOBAL_CONFIG not found — run claude once first" >&2; exit 1; }
  local rc; rc=$(rc_file) || {
    echo ">> unknown shell ($SHELL) — add these two lines to your shell startup file yourself:" >&2
    echo "   export DISABLE_TELEMETRY=1" >&2
    echo "   export CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF=1" >&2
    rc=""
  }
  [ -n "$rc" ] && { rc_add_block "$rc"; echo ">> env vars written to $rc"; }
  echo ">> flag cache: $(write_flag on) ($GLOBAL_CONFIG)"
  ensure_setting
  touch "$FLAG_STATE"
  echo ">> DONE — quit ALL running claude sessions, open a NEW terminal, start claude:"
  echo "   /memory shows the Auto-dream toggle."
  echo ">> note: a session started without the env vars will refresh the cache and undo"
  echo "   the flag; the SessionStart hook (./install.sh) re-applies it on every launch."
}

cmd_flag_off() {
  local rc; rc=$(rc_file) && rc_remove_block "$rc" && echo ">> env block removed from $rc"
  echo ">> flag cache: $(write_flag off)"
  rm -f "$FLAG_STATE"
  echo ">> DONE — open a new terminal; telemetry and remote feature flags are back to normal."
}

# ---------------------------------------------------------------------------

cmd_status() {
  local bin; bin=$(resolve_bin) || { echo "claude not found in PATH" >&2; exit 1; }
  echo "binary   : $bin"
  echo "version  : $(claude --version 2>&1 | head -1)"
  echo "--- flag mode"
  echo "env vars : $(env_is_set && echo set || echo "not set in this shell")"
  echo "rc block : $( { rc=$(rc_file) && rc_has_block "$rc" && echo "present ($rc)"; } || echo none)"
  echo "flag     : $(flag_is_set && echo "OPEN (tengu_onyx_plover enabled/available)" || echo "closed / not cached")"
  echo "--- patch mode"
  echo "backup   : $([ -f "$bin.dream-orig.bak" ] && echo present || echo none)"
  case "$(do_patch "$bin" 2>/dev/null)" in
    ALREADY)   echo "patch    : PATCHED" ;;
    BYTECODE*) echo "patch    : n/a — bytecode build, text patch has no effect (use flag mode)" ;;
    PATCHED*)  rm -f "$bin.new"; echo "patch    : not patched" ;;
    *)         echo "patch    : not patched (gate signature not found)" ;;
  esac
}

# Called by the SessionStart hook. Must never block startup (install.sh backgrounds it).
cmd_auto() {
  # Flag mode: an env-less session may have refreshed the cache — put the flag back.
  if [ -f "$FLAG_STATE" ]; then
    [ "$(write_flag on)" = "CHANGED" ] && log "flag re-applied to $GLOBAL_CONFIG"
  fi
  # Patch mode: re-patch after an upgrade.
  [ -f "$STATE" ] || exit 0
  local bin; bin=$(resolve_bin) || exit 0
  [ "$(cat "$STATE" 2>/dev/null)" = "$bin" ] && exit 0      # fast path: unchanged
  mkdir "$LOCK" 2>/dev/null || exit 0                        # another run in progress
  trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT
  case "$(do_patch "$bin")" in
    ALREADY)   echo "$bin" > "$STATE"; log "already patched: $bin" ;;
    BYTECODE*) log "bytecode build ($bin) — text patch ineffective; switch to flag mode: $0 flag-on" ;;
    BAIL*)     log "BAIL — gate signature not found; manual update needed" ;;
    PATCHED*)  finalize "$bin" && log "repatched: $bin" || log "finalize failed: $bin" ;;
    *)         log "unexpected error"; rm -f "$bin.new" ;;
  esac
}

case "${1:-status}" in
  on)       cmd_on ;;
  off)      cmd_off ;;
  flag-on)  cmd_flag_on ;;
  flag-off) cmd_flag_off ;;
  status)   cmd_status ;;
  auto)     cmd_auto ;;
  *) echo "Usage: $0 {flag-on|flag-off|on|off|status|auto}" >&2; exit 1 ;;
esac
