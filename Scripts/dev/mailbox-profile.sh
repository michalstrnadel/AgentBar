#!/bin/bash
# The Developer ID provisioning profile that lets a released AgentBar use iCloud and be
# told by Apple that something came (SECURITY.md, "Reach this Mac from anywhere").
#
#   mailbox-profile.sh find                       # prints its path, or nothing
#   mailbox-profile.sh check <profile> <team>     # is it AgentBar's, and good for this?
#   mailbox-profile.sh entitlements <base.plist> <team> <out.plist>
#
# macOS kills an app that claims iCloud without a profile that grants it, so nothing is
# claimed unless `check` passed. Without a profile AgentBar is signed as it always was, and
# "Reach this Mac from anywhere" says that this copy does not have it.
set -euo pipefail
BUNDLE=com.michalstrnadel.agentbar
CONTAINER=iCloud.com.michalstrnadel.agentbar
fail() { echo "✗ iCloud profile: $*" >&2; exit 1; }
case "${1:-}" in
  find)
    p="${AGENTBAR_PROFILE:-$HOME/.appstoreconnect/AgentBar.provisionprofile}"
    if [ -f "$p" ]; then echo "$p"; elif [ -n "${AGENTBAR_PROFILE:-}" ]; then fail "no $p"; fi ;;
  check)
    [ $# -eq 3 ] || fail "usage: check <profile> <team>"
    plain="$(mktemp)"; trap 'rm -f "$plain"' EXIT
    security cms -D -i "$2" -o "$plain" 2>/dev/null || fail "cannot be read"
    get() { /usr/libexec/PlistBuddy -c "Print :$1" "$plain" 2>/dev/null || true; }
    e=Entitlements
    [ "$(get "$e:com.apple.application-identifier")" = "$3.$BUNDLE" ] || fail "is for another app"
    [ "$(get ProvisionsAllDevices)" = true ] || fail "is not a Developer ID profile"
    [ "$(get "$e:com.apple.developer.aps-environment")" = production ] || fail "has no push notifications"
    boxes="$(get "$e:com.apple.developer.icloud-container-identifiers")"
    grep -qw "$CONTAINER" <<<"$boxes" || fail "does not have $CONTAINER"
    services="$(get "$e:com.apple.developer.icloud-services")"
    grep -qE '\*|CloudKit' <<<"$services" || fail "does not have CloudKit"
    until="$(plutil -extract ExpirationDate raw "$plain")"
    [[ "$until" > "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]] || fail "ran out on $until" ;;
  entitlements)
    [ $# -eq 4 ] || fail "usage: entitlements <base> <team> <out>"
    cp "$2" "$4"
    add() { /usr/libexec/PlistBuddy -c "Add :$1 $2" ${3:+-c "Add :$1:0 string $3"} "$out"; }
    out="$4"; team="$3"
    add com.apple.application-identifier "string $team.$BUNDLE"
    add com.apple.developer.team-identifier "string $team"
    add com.apple.developer.aps-environment "string production"
    add com.apple.developer.icloud-container-environment "string Production"
    add com.apple.developer.icloud-container-identifiers array "$CONTAINER"
    add com.apple.developer.icloud-services array CloudKit ;;
  *) fail "find, check or entitlements" ;;
esac
