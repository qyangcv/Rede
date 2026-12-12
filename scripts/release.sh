#!/bin/bash
# Usage:
#   bash scripts/release.sh [--target macos|ios|both] [--beta]

set -euo pipefail

cd "$(dirname "$0")/.."

TARGET=""
BETA=false

usage() {
  echo "Usage: bash scripts/release.sh [--target macos|ios|both] [--beta]"
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --target)
      [[ $# -ge 2 ]] || { usage; exit 64; }
      TARGET=$2
      shift 2
      ;;
    --target=*)
      TARGET=${1#*=}
      shift
      ;;
    --beta)
      BETA=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage
      exit 64
      ;;
  esac
done

if [[ -z $TARGET ]]; then
  TARGET=$(gum choose --header "Choose release target" "macos" "ios" "both")
fi

case $TARGET in
  macos|ios|both) ;;
  *) echo "Invalid target: $TARGET (expected macos, ios, or both)"; exit 64 ;;
esac

BRANCH=$(git branch --show-current)
[[ -n $BRANCH ]] || { echo "Detached HEAD is not supported"; exit 1; }
if $BETA; then
  [[ $BRANCH != main ]] || { echo "Please release beta from a non-main branch"; exit 1; }
else
  [[ $BRANCH == main ]] || { echo "Please release from the main branch"; exit 1; }
fi
[[ -z $(git status --porcelain) ]] || { echo "Working tree has uncommitted changes"; exit 1; }

# Run CloudKit schema check once across targets
bash scripts/cloudkit-schema.sh release

ARGS=()
$BETA && ARGS+=(--beta)

export SKIP_CLOUDKIT_CHECK=1

run_target() {
  bash "$1" ${ARGS[@]+"${ARGS[@]}"}
}

case $TARGET in
  macos)
    run_target scripts/release-macos.sh
    ;;
  ios)
    run_target scripts/release-ios.sh
    ;;
  both)
    run_target scripts/release-macos.sh
    run_target scripts/release-ios.sh
    ;;
esac
