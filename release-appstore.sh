#!/bin/bash
# Build (and optionally validate/upload) the App Store artifacts for both
# App Store targets: CalMirror (iOS/iPadOS) and CalMirrorMac (macOS).
#
# SIGNING
# -------
# Archives are signed for DISTRIBUTION at archive time, using manually managed
# App Store profiles. That matters: Xcode-managed profiles cannot be used with
# manual signing ("is Xcode managed, but signing settings require a manually
# managed profile"), and automatic signing insists on a DEVELOPMENT profile,
# which a team with no registered devices cannot mint.
#
# Earlier revisions of this script worked around that by archiving unsigned (or
# ad-hoc) and letting -exportArchive apply the signature. Do not go back to it.
# Those builds passed `altool --validate-app` and were then REJECTED by App
# Review on both platforms. The binaries were missing what a real distribution
# archive carries -- beta-reports-active, get-task-allow=false, an embedded
# profile -- and on macOS the app-sandbox entitlement was dropped entirely,
# because entitlements are embedded at SIGNING time.
#
# The profiles are created once (App Store Connect > Certificates, Identifiers
# & Profiles, or the API) and named below. If they are missing or expired,
# regenerate them rather than reintroducing the unsigned path.
#
# TOOLCHAIN
# ---------
# App Store Connect expects binaries from a RELEASE Xcode, not a beta. This
# script prints the toolchain it used and warns if it looks like a beta.
# Override with CM_XCODEBUILD if the selected Xcode is not the one you want:
#   CM_XCODEBUILD=/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild
#
# USAGE
#   ./release-appstore.sh                build + export both targets
#   ./release-appstore.sh --validate     ... then altool --validate-app
#   ./release-appstore.sh --upload       ... then altool --upload-app
#   ./release-appstore.sh --ios          only the iOS target (also --mac)
#
# --validate/--upload need an App Store Connect API key. The .p8 lives in
# ~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8, and you must export:
#   CM_ASC_KEY_ID=<KEYID>      # the <KEYID> from that filename
#   CM_ASC_ISSUER=<ISSUER_ID>  # Users and Access > Integrations > App Store Connect API
# Neither value is stored in this repo.

set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST="$DIR/dist"
XCB="${CM_XCODEBUILD:-$(xcrun -f xcodebuild)}"
IOS_PROFILE="${CM_IOS_PROFILE:-cal-mirror iOS App Store (manual)}"
MAC_PROFILE="${CM_MAC_PROFILE:-cal-mirror Mac App Store (manual)}"

DO_VALIDATE=0; DO_UPLOAD=0; WANT_IOS=1; WANT_MAC=1
for arg in "$@"; do
  case "$arg" in
    --validate) DO_VALIDATE=1 ;;
    --upload)   DO_UPLOAD=1 ;;
    --ios)      WANT_MAC=0 ;;
    --mac)      WANT_IOS=0 ;;
    -h|--help)  sed -n '2,40p' "$0"; exit 0 ;;
    *) echo "unknown flag: $arg" >&2; exit 2 ;;
  esac
done

# Capture once rather than piping: `| head -1` and `| grep -q` exit early,
# which SIGPIPEs xcodebuild and trips `set -o pipefail` before we print a thing.
XCODE_VER_ALL="$("$XCB" -version 2>/dev/null || true)"
XCODE_VER="${XCODE_VER_ALL%%$'\n'*}"
echo "==> Toolchain: $XCODE_VER  ($XCB)"
if printf '%s' "$XCODE_VER_ALL" | grep -qi beta; then
  echo "    WARNING: this looks like a beta Xcode. App Store Connect normally"
  echo "    rejects beta-built binaries — set CM_XCODEBUILD to a release Xcode."
fi

# Keep the .xcodeproj in step with project.yml. They are gitignored and
# regenerated, so a stale one silently ships the wrong version or team.
if command -v xcodegen >/dev/null 2>&1; then
  echo "==> Regenerating Xcode projects from project.yml"
  (cd "$DIR/apple/ios" && xcodegen generate >/dev/null)
  (cd "$DIR/apple/mac" && xcodegen generate >/dev/null)
else
  echo "    xcodegen not found — using the existing .xcodeproj as-is"
fi

mkdir -p "$DIST"

# write_export_options <path>
write_export_options() {   # $1=path $2=profile name $3=ios|mac
  # macOS App Store exports sign TWO things with TWO different certificates: the
  # .app with Apple Distribution, and the .pkg with "3rd Party Mac Developer
  # Installer". Without installerSigningCertificate, Xcode tries to match the
  # installer cert against the app's provisioning profile and fails with:
  #   Provisioning profile "..." doesn't include signing certificate
  #   "3rd Party Mac Developer Installer: ...".
  local installer=""
  if [ "$3" = mac ]; then
    installer='  <key>installerSigningCertificate</key><string>3rd Party Mac Developer Installer</string>'
  fi
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>teamID</key><string>VAAN252QS8</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key>
  <dict><key>io.github.mattbaylor.cal-mirror</key><string>$2</string></dict>
  <key>destination</key><string>export</string>
  <key>uploadSymbols</key><true/>
  <!-- Do not let the export silently renumber the build. Left at its default
       (true), -exportArchive asks App Store Connect whether the build number is
       taken and quietly increments it, so the artifact stops matching
       project.yml. Version bumps belong in the spec, in a commit. -->
  <key>manageAppVersionAndBuildNumber</key><false/>
$installer
</dict>
</plist>
PLIST
}

# build_target <scheme> <project> <archive-name> <export-dir> <ios|mac>
build_target() {
  local scheme="$1" project="$2" name="$3" outdir="$4" platform="$5"
  local archive="$DIST/$name.xcarchive" opts="$DIST/ExportOptions-$name.plist"
  local dest=() sign=()
  # Both platforms get an explicit destination: bash 3.2 (which macOS ships)
  # treats "${empty[@]}" as unbound under `set -u`, and naming the Mac
  # destination also avoids xcodebuild's "multiple matching destinations" warning.

  # See the header: macOS must be ad-hoc signed to carry its entitlements, and
  # iOS must be unsigned because it cannot be ad-hoc signed at all.
  local profile
  if [ "$platform" = ios ]; then
    dest=(-destination 'generic/platform=iOS'); profile="$IOS_PROFILE"
  else
    dest=(-destination 'generic/platform=macOS'); profile="$MAC_PROFILE"
  fi
  sign=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution"
        PROVISIONING_PROFILE_SPECIFIER="$profile")

  # The build's key for reserving an askwhen.me subdomain, from AW_HOLD_KEY.
  # Unset locally, and the app then simply cannot reserve a name — every other
  # path works, so nobody needs a production value to build this. It is not a
  # secret (anyone with the app can read it out of the bundle); it is a floor
  # under the one unauthenticated write the service has. See AskwhenClient.
  local holdkey=()
  if [ -n "${AW_HOLD_KEY:-}" ]; then
    holdkey=(AW_HOLD_KEY="$AW_HOLD_KEY")
    echo "==> Build carries an askwhen.me hold key"
  else
    echo "==> No AW_HOLD_KEY: this build cannot reserve subdomain names"
  fi

  echo "==> Archiving $scheme (distribution signing happens on export)"
  rm -rf "${archive:?}" "${DIST:?}/${outdir:?}"
  "$XCB" -scheme "$scheme" -project "$project" -configuration Release \
    "${dest[@]}" -archivePath "$archive" "${sign[@]}" "${holdkey[@]+"${holdkey[@]}"}" \
    archive >/dev/null

  # App Store Connect ACCEPTS an upload missing CFBundleIconName and only then
  # rejects the build as Invalid Binary (ITMS-90713); altool --validate-app does
  # not catch it. Both targets set GENERATE_INFOPLIST_FILE: NO, so whether Xcode
  # injects the key from ASSETCATALOG_COMPILER_APPICON_NAME varies by Xcode
  # version (26.6 did for macOS, 26.3 does not) — which is why both Info.plists
  # now declare it outright. Fail here instead of a day later.
  local app plist
  app="$(find "$archive/Products/Applications" -maxdepth 1 -name '*.app' 2>/dev/null | head -1)"
  # iOS keeps Info.plist at the bundle root; macOS keeps it under Contents/.
  # Checking only the iOS location made this guard fire on every Mac build.
  plist="$app/Info.plist"
  [ -f "$plist" ] || plist="$app/Contents/Info.plist"
  if [ -n "$app" ] && ! plutil -extract CFBundleIconName raw "$plist" >/dev/null 2>&1; then
    echo "ERROR: CFBundleIconName is missing from $(basename "$app") ($plist)." >&2
    echo "       Add it to the target's Info.plist (value: the asset-catalog" >&2
    echo "       icon set name, e.g. AppIcon) or the build will be rejected." >&2
    exit 1
  fi

  # A build signed without these still runs: it just shows nothing about iCloud,
  # or can't reach AskWhen.me from the Mac's sandbox. So it is checked here.
  local need ents
  ents="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)"
  for need in com.apple.developer.ubiquity-kvstore-identifier \
      $([ "$platform" = mac ] && echo com.apple.security.network.client); do
    case "$ents" in
      *"$need"*) ;;
      *) echo "ERROR: $(basename "$app") is signed without $need." >&2; exit 1 ;;
    esac
  done

  echo "==> Exporting $scheme with the Apple Distribution certificate"
  write_export_options "$opts" "$profile" "$platform"
  "$XCB" -exportArchive -archivePath "$archive" -exportOptionsPlist "$opts" \
    -exportPath "$DIST/$outdir" -allowProvisioningUpdates >/dev/null
}

# asc_args — the shared altool authentication flags
asc_args() {
  : "${CM_ASC_KEY_ID:?set CM_ASC_KEY_ID (the <KEYID> in AuthKey_<KEYID>.p8)}"
  : "${CM_ASC_ISSUER:?set CM_ASC_ISSUER (App Store Connect issuer id)}"
  echo "--apiKey $CM_ASC_KEY_ID --apiIssuer $CM_ASC_ISSUER"
}

# ship <file> <platform>
# altool can exit 0 on a delivery it did NOT perform: it prints "ERROR: ..." and
# "Failed to upload package." and still returns success. Three consecutive
# release runs therefore reported green while App Store Connect rejected every
# build ("The bundle version must be higher than the previously uploaded
# version"), which is indistinguishable from a working release until you go
# looking for the build and it is not there.
#
# So the exit code is necessary but not sufficient: scan the output too, and
# fail on either.
#
# One ERROR line is noise: on the xcode-27 runner the uploader logs "Failed to
# create URL for 'CDUploaderStateInfoResumeFilePath'" (it has nowhere to keep a
# resume file) next to UPLOAD SUCCEEDED. That stopped 2.0.3 after the iOS
# upload had landed (27 Dec 2026), so it alone is left out of the scan.
run_altool() {
  local mode="$1" file="$2" platform="$3" out rc=0
  # shellcheck disable=SC2046
  out="$(xcrun altool "$mode" -f "$file" -t "$platform" $(asc_args) 2>&1)" || rc=$?
  printf '%s\n' "$out"
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -v 'CDUploaderStateInfoResumeFilePath' \
      | grep -qiE 'ERROR:|Failed to (upload|validate)'; then
    echo "::error::altool $mode failed for $(basename "$file") — see the output above" >&2
    return 1
  fi
}

ship() {
  local file="$1" platform="$2"
  [ -f "$file" ] || { echo "missing artifact: $file" >&2; exit 1; }
  if [ "$DO_VALIDATE" = 1 ]; then
    echo "==> Validating $(basename "$file")"
    run_altool --validate-app "$file" "$platform"
  fi
  if [ "$DO_UPLOAD" = 1 ]; then
    echo "==> Uploading $(basename "$file") — this publishes to App Store Connect"
    run_altool --upload-app "$file" "$platform"
  fi
}

# Each platform's own numbers: the two can differ (Mac 2.0.1 shipped while
# iOS 2.0 was still in review), and naming the Mac archive after the iOS
# version would be a label that lies.
setting() { grep -m1 "$1" "$DIR/apple/$2/project.yml" | tr -d ' "' | cut -d: -f2; }
VERSION="$(setting MARKETING_VERSION ios)"
MAC_VERSION="$(setting MARKETING_VERSION mac)"
[ "$WANT_IOS" = 1 ] && echo "==> iOS $VERSION (build $(setting CURRENT_PROJECT_VERSION ios))"
[ "$WANT_MAC" = 1 ] && echo "==> macOS $MAC_VERSION (build $(setting CURRENT_PROJECT_VERSION mac))"

if [ "$WANT_IOS" = 1 ]; then
  build_target CalMirror "$DIR/apple/ios/CalMirror.xcodeproj" \
    "CalMirror-$VERSION" ios-export ios
  ship "$DIST/ios-export/CalMirror.ipa" ios
fi

if [ "$WANT_MAC" = 1 ]; then
  build_target CalMirrorMac "$DIR/apple/mac/CalMirrorMac.xcodeproj" \
    "CalMirrorMac-$MAC_VERSION" mac-export mac
  ship "$DIST/mac-export/cal-mirror.pkg" macos
fi

echo
echo "==> Artifacts"
ls -1 "$DIST"/ios-export/*.ipa "$DIST"/mac-export/*.pkg 2>/dev/null || true
if [ "$DO_UPLOAD" = 0 ]; then
  echo
  echo "Not uploaded. To validate or ship:"
  echo "  export CM_ASC_KEY_ID=... CM_ASC_ISSUER=..."
  echo "  ./release-appstore.sh --validate     # then --upload"
fi
