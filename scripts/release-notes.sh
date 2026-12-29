#!/bin/bash
# Usage: bash scripts/release-notes.sh mac|ios <previous-tag-or-empty> <new-tag>
set -euo pipefail

cd "$(dirname "$0")/.."

TARGET=$1
LATEST=$2
TAG=$3
case $TARGET in
  mac) HEADER="macOS $TAG · Sparkle & GitHub · ### 标题 / - 条目" ;;
  ios) HEADER="iOS $TAG · TestFlight · 纯文本" ;;
  *) echo "Invalid release notes target: $TARGET" >&2; exit 64 ;;
esac

DRAFT=$(python3 - "$TARGET" "${LATEST:+$LATEST..}HEAD" <<'PY'
import re
import subprocess
import sys

target, revisions = sys.argv[1:]
excluded = ["Rede/Mobile", "Rede/iOS", "Rede/iPadOS"] if target == "mac" else ["Rede/macOS"]
subjects = subprocess.check_output([
    "git", "log", "--no-merges", "--format=%s", revisions,
    "--", ".", *(f":(exclude){path}/**" for path in excluded),
], encoding="utf-8")

groups = {
    "feat": "新增功能",
    "improve": "体验优化",
    "fix": "问题修复",
    "chore": "其他变更",
}
entries = {kind: [] for kind in groups}
platform = "ios" if target == "ios" else "mac"
pattern = re.compile(rf"(feat|improve|fix|chore)(?:\((?:{platform})\))?[:：]\s*(\S.*)", re.I)
for subject in subjects.splitlines():
    match = pattern.fullmatch(subject)
    if match:
        kind, title = match.groups()
        entries[kind.lower()].append("- " + title)

prefix = "### " if target == "mac" else ""
print("\n\n".join(
    prefix + heading + "\n\n" + "\n".join(entries[kind])
    for kind, heading in groups.items() if entries[kind]
))
PY
)

SAVED_STTY=$(stty -g </dev/tty)
trap 'stty "$SAVED_STTY" </dev/tty' EXIT
stty oxtabs </dev/tty

NOTES=$(EDITOR="${EDITOR:-code --wait}" gum write --width "$(tput cols)" --height 15 --value="$DRAFT" --header "$HEADER" \
  --placeholder "没有匹配的提交，请填写本次更新内容")
[[ $NOTES =~ [^[:space:]] ]] || { echo "Empty release notes. Cancelled." >&2; exit 1; }
printf '%s\n' "$NOTES"
