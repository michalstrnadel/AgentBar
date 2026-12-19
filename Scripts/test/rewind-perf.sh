#!/bin/bash
# Snapshot timings for the v2 budget (p50 < 200 ms incremental on a mid-size repo,
# the pre-shell budget 300 ms): this repository, then generated repos of ~10k and
# ~50k files. The first snapshot (full hash) is reported apart; it always runs
# detached. Prints a table for the PR; exits 1 if the mid repo's p95 is over 500 ms
# (the v2 stop rule). The state root is a throwaway; this repo is only read.
set -uo pipefail
cd "$(dirname "$0")/../.."
HOOKS="$PWD/Scripts/hooks"
TESTROOT="$(mktemp -d)"; trap 'rm -rf "$TESTROOT"' EXIT
export AGENTBAR_HOME="$TESTROOT/state"
RUNS="${RUNS:-15}"

gen() { # $1 dir, $2 files
  node -e '
    const fs = require("fs"), path = require("path");
    const [dir, n] = [process.argv[1], Number(process.argv[2])];
    for (let i = 0; i < n; i++) {
      const d = path.join(dir, "src", "m" + (i % 200), "s" + (i % 7));
      fs.mkdirSync(d, { recursive: true });
      fs.writeFileSync(path.join(d, "f" + i + ".ts"), ("export const v" + i + " = " + i + ";\n").repeat(20));
    }' "$1" "$2"
  (cd "$1" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm init)
}

measure() { # $1 label, $2 work tree, $3 file to touch (relative)
  node -e '
    const s = require(process.argv[1]); const fs = require("fs"), path = require("path");
    const [, , label, top, touch, runs] = process.argv;
    let t = Date.now(); const first = s.snapshot({ cwd: top, reason: "turn", agent: "perf" }); const full = Date.now() - t;
    if (!first.point) { console.log(label, "first snapshot failed", JSON.stringify(first)); process.exit(1); }
    const times = [];
    for (let i = 0; i < Number(runs); i++) {
      fs.appendFileSync(path.join(top, touch), "// " + i + "\n");
      t = Date.now(); const r = s.snapshot({ cwd: top, reason: "pre-shell", agent: "perf" }); times.push(Date.now() - t);
      if (!r.point) { console.log(label, "snapshot failed", JSON.stringify(r)); process.exit(1); }
    }
    times.sort((a, b) => a - b);
    const q = (p) => times[Math.min(times.length - 1, Math.floor(p * times.length))];
    console.log([label.padEnd(22), String(full).padStart(8), String(q(0.5)).padStart(6), String(q(0.95)).padStart(6)].join(" "));
    if (process.env.GATE === "1" && q(0.95) > 500) process.exit(1);
  ' "$HOOKS/snapshot.js" "$1" "$2" "$3" "$RUNS"
}

echo "repo                   first ms  p50ms  p95ms   (incremental, $RUNS runs)"
# This repository, through a copy so the touch lands on nobody's work.
git clone -q --no-hardlinks "$PWD" "$TESTROOT/self" 2>/dev/null
measure "this repo ($(cd "$TESTROOT/self" && git ls-files | wc -l | tr -d ' ') files)" "$TESTROOT/self" README.md
gen "$TESTROOT/mid" 10000
GATE=1 measure "generated 10k files" "$TESTROOT/mid" src/m0/s0/f0.ts; gate=$?
gen "$TESTROOT/big" 50000
measure "generated 50k files" "$TESTROOT/big" src/m0/s0/f0.ts
exit $gate
