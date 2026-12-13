#!/bin/sh
set -eu
cd -- "$(dirname -- "$0")"

APP_NAME="Lab599 Utility.app"
BIN_NAME="Lab599 Utility"

mkdir -p build "$APP_NAME/Contents/MacOS" "$APP_NAME/Contents/Resources"
test -s Resources/AppIcon.icns || test -s assets/AppIcon.icns || { echo "Missing app icon. Run sh build-icon.sh first." >&2; exit 1; }

if [ "${1:-}" = "--test" ] || [ "${1:-}" = "--test-only" ]; then
    sh tests/run-power-calibration-tests.sh
    sh tests/run-digital-controls-tests.sh
    sh tests/run-app-updater-tests.sh
    sh tests/run-startup-privacy-tests.sh
    sh tests/verify-help-guide.sh
    sh tests/run-dxcluster-tests.sh
    sh tests/run-cw-transmit-safety-tests.sh
    sh tests/run-media-gallery-safety-tests.sh
    sh tests/run-station-tests.sh
    sh tests/run-station-tuning-tests.sh
    sh tests/run-world-map-tests.sh
    sh tests/run-voice-keyer-tests.sh
    FW_PATH="../mtrx1.30.00.fw"
    [ -f "$FW_PATH" ] || FW_PATH="mtrx1.30.00.fw"
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Foundation \
        -IHeaders -ISources \
        tests/TransferTests.m Sources/TX500Transfer.m -o build/TransferTests
    echo "Running simulated transfer tests with $FW_PATH..."
    ./build/TransferTests "$FW_PATH"
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Foundation \
        -IHeaders -ISources \
        tests/TimeSyncTests.m Sources/TX500TimeSync.m -o build/TimeSyncTests
    ./build/TimeSyncTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Foundation \
        -IHeaders -ISources \
        tests/TimeDisciplineTests.m Sources/TX500TimeDiscipline.m Sources/TX500FT8Message.m -o build/TimeDisciplineTests
    ./build/TimeDisciplineTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Foundation \
        -IHeaders -ISources \
        tests/UtilityTests.m Sources/Lab599SerialPort.m Sources/TX500CATTest.m Sources/TX500Configuration.m Sources/TX500ProfilesAndBackup.m Sources/TX500SettingsModel.m -o build/UtilityTests
    UTILITY_TEST_HOME=$(mktemp -d /tmp/Lab599UtilityTests.XXXXXX)
    (trap 'rm -rf "$UTILITY_TEST_HOME"' EXIT; CFFIXED_USER_HOME="$UTILITY_TEST_HOME" ./build/UtilityTests)
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa -framework UniformTypeIdentifiers \
        -IHeaders -ISources \
        tests/SettingsEditorTests.m Sources/Lab599ToolsController.m Sources/TX500CATTest.m Sources/TX500Configuration.m Sources/TX500Transfer.m Sources/TX500ProfilesAndBackup.m Sources/TX500SettingsModel.m Sources/Lab599SerialPort.m -o build/SettingsEditorTests
    SETTINGS_TEST_HOME=$(mktemp -d /tmp/Lab599SettingsEditorTests.XXXXXX)
    (trap 'rm -rf "$SETTINGS_TEST_HOME"' EXIT; CFFIXED_USER_HOME="$SETTINGS_TEST_HOME" ./build/SettingsEditorTests)
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa \
        -IHeaders -ISources \
        tests/DriverAndDocsTests.m Sources/Lab599DriverController.m Sources/Lab599DocsController.m Sources/Lab599FirmwareCatalog.m Sources/TX500Transfer.m -o build/DriverAndDocsTests
    ./build/DriverAndDocsTests
    sh tests/run-firmware-catalog-security-tests.sh
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa -framework UniformTypeIdentifiers -framework Security \
        -IHeaders -ISources \
        tests/ModAndDetectionTests.m Sources/Lab599FirmwareCatalog.m Sources/TX500Transfer.m Sources/TX500ModEngine.m Sources/TX500ModController.m Sources/Lab599SerialPort.m Sources/TX500CATTest.m Sources/TX500SettingsModel.m -o build/ModAndDetectionTests
    ./build/ModAndDetectionTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa \
        -IHeaders -ISources \
        tests/TelemetryTests.m Sources/TX500TelemetryEngine.m Sources/Lab599SerialPort.m -o build/TelemetryTests
    ./build/TelemetryTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa \
        -IHeaders -ISources \
        tests/FeedbackTests.m Sources/Lab599FeedbackController.m -o build/FeedbackTests
    ./build/FeedbackTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa -framework UniformTypeIdentifiers \
        -IHeaders -ISources \
        tests/ScreenCaptureTests.m Sources/TX500ScreenModel.m Sources/TX500ScreenRenderer.m Sources/TX500ScreenCaptureController.m Sources/TX500CATTest.m Sources/Lab599SerialPort.m -o build/ScreenCaptureTests
    ./build/ScreenCaptureTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa -framework UniformTypeIdentifiers -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework WebKit -framework Security -lsqlite3 \
        -DTX500_TEST_SECRET_STORE -IHeaders -ISources -IHeaders/cft8 -ISources/cft8 \
        tests/CWStationTests.m Sources/TX500CWAudioDecoder.m Sources/TX500CWKeyer.m Sources/TX500CWQSOAssistant.m Sources/TX500CWSpectrumView.m Sources/TX500CWStationController.m Sources/TX500AudioEngine.m \
        Sources/TX500LogbookManager.m Sources/TX500CallsignLookupService.m Sources/TX500CloudSyncEngine.m Sources/TX500WebAuthenticatorController.m -o build/CWStationTests
    ./build/CWStationTests
    sh tests/run-cw-decoder-tests.sh
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa -framework AVFoundation -framework CoreAudio -framework AudioToolbox \
        -IHeaders -ISources \
        tests/AudioMonitorTests.m Sources/TX500AudioEngine.m Sources/TX500AudioVisualizerView.m Sources/TX500AudioMonitorController.m -o build/AudioMonitorTests
    ./build/AudioMonitorTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework WebKit -framework Security -lsqlite3 \
        -DTX500_TEST_SECRET_STORE -IHeaders -ISources -IHeaders/cft8 -ISources/cft8 \
        tests/FT8StationTests.m Sources/TX500FT8Message.m Sources/TX500FT8AudioEngine.m Sources/TX500FT8AutoEngine.m Sources/TX500TimeDiscipline.m \
        Sources/TX500LogbookManager.m Sources/TX500CallsignLookupService.m Sources/TX500CloudSyncEngine.m Sources/TX500WebAuthenticatorController.m \
        Sources/cft8/ft8/constants.c Sources/cft8/ft8/crc.c Sources/cft8/ft8/encode.c Sources/cft8/ft8/decode.c Sources/cft8/ft8/ldpc.c Sources/cft8/ft8/message.c Sources/cft8/ft8/text.c Sources/cft8/fft/kiss_fft.c Sources/cft8/fft/kiss_fftr.c Sources/cft8/common/wave.c Sources/cft8/common/monitor.c Sources/cft8/shim/tx500_ft8_shim.c \
        -o build/FT8StationTests
    ./build/FT8StationTests
    clang -std=gnu11 -O1 -g -Wall -Wextra -Wno-unused-parameter -Werror -fsanitize=address,undefined \
        -mmacosx-version-min=12.0 -IHeaders/cft8 -ISources/cft8 \
        tests/FT8DecoderSafetyTests.c \
        Sources/cft8/ft8/constants.c Sources/cft8/ft8/crc.c Sources/cft8/ft8/encode.c Sources/cft8/ft8/decode.c Sources/cft8/ft8/ldpc.c Sources/cft8/ft8/message.c Sources/cft8/ft8/text.c Sources/cft8/fft/kiss_fft.c Sources/cft8/fft/kiss_fftr.c Sources/cft8/common/wave.c Sources/cft8/common/monitor.c \
        -o build/FT8DecoderSafetyTests
    ./build/FT8DecoderSafetyTests
    clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
        -mmacosx-version-min=12.0 -framework Cocoa \
        -IHeaders -ISources \
        tests/FT8WaterfallTests.m Sources/TX500FT8WaterfallView.m -o build/FT8WaterfallTests
    ./build/FT8WaterfallTests
    sh tests/run-logbook-cloud-tests.sh
fi

[ "${1:-}" != "--test-only" ] || exit 0

# Increment for a new version, or rebuild the committed version for a release.
CURRENT_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist 2>/dev/null || echo "13")
CURRENT_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist 2>/dev/null || echo "2.7")
if [ "${1:-}" = "--build-current" ]; then
    NEW_BUILD=$CURRENT_BUILD
    NEW_VER=$CURRENT_VER
    echo "==> Rebuilding committed version: $NEW_VER (Build $NEW_BUILD)"
else
    NEW_BUILD=$((CURRENT_BUILD + 1))
    MAJOR=$(echo "$CURRENT_VER" | cut -d. -f1)
    MINOR=$(echo "$CURRENT_VER" | cut -d. -f2)
    PATCH=$(echo "$CURRENT_VER" | cut -d. -f3)
    if [ -n "$PATCH" ]; then
        NEW_PATCH=$((PATCH + 1))
        NEW_VER="${MAJOR}.${MINOR}.${NEW_PATCH}"
    elif [ -n "$MINOR" ]; then
        NEW_MINOR=$((MINOR + 1))
        NEW_VER="${MAJOR}.${NEW_MINOR}"
    else
        NEW_MAJOR=$((MAJOR + 1))
        NEW_VER="${NEW_MAJOR}.0"
    fi
    echo "==> Auto-incrementing version: $CURRENT_VER (Build $CURRENT_BUILD) -> $NEW_VER (Build $NEW_BUILD)"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $NEW_VER" Resources/Info.plist
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $NEW_BUILD" Resources/Info.plist
    # Keep Xcode project settings in sync.
    sed -i '' "s/MARKETING_VERSION = [^;]*;/MARKETING_VERSION = $NEW_VER;/g" Lab599-Utility.xcodeproj/project.pbxproj 2>/dev/null || true
    sed -i '' "s/CURRENT_PROJECT_VERSION = [^;]*;/CURRENT_PROJECT_VERSION = $NEW_BUILD;/g" Lab599-Utility.xcodeproj/project.pbxproj 2>/dev/null || true
fi

sh scripts/prepare-sparkle.sh

echo "Compiling universal binary for $BIN_NAME $NEW_VER ($NEW_BUILD) (arm64 & x86_64)..."
clang -O2 -Wall -Wextra -Wno-unused-parameter -Werror -fobjc-arc \
    -arch arm64 -arch x86_64 -mmacosx-version-min=12.0 \
    -framework Cocoa -framework Network -framework UniformTypeIdentifiers -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework WebKit -framework Security -lsqlite3 \
    -IHeaders -ISources -IHeaders/cft8 -ISources/cft8 \
    -FVendor/Sparkle -framework Sparkle -Wl,-rpath,@executable_path/../Frameworks \
    Sources/Lab599AppUpdater.m Sources/Lab599Utility.m Sources/Lab599FirmwareCatalog.m Sources/TX500Transfer.m Sources/TX500TimeSync.m Sources/TX500TimeDiscipline.m Sources/Lab599SerialPort.m Sources/TX500CATTest.m Sources/TX500Configuration.m Sources/TX500ProfilesAndBackup.m Sources/TX500SettingsModel.m Sources/TX500ScreenModel.m Sources/TX500ScreenRenderer.m Sources/TX500ScreenCaptureController.m Sources/Lab599ToolsController.m Sources/Lab599DriverController.m Sources/Lab599DocsController.m Sources/Lab599HelpController.m Sources/TXGaugeView.m Sources/TX500TelemetryEngine.m Sources/Lab599TelemetryController.m Sources/TX500PowerCalibration.m Sources/TX500PowerCalibrationController.m Sources/Lab599FeedbackController.m Sources/TX500CWAudioDecoder.m Sources/TX500CWKeyer.m Sources/TX500CWQSOAssistant.m Sources/TX500CWSpectrumView.m Sources/TX500CWStationController.m Sources/TX500AudioEngine.m Sources/TX500AudioVisualizerView.m Sources/TX500AudioMonitorController.m \
    Sources/TX500FT8Message.m Sources/TX500FT8AudioEngine.m Sources/TX500FT8AutoEngine.m Sources/TX500FT8WaterfallView.m Sources/TX500FT8StationController.m Sources/TX500WorldMapView.m \
    Sources/TX500LogbookManager.m Sources/TX500CallsignLookupService.m Sources/TX500CloudSyncEngine.m Sources/TX500WebAuthenticatorController.m Sources/TX500CloudSettingsController.m Sources/TX500LogbookController.m \
    Sources/TX500DXCluster.m Sources/TX500DXClusterController.m \
    Sources/TX500StationCore.m Sources/TX500StationStore.m Sources/TX500PSKReporter.m Sources/TX500StationController.m \
    Sources/TX500VoiceCATRadio.m Sources/TX500VoiceAudio.m Sources/TX500VoiceLibrary.m Sources/TX500VoiceKeyer.m Sources/TX500VoiceKeyerController.m \
    Sources/TX500SSTVEngine.m Sources/TX500SSTVStationController.m Sources/TX500SSTVOptionNotes.m Sources/TX500SSTVLogDraft.m Sources/TX500SSTVRecordingStore.m Sources/TX500FaxEngine.m Sources/TX500FaxStationController.m \
    Sources/TX500ModEngine.m Sources/TX500ModController.m Sources/Lab599FamilyFleet.m \
    Sources/sstv1/sstv_rx.c Sources/sstv1/wefax_rx.c Sources/sstv1/demod.c Sources/sstv1/modes.c Sources/sstv1/wav.c \
    Sources/cft8/ft8/constants.c Sources/cft8/ft8/crc.c Sources/cft8/ft8/encode.c Sources/cft8/ft8/decode.c Sources/cft8/ft8/ldpc.c Sources/cft8/ft8/message.c Sources/cft8/ft8/text.c Sources/cft8/fft/kiss_fft.c Sources/cft8/fft/kiss_fftr.c Sources/cft8/common/wave.c Sources/cft8/common/monitor.c Sources/cft8/shim/tx500_ft8_shim.c \
    -o "build/$BIN_NAME"

mkdir -p "$APP_NAME/Contents/Frameworks"
/usr/bin/ditto Vendor/Sparkle/Sparkle.framework "$APP_NAME/Contents/Frameworks/Sparkle.framework"
/bin/cp "build/$BIN_NAME" "$APP_NAME/Contents/MacOS/$BIN_NAME"
/bin/cp Resources/Sparkle-LICENSE.txt "$APP_NAME/Contents/Resources/Sparkle-LICENSE.txt"
for DOC in LICENSE THIRD_PARTY_LICENSES.md README.md QUICKSTART-FA.md; do
    /bin/cp "$DOC" "$APP_NAME/Contents/Resources/$DOC"
done
/bin/cp Resources/Info.plist "$APP_NAME/Contents/Info.plist"
/bin/cp Resources/AppIcon.icns "$APP_NAME/Contents/Resources/AppIcon.icns"
/bin/cp Resources/tx500_radio.png "$APP_NAME/Contents/Resources/tx500_radio.png"
/bin/cp Resources/tx500_mp.png "$APP_NAME/Contents/Resources/tx500_mp.png"
/bin/cp Resources/tx500_pro.png "$APP_NAME/Contents/Resources/tx500_pro.png"
/bin/cp Resources/tx500_pro_altai.png "$APP_NAME/Contents/Resources/tx500_pro_altai.png"
/bin/cp Resources/lab599_logo.png "$APP_NAME/Contents/Resources/lab599_logo.png"
/bin/cp Resources/DXCCEntities-2026-01.json "$APP_NAME/Contents/Resources/DXCCEntities-2026-01.json"
/bin/cp Resources/WorldLand-50m.json "$APP_NAME/Contents/Resources/WorldLand-50m.json"
/bin/rm -rf "$APP_NAME/Contents/Resources/Help"
/usr/bin/ditto --norsrc Resources/Help "$APP_NAME/Contents/Resources/Help"
# Remove the old bundled D2XX package when rebuilding an existing app bundle.
/bin/rm -rf "$APP_NAME/Contents/Resources/ftdi"
# The retired personal FT8 PDF incorrectly required D2XX for serial-port apps.
# Do not carry it forward when rebuilding an existing app bundle.
/bin/rm -f "$APP_NAME/Contents/Resources/Manual/tx500_ft8_macos_v6.pdf"
xattr -cr "$APP_NAME" 2>/dev/null || true

codesign --force --sign - "$APP_NAME"
codesign --verify --deep --strict "$APP_NAME"
plutil -lint "$APP_NAME/Contents/Info.plist"
echo "Built $APP_NAME successfully with architectures:"
lipo -archs "$APP_NAME/Contents/MacOS/$BIN_NAME"

# Build/sign a reviewable bundle without modifying the installed application.
if [ "${1:-}" = "--build-only" ] || [ "${1:-}" = "--build-current" ]; then
    exit 0
fi

echo "==> Deploying $APP_NAME ($NEW_VER Build $NEW_BUILD) to /Applications/..."
/bin/rm -rf "/Applications/$APP_NAME"
/bin/cp -R "$APP_NAME" "/Applications/"
echo "==> Installed $APP_NAME successfully into /Applications/"
