#!/bin/sh

set -e
set -o pipefail

if ! [ -x "$(command -v xcpretty)" ] ; then
    echo 'xcpretty is not found, aborting. (https://github.com/xcpretty/xcpretty)'
    exit -1
fi

if ! [ -x "$(command -v create-dmg)" ] ; then
    echo 'create-dmg is not found, aborting. (https://github.com/create-dmg/create-dmg)'
    exit -1
fi

# https://github.com/xcpretty/xcpretty/issues/48
export LC_CTYPE=en_US.UTF-8

# get current directory
SCRIPTS_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"

# allocate a dir for build artifacts
BUILD_DIR="${SCRIPTS_DIR}/build_unsigned.tmp"
mkdir "${BUILD_DIR}"

LOG_FILE=${BUILD_DIR}/xcodebuild.log

# all builds paths will be relative to ROOT_DIR
ROOT_DIR=$(cd "$SCRIPTS_DIR/.." && pwd)
XCODEPROJ="../Source/NimbleCommander/NimbleCommander.xcodeproj"
PBUDDY=/usr/libexec/PlistBuddy

XC="xcodebuild \
 -project ${XCODEPROJ} \
 -scheme NimbleCommander-NonMAS \
 -configuration Release \
 CODE_SIGNING_ALLOWED=NO \
 CODE_SIGN_IDENTITY= \
 DEVELOPMENT_TEAM= \
 PROVISIONING_PROFILE_SPECIFIER= \
 CODE_SIGN_ENTITLEMENTS= \
 SYMROOT=${BUILD_DIR} \
 OBJROOT=${BUILD_DIR} \
 -parallelizeTargets"

APP_DIR=$($XC -showBuildSettings | grep " BUILT_PRODUCTS_DIR =" | sed -e 's/.*= *//' )
APP_NAME=$($XC -showBuildSettings | grep " FULL_PRODUCT_NAME =" | sed -e 's/.*= *//' )
APP_PATH=$APP_DIR/$APP_NAME

$XC build | tee -a ${LOG_FILE} | xcpretty
    
cp -R "${APP_PATH}" ./

# The build number is the number of commits: it only ever grows, which is what Sparkle compares
# against the appcast items when checking for updates.
BUILD=$(git -C "${ROOT_DIR}" rev-list --count HEAD)
$PBUDDY -c "Set :CFBundleVersion ${BUILD}" "${APP_NAME}/Contents/Info.plist"

# The build leaves only the linker's ad-hoc signature on the main executable: the resources and
# Info.plist are not sealed. Sparkle rejects such an update as "improperly signed", so sign the
# whole bundle ad-hoc after the last change to it, and check the result.
codesign --force --deep --sign - "${APP_NAME}"
codesign --verify --deep --strict "${APP_NAME}"

VERSION=$( $PBUDDY -c "Print CFBundleShortVersionString" "${APP_NAME}/Contents/Info.plist" )

DMG_NAME="nimble-commander-fork-unsigned-${VERSION}(${BUILD}).dmg"

# create-dmg lays out the window through Finder and AppleScript, which sometimes fails on CI runners
# ("Can't get disk (-1728)", "hdiutil: detach failed"). Try up to 3 times and clean up in between.
ATTEMPT=1
until create-dmg \
 --volname "Nimble Commander-Fork Unsigned" \
 --window-pos 200 200 \
 --window-size 610 386 \
 --background "dmg/background.png" \
 --text-size 12 \
 --icon-size 128 \
 --icon "${APP_NAME}" 176 192 \
 --app-drop-link 432 192 \
 "${DMG_NAME}" \
 "${APP_NAME}"
do
    if [ "${ATTEMPT}" -ge 3 ]; then
        echo "create-dmg failed ${ATTEMPT} times, giving up" >&2
        exit 1
    fi
    echo "create-dmg failed on attempt ${ATTEMPT}, retrying" >&2
    for VOLUME in /Volumes/dmg.*; do
        [ -d "${VOLUME}" ] && hdiutil detach "${VOLUME}" -force -quiet || true
    done
    rm -f "${DMG_NAME}" rw.*.dmg
    ATTEMPT=$((ATTEMPT + 1))
    sleep 10
done
