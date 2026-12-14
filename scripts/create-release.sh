#!/bin/bash
# create-release.sh — Bump version, build, sign, notarize, and produce a DMG in dist/
# Usage: ./scripts/create-release.sh [version]
#        If no version is given, patch version is auto-bumped.
#
# After this script succeeds, run ./scripts/deploy-release.sh to push to GitHub.

set -e

echo "🚀 Hum Release Builder"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

# ── Preflight: must be at repo root ───────────────────────────────────────────
PROJECT_FILE="speaktype.xcodeproj/project.pbxproj"
CHANGELOG="CHANGELOG.md"

if [ ! -f "$PROJECT_FILE" ]; then
  echo "❌ Error: Must run from project root"
  exit 1
fi

# ── Preflight: no uncommitted changes ─────────────────────────────────────────
if ! git diff-index --quiet HEAD --; then
  echo "❌ Error: You have uncommitted changes"
  echo ""
  git status --short
  exit 1
fi

# ── Step 1: Determine version ──────────────────────────────────────────────────
CURRENT_VERSION=$(perl -ne 'print $1 and exit if /MARKETING_VERSION = ([^;]+);/' "$PROJECT_FILE")

if [ -z "$1" ]; then
  MAJOR=$(echo "$CURRENT_VERSION" | cut -d. -f1)
  MINOR=$(echo "$CURRENT_VERSION" | cut -d. -f2)
  PATCH=$(echo "$CURRENT_VERSION" | cut -d. -f3)
  VERSION="${MAJOR}.${MINOR}.$((PATCH + 1))"
  echo "📈 Auto-bumping: v${CURRENT_VERSION} → v${VERSION}"
else
  VERSION="$1"
  if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "❌ Error: Version must be semver (e.g., 1.2.3)"
    exit 1
  fi
  echo "📋 Using specified version: v${VERSION}"
fi
echo ""

# ── Step 2: Bump version in project ───────────────────────────────────────────
echo "🔢 Updating version numbers..."
perl -0pi -e "s/(MARKETING_VERSION = )[^;]+;/\${1}${VERSION};/g" "$PROJECT_FILE"

CURRENT_BUILD=$(perl -ne 'print $1 and exit if /CURRENT_PROJECT_VERSION = (\d+);/' "$PROJECT_FILE")
NEXT_BUILD=$((CURRENT_BUILD + 1))
perl -0pi -e "s/(CURRENT_PROJECT_VERSION = )\d+;/\${1}${NEXT_BUILD};/g" "$PROJECT_FILE"

echo "  Version : v${VERSION}"
echo "  Build   : ${NEXT_BUILD}"

# ── Step 3: Update CHANGELOG ──────────────────────────────────────────────────
if [ -f "$CHANGELOG" ]; then
  echo ""
  echo "📝 Updating CHANGELOG..."
  RELEASE_DATE=$(date +%Y-%m-%d)
  perl -0pi -e "s/## \[Unreleased\]\n- \n/## [Unreleased]\n- \n\n## [${VERSION}] - ${RELEASE_DATE}\n- \n/" "$CHANGELOG"
fi

# ── Step 4: Commit + tag (local only) ─────────────────────────────────────────
echo ""
echo "💾 Creating release commit + tag (local only)..."
git add "$PROJECT_FILE" "$CHANGELOG"
git commit -m "release: v${VERSION}"
git tag "v${VERSION}"
echo "📌 Tagged: v${VERSION}"

# ── Step 5: Check notarization credentials ────────────────────────────────────
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🔐 Checking notarization credentials..."
echo ""

# Notarization login: an App Store Connect API key when one is on this Mac
# (~/.appstoreconnect/private/AuthKey_<id>.p8 plus ~/.appstoreconnect/issuer_id,
# or ASC_KEY_PATH / ASC_KEY_ID / ASC_ISSUER_ID), else the "AC_PASSWORD" keychain profile.
ASC_KEY_PATH="${ASC_KEY_PATH:-$(ls "$HOME"/.appstoreconnect/private/AuthKey_*.p8 2>/dev/null | head -n 1)}"
ASC_KEY_ID="${ASC_KEY_ID:-$(basename "${ASC_KEY_PATH:-x}" .p8 | sed 's/^AuthKey_//')}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-$(cat "$HOME/.appstoreconnect/issuer_id" 2>/dev/null)}"
if [ -f "$ASC_KEY_PATH" ] && [ -n "$ASC_ISSUER_ID" ]; then
  NOTARY_AUTH=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
else
  NOTARY_AUTH=(--keychain-profile "AC_PASSWORD")
fi

if ! xcrun notarytool history "${NOTARY_AUTH[@]}" &>/dev/null; then
  echo "❌ Keychain profile 'AC_PASSWORD' not found"
  echo ""
  echo "You need an app-specific password for notarization."
  echo "  1. Go to: https://appleid.apple.com"
  echo "  2. Sign in with the Apple ID for Team XDBG7P4V96"
  echo "  3. Security → App-Specific Passwords → Generate"
  echo ""
  read -p "Enter app-specific password: " -s APP_PASSWORD
  echo ""
  [ -z "$APP_PASSWORD" ] && { echo "❌ Password required"; exit 1; }

  xcrun notarytool store-credentials "AC_PASSWORD" \
    --apple-id "ludvig@ludvighedin.com" \
    --team-id "XDBG7P4V96" \
    --password "$APP_PASSWORD"
  echo ""
  echo "✅ Credentials stored. Continuing..."
  echo ""
fi

APPLE_TEAM_ID="${APPLE_TEAM_ID:-XDBG7P4V96}"

# ── Step 6: Build ─────────────────────────────────────────────────────────────
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🏗️  Building Release..."
echo ""

xcodebuild -scheme "speaktype" \
  -configuration Release \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="Developer ID Application" \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" \
  ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime" \
  clean build

APP_PATH="build/Build/Products/Release/speaktype.app"
[ -z "$APP_PATH" ] && { echo "❌ Could not find speaktype.app!"; exit 1; }
[ -d "$APP_PATH" ] || { echo "❌ Release app not found at $APP_PATH"; exit 1; }

APP_BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP_PATH/Contents/Info.plist")
if [ "$APP_BUNDLE_ID" != "com.ludvighedin.speaktype" ]; then
  echo "❌ Refusing to package unexpected app bundle: $APP_BUNDLE_ID"
  exit 1
fi

echo ""
echo "🔍 Verifying app signature..."
codesign --verify --deep --strict "$APP_PATH"
echo "✅ App signature verified"

# ── Step 7: Create + sign DMG ─────────────────────────────────────────────────
mkdir -p dist
DMG_NAME="Hum-${VERSION}.dmg"
DMG_PATH="dist/${DMG_NAME}"

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "💿 Creating DMG..."

if [ ! -f "dmg-assets/dmg-background.png" ]; then
  cd dmg-assets
  python3 create-background.py 2>/dev/null || ./create-background.sh 2>/dev/null || echo "⚠️  Using default background"
  cd ..
fi

[ -f "$DMG_PATH" ] && rm "$DMG_PATH"

# The DMG holds the app as Hum.app so new installs get the new name.
DMG_SRC="$(mktemp -d)"
ditto "$APP_PATH" "$DMG_SRC/Hum.app"
chmod 755 "$DMG_SRC"
trap 'rm -rf "$DMG_SRC"' EXIT

# Styling the DMG opens a Finder window on screen. With LAYOUT_DMG=<an earlier Hum DMG> its
# window layout is copied instead, and nothing shows.
QUIET=()
if [ -n "$LAYOUT_DMG" ]; then
  LAYOUT_MOUNT="$(mktemp -d)"
  hdiutil attach "$LAYOUT_DMG" -nobrowse -readonly -mountpoint "$LAYOUT_MOUNT" >/dev/null
  LAYOUT_FILE="$(mktemp -d)/.DS_Store"
  cp "$LAYOUT_MOUNT/.DS_Store" "$LAYOUT_FILE"
  hdiutil detach "$LAYOUT_MOUNT" >/dev/null
  # Added to the mounted image: hdiutil leaves .DS_Store out of a copied folder.
  QUIET=(--skip-jenkins --add-file .DS_Store "$LAYOUT_FILE" 0 0)
fi

create-dmg ${QUIET[@]+"${QUIET[@]}"} \
  --volname "Hum" \
  --volicon "speaktype/Assets.xcassets/AppIcon.appiconset/icon_512x512.png" \
  --background "dmg-assets/dmg-background.png" \
  --window-pos 200 120 \
  --window-size 660 400 \
  --icon-size 160 \
  --icon "Hum.app" 180 170 \
  --hide-extension "Hum.app" \
  --app-drop-link 480 170 \
  "$DMG_PATH" \
  "$DMG_SRC"

echo ""
echo "🔐 Signing DMG..."
codesign --sign "Developer ID Application" --force --timestamp --options runtime "$DMG_PATH"
codesign --verify --deep --strict "$DMG_PATH"
echo "✅ DMG signed"

# ── Step 8: Notarize + staple ─────────────────────────────────────────────────
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🔒 Submitting for notarization (2-5 min)..."
echo ""

SUBMIT_OUTPUT=$(xcrun notarytool submit "$DMG_PATH" \
  "${NOTARY_AUTH[@]}" \
  --wait 2>&1)

echo "$SUBMIT_OUTPUT"
SUBMISSION_ID=$(echo "$SUBMIT_OUTPUT" | grep -E '^\s*id:' | head -1 | awk '{print $2}')

if echo "$SUBMIT_OUTPUT" | grep -q "status: Accepted"; then
  echo ""
  echo "📎 Stapling notarization ticket..."
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"

  echo ""
  echo "🔍 Final Gatekeeper check..."
  spctl --assess --type open --context context:primary-signature --verbose "$DMG_PATH" || true

  # Stable asset name for the website:
  # …/releases/latest/download/Hum.dmg (see website/src/lib/site.ts)
  STABLE_DMG="dist/Hum.dmg"
  cp -f "$DMG_PATH" "$STABLE_DMG"
  echo ""
  echo "Also wrote ${STABLE_DMG} (same build; upload with versioned DMG for stable URL)"

  # Write a small metadata file so deploy-release.sh can pick up the version/path
  echo "${VERSION}" > dist/.release-version
  echo "${DMG_PATH}"  > dist/.release-dmg

  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "🎉  Release built successfully!"
  echo "    DMG: ${DMG_PATH}"
  echo ""
  echo "Next step → push to GitHub:"
  echo "    ./scripts/deploy-release.sh"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
else
  echo ""
  echo "❌ Notarization failed!"
  if [ -n "$SUBMISSION_ID" ]; then
    echo ""
    echo "Fetching detailed logs..."
    xcrun notarytool log "$SUBMISSION_ID" "${NOTARY_AUTH[@]}"
  fi
  exit 1
fi
