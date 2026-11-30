#!/bin/bash
# Build the independent Manager using only the macOS SDK, CMake and Ninja.
set -euo pipefail
[ "$#" -eq 2 ] || { echo 'Usage: bash tools/build-manager.sh VERSION OUTPUT_DIRECTORY' >&2; exit 2; }
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo 'Native arm64 macOS is required.' >&2; exit 1; }
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
VERSION=$1
[ "$VERSION" = "$(cat "$ROOT/manager/VERSION")" ] || { echo 'Manager version does not match source.' >&2; exit 1; }
mkdir -p "$2"
OUTPUT=$(cd "$2" && pwd -P)
BUILD="${RSTUDIO_MANAGER_BUILD_DIR:-$ROOT/.cache/manager-build}"
cmake -S "$ROOT/manager" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release \
 -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DCMAKE_INSTALL_PREFIX=/Applications
cmake --build "$BUILD" --parallel "${BUILD_JOBS:-3}"
PAYLOAD=$(mktemp -d "$BUILD/payload.XXXXXX")
COMPONENTS=$(mktemp "$BUILD/components.XXXXXX")
trap 'rm -rf "$PAYLOAD"; rm -f "$COMPONENTS"' EXIT
DESTDIR="$PAYLOAD" cmake --install "$BUILD"
APP="$PAYLOAD/Applications/RStudioServerManager.app"
[ "$(/usr/bin/lipo -archs "$APP/Contents/MacOS/RStudioServerManager")" = arm64 ]
/usr/bin/codesign --force --deep --sign "${RSTUDIO_MACOS_SIGN_IDENTITY:--}" "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
/usr/bin/pkgbuild --analyze --root "$PAYLOAD" "$COMPONENTS"
/usr/bin/plutil -replace '0.BundleIsRelocatable' -bool false "$COMPONENTS"
/usr/bin/plutil -replace '0.BundleIsVersionChecked' -bool false "$COMPONENTS"
args=(--root "$PAYLOAD" --component-plist "$COMPONENTS" --scripts "$ROOT/manager/package/scripts"
 --identifier org.rstudio.RStudioServerManager.pkg --version "$VERSION" --install-location / --ownership recommended)
if [ -n "${RSTUDIO_MACOS_INSTALLER_IDENTITY:-}" ]; then args+=(--sign "$RSTUDIO_MACOS_INSTALLER_IDENTITY"); fi
/usr/bin/pkgbuild "${args[@]}" "$OUTPUT/RStudioServerManager-$VERSION-arm64.pkg"
