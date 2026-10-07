#!/usr/bin/env bash
# PostToolUse Write|Edit: format the edited .swift file in place with the repo's .swiftformat.
# Synchronous on purpose: an async formatter races the next Edit's old_string match.
# Formatting is advisory, so every failure path exits 0 (never blocks the edit).
command -v swiftformat >/dev/null 2>&1 || exit 0
f=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("file_path",""))' 2>/dev/null) || exit 0
case "$f" in
  *.swift) [ -f "$f" ] && swiftformat --quiet "$f" >/dev/null 2>&1 ;;
esac
exit 0
