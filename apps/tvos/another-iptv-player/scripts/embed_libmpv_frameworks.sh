#!/bin/sh
# Wraps prepared libmpv/FFmpeg dylibs from LinkStaging into standard tvOS .framework
# bundles inside the app's Frameworks folder and rewrites @rpath install names.
# App Store Connect requires dynamic libraries on tvOS/iOS to be packaged as .framework
# bundles (bare .dylib files in Frameworks/ trigger ITMS-90426).

set -eo pipefail

SRC="${SRCROOT}/Vendor/libmpv/LinkStaging/${PLATFORM_NAME}"
DEST="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
APP_BIN="${TARGET_BUILD_DIR}/${EXECUTABLE_PATH}"

if [ ! -d "$SRC" ]; then
  echo "error: run 'Prepare libmpv link paths' first (missing $SRC)" >&2
  exit 1
fi

case "${PLATFORM_NAME}" in
  appletvos)
    SUPPORTED_PLATFORM="AppleTVOS"
    ;;
  appletvsimulator)
    SUPPORTED_PLATFORM="AppleTVSimulator"
    ;;
  *)
    SUPPORTED_PLATFORM="AppleTVOS"
    ;;
esac

mkdir -p "$DEST"
# Remove any legacy bare .dylib files so App Store Connect never sees loose dylibs.
rm -f "$DEST"/*.dylib

# Collect all dylib stems first.
STEMS=""
for lib in "$SRC"/*.dylib; do
  [ -f "$lib" ] || continue
  stem=$(basename "$lib" .dylib)
  STEMS="$STEMS $stem"
done

# 1. Create .framework bundles and set each framework's LC_ID_DYLIB.
for stem in $STEMS; do
  fw_dir="$DEST/${stem}.framework"
  fw_bin="$fw_dir/${stem}"
  rm -rf "$fw_dir"
  mkdir -p "$fw_dir"
  cp "$SRC/${stem}.dylib" "$fw_bin"
  chmod +x "$fw_bin"

  cat > "$fw_dir/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>${stem}</string>
	<key>CFBundleIdentifier</key>
	<string>com.mtahca.odinstream.tv.${stem}</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>${stem}</string>
	<key>CFBundlePackageType</key>
	<string>FMWK</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>${SUPPORTED_PLATFORM}</string>
	</array>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>MinimumOSVersion</key>
	<string>18.0</string>
</dict>
</plist>
EOF

  /usr/bin/install_name_tool -id "@rpath/${stem}.framework/${stem}" "$fw_bin"
done

# 2. Rewrite all inter-library @rpath/<dep>.dylib references inside every framework
#    binary AND inside the main app executable to @rpath/<dep>.framework/<dep>.
rewrite_refs() {
  target_bin="$1"
  [ -f "$target_bin" ] || return 0
  linked=$(/usr/bin/otool -L "$target_bin" | /usr/bin/awk '/@rpath\/.*\.dylib/{print $1}')
  for ref in $linked; do
    dep_stem=$(basename "$ref" .dylib)
    if [ -d "$DEST/${dep_stem}.framework" ]; then
      /usr/bin/install_name_tool -change "$ref" "@rpath/${dep_stem}.framework/${dep_stem}" "$target_bin"
    fi
  done
}

for stem in $STEMS; do
  rewrite_refs "$DEST/${stem}.framework/${stem}"
done
rewrite_refs "$APP_BIN"

# 3. Sign each .framework bundle cleanly.
SIGN="${EXPANDED_CODE_SIGN_IDENTITY:-}"
if [ -z "$SIGN" ]; then
  SIGN="${CODE_SIGN_IDENTITY:--}"
fi
if [ -z "$SIGN" ]; then
  SIGN="-"
fi

for stem in $STEMS; do
  /usr/bin/codesign --force --sign "$SIGN" --timestamp=none \
    --generate-entitlement-der "$DEST/${stem}.framework"
done
