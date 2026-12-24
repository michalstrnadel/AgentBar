#!/bin/bash
# Sharing a page for real (docs/share.md): a public link to one made-up page, opened from
# outside, counted, stopped, and gone. No window, a state folder of its own, no tunnel of
# yours is touched, and no e-mail is sent.
#   swift build --build-tests && Scripts/share-test.sh [a cloudflared of 2026.9.3 or later]
# The first argument also checks a page limited to an address. AGENTBAR_SHARE_WAIT=1 also
# waits the five minutes until a link ends by itself. Not in CI: it needs Cloudflare.
set -uo pipefail
cd "$(dirname "$0")/.."
home="$(mktemp -d "${TMPDIR:-/tmp}/agentbar-share.XXXXXX")"
export AGENTBAR_HOME="$home/state" AGENTBAR_SHARE_TEST=1
mkdir -p "$AGENTBAR_HOME"
[ -n "${1:-}" ] && export AGENTBAR_SHARE_TOOL="$1"
swift test --skip-build --filter PageShareLiveTests 2>&1 | grep -E "^LIVE|Expectation|recorded an issue|error:|Test run with"
exit "${PIPESTATUS[0]}"
