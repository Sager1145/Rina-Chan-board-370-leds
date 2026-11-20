#!/usr/bin/env bash
# Runs the iPhone menu walker (ios/RinaBoardUITests/MenuWalkUITests.swift) on a
# temporary iPhone 17 simulator against the five local board emulators, and
# leaves numbered PNGs plus index.md in the output directory.
#
# Usage: tools/run_menu_walk.sh [output-dir]
#   output-dir   default: $TMPDIR/rina-menu-walk/iphone
# Env:
#   RINA_WALK_DD     derived data (default: $TMPDIR/rina-menu-walk/dd; keep it outside ~/Documents)
#   RINA_WALK_TEST   one test, e.g. MenuWalkUITests/test2_OneBoard (default: the whole walk)
#   WALK_TREE=1      also save the accessibility tree per step under trees/
#
# The emulators are started (and stopped afterwards) only if ports
# 15370-15374 are free; otherwise the running set is used and left alone.
# The simulator is created for the run and deleted afterwards.
set -uo pipefail
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BASE=${TMPDIR:-/tmp}/rina-menu-walk
OUT=${1:-$BASE/iphone}
DD=${RINA_WALK_DD:-$BASE/dd}
TEST=${RINA_WALK_TEST:-MenuWalkUITests}
mkdir -p "$OUT" "$BASE"

emulators=""
if ! lsof -nP -iTCP:15370 -sTCP:LISTEN >/dev/null 2>&1; then
    python3 "$ROOT/tools/run_simulator_group_boards.py" >"$BASE/emulators.log" 2>&1 &
    emulators=$!
    for _ in $(seq 1 50); do lsof -nP -iTCP:15374 -sTCP:LISTEN >/dev/null 2>&1 && break; sleep 0.2; done
fi
udid=$(xcrun simctl create "menu-walk-$$" com.apple.CoreSimulator.SimDeviceType.iPhone-17) || exit 1
cleanup() {
    xcrun simctl shutdown "$udid" >/dev/null 2>&1
    xcrun simctl delete "$udid" >/dev/null 2>&1
    [ -n "$emulators" ] && kill "$emulators" 2>/dev/null
}
trap cleanup EXIT
xcrun simctl boot "$udid"
# Wait until the device has finished booting: a runner started earlier stalls.
xcrun simctl bootstatus "$udid" -b >/dev/null

# On a freshly created simulator the runner sometimes stalls before the
# first test ("crashed while preparing to run tests"); that attempt is retried once.
for attempt in 1 2; do
    rm -rf "$BASE/walk.xcresult"
    TEST_RUNNER_WALK_DIR="$OUT" TEST_RUNNER_WALK_TREE="${WALK_TREE:-0}" \
    xcodebuild test -project "$ROOT/ios/RinaBoard.xcodeproj" -scheme RinaBoard \
        -destination "platform=iOS Simulator,id=$udid" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO \
        'EXCLUDED_SOURCE_FILE_NAMES="* 2.swift"' -resultBundlePath "$BASE/walk.xcresult" \
        -only-testing:"RinaBoardUITests/$TEST" >"$BASE/walk.log" 2>&1
    status=$?
    [ $status -eq 0 ] && break
    grep -q "crashed while preparing to run tests" "$BASE/walk.log" || break
    echo "runner stalled before the first test; retrying"
done
grep -E "error:|Test Case .*(passed|failed)|Executed" "$BASE/walk.log" | tail -8
echo "PNGs: $(ls "$OUT"/*.png 2>/dev/null | wc -l | tr -d ' ')  index: $OUT/index.md  log: $BASE/walk.log"
exit $status
