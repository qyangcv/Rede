#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

PROJECT="Rede.xcodeproj"
STATE_FILE="build/.dev-targets"
DERIVED_ROOT="build/DerivedData"

if [[ -t 1 ]]; then
  OUT_GREEN=$'\033[32m'
  OUT_RESET=$'\033[0m'
else
  OUT_GREEN="" OUT_RESET=""
fi

if [[ -t 2 ]]; then
  ERR_RED=$'\033[1;31m'
  ERR_YELLOW=$'\033[33m'
  ERR_RESET=$'\033[0m'
else
  ERR_RED="" ERR_YELLOW="" ERR_RESET=""
fi

ok() {
  printf '%s✓%s %s\n' "$OUT_GREEN" "$OUT_RESET" "$*"
}

warn() {
  printf '%s!%s %s\n' "$ERR_YELLOW" "$ERR_RESET" "$*" >&2
}

err() {
  printf '%s✗%s %s\n' "$ERR_RED" "$ERR_RESET" "$*" >&2
}

die() {
  local code=$1
  shift
  err "$*"
  exit "$code"
}

CLEANUP_PIDS=()
CLEANUP_PATHS=()

run_cleanup() {
  local pid path
  if (( ${#CLEANUP_PIDS[@]} > 0 )); then
    for pid in "${CLEANUP_PIDS[@]}"; do
      [[ -n $pid ]] || continue
      disown "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
    done
    CLEANUP_PIDS=()
  fi
  if (( ${#CLEANUP_PATHS[@]} > 0 )); then
    for path in "${CLEANUP_PATHS[@]}"; do
      [[ -n $path ]] && rm -rf "$path"
    done
    CLEANUP_PATHS=()
  fi
}

on_interrupt() {
  trap - INT TERM EXIT
  run_cleanup
  printf '\n' >&2
  warn "Interrupted."
  exit 130
}

on_terminate() {
  trap - INT TERM EXIT
  run_cleanup
  printf '\n' >&2
  warn "Terminated."
  exit 143
}

trap run_cleanup EXIT
trap on_interrupt INT
trap on_terminate TERM

usage() {
  cat <<'EOF'
Usage:
  bash scripts/dev.sh run [--logs [--all] [--filter <category>]] [--pick] [--config <Debug|Release>]
  bash scripts/dev.sh build [--pick] [--config <Debug|Release>]
  bash scripts/dev.sh target [show]
  bash scripts/dev.sh clean
EOF
}

list_targets() {
  python3 - <<'PY'
import json
import os
import re
import subprocess
import sys
import tempfile

devicectl_path = None
try:
    print("macos\tRede\tmacos\tMy Mac\tMy Mac")

    with tempfile.NamedTemporaryFile(suffix=".json", delete=False) as f:
        devicectl_path = f.name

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
            tunnel_state = cp.get("tunnelState") or "unknown"
            transport = cp.get("transportType") or ""
            pairing = cp.get("pairingState") or ""
            if tunnel_state == "unavailable":
                status = "[unavailable]"
                rank = 1
            elif pairing and pairing != "paired":
                status = f"[{pairing}]"
                rank = 1
            elif tunnel_state in ("connected", "disconnected"):
                rank = 0
                if transport == "wired":
                    status = "[wired]"
                elif transport == "localNetwork":
                    status = "[wifi]"
                elif tunnel_state == "connected":
                    status = "[connected]"
                else:
                    status = "[available]"
            else:
                status = f"[{tunnel_state}]"
                rank = 1
            parts = [name]
            if product and product != name:
                parts.append(product)
            label = " · ".join(parts)
            if os_ver:
                label += f" (iOS {os_ver})"
            display = f"{label} {status}"
            devices.append((rank, name.lower(), udid, label, display))
        for _, _, udid, label, display in sorted(devices):
            print(f"device\tRede iOS\t{udid}\t{label}\t{display}")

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
            display = f"{label} [Booted]" if state == "Booted" else label
            sims.append((rank, name.lower(), udid, label, display))

    for _, _, udid, label, display in sorted(sims):
        print(f"simulator\tRede iOS\t{udid}\t{label}\t{display}")
except KeyboardInterrupt:
    sys.exit(130)
finally:
    if devicectl_path and os.path.exists(devicectl_path):
        os.unlink(devicectl_path)
PY
}

pick_targets() {
  local live
  live=$(list_targets)

  local saved=""
  if [[ -s $STATE_FILE ]]; then
    saved=$(cat "$STATE_FILE")
  fi

  local fzf_input=""
  local load_actions=""
  local idx=0
  local l_kind l_scheme l_dest_id l_label l_display
  while IFS=$'\t' read -r l_kind l_scheme l_dest_id l_label l_display; do
    [[ -n $l_kind ]] || continue
    idx=$((idx + 1))
    local row
    printf -v row '%s\t%s\t%s\t%s\t%-9s  %s' "$l_kind" "$l_scheme" "$l_dest_id" "$l_label" "$l_kind" "$l_display"
    fzf_input+="${row}"$'\n'
    if [[ -n $saved ]]; then
      local s_kind s_scheme s_dest_id s_rest
      while IFS=$'\t' read -r s_kind s_scheme s_dest_id s_rest; do
        if [[ $s_kind == "$l_kind" && $s_dest_id == "$l_dest_id" ]]; then
          load_actions+="pos($idx)+select+"
          break
        fi
      done <<< "$saved"
    fi
  done <<< "$live"

  local -a fzf_args=(
    --multi
    --height=~50%
    --layout=reverse
    --border
    --delimiter=$'\t'
    --with-nth=5
    --marker='✓ '
    --no-separator
    --info-command='echo " Selected targets: $FZF_SELECT_COUNT"'
    --bind="tab:toggle"
    --prompt="Target > "
    --ghost="Search..."
    --header="Tab to toggle, Enter to confirm"
  )
  if [[ -n $load_actions ]]; then
    fzf_args+=(--bind "load:${load_actions}pos(1)")
  fi

  printf '%s' "$fzf_input" | fzf "${fzf_args[@]}" | cut -f1-4
}

save_targets() {
  local selected=$1
  mkdir -p "$(dirname "$STATE_FILE")"
  printf '%s\n' "$selected" > "$STATE_FILE"
}

print_targets() {
  local content=$1
  local live
  live=$(list_targets)
  printf '  %-9s  %-10s  %s\n' "KIND" "SCHEME" "DESTINATION"
  printf '  %-9s  %-10s  %s\n' "---------" "----------" "-----------"
  while IFS=$'\t' read -r kind scheme dest_id label _; do
    [[ -n $kind ]] || continue
    local display="$label"
    local l_kind l_scheme l_dest_id l_label l_display
    while IFS=$'\t' read -r l_kind l_scheme l_dest_id l_label l_display; do
      if [[ $l_kind == "$kind" && $l_dest_id == "$dest_id" ]]; then
        display="$l_display"
        break
      fi
    done <<< "$live"
    printf '  %-9s  %-10s  %s\n' "$kind" "$scheme" "$display"
  done <<< "$content"
}

pick_or_abort() {
  local selected="" rc=0
  selected=$(pick_targets) || rc=$?
  if (( rc == 130 )); then
    warn "Selection cancelled."
    exit 130
  elif (( rc != 0 )); then
    die "$rc" "Target selection failed."
  fi
  [[ -n $selected ]] || die 1 "No target selected."
  printf '%s\n' "$selected"
}

resolve_targets() {
  local pick=$1
  local selected=""
  if $pick || [[ ! -s $STATE_FILE ]]; then
    selected=$(pick_or_abort)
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
    *) die 1 "Unknown target kind: $kind" ;;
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
  exec python3 -u -c '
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

try:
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
except (KeyboardInterrupt, BrokenPipeError):
    pass
' "$filter"
}

format_console_logs() {
  local filter=${1:-}
  exec python3 -u -c '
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

try:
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
except (KeyboardInterrupt, BrokenPipeError):
    pass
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
  [[ -d $app_path ]] || die 1 "Built app not found: $app_path"

  case $kind in
    macos)
      local exec_path="$app_path/Contents/MacOS/$executable_name"
      stop_macos_app "$exec_path"
      if $logs; then
        local predicate="processImagePath == \"$exec_path\""
        if ! $logs_all; then
          predicate="$predicate AND subsystem == \"Rede\""
        fi
        local log_dir
        log_dir=$(mktemp -d "${TMPDIR:-/tmp}/rede-log.XXXXXX")
        local log_fifo="$log_dir/stream.fifo"
        mkfifo "$log_fifo"
        CLEANUP_PATHS+=("$log_dir")
        /usr/bin/log stream --style ndjson --level debug --predicate "$predicate" >"$log_fifo" 2>/dev/null &
        CLEANUP_PIDS+=("$!")
        format_ndjson_logs "$log_filter" <"$log_fifo" &
        CLEANUP_PIDS+=("$!")
        sleep 0.2
        "$exec_path" &
        local app_pid=$!
        CLEANUP_PIDS+=("$app_pid")
        wait "$app_pid" || true
        run_cleanup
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
        local log_dir
        log_dir=$(mktemp -d "${TMPDIR:-/tmp}/rede-log.XXXXXX")
        local log_fifo="$log_dir/stream.fifo"
        mkfifo "$log_fifo"
        CLEANUP_PATHS+=("$log_dir")
        xcrun simctl spawn "$dest_id" log stream --style ndjson --level debug --predicate "$predicate" >"$log_fifo" 2>/dev/null &
        CLEANUP_PIDS+=("$!")
        format_ndjson_logs "$log_filter" <"$log_fifo" &
        local fmt_pid=$!
        CLEANUP_PIDS+=("$fmt_pid")
        sleep 0.2
        xcrun simctl launch "$dest_id" "$bundle_id" >/dev/null
        wait "$fmt_pid" || true
        run_cleanup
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
    die 1 "No target selected."
  fi

  if $logs && (( count > 1 )); then
    die 64 "--logs requires a single target (currently $count targets selected)."
  fi

  if (( count == 1 )); then
    echo "==> Building ${labels[0]} ($config)"
    local rc=0
    run_xcodebuild "${kinds[0]}" "${schemes[0]}" "${dest_ids[0]}" "$config" || rc=$?
    if (( rc != 0 )); then
      die "$rc" "Build failed: ${labels[0]}"
    fi
    if [[ $mode == run ]]; then
      echo "==> Launching ${labels[0]}"
      rc=0
      launch_target "${kinds[0]}" "${schemes[0]}" "${dest_ids[0]}" "$config" "$logs" "$logs_all" "$log_filter" || rc=$?
      if (( rc != 0 )); then
        die "$rc" "Launch failed: ${labels[0]}"
      fi
    fi
    return
  fi

  local tmpdir
  tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/rede-dev.XXXXXX")
  CLEANUP_PATHS+=("$tmpdir")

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
    CLEANUP_PIDS+=("$!")
  done

  local failed=0
  for i in "${!pids[@]}"; do
    if wait "${pids[$i]}"; then
      if [[ $mode == run ]]; then
        ok "Running ${labels[$i]}"
      else
        ok "Built ${labels[$i]}"
      fi
    else
      failed=1
      err "Failed ${labels[$i]}"
      cat "$tmpdir/$i.log" >&2
    fi
  done

  CLEANUP_PIDS=()
  run_cleanup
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
          [[ $cmd == run ]] || die 64 "--logs is only valid for run."
          logs=true
          shift
          ;;
        --all)
          [[ $cmd == run ]] || die 64 "--all is only valid for run."
          logs_all=true
          shift
          ;;
        --filter)
          [[ $cmd == run ]] || die 64 "--filter is only valid for run."
          (( $# >= 2 )) || { err "Missing value for --filter."; usage >&2; exit 64; }
          log_filter=$2
          shift 2
          ;;
        --filter=*)
          [[ $cmd == run ]] || die 64 "--filter is only valid for run."
          log_filter=${1#*=}
          shift
          ;;
        --pick)
          pick=true
          shift
          ;;
        --config)
          (( $# >= 2 )) || { err "Missing value for --config."; usage >&2; exit 64; }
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
          err "Unknown option: $1"
          usage >&2
          exit 64
          ;;
      esac
    done
    execute_targets "$cmd" "$config" "$logs" "$logs_all" "$log_filter" "$pick"
    ;;
  target)
    sub=${1:-}
    case $sub in
      "")
        selected=$(pick_or_abort)
        save_targets "$selected"
        echo "Selected target(s):"
        print_targets "$selected"
        ;;
      show)
        if [[ ! -s $STATE_FILE ]]; then
          echo "No target selected. Run: just target"
          exit 0
        fi
        print_targets "$(cat "$STATE_FILE")"
        ;;
      -h|--help)
        usage
        ;;
      *)
        err "Unknown target action: $sub"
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
    err "Unknown command: $cmd"
    usage >&2
    exit 64
    ;;
esac
