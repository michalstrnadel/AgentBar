// Generates Tests/Fixtures/ledger-chain/cases.json. Usage: node Scripts/dev/gen-ledger-fixture.js Tests/Fixtures/ledger-chain/cases.json
const crypto = require("crypto");
const fs = require("fs");
const keyHex = Array.from({ length: 32 }, (_, i) => i.toString(16).padStart(2, "0")).join("");
const key = Buffer.from(keyHex, "hex");
const sha = (s) => crypto.createHash("sha256").update(Buffer.from(s)).digest("hex");
const mac = (body) => crypto.createHmac("sha256", key).update(Buffer.from(body)).digest("hex");
const seal = (body) => body.slice(0, -1) + `,"mac":"${mac(body)}"}`;

// Builds lines from specs: {o, seal} objects get prev linked; strings are taken as is.
function chain(specs, start = []) {
  const out = [...start];
  for (const s of specs) {
    if (typeof s === "string") { out.push(s); continue; }
    const prev = out.length ? sha(out[out.length - 1]) : "";
    const o = { ...s.o, prev };
    if (s.o.kind === "checkpoint" && s.o.before === undefined) {
      o.before = sha(out.map((l) => l + "\n").join(""));
    }
    const body = JSON.stringify(o);
    out.push(s.seal ? seal(body) : body);
  }
  return out;
}
const row = (shape, ts, extra = {}) => ({ v: 1, ts, agent: "claude", sessionId: "s1", cwd: "/repo", tool: "Bash",
  shape, display: "Bash: " + shape, decision: "allow", waited: 3, via: "app", rule: "", would: "", ...extra });
const T = 1789646400;

const sealed3 = chain([{ o: row("bash:ls", T), seal: true }, { o: row("bash:rm", T + 1, { decision: "deny" }), seal: true },
  { o: row("bash:make", T + 2), seal: true }]);
const edited = [...sealed3];
edited[1] = edited[1].replace('"decision":"deny"', '"decision":"allow"');
const relinked = [edited[0], edited[1]];
{
  const o = JSON.parse(sealed3[2]); delete o.mac; o.prev = sha(edited[1]);
  relinked.push(JSON.stringify(o));
}
const pre = ['{"v":1,"ts":1789640000,"shape":"bash:ls","decision":"allow"}',
             '{"v":1,"ts":1789640100,"shape":"bash:rm","decision":"deny"}'];
const started = chain([{ o: { v: 1, kind: "checkpoint", reason: "start", ts: T, by: "app" }, seal: true },
  { o: row("bash:make", T + 5), seal: true }], pre);
const preEdited = [...started];
preEdited[0] = preEdited[0].replace("allow", "deny");
const forget = chain([{ o: { v: 1, kind: "checkpoint", reason: "forget", ts: T, before: sha(""), dropped: 12,
  replaced: sha("x"), by: "cli" }, seal: false }]);
const forgetThenSealed = chain([{ o: row("bash:ls", T + 9), seal: true }], forget);
const forgetMiddle = chain([{ o: { v: 1, kind: "checkpoint", reason: "forget", ts: T, before: "", dropped: 1, by: "cli" }, seal: false }],
  sealed3.slice(0, 1));
forgetMiddle[1] = (() => { const o = JSON.parse(forgetMiddle[1]); o.before = sha(sealed3[0] + "\n"); return JSON.stringify(o); })();
const pruneBroken = chain([{ o: { v: 1, kind: "checkpoint", reason: "prune", ts: T, dropped: 3, prior: "broken",
  priorNote: "Broken at line 4: its seal does not match.", replaced: sha("y"), by: "app" }, seal: true },
  { o: row("bash:ls", T + 3), seal: true }]);
const pruneUnsealed = chain([{ o: { v: 1, kind: "checkpoint", reason: "prune", ts: T, dropped: 3, prior: "intact",
  replaced: sha("y"), by: "app" }, seal: false }, { o: row("bash:ls", T + 3), seal: true }]);
const torn = chain([{ o: row("bash:make", T + 3), seal: true }], [...sealed3.slice(0, 2), '{"shape":"bash:incomp']);
const cli = chain([{ o: { ...row("bash:ls", T), via: "cli" }, seal: false }, { o: { ...row("bash:rm", T + 1), via: "cli" }, seal: false }]);
const cliThenApp = chain([{ o: row("bash:make", T + 2), seal: true }], cli);

const cases = [
  { name: "sealed chain", lines: sealed3, noKey: { status: "partial" }, withKey: { status: "intact" } },
  { name: "rows the CLI wrote", lines: cli, noKey: { status: "partial" }, withKey: { status: "partial" } },
  { name: "the CLI's rows covered by the app's seal", lines: cliThenApp, noKey: { status: "partial" }, withKey: { status: "intact" } },
  { name: "a sealed row edited", lines: edited, noKey: { status: "broken", line: 3 }, withKey: { status: "broken", line: 2 } },
  { name: "an edit that relinks the next row", lines: relinked, noKey: { status: "partial" }, withKey: { status: "broken", line: 2 } },
  { name: "two rows swapped", lines: [sealed3[0], sealed3[2], sealed3[1]], noKey: { status: "broken", line: 2 }, withKey: { status: "broken", line: 2 } },
  { name: "a row removed", lines: [sealed3[0], sealed3[2]], noKey: { status: "broken", line: 2 }, withKey: { status: "broken", line: 2 } },
  { name: "rows from before the chain, then the chain", lines: started, noKey: { status: "partial" }, withKey: { status: "intact" } },
  { name: "a row from before the chain edited after it began", lines: preEdited, noKey: { status: "broken", line: 3 }, withKey: { status: "broken", line: 3 } },
  { name: "rows from before the chain only", lines: pre, noKey: { status: "partial" }, withKey: { status: "partial" } },
  { name: "emptied by forget", lines: forget, noKey: { status: "partial" }, withKey: { status: "partial" } },
  { name: "emptied by forget, then sealed again", lines: forgetThenSealed, noKey: { status: "partial" }, withKey: { status: "intact" } },
  { name: "a forget in the middle", lines: forgetMiddle, noKey: { status: "broken", line: 2 }, withKey: { status: "broken", line: 2 } },
  { name: "a prune of a broken record", lines: pruneBroken, noKey: { status: "broken", line: 1 }, withKey: { status: "broken", line: 1 } },
  { name: "a prune nobody sealed", lines: pruneUnsealed, noKey: { status: "partial" }, withKey: { status: "partial" } },
  { name: "a torn line inside the chain", lines: torn, noKey: { status: "partial" }, withKey: { status: "partial" } },
];
fs.writeFileSync(process.argv[2], JSON.stringify({
  about: "decisions.jsonl chains and the verdict each must get, with the key (the app) and without it (the CLI, or the app with no Keychain). Lines are written one per line, each followed by a newline. `line` is the first bad line. Read by SharedFixtureTests.swift and Scripts/test/shared-fixtures.test.js.",
  key: keyHex, cases }, null, 2) + "\n");
