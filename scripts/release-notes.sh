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

TMPFILE=$(mktemp "${TMPDIR:-/tmp}/rede-release-notes.XXXXXX.md")
trap 'rm -f "$TMPFILE"' EXIT

{
  printf '#> %s\n' "$HEADER"
  printf '#> 以 #> 开头的行会被自动忽略；清空全部内容并保存可取消发布\n\n'
  if [[ -n $DRAFT ]]; then
    printf '%s\n' "$DRAFT"
  fi
} > "$TMPFILE"

EDITOR_CMD=${VISUAL:-${EDITOR:-micro -softwrap true}}
# shellcheck disable=SC2086
$EDITOR_CMD "$TMPFILE" </dev/tty >/dev/tty

NOTES=$(grep -v '^#>' "$TMPFILE" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/./,$!d' || true)
[[ $NOTES =~ [^[:space:]] ]] || { echo "Empty release notes. Cancelled." >&2; exit 1; }
printf '%s\n' "$NOTES"
