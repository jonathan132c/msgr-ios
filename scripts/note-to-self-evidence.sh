#!/usr/bin/env bash
# MSGR-4.23-IOS AC1: Note to Self on a simulator against a LOCAL relay. Boots a throwaway Postgres (docker) and
# msgr-server from its own checkout (compiled into .build/, never into that repo) on 127.0.0.1, fronts it with TLS the
# simulator trusts (a self-signed CA installed with `xcrun simctl keychain add-root-cert`), builds the app with
# MSGR_BASE_URL pointing at it and runs ONLY NoteToSelfLiveUITests: register, onboard, send into Note to Self, Sent
# status, relaunch, chat-list preview. Writes docs/evidence/msgr-4-23-ios/. Exit 0 only when every step passed.
# Needs docker, node 22, openssl, xcodegen, xcodebuild and the iPhone 15 / iOS 17.5 simulator (override SIMULATOR /
# IOS_VERSION like `make uitest`).
#
#   bash scripts/note-to-self-evidence.sh        # MSGR_SERVER_REPO=/path/to/msgr-server to override the checkout
set -euo pipefail
exec python3 "$(dirname "$0")/note_to_self_evidence.py" "$@"
