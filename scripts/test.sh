#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo 'Usage: bash scripts/test.sh [--platform mac|ios] [--type ui|snapshot|performance] [--clean]'
}

platform=both
type=all
clean=false
while (( $# )); do
  case "$1" in
    --platform|--type)
      (( $# >= 2 )) || { usage >&2; exit 64; }
      if [[ $1 == --platform ]]; then platform=$2; else type=$2; fi
      shift 2 ;;
    --clean) clean=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 64 ;;
  esac
done
case "$platform" in
  mac) platforms=(macOS) ;;
  ios) platforms=(iOS) ;;
  both) platforms=(macOS iOS) ;;
  *) usage >&2; exit 64 ;;
esac
case "$type" in
  all) suite='' ;;
  ui) suite=/UITests ;;
  snapshot) suite=/SnapshotTests ;;
  performance) suite=/PerformanceTests ;;
  *) usage >&2; exit 64 ;;
esac

simulator() {
  local model=com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro
  local runtime=com.apple.CoreSimulator.SimRuntime.iOS-26-5
  local id
  id=$(xcrun simctl list devices available -j | /usr/bin/jq -r --arg runtime "$runtime" --arg model "$model" '
    .devices[$runtime][]? | select(.name == "Rede Tests" and .deviceTypeIdentifier == $model) | .udid')
  if [[ $id == *$'\n'* ]]; then
    echo 'Multiple Rede Tests simulators match. Keep one iPhone 17 Pro on iOS 26.5.' >&2
    return 1
  elif [[ -z $id && $clean == false ]]; then
    xcrun simctl create 'Rede Tests' "$model" "$runtime"
  else
    echo "$id"
  fi
}

report() {
  local bundle="$out/Results.xcresult"
  if ! xcrun xcresulttool get test-results summary --path "$bundle" > "$out/summary.json" 2>>"$out/build.log"; then
    /usr/bin/jq -n --arg platform "$os" --arg type "$type" \
      '{platform: $platform, type: $type, result: "Build or runner error", log: "build.log"}' > "$out/report.json"
    tail -30 "$out/build.log" >&2
    return
  fi
  xcrun xcresulttool get build-results --path "$bundle" > "$out/build.json"
  xcrun xcresulttool get test-results tests --path "$bundle" > "$out/tests.json"
  xcrun xcresulttool get test-results metrics --path "$bundle" > "$out/metrics.json"
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$out/screenshots" >/dev/null
  mkdir -p "$out/diffs"
  while IFS= read -r file; do
    ln "$out/screenshots/$file" "$out/diffs/$file"
  done < <(/usr/bin/jq -r '.[].attachments[] | select(.suggestedHumanReadableName | contains(".difference")) | .exportedFileName' "$out/screenshots/manifest.json")
  /usr/bin/jq --arg platform "$os" --arg type "$type" --argjson status "$status" \
    --slurpfile build "$out/build.json" --slurpfile tests "$out/tests.json" \
    --slurpfile metrics "$out/metrics.json" --slurpfile files "$out/screenshots/manifest.json" '
    {platform: $platform, type: $type, result, exitCode: $status, environment: .environmentDescription,
     buildErrors: $build[0].errors, log: "build.log",
     device: .devicesAndConfigurations[0].device, duration: (.finishTime - .startTime),
     passed: .passedTests, failed: .failedTests, skipped: .skippedTests,
     tests: [$tests[0] | .. | objects | select(.nodeType == "Test Case") |
       {test: .nodeIdentifier, result, seconds: .durationInSeconds}],
     failures: [.testFailures[] | {test: .testIdentifierString, message: .failureText}],
     attachments: [$files[0][] | .testIdentifier as $test | .attachments[] |
       {test: $test, name: .suggestedHumanReadableName,
        path: ((if .suggestedHumanReadableName | contains(".difference") then "diffs/" else "screenshots/" end) + .exportedFileName)}],
     metrics: [$metrics[0][] | .testIdentifier as $test | .testRuns[].metrics[] |
       {test: $test, name: .displayName, unit: .unitOfMeasurement, samples: .measurements,
        mean: (.measurements | add / length)}]}' "$out/summary.json" > "$out/report.json"
}

failed=0
for os in "${platforms[@]}"; do
  out="build/tests/$os"
  if [[ $os == macOS ]]; then
    scheme=Rede
    target=RedeMacUITests
    destination="platform=macOS,arch=$(uname -m)"
    signing=()
  else
    scheme='Rede iOS'
    target=RedeIOSUITests
    id=$(simulator)
    destination="platform=iOS Simulator,id=$id"
    signing=(CODE_SIGNING_ALLOWED=NO)
  fi

  rm -rf "$out"
  if $clean; then
    if [[ $os == macOS ]]; then
      rm -rf "$(getconf DARWIN_USER_TEMP_DIR)Rede-Tests"
    elif [[ -n $id ]]; then
      xcrun simctl bootstatus "$id" -b >/dev/null
      if container=$(xcrun simctl get_app_container "$id" dev.qyang.Rede.testing data 2>/dev/null); then
        rm -rf "${container:?}/tmp/Rede-Tests"
      fi
    fi
    continue
  fi

  mkdir -p "$out"
  echo "Running $os $type → $out/report.json"
  if [[ $os == iOS ]]; then
    xcrun simctl bootstatus "$id" -b >/dev/null
    xcrun simctl status_bar "$id" override --time '9:41' --batteryLevel 100 --wifiBars 3 --cellularBars 4
    xcrun simctl ui "$id" appearance light
  fi
  status=0
  xcodebuild test -project Rede.xcodeproj -scheme "$scheme" -configuration Testing \
    ${signing[@]+"${signing[@]}"} -disableAutomaticPackageResolution \
    -destination "$destination" -derivedDataPath build/Testing -parallel-testing-enabled NO \
    -only-testing:"$target$suite" -resultBundlePath "$out/Results.xcresult" \
    >"$out/build.log" 2>&1 || status=$?
  report
  /usr/bin/jq 'del(.tests, .attachments, .metrics)' "$out/report.json"
  if ! /usr/bin/jq -e '.result == "Passed" and .exitCode == 0 and .passed > 0 and .skipped == 0' "$out/report.json" >/dev/null; then
    failed=1
  fi
done
exit "$failed"
