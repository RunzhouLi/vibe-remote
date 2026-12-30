#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
OUTPUT="$ROOT/.build/self-test/XiaomiRemoteBridgeMacSelfTest"

mkdir -p "${OUTPUT:h}"
xcrun swiftc \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/ATVVProtocol.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/VoiceBridgeDeviceProfile.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/DeviceProfileCatalog.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/BluetoothLifecycle.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/RemoteButtons.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/UpdatePolicy.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/VoiceShortcuts/Recipe.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/VoiceShortcuts/ModelProvider.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/VoiceShortcuts/ShortcutSession.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/VoiceShortcuts/CuaScriptHost.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/KeyGestureEngine.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/HoldWheel.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/ComposeFlow.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/Pilot/PilotStep.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/Pilot/PilotRun.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/Pilot/PilotFlow.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/Pilot/PilotMemory.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/Pilot/ClaudeBrain.swift" \
  "$ROOT/Tests/SelfTest/PilotTests.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/AppSettings.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/LaunchAtLoginManager.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/VoiceFunctionKeyLatch.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/RemoteVoiceKeyArbitration.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/RemoteVoiceFunctionMapper.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/AppLogger.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/AudioPathDiagnostics.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/AudioOutput.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/SystemInputPolicy.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/UI/Onboarding/SetupFlow.swift" \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/DiagnosticsChecklist.swift" \
  "$ROOT/Tests/SelfTest/main.swift" \
  -o "$OUTPUT"
OVB_DEVICE_PROFILES_DIR="$ROOT/device-profiles" OVB_RECIPES_DIR="$ROOT/Resources/recipes" "$OUTPUT"

# The ask_user panel parser links A2UI, which bare swiftc cannot, so it has its own runner.
xcrun swift run --package-path "$ROOT" AskSurfaceCheck "$ROOT/Tests/fixtures/ask"

python3 "$ROOT/scripts/validate-device-profiles.py"

SPARKLE_FRAMEWORK="$ROOT/Vendor/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
test "$(plutil -extract CFBundleShortVersionString raw -o - "$SPARKLE_FRAMEWORK/Versions/B/Resources/Info.plist")" = "2.9.2"
codesign --verify --deep --strict "$SPARKLE_FRAMEWORK"
print "PASS vendored Sparkle framework is the reviewed 2.9.2 bundle and its upstream code seal is intact"

INFO_PLIST="$ROOT/Resources/Info.plist"
test "$(plutil -extract SUFeedURL raw -o - "$INFO_PLIST")" = \
  "https://github.com/RunzhouLi/vibe-remote/releases/latest/download/appcast.xml"
test "$(plutil -extract SUPublicEDKey raw -o - "$INFO_PLIST")" = "WwfJgpcMNKPPpQxPIhV5YIh0DBJbQ/AQaTTUC3ulphs="
test "$(plutil -extract SUEnableAutomaticChecks raw -o - "$INFO_PLIST")" = "true"
test "$(plutil -extract SUScheduledCheckInterval raw -o - "$INFO_PLIST")" = "86400"
test "$(plutil -extract SUAutomaticallyUpdate raw -o - "$INFO_PLIST")" = "false"
test "$(plutil -extract SUAllowsAutomaticUpdates raw -o - "$INFO_PLIST")" = "false"
test "$(plutil -extract SUEnableSystemProfiling raw -o - "$INFO_PLIST")" = "false"
test "$(plutil -extract SURequireSignedFeed raw -o - "$INFO_PLIST")" = "true"
test "$(plutil -extract SUVerifyUpdateBeforeExtraction raw -o - "$INFO_PLIST")" = "true"
test -f "$ROOT/release-notes/v$(plutil -extract CFBundleShortVersionString raw -o - "$INFO_PLIST").md"
print "PASS Sparkle feed, EdDSA key, signed feed, daily check, no silent install, no profiling, and release notes are pinned"

UI_DIR="$ROOT/Sources/XiaomiRemoteBridgeMac/UI"
if [ "$(rg -c 'NSImage\(contentsOf:' "$ROOT/Sources/XiaomiRemoteBridgeMac")" != "$UI_DIR/RemotePhoto.swift:1" ]; then
  print -u2 "FAIL bundled remote images must load only in RemoteImageCatalog"
  exit 1
fi
if ! rg -Fq 'RemoteImageCatalog.image(for:' "$UI_DIR/RemotePhoto.swift"; then
  print -u2 "FAIL RemotePhoto does not use the process-lifetime remote image cache"
  exit 1
fi
for window_root in "$UI_DIR/Onboarding/SetupView.swift" "$UI_DIR/Main/MainView.swift"; do
  if ! rg -Fq 'RemoteImageCatalog.prewarm()' "$window_root"; then
    print -u2 "FAIL ${window_root:t} does not prewarm the remote image cache before body evaluation"
    exit 1
  fi
done
print "PASS UI performs no synchronous remote-image decoding from view bodies"

if rg -l 'NSVisualEffectView\(' "$ROOT/Sources/XiaomiRemoteBridgeMac" | rg -v '/WindowBackdrop\.swift$'; then
  print -u2 "FAIL floating panels must use HUDBackground; rounding a glass view's layer leaves square corners in its shadow"
  exit 1
fi
print "PASS floating panels share one rounded glass background"

BLUETOOTH_SOURCE="$ROOT/Sources/XiaomiRemoteBridgeMac/XiaomiBluetoothBridge.swift"
for required_model_gate in \
  'modelConfirmation.isConfirmed' \
  '遥控器未提供可验证的型号信息' \
  '遥控器未提供型号字段' \
  '读取遥控器型号失败' \
  '暂不支持遥控器型号'; do
  if ! rg -Fq "$required_model_gate" "$BLUETOOTH_SOURCE"; then
    print -u2 "FAIL Xiaomi model-number gate is missing: $required_model_gate"
    exit 1
  fi
done
print "PASS Xiaomi BLE initialization fails closed until a supported model number is confirmed"

APP_SOURCE="$ROOT/Sources/XiaomiRemoteBridgeMac/XiaomiRemoteBridgeMacApp.swift"
if ! rg -q 'hostingController\.sizingOptions = \[\]' "$APP_SOURCE"; then
  print -u2 "FAIL window host can feed SwiftUI preferred size back into the AppKit window"
  exit 1
fi
if ! rg -q 'func windowWillClose' "$APP_SOURCE" || \
   ! rg -q 'closingWindow\.contentViewController = nil' "$APP_SOURCE" || \
   ! rg -q 'mainWindowController = nil' "$APP_SOURCE" || \
   ! rg -q 'setupWindowController = nil' "$APP_SOURCE"; then
  print -u2 "FAIL closing a window does not destroy the hidden SwiftUI observation tree"
  exit 1
fi
print "PASS Windows have one-way sizing and releases its hidden SwiftUI tree"

if rg -q '1\.0 / 25\.0|A 25 Hz UI snapshot' \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/BridgeAppModel.swift"; then
  print -u2 "FAIL BridgeAppModel contains the retired permanent 25 Hz diagnostics refresh"
  exit 1
fi
if rg -q 'Timer\(' "$ROOT/Sources/XiaomiRemoteBridgeMac/BridgeAppModel.swift"; then
  print -u2 "FAIL BridgeAppModel directly owns a diagnostics Timer"
  exit 1
fi
if ! rg -q 'AudioDiagnosticsRefreshController' \
  "$ROOT/Sources/XiaomiRemoteBridgeMac/BridgeAppModel.swift"; then
  print -u2 "FAIL BridgeAppModel does not use the diagnostics lifecycle controller"
  exit 1
fi
print "PASS BridgeAppModel delegates diagnostics scheduling to one lifecycle controller"

xcrun swift build
