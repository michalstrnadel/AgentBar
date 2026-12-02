#!/usr/bin/env bash
# Renders AgentBar Wrapped from the made-up year in WrapDemo — no real data — into
# a folder: every slide, the summary card, the Agent Arena card, and the GIF and
# MP4 (9:16). Offscreen; nothing opens, and it runs under a throwaway AGENTBAR_HOME
# so nothing can touch ~/.agentbar.
#
#   Scripts/dev/render-wrapped.sh [OUT_DIR]          # default: docs/assets
#
# In OUT_DIR it leaves wrapped-2026.gif, wrapped-2026.mp4, arena.png and
# wrapped-card.png (the README's). The slides one by one: --render-wrapped DIR --demo.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="${1:-$root/docs/assets}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"

home="$(mktemp -d "${TMPDIR:-/tmp}/agentbar-wrapped-home.XXXXXX")"
work="$(mktemp -d "${TMPDIR:-/tmp}/agentbar-wrapped-out.XXXXXX")"
trap 'rm -rf "$home" "$work"' EXIT

(cd "$root" && swift build -q)
bin="$(cd "$root" && swift build --show-bin-path)/AgentBar"
AGENTBAR_HOME="$home" "$bin" --render-wrapped "$work" --demo --video

mv -f "$work/wrapped-2026.gif" "$work/wrapped-2026.mp4" "$work/arena.png" "$work/wrapped-card.png" "$out/"

size=$(stat -f %z "$out/wrapped-2026.gif")
echo "wrote $out/wrapped-2026.gif ($((size / 1024)) KB), wrapped-2026.mp4, arena.png, wrapped-card.png"
if [ "$size" -gt $((8 * 1024 * 1024)) ]; then
  echo "render-wrapped: the GIF is over 8 MB" >&2
  exit 1
fi
