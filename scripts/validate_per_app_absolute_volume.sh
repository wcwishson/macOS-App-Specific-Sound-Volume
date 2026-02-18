#!/usr/bin/env bash
set -euo pipefail

APP_PATH="${1:-}"
SETTINGS_PATH="$HOME/Library/Application Support/SoundMaster/settings.json"
DIAGNOSTICS_PATH="$HOME/Library/Application Support/SoundMaster/diagnostics.log"
TEST_AUDIO_PATH="/tmp/soundmaster_validation_tone.aiff"
TEST_BUNDLE_ID="com.apple.QuickTimePlayerX"
TEST_APP_NAME="QuickTime Player"
MASTER_LEVEL="0.20"
BASELINE_LEVEL="0.20"
BOOST_LEVEL="0.80"
CALLBACK_MARKER="callbacks=50"

if [[ -z "$APP_PATH" ]]; then
  APP_PATH="$(ls -td "$HOME"/Library/Developer/Xcode/DerivedData/SoundMaster-*/Build/Products/Debug/SoundMaster.app 2>/dev/null | head -n 1 || true)"
fi

if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
  echo "ERROR: SoundMaster.app not found. Pass app path as the first argument."
  exit 1
fi

for cmd in jq rg osascript say awk; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Missing required command: $cmd"
    exit 1
  fi
done

if [[ ! -f "$SETTINGS_PATH" ]]; then
  echo "ERROR: Settings file not found at $SETTINGS_PATH"
  exit 1
fi

BACKUP_SETTINGS="$(mktemp)"
cp "$SETTINGS_PATH" "$BACKUP_SETTINGS"

cleanup() {
  set +e
  pkill -x SoundMaster >/dev/null 2>&1 || true
  pkill -x "QuickTime Player" >/dev/null 2>&1 || true
  cp "$BACKUP_SETTINGS" "$SETTINGS_PATH"
  rm -f "$BACKUP_SETTINGS"
}
trap cleanup EXIT

write_test_policy() {
  local custom_level="$1"
  local device_uid
  device_uid="$(jq -r '.deviceProfiles | keys[0] // empty' "$SETTINGS_PATH")"
  if [[ -z "$device_uid" ]]; then
    echo "ERROR: No output device profile found in settings."
    exit 1
  fi

  local tmp_json
  tmp_json="$(mktemp)"
  jq \
    --arg device "$device_uid" \
    --arg bundle "$TEST_BUNDLE_ID" \
    --arg app_name "$TEST_APP_NAME" \
    --argjson master "$MASTER_LEVEL" \
    --argjson custom "$custom_level" \
    '
      .deviceProfiles[$device].masterVolume = $master
      | .deviceProfiles[$device].rules[$bundle] = {
          "id": $bundle,
          "appName": $app_name,
          "mode": "custom",
          "customLevel": $custom,
          "isMuted": false,
          "updatedAt": now
        }
    ' "$SETTINGS_PATH" > "$tmp_json"
  mv "$tmp_json" "$SETTINGS_PATH"
}

extract_metric() {
  local line="$1"
  local key="$2"
  sed -E "s/.*${key}=([0-9.]+).*/\\1/" <<<"$line"
}

run_case() {
  local label="$1"
  local custom_level="$2"
  local expect_tap="$3"

  pkill -x SoundMaster >/dev/null 2>&1 || true
  pkill -x "QuickTime Player" >/dev/null 2>&1 || true
  sleep 1

  write_test_policy "$custom_level"
  rm -f "$DIAGNOSTICS_PATH"

  osascript <<'APPLESCRIPT'
tell application "QuickTime Player"
    activate
    open POSIX file "/tmp/soundmaster_validation_tone.aiff"
    delay 0.8
    tell front document to play
end tell
APPLESCRIPT

  open "$APP_PATH"
  sleep 7

  local create_line
  create_line="$(rg "Creating tap for ${TEST_BUNDLE_ID}" "$DIAGNOSTICS_PATH" | tail -n 1 || true)"
  
  if [[ "$expect_tap" == "no" ]]; then
    if [[ -n "$create_line" ]]; then
      echo "ERROR: Unexpected tap creation for $label case."
      exit 1
    fi
    echo "$label tap=absent"
    return
  fi
  
  if [[ -z "$create_line" ]]; then
    echo "ERROR: Expected tap creation for $label case but none found."
    exit 1
  fi
  
  local line
  line="$(
    rg "RMS monitor for ${TEST_BUNDLE_ID}" "$DIAGNOSTICS_PATH" \
      | awk '
          {
            if (match($0, /latestInputRMS=[0-9.]+/)) {
              token = substr($0, RSTART, RLENGTH)
              split(token, parts, "=")
              v = parts[2] + 0.0
              if (v > max) {
                max = v
                best = $0
              }
            }
          }
          END {
            if (best != "") {
              print best
            }
          }
        '
  )"
  if [[ -z "$line" ]]; then
    echo "ERROR: No RMS monitor line found for $label case."
    exit 1
  fi

  local input_rms output_rms ratio
  input_rms="$(extract_metric "$line" "latestInputRMS")"
  output_rms="$(extract_metric "$line" "latestOutputPostRMS")"
  ratio="$(awk -v input_v="$input_rms" -v output_v="$output_rms" 'BEGIN { if (input_v <= 0.000001) { print "nan" } else { printf "%.6f", output_v / input_v } }')"
  local limiter_events
  limiter_events="$(rg -c "Limiting gain for ${TEST_BUNDLE_ID}" "$DIAGNOSTICS_PATH" || echo 0)"

  echo "$label tap=present input=$input_rms output=$output_rms ratio=$ratio limiter_events=$limiter_events"
}

say -o "$TEST_AUDIO_PATH" "Sound master automated validation phrase. This phrase repeats. Sound master automated validation phrase. This phrase repeats."

baseline_result="$(run_case "baseline" "$BASELINE_LEVEL" "no")"
boost_result="$(run_case "boost" "$BOOST_LEVEL" "yes")"

echo "$baseline_result"
echo "$boost_result"

boost_ratio="$(awk -F'ratio=' '{print $2}' <<<"$boost_result" | awk '{print $1}')"

if [[ "$boost_ratio" == "nan" ]]; then
  echo "FAIL: RMS ratio could not be computed."
  exit 1
fi

boost_ok="$(awk -v r="$boost_ratio" 'BEGIN { if (r > 1.20) print "yes"; else print "no"; }')"
baseline_ok="$(grep -q "tap=absent" <<<"$baseline_result" && echo "yes" || echo "no")"

if [[ "$baseline_ok" == "yes" && "$boost_ok" == "yes" ]]; then
  echo "PASS: Delink-at-master keeps native path, and boosted custom volume remains active."
  echo "Expected baseline tap absence (custom == master), and boost ratio >1.2 (custom > master, limiter-protected)."
  exit 0
fi

echo "FAIL: Unexpected validation outcome. baseline_result='$baseline_result' boost_result='$boost_result'"
echo "Hint: Check $DIAGNOSTICS_PATH for RMS monitor lines."
exit 1
