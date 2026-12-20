#!/bin/bash
# Signs AgentBar.app from the inside out: the widget extension first, with its own
# entitlements, then the app around it. Every script that signs the bundle comes
# through here (build.sh, dev/sandbox.sh, dev/release.sh, dev/notarize.sh), because
# the obvious one-liner, `codesign --force --deep -s ID AgentBar.app`, re-signs the
# extension WITHOUT its entitlements — no sandbox, and macOS refuses to load it.
#
#   Scripts/sign-app.sh <AgentBar.app> <identity|->            # dev and local builds
#   Scripts/sign-app.sh --release <AgentBar.app> <identity>    # Developer ID: hardened
#                                                              # runtime, timestamp,
#                                                              # the app's entitlements
set -euo pipefail
RELEASE=0
if [ "${1:-}" = --release ]; then RELEASE=1; shift; fi
[ $# -eq 2 ] || { echo "usage: $0 [--release] <AgentBar.app> <identity|->" >&2; exit 2; }
APP="${1%/}"
ID="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WIDGET_ENTITLEMENTS="$ROOT/Scripts/widgets/AgentBarWidgets.entitlements"
APP_ENTITLEMENTS="$ROOT/Scripts/dev/AgentBar.entitlements"

[ -d "$APP/Contents/MacOS" ] || { echo "sign-app: $APP is not an app bundle" >&2; exit 1; }

opts=(--force -s "$ID")
[ "$RELEASE" = 1 ] && opts+=(--options runtime --timestamp)

# Nested code first: a signature seals what is inside it, so signing the app before
# the extension would leave the app's seal pointing at the extension's old bytes.
if [ -d "$APP/Contents/PlugIns" ]; then
  for appex in "$APP"/Contents/PlugIns/*.appex; do
    [ -d "$appex" ] || continue
    codesign "${opts[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "$appex"
  done
fi
if [ "$RELEASE" = 1 ]; then
  codesign "${opts[@]}" --entitlements "$APP_ENTITLEMENTS" "$APP"
else
  codesign "${opts[@]}" "$APP"
fi
