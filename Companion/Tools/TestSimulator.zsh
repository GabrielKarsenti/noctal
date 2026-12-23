#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
device="${1:?Pass the UDID of an isolated, booted iPhone simulator with an Insomnia debug build}"
app=local.noctal.phone
docs="$(xcrun simctl get_app_container "$device" "$app" data)/Documents"
[[ -d "$docs" && "$docs" == */Library/Developer/CoreSimulator/Devices/*/data/Containers/Data/Application/*/Documents ]]
xcrun simctl terminate "$device" "$app" 2>/dev/null || true
work=$(mktemp -d "${TMPDIR:-/tmp}/insomnia-test.XXXXXX")
export INSOMNIA_HOME="$work"
export INSOMNIA_SIM_CHECK_DIR="$docs"
[[ ! -e "$docs/temporary-test.json" && ! -e "$docs/transport-ok.txt" ]]
filter=PhoneMonitorTests.testOptionalLiveSimulator
args=(--insomnia-transport-test)
if [[ "${2:-}" == relay ]]; then export INSOMNIA_SIM_RELAY=1; fi
if [[ "${2:-}" == controls || "${2:-}" == relay ]]; then
    export INSOMNIA_SIM_CONTROLS=1
    filter=PhoneMonitorTests.testOptionalSimulatorControls
    args+=(--insomnia-control-test)
fi
nice -n 15 swift test --jobs 4 --scratch-path "${INSOMNIA_SCRATCH:-.build}" --filter "$filter" &
testpid=$!
for attempt in {1..1200}; do
    if [[ -s "$docs/temporary-test.json" ]]; then
        xcrun simctl launch --terminate-running-process "$device" "$app" "${args[@]}"
        break
    fi
    if ! kill -0 "$testpid" 2>/dev/null; then break; fi
    sleep 0.1
done
wait "$testpid"
xcrun simctl terminate "$device" "$app" 2>/dev/null || true
rmdir "$work" 2>/dev/null || true
