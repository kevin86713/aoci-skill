# aoci-skill

Agent skill for **[AOCI-CODE](https://github.com/aoci-spec/aoci-code)** — a persistent, Git-versioned cognition index of a codebase and its database schema that coding agents read before they touch anything.

AOCI's own repository ships no skill: it ships a binary, an in-project `AGENTS.md` managed block, and `aoci init --agent` for five hosts. This package adds the missing **cross-repository bootstrap layer** so any skill-capable agent can install the binary and learn the standing session loop.

## What this is (and is not)

| | |
|---|---|
| **Is** | `SKILL.md` instructions + an installer that fetches a *verified* `aoci` binary + manual MCP snippets for hosts without native support |
| **Is not** | a redistribution of the `aoci` binary, or a replacement for the repository's own `AGENTS.md` block and the live `aoci_rules` / Guide |

A skill is text. The MCP server is a local Go binary — every machine still has to install it once. The installer does that, with `SHA256SUMS` verification.

Authority is two-layer: the repository's `AGENTS.md` `<!-- aoci:begin -->` block and the runtime Guide are authoritative for that repository; this skill is the entry layer and never overrides them.

## Layout

```
skills/aoci/
├── SKILL.md                    # session loop, bootstrap, task-closing, gotchas
├── scripts/install.sh          # download + SHA256 verify + install + host detection
└── references/platforms.md     # manual MCP registration per host
```

## Install

### From a checkout

```sh
sh skills/aoci/scripts/install.sh
```

Options:

```
--repo <path>       also run `aoci init --agent <platform>` in that repository
--version <tag>     pin a release (default: newest, pre-releases included)
--platform <name>   force the host platform for --repo
--force             reinstall even if aoci is already present
```

The script detects OS/arch, resolves the newest release (via `gh` if authenticated, otherwise the `api.github.com` asset endpoint — both work on restricted networks), verifies the archive against the release `SHA256SUMS`, installs to `~/.local/share/aoci/<version>/`, and symlinks `~/.local/bin/aoci`.

### Version selection

AOCI-CODE ships as **release candidates**, not stable tags. The installer deliberately takes the newest release **including pre-releases**:

| Query | Returns | Use it? |
|---|---|---|
| `gh release list --limit 1` | newest by date, e.g. `v0.2.0-rc15` | ✅ what the installer uses |
| `api.github.com/.../releases?per_page=1` | same, no auth needed | ✅ fallback path |
| `gh release view` (no `--tag`) | GitHub's **Latest stable** marker, e.g. `v0.1.1` | ❌ older than the RCs |
| `gh release view --json assets` without `--tag` | assets of that older stable tag | ❌ wrong archive |

The "Latest" badge on the releases page points at a stable tag that trails the RC line by many versions. Anything that resolves a version must enumerate releases by date, not read the Latest marker.

Pin a specific release when you need reproducibility:

```sh
sh skills/aoci/scripts/install.sh --version v0.2.0-rc15 --force
```

Verified end-to-end against `v0.2.0-rc15` (macOS arm64): download → `SHA256SUMS` check → extract → symlink → `--repo` host registration writing `.mcp.json`.

### Offline / air-gapped install

The **runtime needs no network at all** — AOCI-CODE never reaches the Internet, computes its projections locally, and only ever connects to a database you explicitly declare (read-only schema metadata) plus its own loopback status page. Only the **initial binary download** needs connectivity, and `--export` / `--from` bridge that gap by hand.

Round trip:

```sh
# machine that has network — stage a verified bundle
sh skills/aoci/scripts/install.sh --export ./aoci-bundle
#   writes: aoci_<ver>_<os>_<arch>.tar.gz + SHA256SUMS

# carry ./aoci-bundle to the offline machine (USB, scp over LAN, ...), then
sh skills/aoci/scripts/install.sh --from ./aoci-bundle
```

`--from` accepts either the bundle directory or the archive itself (it looks for `SHA256SUMS` beside the archive). It derives the version from the filename, refuses a `--version` that disagrees with it, and **never installs unverified**: if `SHA256SUMS` is missing it demands `--sha256 <hash>` and exits rather than skipping the check.

Verified with a `PATH` containing only `sh tar shasum find sed awk grep cp ln chmod mktemp mkdir rm basename dirname head uname cat` — no `curl`, no `gh`, no `python3`, no `wget` — the offline path completes end to end. Those three tools are only needed on the network side.

The offline host still needs `tar` and `shasum` (or `sha256sum` on Linux), and `git` for `aoci scan`.

### Per repository

```sh
aoci --repo /absolute/path/to/repo init --here
aoci --repo /absolute/path/to/repo scan
```

Do **not** gitignore `aoci.txt`, `aoci.code.txt`, `aoci.meta.txt`, or `AGENTS.md` — `scan` takes its inventory from Git and silently skips ignored assets, which makes the index unbuildable.

### Register the MCP server

Native: `aoci --repo <path> init --agent claude|codex|cursor|opencode|qoder`.

Everything else: see [`skills/aoci/references/platforms.md`](skills/aoci/references/platforms.md).

## Platform support

| Host | Integration |
|---|---|
| Claude Code, Codex, Cursor, OpenCode, Qoder | native `aoci init --agent` |
| Gemini CLI, Antigravity, Windsurf, ZCode, DeepSeek Harness, Hermes | manual snippet provided |
| Anything speaking stdio MCP | same command, host-specific file |

## Requirements

- **OS:** macOS or Linux (x86_64 / arm64), or **Windows** under Git Bash / MSYS2 / Cygwin
  (`cmd.exe` and PowerShell cannot run the `.sh` installer — transfer the `.zip` + `SHA256SUMS` by hand, see `references/platforms.md`)
- `tar` (`unzip` or `tar` on Windows), `git` (git only for `aoci scan`)
- `shasum` (macOS) or `sha256sum` (Linux / Git Bash) for verification
- **Network path only:** `curl`; `gh` or Python 3 as release-discovery fallbacks
- **Offline path only:** none of the above — just the transferred bundle
- The host must support skills and stdio MCP

Upstream AOCI-CODE itself supports Windows fully (`aoci_*_windows_<arch>.zip`, `aoci.exe`, and `docs/windows-host-agent.md`); anything "Windows unsupported" refers only to this installer's shell requirements.

## License

MIT for this skill package. AOCI-CODE itself is **FSL-1.1-MIT** — see its [LICENSE](https://github.com/aoci-spec/aoci-code/blob/main/LICENSE). This package installs the upstream binary from its official releases; it does not vendor or relicense it.
