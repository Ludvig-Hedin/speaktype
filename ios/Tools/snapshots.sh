#!/bin/zsh
# Renders every Hum screen on the iPhone (DEBUG -uiSnapshots) and copies the PNGs here.
# Waits for the phone to be unlocked. Usage: Tools/snapshots.sh <out dir> [only,shot,names]
set -u
DEVICE=FDA23FE4-6D74-59CE-89D5-E93F1E084245
BUNDLE=com.ludvighedin.hum.ios
OUT=${1:-build/snapshots}
ONLY=${2:-}
mkdir -p "$OUT"
for attempt in {1..240}; do
  if [[ -n "$ONLY" ]]; then
    result=$(xcrun devicectl device process launch --device $DEVICE --terminate-existing \
      --environment-variables "{\"HUM_SNAPSHOT_ONLY\":\"$ONLY\"}" $BUNDLE -- -uiSnapshots 2>&1)
  else
    result=$(xcrun devicectl device process launch --device $DEVICE --terminate-existing $BUNDLE -- -uiSnapshots 2>&1)
  fi
  if echo "$result" | grep -q "Launched application"; then
    echo "launched (attempt $attempt)"
    break
  fi
  sleep 15
done
# Wait for the "done" marker, then copy the folder off.
for i in {1..60}; do
  sleep 5
  rm -rf "$OUT/.probe"
  if xcrun devicectl device copy from --device $DEVICE --domain-type appDataContainer --domain-identifier $BUNDLE \
      --source Documents/Snapshots/done --destination "$OUT/.probe" >/dev/null 2>&1; then
    xcrun devicectl device copy from --device $DEVICE --domain-type appDataContainer --domain-identifier $BUNDLE \
      --source Documents/Snapshots --destination "$OUT" >/dev/null 2>&1
    rm -rf "$OUT/.probe"
    echo "copied: $(ls "$OUT" | grep -c png) images"
    exit 0
  fi
done
echo "timed out"
exit 1
