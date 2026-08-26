# Claude Code Auto-Dream

Force-enable Claude Code's hidden **auto-dream** feature (automatic memory consolidation) on your own machine.

`/dream` and the **Auto-dream** toggle under `/memory` sit behind a server-side feature gate. If that gate hasn't rolled out to your account, `/dream` shows up as *"Unknown skill"* and the toggle never appears — even with `"autoDreamEnabled": true` in your settings. This tool flips the gate **locally** so the feature turns on.

> [!WARNING]
> **Read this first.** This tool modifies the locally-installed Claude Code binary, replaces its code signature with an ad-hoc one, and bypasses a server-side feature gate. This may violate Anthropic's Terms of Service / Usage Policies, which typically prohibit reverse-engineering, modifying, or circumventing technical restrictions. **Use entirely at your own risk.** There is no warranty, and you are responsible for any consequences to your account. The tool does **not** redistribute any Anthropic binary — it only patches the copy already on your machine, and it keeps a backup so you can restore the original at any time.

> [!IMPORTANT]
> **Claude Code 2.1.246 and newer ship the JavaScript as precompiled bytecode.** The binary patch (`on`) still "succeeds" but has no effect at runtime, so `/memory` shows no toggle. Use **flag mode** (`flag-on`) instead — it edits no binary and survives upgrades. The patch mode is kept for 2.1.245 and older.

## What it does

Two modes, pick one:

**Flag mode (`flag-on`) — recommended, all versions.** The gate reads a server-side feature flag (`tengu_onyx_plover`) that Claude Code caches in `~/.claude.json`. Claude Code has a built-in switch to read that cache instead of fetching it: with `DISABLE_TELEMETRY=1` the remote fetch is skipped, and `CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF=1` makes it fall back to the cached values. So the tool:

- appends those two `export` lines to your shell startup file (`~/.zshrc` / `~/.bash_profile` / `~/.bashrc`, in a marked block),
- writes `tengu_onyx_plover: {enabled: true, available: true}` into the flag cache in `~/.claude.json` (backed up once to `~/.claude.json.bak-auto-dream`),
- sets `"autoDreamEnabled": true` in `~/.claude/settings.json`.

Trade-off: telemetry is off and **all** remote feature flags freeze at their cached values — new server-side rollouts won't reach you until you `flag-off`, and Remote Control (which needs live flag evaluation) is unavailable.

**Patch mode (`on`) — 2.1.245 and older only.**

- Finds the gate function inside your local `claude` binary by its **logic shape** (not its minified name, which changes every release) and rewrites the body to always return `true` — an **equal-length, in-place** edit, so no other offsets shift.
- Re-signs the binary ad-hoc (required on macOS after any modification).
- Sets `"autoDreamEnabled": true` in `~/.claude/settings.json`.
- Backs up the original Anthropic-signed binary so you can restore it.
- On a bytecode build it detects the situation and **refuses to patch** (exit code 3) so your binary keeps its original signature.

## Requirements

- macOS (Apple Silicon or Intel) or Linux
- `python3`, and on macOS `codesign` (ships with the Xcode Command Line Tools)
- Claude Code installed and on your `PATH`

## Install

```bash
git clone https://github.com/mm7894215/claude-code-auto-dream.git
cd claude-code-auto-dream
chmod +x claude-auto-dream.sh install.sh
```

## Usage

```bash
# Flag mode (recommended)
./claude-auto-dream.sh flag-on    # env vars + flag cache + settings
./claude-auto-dream.sh flag-off   # undo

# Patch mode (Claude Code <= 2.1.245)
./claude-auto-dream.sh on         # patch the current binary
./claude-auto-dream.sh off        # restore the original binary

./claude-auto-dream.sh status     # state of both modes
```

After `flag-on`, **quit every running Claude Code session**, open a **new terminal** (so the env vars are loaded) and start `claude`. Run `/memory`: the **Auto-dream** toggle should be there, and `/dream` works.

Why quit everything first: a session started *without* the env vars keeps refreshing the flag cache from the server and will overwrite the value you just wrote. The optional hook below repairs the cache on every launch, so this only matters right after `flag-on`.

After `on` (patch mode), **fully quit** Claude Code — the main process must exit, closing a window is not enough — then restart.

## Keep it applied across upgrades and sessions (optional)

```bash
./install.sh             # add a SessionStart hook
./install.sh uninstall   # remove it
```

The hook runs `claude-auto-dream.sh auto` **in the background** on every launch, so startup is never blocked. What it does depends on the active mode:

- **Flag mode:** re-writes the open gate into `~/.claude.json` if something (an env-less session, a reinstall) reset it.
- **Patch mode:** Claude Code auto-updates roughly weekly and each update installs a fresh, un-patched binary; the hook re-patches it. The **first** launch after an upgrade still runs un-patched; the re-patch lands on the **next** launch. On a bytecode build it logs a hint to switch to flag mode instead of touching the binary.

## How it works

### Flag mode

Claude Code's feature flags come from a remote evaluation service and are cached in `~/.claude.json` under `cachedGrowthBookFeatures`. Every override path (env var / config overrides) is compiled out of production builds, but the disk cache is still consulted when the remote fetch is disabled *and* `CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF` is set — an escape hatch for offline/telemetry-off environments. Flag mode uses exactly that: disable the fetch, then make the cached `tengu_onyx_plover` say the feature is enabled and available. The `/memory` toggle renders when auto-memory is on **and** that flag is open; with `autoDreamEnabled: true` in settings the consolidation itself runs.

### Patch mode

Claude Code hides auto-dream behind a feature gate. A small minified function — call it the *gate function* — decides whether the feature is available. Its name changes every release (`i36` → `Kqn` → `Q8n` → …), so this tool never hardcodes it. It matches the function's **stable logic shape** instead. Two shapes have shipped, and the tool tries the newer one first:

```
# 2.1.212 and newer — the availability check (the gate was split in two here)
XXX(){let e=YYY();return e?.enabled===!0||e?.available===!0}

# 2.1.211 and older — a single combined gate with a fallback
XXX(){let e=YYY();if(e?.enabled===!0||e?.available===!0)return!0;return ZZZ()}
```

In 2.1.212 the single gate was split into the availability check above plus an *enabled* wrapper that reads your `autoDreamEnabled` setting. The tool rewrites the availability function's body to `XXX(){return!0; … }`, padded with spaces to keep the byte length identical so every other offset in the binary stays valid, then re-signs. With the gate always open, your `autoDreamEnabled` setting takes effect and `/memory` renders the toggle.

If a future release changes both shapes, the script matches **zero** functions and **bails out without touching the binary** — at that point the pattern needs updating.

**Why it stopped working in 2.1.246:** the Bun single-file executable now embeds the JavaScript as precompiled JSC bytecode next to the source text, and the runtime executes the bytecode. Rewriting the source text therefore changes nothing. The script detects a bytecode build (the gate's minified name shows up in the bytecode's identifier table) and refuses to patch.

## Verify

```bash
./claude-auto-dream.sh status   # flag mode: "flag : OPEN" — patch mode: "patch : PATCHED"
claude --version                # patch mode: should run without error (re-sign succeeded)
```

Then in a session, `/memory` shows the Auto-dream toggle.

## Uninstall / restore

```bash
./install.sh uninstall            # remove the SessionStart hook (if installed)
./claude-auto-dream.sh flag-off   # flag mode: remove env block, drop the cached flag
./claude-auto-dream.sh off        # patch mode: restore the original Anthropic-signed binary
```

## Notes & caveats

- After patching, the binary carries an **ad-hoc signature** instead of Anthropic's. Fine for local use, but managed devices (MDM) may block ad-hoc binaries.
- Flag mode turns telemetry off and freezes remote feature flags for **every** Claude Code session on the machine (see trade-off above). `flag-off` reverses it.
- Tested on Claude Code 2.1.x on Apple Silicon (flag mode on 2.1.246, patch mode up to 2.1.245). Other platforms and versions should work as long as the gate logic shape holds, but are not guaranteed.
- This repository ships **scripts only** — no Anthropic binaries are included or redistributed.

## License

[MIT](LICENSE)
