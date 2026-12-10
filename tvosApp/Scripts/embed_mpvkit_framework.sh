#!/bin/sh
set -eu

# MPVKitDynamic is built as a dynamic SwiftPM product so its internal FFmpeg
# n9.0.2 symbols stay isolated from AetherEngine's AetherLib* (FFmpeg n8.1)
# frameworks. Xcode does not consistently embed dynamic SwiftPM library
# products into NuvioTV.app/Frameworks for simulator or archive builds, so copy
# it here when absent or outdated.

app_frameworks_dir=""
if [ -n "${FRAMEWORKS_FOLDER_PATH:-}" ]; then
    app_frameworks_dir="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
fi
if [ -z "$app_frameworks_dir" ]; then
    app_wrapper="${WRAPPER_NAME:-${PRODUCT_NAME}.app}"
    app_frameworks_dir="${TARGET_BUILD_DIR}/${app_wrapper}/Frameworks"
fi

source_framework=""
for candidate in \
    "${BUILT_PRODUCTS_DIR}/PackageFrameworks/MPVKitDynamic.framework" \
    "${BUILT_PRODUCTS_DIR}/MPVKitDynamic.framework"
do
    if [ -d "$candidate" ] && [ -f "$candidate/MPVKitDynamic" ]; then
        source_framework="$(cd -P "$candidate" && pwd)"
        break
    fi
done

if [ -z "$source_framework" ]; then
    echo "error: Could not locate built MPVKitDynamic.framework under BUILT_PRODUCTS_DIR (${BUILT_PRODUCTS_DIR:-unset})." >&2
    exit 1
fi

dest_framework="${app_frameworks_dir}/MPVKitDynamic.framework"
mkdir -p "$app_frameworks_dir"
rm -rf "$dest_framework"
/usr/bin/ditto "$source_framework" "$dest_framework"

if [ "${CODE_SIGNING_ALLOWED:-NO}" = "YES" ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY}" --timestamp=none --preserve-metadata=identifier,entitlements,flags "$dest_framework"
elif [ "${PLATFORM_NAME:-}" = "appletvsimulator" ]; then
    /usr/bin/codesign --force --sign - --timestamp=none "$dest_framework"
fi
