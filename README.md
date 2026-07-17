# Claude Code Auto-Dream

Force-enable Claude Code's hidden **auto-dream** feature (automatic memory consolidation) on your own machine.

`/dream` and the **Auto-dream** toggle under `/memory` sit behind a server-side feature gate. If that gate hasn't rolled out to your account, `/dream` shows up as *"Unknown skill"* and the toggle never appears — even with `"autoDreamEnabled": true` in your settings. This tool flips the gate **locally** so the feature turns on.

> [!WARNING]
> **Read this first.** This tool modifies the locally-installed Claude Code binary, replaces its code signature with an ad-hoc one, and bypasses a server-side feature gate. This may violate Anthropic's Terms of Service / Usage Policies, which typically prohibit reverse-engineering, modifying, or circumventing technical restrictions. **Use entirely at your own risk.** There is no warranty, and you are responsible for any consequences to your account. The tool does **not** redistribute any Anthropic binary — it only patches the copy already on your machine, and it keeps a backup so you can restore the original at any time.

## What it does

- Finds the gate function inside your local `claude` binary by its **logic shape** (not its minified name, which changes every release) and rewrites the body to always return `true` — an **equal-length, in-place** edit, so no other offsets shift.
- Re-signs the binary ad-hoc (required on macOS after any modification).
- Sets `"autoDreamEnabled": true` in `~/.claude/settings.json`.
- Backs up the original Anthropic-signed binary so you can restore it.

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
./claude-auto-dream.sh on       # patch the current binary
./claude-auto-dream.sh status   # show patch state
./claude-auto-dream.sh off      # restore the original binary
```

After `on`, **fully quit** Claude Code — the main process must exit, closing a window is not enough — then restart. Run `/memory`: the **Auto-dream** toggle should be there, and `/dream` works.

## Stay patched across upgrades (optional)

Claude Code auto-updates roughly weekly. Each update installs a fresh binary and the patch is gone. To re-apply it automatically, install a `SessionStart` hook:

```bash
./install.sh             # add the hook
./install.sh uninstall   # remove it
```

The hook is built to **never slow down startup**. On every launch it does a sub-millisecond check — resolve the binary path, compare it to a cached value — and returns. Only when it detects the binary changed (i.e. you upgraded) does it re-patch, and that happens **in the background**, so startup is never blocked.

Trade-off: the **first** launch after an upgrade still runs the un-patched new binary (so `/dream` is briefly missing); the background re-patch lands on the **next** launch. Run `./claude-auto-dream.sh on` if you want it back immediately.

## How it works

Claude Code hides auto-dream behind a feature gate. A small minified function — call it the *gate function* — decides whether the feature is available. Its name changes every release (`i36` → `Kqn` → `Q8n` → …), so this tool never hardcodes it. It matches the function's **stable logic shape** instead. Two shapes have shipped, and the tool tries the newer one first:

```
# 2.1.212 and newer — the availability check (the gate was split in two here)
XXX(){let e=YYY();return e?.enabled===!0||e?.available===!0}

# 2.1.211 and older — a single combined gate with a fallback
XXX(){let e=YYY();if(e?.enabled===!0||e?.available===!0)return!0;return ZZZ()}
```

In 2.1.212 the single gate was split into the availability check above plus an *enabled* wrapper that reads your `autoDreamEnabled` setting. The tool rewrites the availability function's body to `XXX(){return!0; … }`, padded with spaces to keep the byte length identical so every other offset in the binary stays valid, then re-signs. With the gate always open, your `autoDreamEnabled` setting takes effect and `/memory` renders the toggle.

If a future release changes both shapes, the script matches **zero** functions and **bails out without touching the binary** — at that point the pattern needs updating.

## Verify

```bash
./claude-auto-dream.sh status   # should report: patch : PATCHED
claude --version                # should run without error (re-sign succeeded)
```

Then in a session, `/memory` shows the Auto-dream toggle.

## Uninstall / restore

```bash
./install.sh uninstall          # remove the auto-repatch hook (if installed)
./claude-auto-dream.sh off      # restore the original Anthropic-signed binary
```

## Notes & caveats

- After patching, the binary carries an **ad-hoc signature** instead of Anthropic's. Fine for local use, but managed devices (MDM) may block ad-hoc binaries.
- Tested on Claude Code 2.1.x on Apple Silicon. Other platforms and versions should work as long as the gate logic shape holds, but are not guaranteed.
- This repository ships **scripts only** — no Anthropic binaries are included or redistributed.

## License

[MIT](LICENSE)
