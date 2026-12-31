#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

PROJECT="Rede.xcodeproj"
STATE_FILE="build/.dev-targets"
DERIVED_ROOT="build/DerivedData"

usage() {
  cat <<'EOF'
Usage:
  bash scripts/dev.sh run [--logs [--all] [--filter <category>]] [--pick] [--config <Debug|Release>]
  bash scripts/dev.sh build [--pick] [--config <Debug|Release>]
  bash scripts/dev.sh target [select]
  bash scripts/dev.sh clean
EOF
}

list_targets() {
  python3 - <<'PY'
import json
import os
import re
import subprocess
import tempfile

print("macos\tRede\tmacos\tMy Mac")

with tempfile.NamedTemporaryFile(suffix=".json", delete=False) as f:
    devicectl_path = f.name

try:
    proc = subprocess.run(
        ["xcrun", "devicectl", "list", "devices", "--json-output", devicectl_path],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if proc.returncode == 0:
        data = json.load(open(devicectl_path, encoding="utf-8"))
        devices = []
        for d in data.get("result", {}).get("devices", []):
            hp = d.get("hardwareProperties", {})
            if hp.get("reality") != "physical":
                continue
            if hp.get("platform") not in ("iOS", "iPadOS"):
                continue
            udid = hp.get("udid")
            if not udid:
                continue
            dp = d.get("deviceProperties", {})
            cp = d.get("connectionProperties", {})
            name = dp.get("name") or hp.get("marketingName") or udid
            product = hp.get("marketingName") or ""
            os_ver = dp.get("osVersionNumber") or ""
            state = cp.get("tunnelState") or "unknown"
            rank = 0 if state in ("connected", "available") else 1
            parts = [name]
            if product and product != name:
                parts.append(product)
            label = " · ".join(parts)
            if os_ver:
                label += f" (iOS {os_ver})"
            label += f" [{state}]"
            devices.append((rank, name.lower(), udid, label))
        for _, _, udid, label in sorted(devices):
            print(f"device\tRede iOS\t{udid}\t{label}")
finally:
    if os.path.exists(devicectl_path):
        os.unlink(devicectl_path)

sim_out = subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "-j"],
    encoding="utf-8",
)
sim_data = json.loads(sim_out)
sims = []
for runtime, items in sim_data.get("devices", {}).items():
    m = re.search(r"SimRuntime\.([A-Za-z]+)-([\d-]+)$", runtime)
    if not m or m.group(1) != "iOS":
        continue
    rt_label = f"{m.group(1)} {m.group(2).replace('-', '.')}"
    for item in items:
        if not item.get("isAvailable", True):
            continue
        udid = item["udid"]
        name = item["name"]
        state = item.get("state", "")
        rank = 0 if state == "Booted" else 1
        label = f"{name} ({rt_label})"
        if state == "Booted":
            label += " [Booted]"
        sims.append((rank, name.lower(), udid, label))

for _, _, udid, label in sorted(sims):
    print(f"simulator\tRede iOS\t{udid}\t{label}")
PY
}

pick_targets() {
  list_targets | fzf \
    --multi \
    --height=~50% \
    --layout=reverse \
    --border \
    --delimiter=$'\t' \
    --with-nth=1,4 \
    --prompt="Target > " \
    --header="Tab: multi-select · Enter: confirm"
}

save_targets() {
  local selected=$1
  mkdir -p "$(dirname "$STATE_FILE")"
  printf '%s\n' "$selected" > "$STATE_FILE"
}

print_targets() {
  local content=$1
  printf '  %-9s  %-10s  %s\n' "KIND" "SCHEME" "DESTINATION"
  printf '  %-9s  %-10s  %s\n' "---------" "----------" "-----------"
  while IFS=$'\t' read -r kind scheme dest_id label; do
    [[ -n $kind ]] || continue
    printf '  %-9s  %-10s  %s\n' "$kind" "$scheme" "$label"
  done <<< "$content"
}

resolve_targets() {
  local pick=$1
  local selected=""
  if $pick || [[ ! -s $STATE_FILE ]]; then
    selected=$(pick_targets) || { echo "Selection cancelled." >&2; exit 1; }
    [[ -n $selected ]] || { echo "No target selected." >&2; exit 1; }
    if ! $pick; then
      save_targets "$selected"
    fi
  else
    selected=$(cat "$STATE_FILE")
  fi
  printf '%s\n' "$selected"
}

destination_for() {
  local kind=$1
  local dest_id=$2
  case $kind in
    macos) echo "platform=macOS" ;;
    simulator) echo "platform=iOS Simulator,id=$dest_id" ;;
    device) echo "platform=iOS,id=$dest_id" ;;
    *) echo "Unknown target kind: $kind" >&2; exit 1 ;;
  esac
}

run_xcodebuild() {
  local kind=$1
  local scheme=$2
  local dest_id=$3
  local config=$4
  local destination
  destination=$(destination_for "$kind" "$dest_id")
  local derived="$DERIVED_ROOT/$dest_id"

  local cmd=(
    xcodebuild
    -project "$PROJECT"
    -scheme "$scheme"
    -configuration "$config"
    -destination "$destination"
    -derivedDataPath "$derived"
  )
  if [[ $kind == device ]]; then
    cmd+=(-allowProvisioningUpdates)
  fi
  cmd+=(build)

  if command -v xcbeautify >/dev/null 2>&1; then
    "${cmd[@]}" 2>&1 | xcbeautify
  else
    "${cmd[@]}"
  fi
}

format_ndjson_logs() {
  local filter=${1:-}
  python3 -u -c '
import json
import sys

needle = sys.argv[1].lower() if len(sys.argv) > 1 else ""
use_color = sys.stdout.isatty()

DIM = "\033[2m" if use_color else ""
CYAN = "\033[36m" if use_color else ""
GREEN = "\033[32m" if use_color else ""
RED = "\033[1;31m" if use_color else ""
YELLOW = "\033[33m" if use_color else ""
RESET = "\033[0m" if use_color else ""

LEVEL_STYLE = {
    "Debug": ("DEBUG", DIM),
    "Info": ("INFO ", GREEN),
    "Default": ("INFO ", GREEN),
    "Error": ("ERROR", RED),
    "Fault": ("FAULT", RED),
}

INDENT = " " * 36

for raw in sys.stdin:
    line = raw.strip()
    if not line.startswith("{"):
        continue
    try:
        ev = json.loads(line)
    except json.JSONDecodeError:
        continue
    if ev.get("eventType") != "logEvent":
        continue

    cat = ev.get("category") or ev.get("subsystem") or "App"
    msg = ev.get("eventMessage") or ""
    if needle and needle not in cat.lower() and needle not in msg.lower():
        continue

    ts = ev.get("timestamp") or ""
    time_part = ts[11:23] if len(ts) >= 23 else ts
    lvl_name, lvl_color = LEVEL_STYLE.get(ev.get("messageType", "Default"), ("INFO ", YELLOW))

    lines = msg.splitlines() or [""]
    head = f"{DIM}{time_part:<12}{RESET} {lvl_color}{lvl_name}{RESET} {CYAN}[{cat:<14}]{RESET} {lines[0]}"
    print(head, flush=True)
    for cont in lines[1:]:
        print(f"{INDENT}{cont}", flush=True)
' "$filter"
}

format_console_logs() {
  local filter=${1:-}
  python3 -u -c '
import re
import sys

needle = sys.argv[1].lower() if len(sys.argv) > 1 else ""
use_color = sys.stdout.isatty()

DIM = "\033[2m" if use_color else ""
CYAN = "\033[36m" if use_color else ""
RED = "\033[1;31m" if use_color else ""
RESET = "\033[0m" if use_color else ""

PATTERN = re.compile(
    r"^\d{4}-\d{2}-\d{2}\s+(\d{2}:\d{2}:\d{2}\.\d{3})\d*[+-]\d{4}\s+\S+\[\d+:\d+\]\s+(?:\[([^\]]+)\]\s+)?(.*)$"
)

for raw in sys.stdin:
    line = raw.rstrip("\r\n")
    if needle and needle not in line.lower():
        continue
    m = PATTERN.match(line)
    if m:
        time_part, cat, msg = m.groups()
        cat_text = f"{CYAN}[{cat:<14}]{RESET} " if cat else ""
        is_err = any(k in msg.lower() for k in ("error", "fault", "failed", "bug"))
        msg_text = f"{RED}{msg}{RESET}" if is_err else msg
        print(f"{DIM}{time_part}{RESET} {cat_text}{msg_text}", flush=True)
    else:
        print(line, flush=True)
' "$filter"
}

stop_macos_app() {
  local exec_path=$1
  pkill -f "^$exec_path" 2>/dev/null || return 0
  local i
  for (( i = 0; i < 50; i++ )); do
    pgrep -f "^$exec_path" >/dev/null 2>&1 || return 0
    sleep 0.1
  done
  pkill -9 -f "^$exec_path" 2>/dev/null || true
  for (( i = 0; i < 20; i++ )); do
    pgrep -f "^$exec_path" >/dev/null 2>&1 || return 0
    sleep 0.1
  done
}

launch_target() {
  local kind=$1
  local scheme=$2
  local dest_id=$3
  local config=$4
  local logs=$5
  local logs_all=${6:-false}
  local log_filter=${7:-}
  local destination
  destination=$(destination_for "$kind" "$dest_id")
  local derived="$DERIVED_ROOT/$dest_id"

  local settings
  settings=$(xcodebuild \
    -project "$PROJECT" \
    -scheme "$scheme" \
    -configuration "$config" \
    -destination "$destination" \
    -derivedDataPath "$derived" \
    -showBuildSettings 2>/dev/null)

  local target_build_dir full_product_name bundle_id executable_name
  target_build_dir=$(awk -F' = ' '$1 ~ /^[[:space:]]*TARGET_BUILD_DIR$/ { print $2; exit }' <<< "$settings")
  full_product_name=$(awk -F' = ' '$1 ~ /^[[:space:]]*FULL_PRODUCT_NAME$/ { print $2; exit }' <<< "$settings")
  bundle_id=$(awk -F' = ' '$1 ~ /^[[:space:]]*PRODUCT_BUNDLE_IDENTIFIER$/ { print $2; exit }' <<< "$settings")
  executable_name=$(awk -F' = ' '$1 ~ /^[[:space:]]*EXECUTABLE_NAME$/ { print $2; exit }' <<< "$settings")

  local app_path="$target_build_dir/$full_product_name"
  [[ -d $app_path ]] || { echo "Built app not found: $app_path" >&2; exit 1; }

  case $kind in
    macos)
      local exec_path="$app_path/Contents/MacOS/$executable_name"
      stop_macos_app "$exec_path"
      if $logs; then
        local predicate="processImagePath == \"$exec_path\""
        if ! $logs_all; then
          predicate="$predicate AND subsystem == \"Rede\""
        fi
        local log_pid="" app_pid=""
        cleanup_macos_logs() {
          [[ -n $app_pid ]] && kill "$app_pid" 2>/dev/null || true
          [[ -n $log_pid ]] && kill "$log_pid" 2>/dev/null || true
        }
        trap cleanup_macos_logs INT TERM EXIT
        /usr/bin/log stream --style ndjson --level debug --predicate "$predicate" 2>/dev/null \
          | format_ndjson_logs "$log_filter" &
        log_pid=$!
        sleep 0.2
        "$exec_path" &
        app_pid=$!
        wait "$app_pid" || true
        cleanup_macos_logs
        trap - INT TERM EXIT
      else
        open -n "$app_path"
      fi
      ;;
    simulator)
      xcrun simctl boot "$dest_id" 2>/dev/null || true
      open -a Simulator
      xcrun simctl terminate "$dest_id" "$bundle_id" 2>/dev/null || true
      xcrun simctl install "$dest_id" "$app_path"
      if $logs; then
        local predicate="process == \"$executable_name\""
        if ! $logs_all; then
          predicate="$predicate AND subsystem == \"Rede\""
        fi
        local log_pid=""
        cleanup_sim_logs() {
          [[ -n $log_pid ]] && kill "$log_pid" 2>/dev/null || true
        }
        trap cleanup_sim_logs INT TERM EXIT
        xcrun simctl spawn "$dest_id" log stream --style ndjson --level debug --predicate "$predicate" 2>/dev/null \
          | format_ndjson_logs "$log_filter" &
        log_pid=$!
        sleep 0.2
        xcrun simctl launch "$dest_id" "$bundle_id" >/dev/null
        wait "$log_pid" || true
        cleanup_sim_logs
        trap - INT TERM EXIT
      else
        xcrun simctl launch "$dest_id" "$bundle_id" >/dev/null
      fi
      ;;
    device)
      xcrun devicectl device install app --device "$dest_id" "$app_path" >/dev/null
      if $logs; then
        env DEVICECTL_CHILD_OS_ACTIVITY_DT_MODE=enable \
          xcrun devicectl device process launch --console --terminate-existing --device "$dest_id" "$bundle_id" 2>&1 \
          | format_console_logs "$log_filter"
      else
        xcrun devicectl device process launch --terminate-existing --device "$dest_id" "$bundle_id" >/dev/null
      fi
      ;;
  esac
}

execute_targets() {
  local mode=$1
  local config=$2
  local logs=$3
  local logs_all=$4
  local log_filter=$5
  local pick=$6

  local targets
  targets=$(resolve_targets "$pick")

  local -a kinds=() schemes=() dest_ids=() labels=()
  while IFS=$'\t' read -r kind scheme dest_id label; do
    [[ -n $kind ]] || continue
    kinds+=("$kind")
    schemes+=("$scheme")
    dest_ids+=("$dest_id")
    labels+=("$label")
  done <<< "$targets"

  local count=${#kinds[@]}
  if (( count == 0 )); then
    echo "No target selected." >&2
    exit 1
  fi

  if $logs && (( count > 1 )); then
    echo "--logs requires a single target (currently $count targets selected)." >&2
    exit 64
  fi

  if (( count == 1 )); then
    echo "==> Building ${labels[0]} ($config)"
    run_xcodebuild "${kinds[0]}" "${schemes[0]}" "${dest_ids[0]}" "$config"
    if [[ $mode == run ]]; then
      echo "==> Launching ${labels[0]}"
      launch_target "${kinds[0]}" "${schemes[0]}" "${dest_ids[0]}" "$config" "$logs" "$logs_all" "$log_filter"
    fi
    return
  fi

  local tmpdir
  tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/rede-dev.XXXXXX")
  trap 'rm -rf "$tmpdir"' EXIT

  local -a pids=()
  for i in "${!kinds[@]}"; do
    local log_file="$tmpdir/$i.log"
    echo "==> Building ${labels[$i]} ($config)"
    (
      run_xcodebuild "${kinds[$i]}" "${schemes[$i]}" "${dest_ids[$i]}" "$config" >"$log_file" 2>&1
      if [[ $mode == run ]]; then
        launch_target "${kinds[$i]}" "${schemes[$i]}" "${dest_ids[$i]}" "$config" false false "" >>"$log_file" 2>&1
      fi
    ) &
    pids+=("$!")
  done

  local failed=0
  for i in "${!pids[@]}"; do
    if wait "${pids[$i]}"; then
      if [[ $mode == run ]]; then
        echo "✓ Running ${labels[$i]}"
      else
        echo "✓ Built ${labels[$i]}"
      fi
    else
      failed=1
      echo "✗ Failed ${labels[$i]}" >&2
      cat "$tmpdir/$i.log" >&2
    fi
  done

  return "$failed"
}

cmd=${1:-run}
shift || true

case $cmd in
  run|build)
    config="Debug"
    logs=false
    logs_all=false
    log_filter=""
    pick=false
    while (( $# )); do
      case $1 in
        --logs)
          [[ $cmd == run ]] || { echo "--logs is only valid for run" >&2; exit 64; }
          logs=true
          shift
          ;;
        --all)
          [[ $cmd == run ]] || { echo "--all is only valid for run" >&2; exit 64; }
          logs_all=true
          shift
          ;;
        --filter)
          [[ $cmd == run ]] || { echo "--filter is only valid for run" >&2; exit 64; }
          (( $# >= 2 )) || { usage >&2; exit 64; }
          log_filter=$2
          shift 2
          ;;
        --filter=*)
          [[ $cmd == run ]] || { echo "--filter is only valid for run" >&2; exit 64; }
          log_filter=${1#*=}
          shift
          ;;
        --pick)
          pick=true
          shift
          ;;
        --config)
          (( $# >= 2 )) || { usage >&2; exit 64; }
          config=$2
          shift 2
          ;;
        --config=*)
          config=${1#*=}
          shift
          ;;
        -h|--help)
          usage
          exit 0
          ;;
        *)
          usage >&2
          exit 64
          ;;
      esac
    done
    execute_targets "$cmd" "$config" "$logs" "$logs_all" "$log_filter" "$pick"
    ;;
  target)
    sub=${1:-show}
    case $sub in
      show|"")
        if [[ ! -s $STATE_FILE ]]; then
          echo "No target selected. Run: just target select"
          exit 0
        fi
        print_targets "$(cat "$STATE_FILE")"
        ;;
      select)
        selected=$(pick_targets) || { echo "Selection cancelled." >&2; exit 1; }
        [[ -n $selected ]] || { echo "No target selected." >&2; exit 1; }
        save_targets "$selected"
        echo "Selected target(s):"
        print_targets "$selected"
        ;;
      -h|--help)
        usage
        ;;
      *)
        usage >&2
        exit 64
        ;;
    esac
    ;;
  clean)
    if [[ -d $DERIVED_ROOT ]]; then
      rm -rf "$DERIVED_ROOT"
      echo "Removed $DERIVED_ROOT"
    else
      echo "Nothing to clean."
    fi
    ;;
  -h|--help)
    usage
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac
