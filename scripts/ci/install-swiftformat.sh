#!/usr/bin/env bash
# ONE SwiftFormat version for the local gate and hosted CI. `brew install swiftformat` floats: the nightly of
# 2026-10-30 picked up 0.64.3 and rejected source that 0.64.0 had accepted the night before. The pinned release
# archive is checksum-verified before anything replaces the previous tool; a cached binary of the pinned
# version is reused without a download.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
version=0.64.4
archive_sha=bb42fbfb0b9d5f1b8b83db3147087220ea414916fce8c5cf71abaea5ad5a3175
tool_dir="$repo_root/.build/tools"
tool="$tool_dir/swiftformat"
if [[ -x "$tool" ]] && [[ "$("$tool" --version)" == "$version" ]]; then
    exit 0
fi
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
mv -f "$staging/swiftformat" "$tool"
echo "Verified SwiftFormat $actual_version at $tool" >&2
