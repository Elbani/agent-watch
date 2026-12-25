#!/bin/bash
# ./build.sh            build "build/Agent Watch.app"
# ./build.sh install    build, copy to /Applications and open. Signed if there's a "Developer ID Application"
#                       certificate, because macOS ignores the island's Allow and Deny buttons without one.
# ./build.sh release    build, sign with Developer ID, have Apple notarize it, and make a .dmg
#                       (needs a "Developer ID Application" certificate, and NOTARY_PROFILE set to the name of
#                       a login saved with "xcrun notarytool store-credentials")
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Agent Watch.app"
WIDGET="Contents/PlugIns/AgentWatchIsland.appex"
IDENTITY="Developer ID Application"
if [[ "${1:-}" == release ]]; then : "${NOTARY_PROFILE:?Set it to the name of your saved notarytool login}"; fi

# Nothing gets installed or released with failing tests.
if [[ -n "${1:-}" ]]; then ./test.sh > build/test.log || { grep -v "^ok" build/test.log; exit 1; }; fi

xcodebuild -project AgentWatch.xcodeproj -target AgentWatch -configuration Release -quiet \
    SYMROOT="$PWD/build/products" OBJROOT="$PWD/build/objects" CURRENT_PROJECT_VERSION="$(date +%Y%m%d%H%M%S)" build
rm -rf "$APP"
ditto "build/products/Release/Agent Watch.app" "$APP"
echo "Built $APP"

sign() { # Apple's timestamp server sometimes doesn't answer, so try a few times
    for attempt in 1 2 3 4 5; do
        codesign --force --timestamp --sign "$IDENTITY" "$@" && return
        sleep $((attempt * 3))
    done
    return 1
}

notarize() { # <file to upload> <file to attach the approval to>
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait | tee build/notarize.log
    grep -q "status: Accepted" build/notarize.log
    xcrun stapler staple "$2"
}

sign_app() {
    sign --options runtime --entitlements Config/Widget.entitlements "$APP/$WIDGET"
    sign --options runtime --entitlements Config/App.entitlements "$APP"
    codesign --verify --deep --strict "$APP"
}

if [[ "${1:-}" == release ]]; then
    # Debug info holds the paths of the folder it was built in.
    strip -S "$APP/Contents/MacOS/Agent Watch" "$APP/$WIDGET/Contents/MacOS/AgentWatchIsland"
    sign_app
    VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
    DMG="build/Agent-Watch-$VERSION.dmg"
    # The app is approved on its own first, so it also opens offline once copied out of the .dmg.
    ditto -c -k --keepParent "$APP" build/notarize.zip
    notarize build/notarize.zip "$APP"
    rm -rf build/dmg "$DMG"
    mkdir build/dmg
    ditto "$APP" "build/dmg/Agent Watch.app"
    ln -s /Applications build/dmg/Applications
    hdiutil create -quiet -volname "Agent Watch" -srcfolder build/dmg -format UDZO "$DMG"
    sign "$DMG"
    notarize "$DMG" "$DMG"
    rm -rf build/dmg build/notarize.zip
    echo "Ready to publish: $DMG"
fi

if [[ "${1:-}" == install ]]; then
    if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then sign_app
    else echo "No $IDENTITY certificate: Allow and Deny won't work in macOS's own island."; fi
    pkill -x "Agent Watch" || true
    rm -rf "/Applications/Agent Watch.app"
    ditto "$APP" "/Applications/Agent Watch.app"
    # macOS may have restarted the old widget in the meantime, and would go on using it.
    pkill -f "^/Applications/Agent Watch.app/$WIDGET/" || true
    # macOS also registers the widget inside the build folder, and may pick that one. Leave only the installed copy.
    for copy in "$PWD/build/products/Release/Agent Watch.app" "$PWD/$APP"; do
        pluginkit -r "$copy/$WIDGET" 2>/dev/null || true
    done
    pluginkit -a "/Applications/Agent Watch.app/$WIDGET"
    open "/Applications/Agent Watch.app"
fi
