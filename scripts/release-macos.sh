#!/bin/bash
# Usage:
#   bash scripts/release-macos.sh

set -euo pipefail

cd "$(dirname "$0")/.."

[[ $(git branch --show-current) == main ]] || { echo "Please release from the main branch"; exit 1; }
[[ -z $(git status --porcelain) ]]         || { echo "Working tree has uncommitted changes"; exit 1; }

git fetch origin main --tags --quiet

# 1. Choose version
LATEST=$(git tag -l 'v*' --sort=-v:refname | head -1)
CURRENT=${LATEST#v}
CURRENT=${CURRENT:-0.0.0}
IFS=. read -r MAJOR MINOR PATCH <<< "$CURRENT"

PATCH_V="$MAJOR.$MINOR.$((PATCH + 1))"
MINOR_V="$MAJOR.$((MINOR + 1)).0"
MAJOR_V="$((MAJOR + 1)).0.0"

CHOICE=$(gum choose --header "Current version: $CURRENT. Choose the version to release" \
  --selected "$PATCH_V  patch" \
  "$PATCH_V  patch" "$MINOR_V  minor" "$MAJOR_V  major" "custom")

case $CHOICE in
  custom) VERSION=$(gum input --header "Enter version" --placeholder "x.y.z") ;;
  *)      VERSION=${CHOICE%% *} ;;
esac

[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must be in x.y.z format"; exit 1; }
if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
  echo "v$VERSION already exists"; exit 1
fi

TAG="v$VERSION"
BUILD=build
DMG=dist/Rede-$VERSION.dmg

# 1b. Generate the CloudKit schema from the models, commit it if changed, and deploy it to Production
bash scripts/cloudkit-schema.sh release
BUILD_NUMBER=$(git rev-list --count HEAD)

gum confirm "Build and release $TAG (build $BUILD_NUMBER)?" || exit 0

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
$BUILD/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast $BUILD/appcast \
  --download-url-prefix "https://github.com/qyangcv/Rede/releases/download/$TAG/"

# 5. Publish to GitHub (GitHub creates the tag together with the release)
CHANGES=$(git log ${LATEST:+$LATEST..}HEAD --no-merges --pretty='- %s')
NOTES=$(printf '### 更新内容\n\n%s' "$CHANGES")

git push --quiet origin main
echo "Pushed branch main -> origin/main"
gh release create "$TAG" "$DMG" $BUILD/appcast/appcast.xml \
  --target "$(git rev-parse HEAD)" \
  --title "Rede $VERSION" \
  --notes "$NOTES" \
  --generate-notes > /dev/null
echo "Created tag $TAG on origin"
git fetch --tags --quiet

# 6. Update Homebrew tap
SHA256=$(shasum -a 256 "$DMG" | awk '{print $1}')
TAP_DIR=$(mktemp -d)
trap 'rm -rf "$TAP_DIR"' EXIT

gum spin --title "Updating Homebrew tap…" --show-error -- \
  git clone --depth 1 --quiet https://github.com/qyangcv/homebrew-tap.git "$TAP_DIR"

sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/" "$TAP_DIR/Casks/rede.rb"
sed -i '' -E "s/^  sha256 \".*\"/  sha256 \"$SHA256\"/" "$TAP_DIR/Casks/rede.rb"

git -C "$TAP_DIR" commit -q -am "Update rede to $VERSION"
git -C "$TAP_DIR" push --quiet origin main
echo "Updated qyangcv/homebrew-tap -> $VERSION"

echo "Released $TAG"
