#!/bin/sh
# aoci skill — installer.
#
# Online:  fetches the newest aoci release for this OS/arch, verifies it against
#          the release SHA256SUMS, installs it, and reports host integration.
# Offline: installs from a local archive or bundle transferred by hand
#          (`--from`), with no network access at all. Pair with `--export` run
#          on a machine that does have network.
#
# Platforms: macOS, Linux, and Windows under Git Bash / MSYS2 / Cygwin.
#            (Native cmd.exe and PowerShell are not POSIX shells — use the
#            archive + SHA256SUMS directly, see references/platforms.md.)
#
# Needs: tar (or unzip on Windows), git (for aoci scan).
#        curl/gh/python3 only on the network path.
#        shasum (macOS) or sha256sum (Linux/Git Bash) for verification.

set -eu

REPO="aoci-spec/aoci-code"

# --- platform detection (before anything that depends on it) ----------------

case "$(uname -s)" in
	Darwin)                ASSET_OS="darwin"; ARCHIVE_EXT="tar.gz" ;;
	Linux)                 ASSET_OS="linux";  ARCHIVE_EXT="tar.gz" ;;
	MINGW*|MSYS*|CYGWIN*)  ASSET_OS="windows"; ARCHIVE_EXT="zip" ;;
	*) die "unsupported OS: $(uname -s)
  supported: macOS, Linux, and Windows via Git Bash / MSYS2 / Cygwin" ;;
esac
case "$(uname -m)" in
	arm64|aarch64) ASSET_ARCH="arm64" ;;
	x86_64|amd64)  ASSET_ARCH="amd64" ;;
	*)             die "unsupported architecture: $(uname -m)" ;;
esac

# Windows uses aoci.exe; POSIX builds ship a plain `aoci`.
if [ "$ASSET_OS" = "windows" ]; then
	BIN_NAME="aoci.exe"
else
	BIN_NAME="aoci"
fi

# --- install locations ------------------------------------------------------

# Overridable so the installer can be exercised end-to-end against a scratch
# directory without touching the real install.
INSTALL_ROOT="${AOCI_SKILL_INSTALL_ROOT:-${XDG_DATA_HOME:-$HOME/.local/share}/aoci}"
BIN_DIR="${AOCI_SKILL_BIN_DIR:-$HOME/.local/bin}"
BIN_LINK="$BIN_DIR/$BIN_NAME"
WORK_DIR=""
SKIP_DOWNLOAD=0
FORCE=0
WANT_REPO=""
WANT_VERSION=""
WANT_PLATFORM=""
FROM_PATH=""
EXPORT_DIR=""
WANT_SHA256=""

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

# Print $1 as a Windows-native path (C:\Users\...\aoci.exe) when running under
# a POSIX-on-Windows layer, so MCP configs can copy it verbatim.
win_path() {
	if command -v cygpath >/dev/null 2>&1; then
		cygpath -w "$1" | tr '\\' '/'
	else
		printf '%s' "$1"
	fi
}

usage() {
	cat <<'EOF'
Usage: install.sh [options]

Online (needs network):
  (no options)         Install the newest release, pre-releases included
  --version <tag>      Install a specific release tag
  --export <dir>       Also write the verified archive + SHA256SUMS into <dir>
                       so the bundle can be carried to an offline machine

Offline (no network):
  --from <path>        Install from a local archive, or a directory holding
                       the archive and SHA256SUMS
  --sha256 <hex>       Expected checksum when SHA256SUMS is not alongside

Either side:
  --repo <path>        Also run `aoci init --agent <platform>` in this repository
  --platform <name>    Force the host platform for --repo
                       (claude|codex|cursor|opencode|qoder)
  --force              Reinstall even if aoci is already present
  -h, --help           Show this help

Platforms: macOS, Linux, Windows (Git Bash / MSYS2 / Cygwin).

Offline round trip:
  # machine with network
  sh install.sh --export ./aoci-bundle
  # carry ./aoci-bundle to the offline machine, then
  sh install.sh --from ./aoci-bundle
EOF
}

# --- report_integration is defined early: it is used by the existing-install
# --- fast path below, and a forward reference would fail under `set -e`.

report_integration() {
	bin_disp="$BIN_LINK"
	[ "$ASSET_OS" = "windows" ] && bin_disp="$(win_path "$BIN_LINK")"
	cat <<EOF

Next steps
----------
1. In a repository you want indexed:

     aoci --repo /absolute/path/to/repo init --here
     aoci --repo /absolute/path/to/repo scan

   Do NOT add aoci.txt / aoci.code.txt / aoci.meta.txt / AGENTS.md to .gitignore —
   scan takes its inventory from Git and skips ignored assets.

2. Register the MCP server with your host. Server command:

     $bin_disp --repo /absolute/path/to/repo mcp

   Native platforms (claude, codex, cursor, opencode, qoder):

     aoci --repo /absolute/path/to/repo init --agent <platform>

   Any other host, including Windows: see references/platforms.md in this skill
   for the exact config snippet. The file and key name differ; the command does
   not — on Windows use the aoci.exe path printed above.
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

sha256_of() {
	# macOS ships shasum; Linux and Git Bash ship sha256sum.
	if command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$1" | awk '{print $1}'
	elif command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | awk '{print $1}'
	else
		die "need shasum or sha256sum to verify the archive"
	fi
}

# Verify $ARCHIVE against an expected hash, reporting the same way either side.
verify_archive() {
	expected="$1"
	actual="$(sha256_of "$ARCHIVE")"
	[ "$actual" = "$expected" ] || die "checksum mismatch for $ARCHIVE_NAME
  expected: $expected
  actual:   $actual"
	log "checksum OK ($actual)"
}

# Extract the archive for this platform into $WORK_DIR/extract.
#
# Windows: Git Bash commonly ships neither `unzip` nor a zip-capable tar (GNU
# tar rejects .zip). PowerShell's Expand-Archive is present on every Windows 10+,
# so prefer it once unzip is absent — this mirrors what aoci's own release
# rehearsal does on windows-latest.
extract_archive() {
	mkdir -p "$WORK_DIR/extract"
	case "$ARCHIVE" in
		*.zip)
			if command -v unzip >/dev/null 2>&1; then
				unzip -q -o "$ARCHIVE" -d "$WORK_DIR/extract"
			else
				zip_dest="$(win_path "$WORK_DIR/extract")"
				zip_src="$(win_path "$ARCHIVE")"
				if command -v pwsh >/dev/null 2>&1; then
					pwsh -NoProfile -Command "Expand-Archive -LiteralPath '$zip_src' -DestinationPath '$zip_dest' -Force"
				elif command -v powershell >/dev/null 2>&1; then
					powershell -NoProfile -Command "Expand-Archive -LiteralPath '$zip_src' -DestinationPath '$zip_dest' -Force"
				elif command -v tar >/dev/null 2>&1; then
					tar -xf "$ARCHIVE" -C "$WORK_DIR/extract"
				else
					die "cannot extract .zip: no unzip, no pwsh/powershell, and no zip-capable tar"
				fi
			fi
			;;
		*)
			tar -xzf "$ARCHIVE" -C "$WORK_DIR/extract"
			;;
	esac
}

# Extract $ARCHIVE (version $VER) and install under $INSTALL_ROOT/$VER.
extract_and_install() {
	extract_archive

	# -perm is unreliable for .exe on NTFS, so only apply it to POSIX builds.
	if [ "$ASSET_OS" = "windows" ]; then
		CANDIDATE="$(find "$WORK_DIR/extract" -type f -name "$BIN_NAME" 2>/dev/null | head -n 1)"
	else
		CANDIDATE="$(find "$WORK_DIR/extract" -type f -name "$BIN_NAME" -perm -u+x 2>/dev/null | head -n 1)"
	fi
	[ -n "$CANDIDATE" ] || die "archive does not contain an executable named $BIN_NAME"
	"$CANDIDATE" --version >/dev/null 2>&1 || die "extracted binary does not run"

	DEST="$INSTALL_ROOT/$VER"
	mkdir -p "$DEST" "$BIN_DIR"
	rm -f -- "$DEST/$BIN_NAME"
	cp "$CANDIDATE" "$DEST/$BIN_NAME"
	[ "$ASSET_OS" = "windows" ] || chmod +x "$DEST/$BIN_NAME"

	# A real symlink where the OS allows it; on MSYS/Cygwin a copy is the
	# portable choice (native symlinks need extra privileges or env flags).
	if [ "$ASSET_OS" = "windows" ]; then
		cp "$DEST/$BIN_NAME" "$BIN_LINK"
	else
		ln -sf "$DEST/$BIN_NAME" "$BIN_LINK"
	fi

	log "installed: $DEST/$BIN_NAME"
	log "linked:    $BIN_LINK"
	"$BIN_LINK" --version
}

# --- arguments -------------------------------------------------------------

while [ $# -gt 0 ]; do
	case "$1" in
		--repo)      [ $# -ge 2 ] || die "--repo needs a path"; WANT_REPO="$2"; shift 2 ;;
		--version)   [ $# -ge 2 ] || die "--version needs a tag"; WANT_VERSION="$2"; shift 2 ;;
		--platform)  [ $# -ge 2 ] || die "--platform needs a name"; WANT_PLATFORM="$2"; shift 2 ;;
		--from)      [ $# -ge 2 ] || die "--from needs a path"; FROM_PATH="$2"; shift 2 ;;
		--export)    [ $# -ge 2 ] || die "--export needs a directory"; EXPORT_DIR="$2"; shift 2 ;;
		--sha256)    [ $# -ge 2 ] || die "--sha256 needs a hash"; WANT_SHA256="$2"; shift 2 ;;
		--force)     FORCE=1; shift ;;
		-h|--help)   usage; exit 0 ;;
		*)           die "unknown option: $1 (try --help)" ;;
	esac
done

[ -n "$FROM_PATH" ] && [ -n "$EXPORT_DIR" ] && die "--from and --export are mutually exclusive"

if [ "$ASSET_OS" = "windows" ]; then
	# zip only, so tar is optional here; extraction also falls back to
	# PowerShell's Expand-Archive (present on every Windows 10+).
	command -v unzip >/dev/null 2>&1 ||
	command -v pwsh >/dev/null 2>&1 ||
	command -v powershell >/dev/null 2>&1 ||
	command -v tar >/dev/null 2>&1 ||
		die "missing a way to extract .zip: need unzip, pwsh/powershell, or tar"
else
	command -v tar >/dev/null 2>&1 || die "missing required command: tar"
fi

# --- release discovery (network only) --------------------------------------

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
		die "could not resolve the latest release tag (offline? use --from <archive>)"
}

# --- existing install fast path -------------------------------------------

# Deliberately skipped for --force, --version, --from and --export: each of
# those means "install or produce this specific thing", so a present binary
# must not short-circuit it.
if [ "$FORCE" -eq 0 ] && [ -z "$FROM_PATH" ] && [ -z "$WANT_VERSION" ] &&
   [ -z "$EXPORT_DIR" ] &&
   [ -x "$BIN_LINK" ] && "$BIN_LINK" --version >/dev/null 2>&1; then
	log "aoci already installed: $("$BIN_LINK" --version 2>/dev/null | head -n 1)"
	if [ -z "$WANT_REPO" ]; then
		log "use --force, --version <tag>, --from <archive>, or --export <dir> to change it."
		report_integration
		exit 0
	fi
	log "reusing the existing binary for --repo integration."
	SKIP_DOWNLOAD=1
fi

# --- install ----------------------------------------------------------------

if [ "$SKIP_DOWNLOAD" -eq 0 ]; then
	WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aoci-skill.XXXXXX")"

	if [ -n "$FROM_PATH" ]; then
		# ---- offline: no curl, no gh, no python3, no DNS ----
		[ -e "$FROM_PATH" ] || die "--from: no such path: $FROM_PATH"

		if [ -d "$FROM_PATH" ]; then
			ARCHIVE="$(find "$FROM_PATH" -maxdepth 1 -type f \
				-name "aoci_*_${ASSET_OS}_${ASSET_ARCH}.${ARCHIVE_EXT}" 2>/dev/null | head -n 1)"
			[ -n "$ARCHIVE" ] || die "--from: no aoci_*_${ASSET_OS}_${ASSET_ARCH}.${ARCHIVE_EXT} in $FROM_PATH
  (this host is ${ASSET_OS}/${ASSET_ARCH}; transfer the matching archive)"
			SUMS_FILE="$FROM_PATH/SHA256SUMS"
		else
			ARCHIVE="$FROM_PATH"
			SUMS_FILE="$(dirname "$FROM_PATH")/SHA256SUMS"
		fi

		ARCHIVE_NAME="$(basename "$ARCHIVE")"
		# aoci_<ver>_<os>_<arch>.<ext> -> <ver>
		EXT_RE="$(printf '%s' "$ARCHIVE_EXT" | sed 's/\./\\./g')"
		VER="$(printf '%s' "$ARCHIVE_NAME" | sed -e 's/^aoci_//' \
			-e "s/_${ASSET_OS}_${ASSET_ARCH}\.${EXT_RE}\$//")"
		[ -n "$VER" ] || die "--from: cannot derive a version from $ARCHIVE_NAME"

		if [ -n "$WANT_VERSION" ] && [ "${WANT_VERSION#v}" != "$VER" ]; then
			die "--version ${WANT_VERSION} does not match the archive version ${VER}"
		fi

		log "offline install: $ARCHIVE"
		log "version:         $VER"

		# Never skip verification silently: SHA256SUMS first, then --sha256.
		if [ -f "$SUMS_FILE" ]; then
			expected="$(awk -v n="$ARCHIVE_NAME" '$2 == n {print $1; exit}' "$SUMS_FILE")"
			[ -n "$expected" ] || die "$SUMS_FILE has no entry for $ARCHIVE_NAME"
		elif [ -n "$WANT_SHA256" ]; then
			expected="$WANT_SHA256"
		else
			die "--from: no SHA256SUMS beside the archive and no --sha256 given.
  Transfer SHA256SUMS with the archive, or pass --sha256 <hash>."
		fi
		verify_archive "$expected"
		extract_and_install
	else
		# ---- network path ----
		command -v curl >/dev/null 2>&1 || die "missing required command: curl"
		TAG="$(resolve_tag)"
		VER="${TAG#v}"
		ARCHIVE_NAME="aoci_${VER}_${ASSET_OS}_${ASSET_ARCH}.${ARCHIVE_EXT}"
		ARCHIVE="$WORK_DIR/$ARCHIVE_NAME"

		log "aoci release:  $TAG"
		log "asset:         $ARCHIVE_NAME"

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

		expected="$(awk -v n="$ARCHIVE_NAME" '$2 == n {print $1; exit}' "$WORK_DIR/SHA256SUMS")"
		[ -n "$expected" ] || die "SHA256SUMS has no entry for $ARCHIVE_NAME"
		verify_archive "$expected"
		extract_and_install

		if [ -n "$EXPORT_DIR" ]; then
			mkdir -p "$EXPORT_DIR"
			cp "$ARCHIVE" "$EXPORT_DIR/$ARCHIVE_NAME"
			cp "$WORK_DIR/SHA256SUMS" "$EXPORT_DIR/SHA256SUMS"
			log ""
			log "offline bundle written to: $EXPORT_DIR"
			log "  $ARCHIVE_NAME"
			log "  SHA256SUMS"
			log "Carry that directory to the offline machine, then run:"
			log "  sh install.sh --from $EXPORT_DIR"
		fi
	fi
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
