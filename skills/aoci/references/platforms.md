# Manual MCP registration

`aoci init --agent <name>` natively writes configuration for **claude, codex, cursor, opencode, qoder** only. Every other host needs the entry written by hand.

The **server command never changes** — only the file and the key it lives under do:

```
aoci --repo /absolute/path/to/repository mcp
```

`--repo` is required: run without it outside an AOCI-initialized repository, the server exits with `error_code=config` (or exits silently). Point one host-level entry at one repository; to switch projects, change `--repo` and run `aoci init --here && aoci scan` in the new one.

Use an **absolute** path for both the binary and the repository — hosts resolve MCP commands with a different cwd than your shell.

---

## Generic JSON `mcpServers` shape

Used by Gemini CLI and most hosts that read a JSON config. Key name is `mcpServers` at the top level.

```json
{
  "mcpServers": {
    "aoci": {
      "command": "/Users/YOU/.local/bin/aoci",
      "args": ["--repo", "/absolute/path/to/repository", "mcp"]
    }
  }
}
```

Merge this into the host's existing object — do not replace the file.

## Gemini CLI — `~/.gemini/settings.json`

Same JSON shape as above. Merge `mcpServers.aoci` into the existing `mcpServers`.

## Antigravity — `~/.gemini/config/mcp_config.json`

Same JSON shape; this host reads a dedicated `mcp_config.json` rather than `settings.json`.

## ZCode — `~/.zcode/cli/config.json`

Schema is strict: an unknown key drops the whole server entry, and paths must be absolute.

```json
{
  "mcp": {
    "servers": {
      "aoci": {
        "type": "stdio",
        "command": "/Users/YOU/.local/bin/aoci",
        "args": ["--repo", "/absolute/path/to/repository", "mcp"],
        "timeoutMs": 30000
      }
    }
  }
}
```

Merge into the existing `mcp.servers`; keep the other servers (`type` is required here).

## DeepSeek Harness — `~/.dsh/cordis.patch.yml`

The home-level overlay. New entries **must** use the `insert:` list form — writing `- id:` directly reports "entry not found"; `insert:` appends while a bare `id:` overwrites.

```yaml
plugins:
  insert:
    - id: aoci
      config:
        serverName: aoci
        transport: stdio
        command: /Users/YOU/.local/bin/aoci
        args: ["--repo", "/absolute/path/to/repository", "mcp"]
```

Verify with `dsh --profile web --dump-config | grep aoci`.

## Hermes — `~/.hermes/config.yaml`

```yaml
mcp_servers:
  aoci:
    command: /Users/YOU/.local/bin/aoci
    args: ["--repo", "/absolute/path/to/repository", "mcp"]
    connect_timeout: 30
    enabled: true
```

## Windsurf — `~/.codeium/windsurf/mcp_config.json`

Same generic `mcpServers` JSON shape.

---

## Windows — `aoci.exe`, native absolute path

Upstream ships Windows builds (`aoci_<ver>_windows_amd64.zip` / `_arm64.zip`) and a full Windows guide at `docs/windows-host-agent.md` in the aoci-code repo. Two routes:

**Route A — Git Bash / MSYS2 / Cygwin (recommended):** run the installer like anywhere else.

```sh
sh skills/aoci/scripts/install.sh              # online
sh skills/aoci/scripts/install.sh --from DIR   # offline bundle
```

It detects `MINGW*`/`MSYS*`/`CYGWIN*`, fetches the `.zip`, and installs `aoci.exe`. Its "Next steps" output prints the **Windows-native path** (via `cygpath`) — copy that into the host config.

Extraction does not assume `unzip`: Git Bash commonly ships neither `unzip` nor a zip-capable tar (GNU tar rejects `.zip`), so the installer falls back to PowerShell's `Expand-Archive`, which exists on every Windows 10+. That is the same strategy aoci's own `windows-latest` release rehearsal uses.

**Route B — cmd.exe / PowerShell only:** the script cannot run there. Transfer the zip and `SHA256SUMS` yourself, verify, extract `aoci.exe` to a stable absolute path, then register by hand.

Codex (from the upstream Windows guide):

```toml
[mcp_servers.aoci]
command = "C:/aoci/bin/aoci.exe"
args = ["--repo", "C:/aoci/project", "mcp"]
```

Generic JSON hosts (`mcpServers`) use the same shape with a forward-slash Windows path:

```json
{
  "mcpServers": {
    "aoci": {
      "command": "C:/Users/YOU/.local/bin/aoci.exe",
      "args": ["--repo", "C:/path/to/repository", "mcp"]
    }
  }
}
```

Rules that matter on Windows:

- The path must be **absolute and Windows-native** (`C:/...`), not a POSIX `/c/...` path — MSYS-style paths are not resolved by native host processes.
- Use forward slashes or escaped backslashes in TOML/JSON; both work.
- `args` must still carry `--repo <repo>`; without it `aoci mcp` exits with `error_code=config`.
- To point a different host at another project, change `--repo` and run `aoci init --here && aoci scan` there.

---

## Streamable HTTP alternative

AOCI ships the stdio server only. Hosts that prefer HTTP should keep using stdio through a local bridge, or check the upstream docs for an HTTP transport — do not assume one exists.

## After registering

Restart or reopen the host session so the new server loads. Then confirm:

```sh
aoci --repo /absolute/path/to/repo doctor     # read-only environment + integration audit
aoci --repo /absolute/path/to/repo status     # index alignment
```

If the host shows no `aoci` tools, the binary path is wrong or `--repo` points at a repository that has not been initialized — those are the two failure modes worth checking first.
