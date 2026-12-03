#!/usr/bin/env bash
# Proves the lint leg of `make gate` can go red (MSGR-33 AC6): plant a force_cast under Sources/,
# run the SAME command the leg runs (no path argument — an explicit path bypasses `included:`),
# require the plant's own line to carry `(force_cast)`, remove the plant. Then the same for the
# MSGR-4.2-IOS `no_logging_of_secrets` custom rule: a `print(` planted under Sources/MsgrRegistration
# must be flagged. Then the MSGR-4.3-IOS `no_logging_in_storage` rule: a compilable `print(record)` planted under
# Sources/MsgrStorage must be flagged. Then the MSGR-4.4-IOS `no_logging_in_protocol` rule: a compilable `print(record)`
# planted under Sources/MsgrProtocol must be flagged. Then the MSGR-4.6-IOS `no_logging_in_conversation` rule: a compilable
# `print(body)` planted under Sources/MsgrConversationFeature must be flagged. Then the MSGR-4.7-IOS
# `no_logging_in_api` rule: a compilable `print(frame)` planted under Sources/MsgrAPI must be flagged. Then the
# MSGR-8.3-IOS `no_logging_in_calls` rule: a `print(sdp)` planted under Sources/MsgrCalls must be flagged. Then the
# MSGR-8.8-IOS `no_logging_in_call_history` rule: a `print(entry)` planted as Sources/MsgrAppShell/*CallHistory*.swift
# must be flagged. Then the MSGR-9.3-IOS `no_logging_of_recovery_key` rule: a `print(key)` planted as a BackupSetup
# file under Sources/MsgrSettingsFeature must be flagged. Then the MSGR-4.21-IOS `no_logging_in_notification_service`
# rule: a `print(text)` planted under Sources/MsgrNotificationService must be flagged. Then the MSGR-20.8-IOS
# `no_logging_in_message_sounds` rule: a `print(messageID)` planted as a MessageSounds file under Sources/MsgrAppShell
# must be flagged, and so must the same plant as a DeliveryModel file there (the incoming-message integration) and,
# MSGR-20.2-IOS, as a LiveConversationMessaging file there (the outgoing-message integration). Then the MSGR-28.4-IOS
# `no_logging_in_share_extension` rule: a `print(text)` planted under Sources/MsgrShareExtension must be flagged.
# Then the MSGR-4.32-IOS `notification_reason_log_only` rule, whose `included:` names one existing file: a `print(`
# and a foreign `\(` interpolation appended to Sources/MsgrNotificationService/NotificationBodyReasonLog.swift must
# each be flagged, and the file is restored byte for byte from a backup (also on any exit, via the trap).
# Skips (exit 0) without swiftlint,
# like the lint leg itself —
# a skipped step proves nothing and the output says so.
set -u
cd "$(dirname "$0")/.." || exit 2
if ! command -v swiftlint >/dev/null; then
  echo "skip: swiftlint not installed"
  exit 0
fi
plant=Sources/MsgrCore/LintSelftestPlant.swift
log_plant=Sources/MsgrRegistration/LintSelftestLogPlant.swift
storage_plant=Sources/MsgrStorage/LintSelftestStoragePlant.swift
protocol_plant=Sources/MsgrProtocol/LintSelftestProtocolPlant.swift
conversation_plant=Sources/MsgrConversationFeature/LintSelftestConversationPlant.swift
api_plant=Sources/MsgrAPI/LintSelftestAPIPlant.swift
calls_plant=Sources/MsgrCalls/LintSelftestCallsPlant.swift
history_plant=Sources/MsgrAppShell/LintSelftestCallHistoryPlant.swift
recovery_plant=Sources/MsgrSettingsFeature/BackupSetupLintSelftestPlant.swift
nse_plant=Sources/MsgrNotificationService/LintSelftestNotificationServicePlant.swift
sounds_plant=Sources/MsgrAppShell/MessageSoundsLintSelftestPlant.swift
delivery_sounds_plant=Sources/MsgrAppShell/DeliveryModelLintSelftestPlant.swift
outgoing_sounds_plant=Sources/MsgrAppShell/LiveConversationMessagingLintSelftestPlant.swift
share_plant=Sources/MsgrShareExtension/LintSelftestShareExtensionPlant.swift
reason_file=Sources/MsgrNotificationService/NotificationBodyReasonLog.swift
reason_backup=.build/lint-selftest-reason-backup.orig
for f in "$plant" "$log_plant" "$storage_plant" "$protocol_plant" "$conversation_plant" "$api_plant" "$calls_plant" \
  "$history_plant" "$recovery_plant" "$nse_plant" "$sounds_plant" "$delivery_sounds_plant" "$outgoing_sounds_plant" \
  "$share_plant" "$reason_backup"; do
  if [ -e "$f" ]; then
    echo "refusing: $f already exists"
    exit 2
  fi
done
if [ ! -f "$reason_file" ]; then
  echo "FAIL: $reason_file is missing, so notification_reason_log_only protects nothing"
  exit 1
fi
trap 'rm -f "$plant" "$log_plant" "$storage_plant" "$protocol_plant" "$conversation_plant" "$api_plant" "$calls_plant" "$history_plant" "$recovery_plant" "$nse_plant" "$sounds_plant" "$delivery_sounds_plant" "$outgoing_sounds_plant" "$share_plant"; if [ -e "$reason_backup" ]; then mv -f "$reason_backup" "$reason_file"; fi' EXIT
printf 'let lintSelftestPlant = 1 as Any as! Int\n' > "$plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$plant:" | grep -q '(force_cast)'; then
  echo "ok: swiftlint --strict rejects a force_cast under Sources/"
else
  echo "FAIL: swiftlint --strict did not flag force_cast in $plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$plant"
printf 'func lintSelftestLogPlant() {\n    print("x")\n}\n' > "$log_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$log_plant:" | grep -q '(no_logging_of_secrets)'; then
  echo "ok: swiftlint --strict rejects a print( under Sources/MsgrRegistration"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_of_secrets in $log_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$log_plant"
printf 'import Foundation\n\nfunc lintSelftestStoragePlant(_ record: Data) {\n    print(record)\n}\n' > "$storage_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$storage_plant:4:" | grep -q '(no_logging_in_storage)'; then
  echo "ok: swiftlint --strict rejects a print(record) under Sources/MsgrStorage"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_storage in $storage_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$storage_plant"
printf 'import Foundation\n\nfunc lintSelftestProtocolPlant(_ record: Data) {\n    print(record)\n}\n' > "$protocol_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$protocol_plant:4:" | grep -q '(no_logging_in_protocol)'; then
  echo "ok: swiftlint --strict rejects a print(record) under Sources/MsgrProtocol"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_protocol in $protocol_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$protocol_plant"
printf 'func lintSelftestConversationPlant(_ body: String) {\n    print(body)\n}\n' > "$conversation_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$conversation_plant:2:" | grep -q '(no_logging_in_conversation)'; then
  echo "ok: swiftlint --strict rejects a print(body) under Sources/MsgrConversationFeature"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_conversation in $conversation_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$conversation_plant"
printf 'func lintSelftestAPIPlant(_ frame: String) {\n    print(frame)\n}\n' > "$api_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$api_plant:2:" | grep -q '(no_logging_in_api)'; then
  echo "ok: swiftlint --strict rejects a print(frame) under Sources/MsgrAPI"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_api in $api_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$api_plant"
printf 'func lintSelftestCallsPlant(_ sdp: String) {\n    print(sdp)\n}\n' > "$calls_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$calls_plant:2:" | grep -q '(no_logging_in_calls)'; then
  echo "ok: swiftlint --strict rejects a print(sdp) under Sources/MsgrCalls"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_calls in $calls_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$calls_plant"
printf 'func lintSelftestCallHistoryPlant(_ entry: String) {\n    print(entry)\n}\n' > "$history_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$history_plant:2:" | grep -q '(no_logging_in_call_history)'; then
  echo "ok: swiftlint --strict rejects a print(entry) in Sources/MsgrAppShell's call history"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_call_history in $history_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$history_plant"
printf 'func lintSelftestRecoveryPlant(_ key: String) {\n    print(key)\n}\n' > "$recovery_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$recovery_plant:2:" | grep -q '(no_logging_of_recovery_key)'; then
  echo "ok: swiftlint --strict rejects a print(key) in the recovery-key setup"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_of_recovery_key in $recovery_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$recovery_plant"
printf 'func lintSelftestNotificationServicePlant(_ text: String) {\n    print(text)\n}\n' > "$nse_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$nse_plant:2:" | grep -q '(no_logging_in_notification_service)'; then
  echo "ok: swiftlint --strict rejects a print(text) in the Notification Service Extension"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_notification_service in $nse_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$nse_plant"
if [ -n "$(tail -c 1 "$reason_file")" ]; then
  echo "FAIL: $reason_file does not end with a newline, so the appended plant lines would not start their own lines"
  exit 1
fi
mkdir -p "$(dirname "$reason_backup")" || exit 2
cp "$reason_file" "$reason_backup" || exit 2
reason_lines=$(wc -l < "$reason_file")
reason_print_line=$((reason_lines + 1))
reason_interp_line=$((reason_lines + 2))
printf '%s\n' 'private func lintSelftestReasonPlant() { print("x") }' \
  'private let lintSelftestReasonPlantValue = "\(NotificationBodyReasonLog.subsystem)"' >> "$reason_file"
out=$(swiftlint lint --strict --quiet 2>&1)
mv -f "$reason_backup" "$reason_file"
if printf '%s\n' "$out" | grep -F "/$reason_file:$reason_print_line:" | grep -q '(notification_reason_log_only)'; then
  echo "ok: swiftlint --strict rejects a stray log call in NotificationBodyReasonLog.swift"
else
  echo "FAIL: swiftlint --strict did not flag notification_reason_log_only for a print( in $reason_file"
  printf '%s\n' "$out"
  exit 1
fi
if printf '%s\n' "$out" | grep -F "/$reason_file:$reason_interp_line:" | grep -q '(notification_reason_log_only)'; then
  echo "ok: swiftlint --strict rejects a foreign interpolation in NotificationBodyReasonLog.swift"
else
  echo "FAIL: swiftlint --strict did not flag notification_reason_log_only for a foreign interpolation in $reason_file"
  printf '%s\n' "$out"
  exit 1
fi
printf 'func lintSelftestShareExtensionPlant(_ text: String) {\n    print(text)\n}\n' > "$share_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$share_plant:2:" | grep -q '(no_logging_in_share_extension)'; then
  echo "ok: swiftlint --strict rejects a print(text) in the share extension"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_share_extension in $share_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$share_plant"
printf 'func lintSelftestMessageSoundsPlant(_ messageID: String) {\n    print(messageID)\n}\n' > "$sounds_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$sounds_plant:2:" | grep -q '(no_logging_in_message_sounds)'; then
  echo "ok: swiftlint --strict rejects a print(messageID) in the message cues"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_message_sounds in $sounds_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$sounds_plant"
printf 'func lintSelftestDeliverySoundsPlant(_ messageID: String) {\n    print(messageID)\n}\n' > "$delivery_sounds_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$delivery_sounds_plant:2:" | grep -q '(no_logging_in_message_sounds)'; then
  echo "ok: swiftlint --strict rejects a print(messageID) in the incoming-message integration"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_message_sounds in $delivery_sounds_plant"
  printf '%s\n' "$out"
  exit 1
fi
rm -f "$delivery_sounds_plant"
printf 'func lintSelftestOutgoingSoundsPlant(_ body: String) {\n    print(body)\n}\n' > "$outgoing_sounds_plant"
out=$(swiftlint lint --strict --quiet 2>&1)
if printf '%s\n' "$out" | grep -F "/$outgoing_sounds_plant:2:" | grep -q '(no_logging_in_message_sounds)'; then
  echo "ok: swiftlint --strict rejects a print(body) in the outgoing-message integration"
else
  echo "FAIL: swiftlint --strict did not flag no_logging_in_message_sounds in $outgoing_sounds_plant"
  printf '%s\n' "$out"
  exit 1
fi
