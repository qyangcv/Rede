#!/bin/bash
# Usage:
#   bash scripts/release-macos.sh [--beta]

set -euo pipefail

cd "$(dirname "$0")/.."

BETA=false
while [[ $# -gt 0 ]]; do
  case $1 in
    --beta) BETA=true; shift ;;
    *) echo "Usage: bash scripts/release-macos.sh [--beta]"; exit 64 ;;
  esac
done

BRANCH=$(git branch --show-current)
[[ -n $BRANCH ]] || { echo "Detached HEAD is not supported"; exit 1; }
if $BETA; then
  [[ $BRANCH != main ]] || { echo "Please release beta from a non-main branch"; exit 1; }
else
  [[ $BRANCH == main ]] || { echo "Please release from the main branch"; exit 1; }
fi
[[ -z $(git status --porcelain) ]] || { echo "Working tree has uncommitted changes"; exit 1; }

git fetch origin "$BRANCH" --tags --quiet 2>/dev/null || git fetch origin --tags --quiet

CLEANUP_DIRS=()
cleanup() {
  if [[ ${#CLEANUP_DIRS[@]} -gt 0 ]]; then
    rm -rf "${CLEANUP_DIRS[@]}"
  fi
}
trap cleanup EXIT

# 1. Choose version
LATEST_STABLE=$(git tag -l 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -1 || true)
CURRENT_STABLE=${LATEST_STABLE#v}
CURRENT_STABLE=${CURRENT_STABLE:-0.0.0}
IFS=. read -r MAJOR MINOR PATCH <<< "$CURRENT_STABLE"

PATCH_V="$MAJOR.$MINOR.$((PATCH + 1))"
MINOR_V="$MAJOR.$((MINOR + 1)).0"
MAJOR_V="$((MAJOR + 1)).0.0"

if $BETA; then
  LATEST_BETA=$(git tag -l 'v*-beta.*' --sort=-v:refname | head -1 || true)
  BETA_OPTIONS=()
  if [[ -n $LATEST_BETA ]]; then
    BETA_BASE=${LATEST_BETA#v}
    BETA_BASE=${BETA_BASE%-beta.*}
    BETA_NUM=${LATEST_BETA##*-beta.}
    if [[ $(printf '%s\n%s\n' "$CURRENT_STABLE" "$BETA_BASE" | sort -V | tail -1) == "$BETA_BASE" && "$BETA_BASE" != "$CURRENT_STABLE" ]]; then
      NEXT_BETA="$BETA_BASE-beta.$((BETA_NUM + 1))"
      BETA_OPTIONS+=("$NEXT_BETA  next beta")
    fi
  fi
  BETA_OPTIONS+=("$MINOR_V-beta.1  minor beta" "$PATCH_V-beta.1  patch beta" "$MAJOR_V-beta.1  major beta" "custom")

  HEADER="Current stable: $CURRENT_STABLE"
  [[ -n $LATEST_BETA ]] && HEADER="$HEADER | Latest beta: ${LATEST_BETA#v}"
  CHOICE=$(gum choose --header "$HEADER. Choose the beta version to release" \
    --selected "${BETA_OPTIONS[0]}" "${BETA_OPTIONS[@]}")

  case $CHOICE in
    custom) VERSION=$(gum input --header "Enter beta version" --placeholder "x.y.z-beta.1") ;;
    *)      VERSION=${CHOICE%% *} ;;
  esac

  [[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+-beta\.[0-9]+$ ]] || { echo "Beta version must be in x.y.z-beta.N format"; exit 1; }
  LATEST=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)
else
  CHOICE=$(gum choose --header "Current version: $CURRENT_STABLE. Choose the version to release" \
    --selected "$PATCH_V  patch" \
    "$PATCH_V  patch" "$MINOR_V  minor" "$MAJOR_V  major" "custom")

  case $CHOICE in
    custom) VERSION=$(gum input --header "Enter version" --placeholder "x.y.z") ;;
    *)      VERSION=${CHOICE%% *} ;;
  esac

  [[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must be in x.y.z format"; exit 1; }
  LATEST="$LATEST_STABLE"
fi

if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
  echo "v$VERSION already exists"; exit 1
fi

TAG="v$VERSION"
BUILD=build
DMG=dist/Rede-$VERSION.dmg

# Review the same notes for Sparkle and GitHub before any release side effects.
DRAFT=$(python3 - "${LATEST:+$LATEST..}HEAD" <<'PY'
import re
import subprocess
import sys

subjects = subprocess.check_output([
    "git", "log", "--no-merges", "--format=%s", sys.argv[1],
    "--", ".", ":(exclude)Rede/iOS/**",
], encoding="utf-8")
groups = {"feat": "新增功能", "perf": "体验优化", "fix": "问题修复"}
entries = {kind: [] for kind in groups}
for subject in subjects.splitlines():
    match = re.fullmatch(r"(feat|perf|fix)(?:\(mac\))?[:：]\s*(\S.*)", subject, re.I)
    if match:
        kind, title = match.groups()
        entries[kind.lower()].append("- " + title)

print("\n\n".join(
    "### " + heading + "\n\n" + "\n".join(entries[kind])
    for kind, heading in groups.items() if entries[kind]
))
PY
)
NOTES=$(gum write --height 15 --value="$DRAFT" \
  --header "macOS $TAG · Sparkle & GitHub · ### 标题 / - 条目" \
  --placeholder "没有匹配的提交，请填写本次更新内容")
[[ $NOTES =~ [^[:space:]] ]] || { echo "Empty release notes. Cancelled."; exit 1; }

# 1b. Generate the CloudKit schema from the models, commit it if changed, and deploy it to Production
if [[ "${SKIP_CLOUDKIT_CHECK:-0}" != "1" ]]; then
  bash scripts/cloudkit-schema.sh release
fi

BUILD_NUMBER=$(date +%Y%m%d%H%M)

CHANNEL_LABEL="stable"
$BETA && CHANNEL_LABEL="beta"
gum confirm "Build and release $TAG [$CHANNEL_LABEL] (build $BUILD_NUMBER)?" || exit 0

# 2. Archive (= Xcode → Product → Archive)
rm -rf $BUILD/Rede.xcarchive $BUILD/export $BUILD/dmg
gum spin --title "Building ${TAG}…" --show-error -- \
  xcodebuild archive -quiet -allowProvisioningUpdates \
    -scheme Rede -configuration Release \
    -destination 'generic/platform=macOS' \
    -archivePath $BUILD/Rede.xcarchive \
    -derivedDataPath $BUILD/DerivedData \
    MARKETING_VERSION=$VERSION \
    CURRENT_PROJECT_VERSION=$BUILD_NUMBER

# 2b. Export with Developer ID (= Organizer → Distribute App → Direct Distribution)
gum spin --title "Exporting…" --show-error -- \
  xcodebuild -exportArchive -quiet -allowProvisioningUpdates \
    -archivePath $BUILD/Rede.xcarchive \
    -exportOptionsPlist scripts/ExportOptions.plist \
    -exportPath $BUILD/export

# 3. Create dmg (= Copy App + manual hdiutil)
mkdir -p $BUILD/dmg dist
cp -R $BUILD/export/Rede.app $BUILD/dmg/
ln -s /Applications $BUILD/dmg/Applications
gum spin --title "Creating dmg…" --show-error -- \
  hdiutil create -volname Rede -srcfolder $BUILD/dmg -ov -format UDZO "$DMG"

# 3b. Sign, notarize and staple the dmg (must happen before generate_appcast,
#     since stapling modifies the dmg and would invalidate its EdDSA signature)
codesign --sign "Developer ID Application: Quan Yang (BTW6LD2Q74)" --timestamp "$DMG"
gum spin --title "Notarizing…" --show-error -- \
  xcrun notarytool submit "$DMG" --keychain-profile rede-notary --wait
xcrun stapler staple "$DMG"

# 4. Generate appcast (signs the dmg with the EdDSA key in Keychain)
rm -rf $BUILD/appcast && mkdir -p $BUILD/appcast
cp "$DMG" $BUILD/appcast/
python3 - "$NOTES" > "$BUILD/appcast/Rede-$VERSION.html" <<'PY'
from html import escape
import sys

in_list = False
for line in sys.argv[1].splitlines():
    line = line.strip()
    if not line:
        continue
    if line.startswith("- "):
        if not in_list:
            print("<ul>")
            in_list = True
        print(f"<li>{escape(line[2:])}</li>")
    else:
        if in_list:
            print("</ul>")
            in_list = False
        if line.startswith("### "):
            print(f"<h3>{escape(line[4:])}</h3>")
        else:
            print(f"<p>{escape(line)}</p>")
if in_list:
    print("</ul>")
PY
APPCAST_ARGS=(--embed-release-notes --download-url-prefix "https://github.com/qyangcv/Rede/releases/download/$TAG/")
$BETA && APPCAST_ARGS+=(--channel beta)
$BUILD/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast \
  $BUILD/appcast "${APPCAST_ARGS[@]}"

# 5. Publish to GitHub (GitHub creates the tag together with the release)
git push --quiet origin "$BRANCH"
echo "Pushed branch $BRANCH -> origin/$BRANCH"

if $BETA; then
  gh release create "$TAG" "$DMG" \
    --prerelease \
    --target "$(git rev-parse HEAD)" \
    --title "Rede $VERSION" \
    --notes "$NOTES" > /dev/null
else
  gh release create "$TAG" "$DMG" $BUILD/appcast/appcast.xml \
    --target "$(git rev-parse HEAD)" \
    --title "Rede $VERSION" \
    --notes "$NOTES" > /dev/null
fi
echo "Created tag $TAG on origin"
git fetch --tags --quiet

# 5b. Merge new item into gh-pages appcast.xml (preserves both stable and beta channels)
PAGES_DIR=$(mktemp -d)
CLEANUP_DIRS+=("$PAGES_DIR")
ORIGIN_URL=$(git remote get-url origin)

if git ls-remote --exit-code --heads origin gh-pages >/dev/null 2>&1; then
  git clone --depth 1 --branch gh-pages --quiet "$ORIGIN_URL" "$PAGES_DIR"
else
  git init --quiet -b gh-pages "$PAGES_DIR"
  git -C "$PAGES_DIR" remote add origin "$ORIGIN_URL"
fi

python3 - "$PAGES_DIR/appcast.xml" "$BUILD/appcast/appcast.xml" "$CHANNEL_LABEL" <<'PY'
import os
import sys
import xml.etree.ElementTree as ET

existing_path, new_path, target_channel = sys.argv[1], sys.argv[2], sys.argv[3]
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE_NS)

new_tree = ET.parse(new_path)
new_root = new_tree.getroot()
new_channel = new_root.find("channel")
new_items = new_channel.findall("item")
if not new_items:
    raise SystemExit("No <item> found in generated appcast.xml")
new_item = new_items[0]

def item_channel(item):
    el = item.find(f"{{{SPARKLE_NS}}}channel")
    return el.text.strip() if el is not None and el.text else "stable"

if os.path.exists(existing_path):
    tree = ET.parse(existing_path)
    root = tree.getroot()
    channel = root.find("channel")
    for item in list(channel.findall("item")):
        if item_channel(item) == target_channel:
            channel.remove(item)
    insert_idx = 0
    for i, child in enumerate(list(channel)):
        if child.tag == "item":
            insert_idx = i
            break
        insert_idx = i + 1
    channel.insert(insert_idx, new_item)
else:
    tree = new_tree

ET.indent(tree, space="    ")
tree.write(existing_path, encoding="utf-8", xml_declaration=True)
PY

git -C "$PAGES_DIR" add appcast.xml
if [[ -n $(git -C "$PAGES_DIR" status --porcelain) ]]; then
  git -C "$PAGES_DIR" commit -q -m "Update appcast for $TAG ($CHANNEL_LABEL)"
  git -C "$PAGES_DIR" push --quiet origin gh-pages
  echo "Updated gh-pages appcast.xml ($CHANNEL_LABEL -> $VERSION)"
fi

# 6. Update Homebrew tap (stable only)
if ! $BETA; then
  SHA256=$(shasum -a 256 "$DMG" | awk '{print $1}')
  TAP_DIR=$(mktemp -d)
  CLEANUP_DIRS+=("$TAP_DIR")

  gum spin --title "Updating Homebrew tap…" --show-error -- \
    git clone --depth 1 --quiet https://github.com/qyangcv/homebrew-tap.git "$TAP_DIR"

  sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/" "$TAP_DIR/Casks/rede.rb"
  sed -i '' -E "s/^  sha256 \".*\"/  sha256 \"$SHA256\"/" "$TAP_DIR/Casks/rede.rb"

  git -C "$TAP_DIR" commit -q -am "Update rede to $VERSION"
  git -C "$TAP_DIR" push --quiet origin main
  echo "Updated qyangcv/homebrew-tap -> $VERSION"
fi

echo "Released $TAG ($CHANNEL_LABEL)"
