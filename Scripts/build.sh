#!/bin/bash
# Builds build/AgentBar.app (universal binary). Usage: ./Scripts/build.sh [--native] [--no-widgets]
#
# --native builds for this Mac's architecture only. It exists because a machine
# with just the Command Line Tools may not be able to link the other one: recent
# CLT versions ship libswiftCompatibility*.a for arm64 only, so the x86_64 half
# dies on "Undefined symbols … __swift_FORCE_LOAD_$_swiftCompatibility56".
# Releases must stay universal, so this flag is for local runs only — never CI,
# which has a full Xcode and both slices.
#
# The desktop widgets are a second binary, Contents/PlugIns/AgentBarWidgets.appex
# (Sources/AgentBarWidgets), built here with swiftc like the app — no Xcode project.
# --no-widgets (or AGENTBAR_WIDGETS=0) leaves it out. If it fails to compile the app
# is still built, without it, unless AGENTBAR_REQUIRE_WIDGETS=1 (CI sets it, so a
# release can never lose the widgets quietly).
set -euo pipefail
cd "$(dirname "$0")/.."

NATIVE=0
WIDGETS="${AGENTBAR_WIDGETS:-1}"
for arg in "$@"; do
  case "$arg" in
    --native) NATIVE=1 ;;
    --no-widgets) WIDGETS=0 ;;
    *) echo "unknown option: $arg (usage: $0 [--native] [--no-widgets])" >&2; exit 2 ;;
  esac
done

APP="build/AgentBar.app"
VERSION="1.81.0"
BUNDLE_ID="com.michalstrnadel.agentbar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Dev builds are artifacts, not installed apps — without this, Spotlight indexes
# build/AgentBar.app and Launchpad shows a second AgentBar next to /Applications.
touch build/.metadata_never_index

# swiftc emits one arch per -target: two compiles joined by lipo (works with plain CLT,
# no full Xcode needed). Deployment target pinned so the binary matches Info.plist.
BIN="$APP/Contents/MacOS/AgentBar"
SWIFT_FILES=$(find Sources/AgentBar -name "*.swift")
if [ "$NATIVE" = 1 ]; then
  ARCH="$(uname -m)"
  echo "Compiling native binary ($ARCH only — dev build, not shippable)…"
  swiftc -O -target "$ARCH-apple-macos12.0" $SWIFT_FILES -o "$BIN" -framework Cocoa
else
  echo "Compiling universal binary (arm64 + x86_64)…"
  swiftc -O -target arm64-apple-macos12.0  $SWIFT_FILES -o "$BIN.arm64"  -framework Cocoa
  swiftc -O -target x86_64-apple-macos12.0 $SWIFT_FILES -o "$BIN.x86_64" -framework Cocoa
  lipo -create "$BIN.arm64" "$BIN.x86_64" -output "$BIN"
  rm -f "$BIN.arm64" "$BIN.x86_64"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>AgentBar</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>AgentBar</string>
  <key>CFBundleDisplayName</key><string>AgentBar</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <!-- Deliberately NO LSUIElement. main.swift sets .accessory before the app runs,
       which keeps the dock icon away just as well — and macOS refuses notification
       authorization outright to a bundle that declares LSUIElement, with no prompt
       and no entry in System Settings to turn on. Declaring it here bought nothing
       and cost the whole Notifications feature. -->
  <!-- Only once Settings > iPhone App is switched on: the paired iPhone finds this Mac. -->
  <key>NSLocalNetworkUsageDescription</key><string>AgentBar lets the iPhone you paired find this Mac on your network.</string>
  <key>NSBonjourServices</key><array><string>_agentbar._tcp</string></array>
  <key>NSAppleEventsUsageDescription</key><string>AgentBar selects the exact terminal tab a session runs in when you jump to it.</string>
  <!-- The folder prompts: reading .git/HEAD and the working tree of a project an
       agent works in (the branch on a row, what a session changed) is what asks.
       Without these the system dialog explains nothing, and it is the first thing
       a new install shows. -->
  <key>NSDocumentsFolderUsageDescription</key><string>AgentBar reads the git branch and changes of the projects your agents work in, to show them next to each session. Nothing leaves this Mac.</string>
  <key>NSDesktopFolderUsageDescription</key><string>AgentBar reads the git branch and changes of the projects your agents work in, to show them next to each session. Nothing leaves this Mac.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>AgentBar reads the git branch and changes of the projects your agents work in, to show them next to each session. Nothing leaves this Mac.</string>
  <!-- agentbar:// for Shortcuts, Raycast and scripts (docs/url-scheme.md). Any web
       page can open one of these too, so every command shows something and none
       answers, writes or runs anything — see Sources/AgentBar/URLCommands.swift. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>${BUNDLE_ID}</string>
      <key>CFBundleURLSchemes</key><array><string>agentbar</string></array>
    </dict>
  </array>
  <key>NSHumanReadableCopyright</key><string>© 2026 Michal Strnadel. MIT licensed.</string>
</dict>
</plist>
PLIST

cp -R Scripts/hooks "$APP/Contents/Resources/hooks"
# The recipe of the one-use computers (docs/computer.md), built on this Mac on first use.
rsync -a --exclude __pycache__ --exclude .DS_Store Scripts/computer/ "$APP/Contents/Resources/computer/"
# The Claude Code mod (Scripts/mods/claude). Copied to ~/.agentbar/mods/ on every
# launch like the hooks, and loaded by Claude Code only once the person switches it
# on (Settings ▸ Agents ▸ Claude Code mod) — bundling it wires nothing.
# Only what Claude Code loads: no tests, no tsconfig, and none of the type files
# `claude plugin test` generates into .claude-plugin/types on a dev machine — a
# release must not carry whatever happened to be on the disk that built it.
if [ -d Scripts/mods ]; then
  rsync -a --exclude tests --exclude tsconfig.json --exclude .claude-plugin/types \
    --exclude .DS_Store Scripts/mods/ "$APP/Contents/Resources/mods/"
fi
# The release notes of exactly this build, for Settings ▸ What's New
# (ReleaseNotes.swift): signed with the code they describe, and readable offline.
cp CHANGELOG.md "$APP/Contents/Resources/CHANGELOG.md"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# ---- Widgets (AgentBarWidgets.appex) -------------------------------------------
# An app extension is a bundle of its own: an XPC! package with an NSExtension
# point, a binary that is application-extension safe, and — at signing time — the
# sandbox (Scripts/widgets/AgentBarWidgets.entitlements). Its id must start with the
# app's. The entry point is Foundation's _NSExtensionMain, as Xcode links it: with
# swiftc's own main (from @main WidgetBundle) the binary starts, but ExtensionFoundation
# traps in _EXRunningExtension._shared at launch, so the widgets never reach the
# gallery (1.74.0). The @main bundle is still how WidgetKit finds the widgets.
build_widgets() {
  local appex="$APP/Contents/PlugIns/AgentBarWidgets.appex"
  local wbin="$appex/Contents/MacOS/AgentBarWidgets"
  # Sources/AgentBarWidgets/WidgetFeed.swift links to the app's copy; find lists it.
  local files
  files=$(find Sources/AgentBarWidgets -name "*.swift")
  mkdir -p "$appex/Contents/MacOS"
  local flags=(-O -parse-as-library -application-extension -framework SwiftUI -framework WidgetKit
                -Xlinker -e -Xlinker _NSExtensionMain)
  if [ "$NATIVE" = 1 ]; then
    swiftc "${flags[@]}" -target "$(uname -m)-apple-macos12.0" $files -o "$wbin" || return 1
  else
    swiftc "${flags[@]}" -target arm64-apple-macos12.0  $files -o "$wbin.arm64"  || return 1
    swiftc "${flags[@]}" -target x86_64-apple-macos12.0 $files -o "$wbin.x86_64" || return 1
    lipo -create "$wbin.arm64" "$wbin.x86_64" -output "$wbin" || return 1
    rm -f "$wbin.arm64" "$wbin.x86_64"
  fi
  # A widget binary on swiftc's own main traps at launch (see above): refuse it.
  # nm's output is taken whole first: piped into `grep -q`, nm is cut off by
  # SIGPIPE when grep stops early, and pipefail reports a symbol that is there
  # as missing (it failed CI for 1.74.1).
  local undefined
  undefined="$(nm -u "$wbin")"
  grep -q '_NSExtensionMain' <<<"$undefined" || { echo "widget binary lacks _NSExtensionMain" >&2; return 1; }
  cat > "$appex/Contents/Info.plist" <<WPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>AgentBarWidgets</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}.widgets</string>
  <key>CFBundleName</key><string>AgentBarWidgets</string>
  <key>CFBundleDisplayName</key><string>AgentBar</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
  </dict>
  <key>NSHumanReadableCopyright</key><string>© 2026 Michal Strnadel. MIT licensed.</string>
</dict>
</plist>
WPLIST
}

if [ "$WIDGETS" = 1 ]; then
  echo "Compiling the widget extension…"
  if ! build_widgets; then
    rm -rf "$APP/Contents/PlugIns"
    if [ "${AGENTBAR_REQUIRE_WIDGETS:-0}" = 1 ]; then
      echo "The widget extension did not build (AGENTBAR_REQUIRE_WIDGETS=1)" >&2
      exit 1
    fi
    echo "warning: the widget extension did not build — AgentBar.app is built without it" >&2
  fi
fi

# TCC keys permission grants to the signing identity, and an ad-hoc signature is
# a brand-new identity every build — macOS would re-ask for Documents access on
# each rebuild. Prefer the stable local cert (CONTRIBUTING shows how to make one).
# Inside out, through sign-app.sh: `--deep` would strip the extension's sandbox.
SIGN_ID="${AGENTBAR_SIGN_ID:-AgentBar Local Signing}"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\""; then
  Scripts/sign-app.sh "$APP" "$SIGN_ID"
  echo "Signed with \"$SIGN_ID\""
else
  Scripts/sign-app.sh "$APP" - 2>/dev/null || true
  echo "Signed ad-hoc — macOS will re-ask for folder permissions on every rebuild"
fi
echo "Built $APP"
