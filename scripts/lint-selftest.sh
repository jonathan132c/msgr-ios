#!/usr/bin/env bash
# Proves the lint leg of `make gate` can go red (MSGR-33 AC6): plant a force_cast under Sources/,
# run the SAME command the leg runs (no path argument — an explicit path bypasses `included:`),
# require the plant's own line to carry `(force_cast)`, remove the plant. Skips (exit 0) without
# swiftlint, like the lint leg itself — a skipped step proves nothing and the output says so.
set -u
cd "$(dirname "$0")/.." || exit 2
if ! command -v swiftlint >/dev/null; then
  echo "skip: swiftlint not installed"
  exit 0
fi
plant=Sources/MsgrCore/LintSelftestPlant.swift
if [ -e "$plant" ]; then
  echo "refusing: $plant already exists"
  exit 2
fi
trap 'rm -f "$plant"' EXIT
printf 'let lintSelftestPlant = 1 as Any as! Int\n' > "$plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$plant:" | grep -q '(force_cast)'; then
  echo "ok: swiftlint --strict rejects a force_cast under Sources/"
else
  echo "FAIL: swiftlint --strict did not flag force_cast in $plant"
  printf '%s\n' "$out"
  exit 1
fi
