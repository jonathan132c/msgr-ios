#!/usr/bin/env bash
# MSGR-2.15-IOS AC1 + AC2: the driven two-client profile-picture proof against a local relay. Boots a throwaway
# Postgres (docker), msgr-server from its own checkout (compiled into .build/, never into that repo) and a TLS
# S3-compatible object store that verifies every presigned signature; runs LiveProfileAvatarTwoClientTests; writes
# docs/evidence/msgr-2-15-ios/two-client/. Exit 0 only when every step passed. Needs docker, node 22, openssl, swift.
#
#   bash scripts/profile-avatar-evidence.sh        # MSGR_SERVER_REPO=/path/to/msgr-server to override the checkout
set -euo pipefail
exec python3 "$(dirname "$0")/profile_avatar_evidence.py" "$@"
