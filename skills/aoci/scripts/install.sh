#!/bin/sh
# aoci skill — installer.
# Fetches the newest aoci release for this OS/arch, verifies it against the
# release SHA256SUMS, installs it to a stable absolute path, and reports how to
# register the MCP server with the host agent.
#
# POSIX sh. Needs: curl, tar (unzip only for Windows archives), git (for aoci scan).

set -eu

REPO="aoci-spec/aoci-code"
# Overridable so the installer can be exercised end-to-end against a scratch
# directory without touching the real install.
INSTALL_ROOT="${AOCI_SKILL_INSTALL_ROOT:-${XDG_DATA_HOME:-$HOME/.local/share}/aoci}"
BIN_DIR="${AOCI_SKILL_BIN_DIR:-$HOME/.local/bin}"
BIN_LINK="$BIN_DIR/aoci"
WORK_DIR=""
SKIP_DOWNLOAD=0
FORCE=0
WANT_REPO=""
WANT_VERSION=""
WANT_PLATFORM=""

log()  { printf '%s\n' "$*" >&2; }
die()  { log "error: $*"; exit 1; }

cleanup() {
	# WORK_DIR comes from mktemp only; require a non-empty directory whose path
	# still sits under the temp root before removing anything.
	if [ -n "${WORK_DIR:-}" ] && [ -d "$WORK_DIR" ]; then
		case "$WORK_DIR" in
			"${TMPDIR:-/tmp}"/*|/tmp/*)
				rm -rf -- "$WORK_DIR" >/dev/null 2>&1 || log "warning: failed to remove $WORK_DIR"
				;;
			*)
				log "warning: refusing to remove unexpected path: $WORK_DIR"
				;;
		esac
	fi
}
trap cleanup EXIT HUP INT TERM

usage() {
	cat <<'EOF'
Usage: install.sh [options]

  --repo <path>       Also run `aoci init --agent <platform>` in this repository
  --version <tag>     Install a specific release tag (default: newest, pre-releases included)
  --platform <name>   Force the host platform for --repo (claude|codex|cursor|opencode|qoder)
  --force             Reinstall even if aoci is already present
  -h, --help          Show this help
EOF
}

# --- report_integration is defined early: it is used by the existing-install
# --- fast path below, and a forward reference would fail under `set -e`.

report_integration() {
	cat <<'EOF'

Next steps
----------
1. In a repository you want indexed:

     aoci --repo /absolute/path/to/repo init --here
     aoci --repo /absolute/path/to/repo scan

   Do NOT add aoci.txt / aoci.code.txt / aoci.meta.txt / AGENTS.md to .gitignore —
   scan takes its inventory from Git and skips ignored assets.

2. Register the MCP server with your host. Server command:

     aoci --repo /absolute/path/to/repo mcp

   Native platforms (claude, codex, cursor, opencode, qoder):

     aoci --repo /absolute/path/to/repo init --agent <platform>

   Any other host: see references/platforms.md in this skill for the exact
   config snippet. The file and key name differ; the command does not.
EOF
}

detect_platform() {
	[ -n "$WANT_PLATFORM" ] && { printf '%s' "$WANT_PLATFORM"; return 0; }
	for pair in \
		"claude:$HOME/.claude" \
		"codex:$HOME/.codex" \
		"cursor:$HOME/.cursor" \
		"qoder:$HOME/.qoder" \
		"opencode:$HOME/.config/opencode"
	do
		name="${pair%%:*}"
		dir="${pair#*:}"
		[ -d "$dir" ] && { printf '%s' "$name"; return 0; }
	done
	return 1
}

# --- arguments -------------------------------------------------------------

while [ $# -gt 0 ]; do
	case "$1" in
		--repo)      [ $# -ge 2 ] || die "--repo needs a path"; WANT_REPO="$2"; shift 2 ;;
		--version)   [ $# -ge 2 ] || die "--version needs a tag"; WANT_VERSION="$2"; shift 2 ;;
		--platform)  [ $# -ge 2 ] || die "--platform needs a name"; WANT_PLATFORM="$2"; shift 2 ;;
		--force)     FORCE=1; shift ;;
		-h|--help)   usage; exit 0 ;;
		*)           die "unknown option: $1 (try --help)" ;;
	esac
done

command -v curl >/dev/null 2>&1 || die "missing required command: curl"
command -v tar  >/dev/null 2>&1 || die "missing required command: tar"
case "$(uname -s)" in
	Darwin|Linux) ;;
	*) log "warning: untested OS $(uname -s); continuing" ;;
esac

# --- platform triple -------------------------------------------------------

case "$(uname -s)" in
	Darwin) ASSET_OS="darwin" ;;
	Linux)  ASSET_OS="linux" ;;
	*)      die "unsupported OS: $(uname -s)" ;;
esac
case "$(uname -m)" in
	arm64|aarch64) ASSET_ARCH="arm64" ;;
	x86_64|amd64)  ASSET_ARCH="amd64" ;;
	*)             die "unsupported architecture: $(uname -m)" ;;
esac

# --- release discovery -----------------------------------------------------

api_get() {
	# api.github.com is the reliable path on this network; github.com is not.
	curl -fsSL --retry 3 --max-time 60 \
		-H "Accept: application/vnd.github+json" \
		"https://api.github.com$1"
}

resolve_tag() {
	if [ -n "$WANT_VERSION" ]; then
		printf '%s' "$WANT_VERSION"
		return 0
	fi
	if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
		tag="$(gh release list --repo "$REPO" --limit 1 --json tagName --jq '.[0].tagName' 2>/dev/null || true)"
		if [ -n "$tag" ] && [ "$tag" != "null" ]; then
			printf '%s' "$tag"
			return 0
		fi
	fi
	api_get "/repos/$REPO/releases?per_page=1" |
		python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["tag_name"])' 2>/dev/null ||
		die "could not resolve the latest release tag"
}

# --- existing install fast path -------------------------------------------

if [ "$FORCE" -eq 0 ] && [ -x "$BIN_LINK" ] && "$BIN_LINK" --version >/dev/null 2>&1; then
	log "aoci already installed: $("$BIN_LINK" --version 2>/dev/null | head -n 1)"
	if [ -z "$WANT_REPO" ] && [ -z "$WANT_VERSION" ]; then
		log "use --force to reinstall, or --version <tag> to pin a different release."
		report_integration
		exit 0
	fi
	log "reusing the existing binary."
	SKIP_DOWNLOAD=1
fi

# --- download + verify + install ------------------------------------------

if [ "$SKIP_DOWNLOAD" -eq 0 ]; then
	TAG="$(resolve_tag)"
	VER="${TAG#v}"
	ARCHIVE_NAME="aoci_${VER}_${ASSET_OS}_${ASSET_ARCH}.tar.gz"

	log "aoci release:  $TAG"
	log "asset:         $ARCHIVE_NAME"

	WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aoci-skill.XXXXXX")"
	ARCHIVE="$WORK_DIR/$ARCHIVE_NAME"

	download_asset() {
		asset_name="$1"
		out="$2"

		if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
			if gh release download "$TAG" --repo "$REPO" --pattern "$asset_name" \
				--dir "$WORK_DIR" --clobber >/dev/null 2>&1; then
				mv "$WORK_DIR/$asset_name" "$out"
				return 0
			fi
		fi

		# Fallback: api.github.com asset endpoint (stable on restricted networks).
		id="$(api_get "/repos/$REPO/releases/tags/$TAG" |
			python3 -c '
import json,sys
name = sys.argv[1]
for a in json.load(sys.stdin).get("assets", []):
    if a["name"] == name:
        print(a["id"]); break
' "$asset_name" 2>/dev/null || true)"
		[ -n "$id" ] || return 1

		curl -fsSL --retry 3 --max-time 600 -H "Accept: application/octet-stream" \
			-o "$out" "https://api.github.com/repos/$REPO/releases/assets/$id"
	}

	log "downloading $ARCHIVE_NAME ..."
	download_asset "$ARCHIVE_NAME" "$ARCHIVE" || die "failed to download $ARCHIVE_NAME from $REPO $TAG"

	log "downloading SHA256SUMS ..."
	download_asset "SHA256SUMS" "$WORK_DIR/SHA256SUMS" || die "failed to download SHA256SUMS"

	expected="$(grep -F "  $ARCHIVE_NAME" "$WORK_DIR/SHA256SUMS" | awk '{print $1}' | head -n 1)"
	[ -n "$expected" ] || die "SHA256SUMS has no entry for $ARCHIVE_NAME"
	actual="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
	[ "$actual" = "$expected" ] || die "checksum mismatch for $ARCHIVE_NAME
  expected: $expected
  actual:   $actual"
	log "checksum OK ($actual)"

	mkdir -p "$WORK_DIR/extract"
	tar -xzf "$ARCHIVE" -C "$WORK_DIR/extract"

	CANDIDATE="$(find "$WORK_DIR/extract" -type f -name 'aoci' -perm -u+x 2>/dev/null | head -n 1)"
	[ -n "$CANDIDATE" ] || die "archive does not contain an executable named aoci"
	"$CANDIDATE" --version >/dev/null 2>&1 || die "extracted binary does not run"

	DEST="$INSTALL_ROOT/$VER"
	mkdir -p "$DEST" "$BIN_DIR"
	rm -f -- "$DEST/aoci"
	cp "$CANDIDATE" "$DEST/aoci"
	chmod +x "$DEST/aoci"
	ln -sf "$DEST/aoci" "$BIN_LINK"

	log "installed: $DEST/aoci"
	log "linked:    $BIN_LINK"
	"$BIN_LINK" --version
fi

# --- host integration ------------------------------------------------------

if [ -n "$WANT_REPO" ]; then
	platform="$(detect_platform || true)"
	[ -n "$platform" ] || die "--repo given but no host platform detected; pass --platform <claude|codex|cursor|opencode|qoder>"
	log "initializing $WANT_REPO for host platform: $platform"
	"$BIN_LINK" --repo "$WANT_REPO" init --agent "$platform"
	log "done. Run: aoci --repo $WANT_REPO scan"
else
	report_integration
fi
