#!/usr/bin/env bash
# ==============================================================================
# Buildbox — Bump nix/pkgs/claude-desktop/source.json to Anthropic's newest .deb
# ==============================================================================
# Reads the signed-repo `Packages` index that `apt` itself uses
# (https://downloads.claude.ai/claude-desktop/apt/stable) for amd64 and arm64,
# picks the highest Version (the index is unsorted and keeps old releases), and
# rewrites version / filename / sha256. The SHA256 comes straight from the index,
# so no prefetch download is needed; `nix build .#claude-desktop` verifies it.
#
# Usage:
#   bash scripts/update-claude-desktop.sh           # update source.json in place
#   bash scripts/update-claude-desktop.sh --check   # exit 1 if an update exists
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SOURCE_JSON="${REPO_ROOT}/nix/pkgs/claude-desktop/source.json"

MODE="update"
case "${1:-}" in
    "") ;;
    --check) MODE="check" ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

for tool in curl jq awk sort; do
    command -v "$tool" >/dev/null 2>&1 || { echo "Missing required tool: $tool (run inside nix develop)" >&2; exit 2; }
done

REPO_URL="$(jq -r '.repo' "${SOURCE_JSON}")"
CURRENT="$(jq -r '.version' "${SOURCE_JSON}")"

# Print "version filename sha256" for the newest claude-desktop stanza of one arch.
latest_for_arch() {
    local deb_arch="$1"
    curl -fsSL "${REPO_URL}/dists/stable/main/binary-${deb_arch}/Packages" \
        | awk '
            /^Package:/  { pkg = $2 }
            /^Version:/  { ver = $2 }
            /^Filename:/ { file = $2 }
            /^SHA256:/   { sha = $2 }
            /^$/ { if (pkg == "claude-desktop" && ver != "") print ver, file, sha; pkg = ver = file = sha = "" }
            END  { if (pkg == "claude-desktop" && ver != "") print ver, file, sha }
        ' \
        | sort -V -k1,1 \
        | tail -n 1
}

read -r amd_ver amd_file amd_sha <<<"$(latest_for_arch amd64)"
read -r arm_ver arm_file arm_sha <<<"$(latest_for_arch arm64)"

if [ -z "${amd_ver:-}" ] || [ -z "${amd_sha:-}" ]; then
    echo "Could not parse the amd64 Packages index from ${REPO_URL}" >&2
    exit 1
fi
if [ "${amd_ver}" != "${arm_ver:-}" ]; then
    echo "⚠ amd64 (${amd_ver}) and arm64 (${arm_ver:-none}) differ; pinning arm64 at its own newest build." >&2
fi
if ! [[ "${amd_sha}" =~ ^[0-9a-f]{64}$ ]] || { [ -n "${arm_sha:-}" ] && ! [[ "${arm_sha}" =~ ^[0-9a-f]{64}$ ]]; }; then
    echo "Unexpected SHA256 format in Packages index; refusing to write." >&2
    exit 1
fi

if [ "${amd_ver}" = "${CURRENT}" ]; then
    echo "claude-desktop is current (${CURRENT})."
    exit 0
fi

echo "claude-desktop: ${CURRENT} -> ${amd_ver}"
if [ "${MODE}" = "check" ]; then
    exit 1
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
jq --arg v "${amd_ver}" \
   --arg af "${amd_file}" --arg as "${amd_sha}" \
   --arg rf "${arm_file:-}" --arg rs "${arm_sha:-}" '
    .version = $v
    | .systems["x86_64-linux"] = { filename: $af, sha256: $as }
    | if $rf != "" then .systems["aarch64-linux"] = { filename: $rf, sha256: $rs } else . end
' "${SOURCE_JSON}" > "$tmp"
mv "$tmp" "${SOURCE_JSON}"
trap - EXIT
echo "Updated ${SOURCE_JSON#"${REPO_ROOT}/"}. Next: nix build .#claude-desktop && nix profile upgrade claude-desktop"
