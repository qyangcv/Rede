#!/bin/bash
# Usage:
#   bash scripts/release-ios.sh [--beta]

set -euo pipefail

cd "$(dirname "$0")/.."

BETA=false
while [[ $# -gt 0 ]]; do
  case $1 in
    --beta) BETA=true; shift ;;
    *) echo "Usage: bash scripts/release-ios.sh [--beta]"; exit 64 ;;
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

# App Store Connect API key (Users and Access → Integrations → Team Keys)
ASC_KEY_ID=3T9BZJ4X96
ASC_ISSUER_ID=a1359993-1cf9-4beb-aacc-9b0dee256ca2
ASC_KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8"
ASC_AUTH=(
  -authenticationKeyPath "$ASC_KEY_PATH"
  -authenticationKeyID $ASC_KEY_ID
  -authenticationKeyIssuerID $ASC_ISSUER_ID
)

APP_ID=6817790500
BETA_GROUP_ID=ea9d9708-80a6-4832-8594-2b7118f9f135

asc() {
  local body
  if ! body=$(curl -sSg --fail-with-body -X "$1" "https://api.appstoreconnect.apple.com/v1/$2" \
    -H "Authorization: Bearer $(swift scripts/asc-jwt.swift $ASC_KEY_ID $ASC_ISSUER_ID "$ASC_KEY_PATH")" \
    -H "Content-Type: application/json" \
    ${3:+-d} ${3:+"$3"}); then
    echo "ASC $1 $2 failed:" >&2
    echo "$body" >&2
    return 1
  fi
  printf '%s' "$body"
}

# 1. Choose version (tags look like ios-v1.2.3-202610011530 or ios-beta-v1.2.3-202610011530)
LATEST=$(git tag -l 'ios-v*' --sort=-v:refname | head -1 || true)
CURRENT=${LATEST#ios-v}
CURRENT=${CURRENT%-*}
CURRENT=${CURRENT:-1.0.0}
IFS=. read -r MAJOR MINOR PATCH <<< "$CURRENT"

PATCH_V="$MAJOR.$MINOR.$((PATCH + 1))"
MINOR_V="$MAJOR.$((MINOR + 1)).0"
MAJOR_V="$((MAJOR + 1)).0.0"

HEADER="Current iOS version: $CURRENT. Choose the version to upload"
$BETA && HEADER="$HEADER (internal TestFlight)"
CHOICE=$(gum choose --header "$HEADER" \
  --selected "$CURRENT  same (new build)" \
  "$CURRENT  same (new build)" "$PATCH_V  patch" "$MINOR_V  minor" "$MAJOR_V  major" "custom")

case $CHOICE in
  custom) VERSION=$(gum input --header "Enter version" --placeholder "x.y.z") ;;
  *)      VERSION=${CHOICE%% *} ;;
esac

[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must be in x.y.z format"; exit 1; }

# Timestamp build numbers stay unique even when the same commit is uploaded twice
BUILD_NUMBER=$(date +%Y%m%d%H%M)
if $BETA; then
  TAG="ios-beta-v$VERSION-$BUILD_NUMBER"
else
  TAG="ios-v$VERSION-$BUILD_NUMBER"
fi
BUILD=build/ios

# 1b. Generate the CloudKit schema from the models, commit it if changed, and deploy it to Production
if [[ "${SKIP_CLOUDKIT_CHECK:-0}" != "1" ]]; then
  bash scripts/cloudkit-schema.sh release
fi

# 1c. Test Message for external TestFlight testers
if ! $BETA; then
  NOTES_FILE=$(mktemp -t rede-what-to-test)
  zsh -f scripts/what-to-test.zsh "$NOTES_FILE" "$(git log --format='- %s' --no-merges -E --grep='^(feat|fix|perf)(\(ios\))?:' "${LATEST:+$LATEST..}HEAD")"
  NOTES=$(<"$NOTES_FILE")
  rm "$NOTES_FILE"
  [[ -n $NOTES ]] || { echo "Test Message cannot be empty"; exit 1; }
fi

# 2. Archive (= Xcode → Product → Archive)
rm -rf $BUILD
gum spin --title "Building $VERSION ($BUILD_NUMBER)…" --show-error -- \
  xcodebuild archive -quiet -allowProvisioningUpdates "${ASC_AUTH[@]}" \
    -scheme "Rede iOS" -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath $BUILD/Rede.xcarchive \
    -derivedDataPath build/DerivedData \
    MARKETING_VERSION=$VERSION \
    CURRENT_PROJECT_VERSION=$BUILD_NUMBER

# 3. Export and upload (= Organizer → Distribute App → TestFlight)
gum spin --title "Uploading to App Store Connect…" --show-error -- \
  xcodebuild -exportArchive -quiet -allowProvisioningUpdates "${ASC_AUTH[@]}" \
    -archivePath $BUILD/Rede.xcarchive \
    -exportOptionsPlist scripts/ExportOptions-iOS.plist \
    -exportPath $BUILD/export

# 4. Push branch and tag the uploaded commit
git tag "$TAG"
git push --quiet origin "$BRANCH" "$TAG"
echo "Pushed branch $BRANCH -> origin/$BRANCH"
echo "Pushed tag $TAG -> origin/$TAG"

if $BETA; then
  echo "Uploaded $TAG — internal testers get it automatically once App Store Connect finishes processing"
  exit 0
fi

# 5. Wait for processing, then hand the build to external testers
echo "Waiting for App Store Connect to process ${BUILD_NUMBER}…"
while :; do
  BUILD_JSON=$(asc GET "builds?filter[app]=$APP_ID&filter[version]=$BUILD_NUMBER&include=buildBetaDetail")
  STATE=$(jq -r '.data[0].attributes.processingState // empty' <<< "$BUILD_JSON")
  EXTERNAL_STATE=$(jq -r '.included[]? | select(.type == "buildBetaDetails") | .attributes.externalBuildState // empty' <<< "$BUILD_JSON")
  case $STATE in
    FAILED|INVALID) echo "Build processing $STATE"; exit 1 ;;
  esac
  [[ $STATE == VALID && $EXTERNAL_STATE == READY_FOR_BETA_SUBMISSION ]] && break
  sleep 30
done
BUILD_ID=$(jq -r '.data[0].id' <<< "$BUILD_JSON")

LOCALIZATION_ID=$(asc GET "betaBuildLocalizations?filter[build]=$BUILD_ID&filter[locale]=zh-Hans" | jq -r '.data[0].id')
asc PATCH "betaBuildLocalizations/$LOCALIZATION_ID" "$(jq -n --arg id "$LOCALIZATION_ID" --arg notes "$NOTES" \
  '{data: {type: "betaBuildLocalizations", id: $id, attributes: {whatsNew: $notes}}}')" > /dev/null

asc POST "builds/$BUILD_ID/relationships/betaGroups" \
  "{\"data\":[{\"type\":\"betaGroups\",\"id\":\"$BETA_GROUP_ID\"}]}" > /dev/null

asc POST betaAppReviewSubmissions \
  "{\"data\":{\"type\":\"betaAppReviewSubmissions\",\"relationships\":{\"build\":{\"data\":{\"type\":\"builds\",\"id\":\"$BUILD_ID\"}}}}}" > /dev/null

echo "Submitted $TAG for Beta App Review — testers get it automatically once approved"
