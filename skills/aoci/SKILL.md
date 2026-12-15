---
name: aoci
description: Bootstrap and maintain AOCI-CODE — a persistent, Git-versioned cognition index of a codebase and database schema that coding agents read before they touch anything. Use when the user mentions aoci / AOCI / 认知索引 / cognition index / repository cognition layer, wants agents to stop re-reading the whole repo, asks to build or maintain a repository index, or when the project's AGENTS.md contains an "aoci:begin" managed block.
---

# AOCI-CODE

AOCI-CODE gives a repository a stable, incrementally-updatable cognition layer: one Entry per managed file, database table, or other managed object, carrying symbolic tags plus F/R/A/S semantics (responsibility, relationships, external contracts, non-obvious constraints). Agents read the index instead of re-deriving the system every session.

**Two-layer authority — read this first:**

1. The repository's own `AGENTS.md` `<!-- aoci:begin -->` block and the **live Guide** returned by `aoci_rules` / `aoci_index agent guide` are authoritative for that repository.
2. This skill is the **bootstrap and cross-repository entry layer**: it gets the binary installed, gets a repository initialized, and teaches the standing session loop. It never overrides the machine-issued Plan, Guide, Tool Schema, Spec, or Validator of the running AOCI version.

Static documentation (including this file) cannot override those machine facts. When they disagree, follow the live Guide.

## 1. Install the binary

The MCP server is a local Go binary — a skill cannot carry it. Run once per machine:

```sh
sh skills/aoci/scripts/install.sh
```

It downloads the newest `aoci` release for the current OS/arch, verifies it against the release `SHA256SUMS`, installs to `~/.local/share/aoci`, and symlinks `~/.local/bin/aoci`. Pass `--repo <path>` to also run `aoci init --agent <detected>` against a specific repository. Requires `git` for repository scanning (AOCI fails closed without it).

**Platforms:** macOS, Linux, and **Windows**. On Windows run the script from **Git Bash / MSYS2 / Cygwin** (it detects `MINGW*`/`MSYS*`/`CYGWIN*`, downloads `aoci_*_windows_<arch>.zip`, and installs `aoci.exe`). `cmd.exe` and PowerShell are not POSIX shells and cannot run `install.sh` — there, transfer the `.zip` + `SHA256SUMS` yourself and place `aoci.exe` at a stable absolute path (the official docs use `C:\aoci\bin\aoci.exe`), then register MCP by hand per `references/platforms.md`.

**No network on the target machine?** The runtime is fully offline — only the initial download needs connectivity. Carry the binary over by hand:

```sh
# machine with network
sh skills/aoci/scripts/install.sh --export ./aoci-bundle
# ...transfer ./aoci-bundle to the offline machine...
# offline machine
sh skills/aoci/scripts/install.sh --from ./aoci-bundle
```

`--from` needs only `tar` and `shasum`/`sha256sum` — no `curl`, `gh`, or `python3`. It refuses to install without `SHA256SUMS` (or an explicit `--sha256 <hash>`); verification is never skipped. Once installed, everything below works with no network at all.

Verify:

```sh
aoci --version
```

## 2. Per-session startup

At the start of a new agent run in an AOCI-enabled repository:

1. `aoci_rules` — obtain the session-level runtime contract for the running version.
2. `aoci_overview` — establish or restore complete cognition for the repository.
3. Follow the returned Guide; do not reconstruct its state machine from this file.

If the repository has no usable index (or only a skeleton), the Guide chooses the bootstrap phase. `aoci_maintain` does **not** replace index establishment.

## 3. Task closing

When AOCI-managed objects change and reach their final stable state:

1. `aoci_maintain` — once, not after every intermediate edit.
2. If it returns semantic candidates, independently author the complete tag and F/R/A/S updates and submit the **complete candidate set in one** `aoci_update_entry` call, preserving every `source_sha256`, `candidate_id`, and batch identity.
3. While `remaining` is nonzero, call `aoci_maintain` again and continue — never slice a batch or shrink Index coverage to fit a transport limit.
4. On `repair_required`, fix only the identified candidates and resubmit the same complete batch. On `stopped`, inspect `failed_step` and Recovery before deciding anything.

Purely read-only tasks that change no managed object need no maintenance call.

## 4. Platform integration

`aoci init --agent <name>` writes host MCP configuration. Native support:

| Platform | `--agent` value | Config written |
|---|---|---|
| Claude Code | `claude` | project `.mcp.json` (+ optional `--hooks`) |
| Codex | `codex` | project `.codex/config.toml` (+ optional `--hooks`) |
| Cursor | `cursor` | project `.cursor` config |
| OpenCode | `opencode` | `opencode.json` |
| Qoder | `qoder` | project `.mcp.json` |

For every other host (Gemini CLI, Windsurf, Trae, GitHub Copilot, DeepSeek Harness, ZCode, Hermes, …) register the server by hand — the shape is always the same, only the file differs. Exact snippets per platform: `references/platforms.md`.

The server command is always:

```
aoci --repo /absolute/path/to/repository mcp
```

**On Windows** the executable is `aoci.exe` and the MCP config needs a Windows-native absolute path, e.g. `C:/Users/<you>/.local/bin/aoci.exe` or the official `C:/aoci/bin/aoci.exe`. The installer prints that converted path in its "Next steps"; copy it verbatim into the host config.

`aoci mcp` **requires an initialized repository**. Run bare in a non-AOCI directory it exits with `error_code=config` (or exits silently). The global `--repo` flag is what lets one host-level MCP entry work from any working directory.

## 5. Gotchas (observed on macOS and Windows, v0.2.0)

- **Do not gitignore the cognition assets.** `aoci scan` takes its inventory from Git; an ignored `aoci.txt`, `aoci.code.txt`, `aoci.meta.txt`, or `AGENTS.md` is silently skipped and the index cannot be built. `init` manages host-config ignores itself — leave those alone.
- **`init --agent` does not cover every host.** The list above is exhaustive for the current release; everything else is manual.
- **A single host-level MCP entry binds one repository.** To point a host at a different project, change `--repo` and run `aoci init --here && aoci scan` in that project.
- **Testing the stdio server by hand:** keep stdin open (e.g. `sleep 4` after the requests). Closing it immediately makes the server exit 0 with no output — that is an EOF artifact, not a broken install.
- **Do not initialize inside `/tmp`.** Observed on macOS: `aoci init` in a repository under `/tmp` fails with `init_volume_create_failed aoci.meta.txt` after writing `.aoci/` and `.gitattributes`, while the identical repository under `$HOME` initializes cleanly. Use a real project directory; if you must test, copy the repo out of `/tmp` first.
- **"Newest release" means newest by date, including pre-releases.** AOCI-CODE ships RCs; GitHub's **Latest** stable marker (what `gh release view` returns without `--tag`) trails the RC line by many versions and is the wrong answer to "is this current?". Enumerate releases by date (`gh release list --limit 1`, or `GET /releases?per_page=1`) instead of reading the Latest badge.
- **Windows needs a POSIX shell, and aoci.exe is a different filename.** The installer targets Git Bash / MSYS2 / Cygwin; under `cmd.exe` or PowerShell it cannot run at all, and even when it does the artifact is `aoci_*_windows_<arch>.zip` containing `aoci.exe` (not `aoci`, not `.tar.gz`). Native Windows hosts that cannot run `.sh` should transfer the zip + `SHA256SUMS` directly and wire MCP by hand — see `references/platforms.md`. Upstream ships full Windows support (`docs/windows-host-agent.md`), so a "Windows is unsupported" claim from an agent refers to *this installer*, not to AOCI-CODE.
- **Offline by design.** AOCI reads source and table structures, never business data; it opens no Internet connections. Database credentials are referenced by environment-variable name and never stored.

## 6. Reference

- `references/platforms.md` — manual MCP registration snippets for hosts without native `--agent` support.
- `aoci --help`, `aoci init --help`, `aoci index agent guide --help` — the machine's own current contract.
- Upstream: <https://github.com/aoci-spec/aoci-code> · docs: <https://github.com/aoci-spec/aoci-code/tree/main/docs>
