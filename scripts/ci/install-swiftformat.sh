#!/usr/bin/env bash
# One formatter version for local gates and hosted CI; verify before replacing tools.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
version=0.64.0
archive_sha=95ea62625d0b898a7af870293311ae6f09e4a3147ecd900593687e4b9ab2fd98
tool_dir="$repo_root/.build/tools"
mkdir -p "$tool_dir"
staging="$(mktemp -d "$tool_dir/.swiftformat.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
curl --fail --location --retry 3 --connect-timeout 20 --max-time 120 --silent --show-error \
    "https://github.com/nicklockwood/SwiftFormat/releases/download/$version/swiftformat.zip" \
    --output "$staging/swiftformat.zip"
printf '%s  %s\n' "$archive_sha" "$staging/swiftformat.zip" | shasum -a 256 --check >&2
unzip -p "$staging/swiftformat.zip" swiftformat > "$staging/swiftformat"
chmod 755 "$staging/swiftformat"
actual_version="$("$staging/swiftformat" --version)"
if [[ "$actual_version" != "$version" ]]; then
    echo "SwiftFormat version mismatch: expected $version, got $actual_version" >&2
    exit 1
fi
mv -f "$staging/swiftformat" "$tool_dir/swiftformat"
if [[ -n "${GITHUB_PATH:-}" ]]; then
    printf '%s\n' "$tool_dir" >> "$GITHUB_PATH"
fi
echo "Verified SwiftFormat $actual_version at $tool_dir/swiftformat" >&2
