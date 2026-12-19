// Every name a rename would touch, for hook code (Sources/AgentBar/Brand.swift and
// the BRAND block in Scripts/cli/agentbar hold the same; the three must agree).
//
// Only hook code written since v2 requires this file. The older hooks each carry
// their own copy of stateRoot on purpose: a hook must never fail its host, and a
// missing sibling file would make every one of them throw at require time.
"use strict";
const os = require("os");
const path = require("path");

const BRAND = Object.freeze({
  name: "AgentBar",
  cli: "agentbar",
  dataDir: ".agentbar",
  homeVariable: "AGENTBAR_HOME",
  urlScheme: "agentbar",
});

// The state root (docs/protocol.md, "Where state lives"): the home variable when it
// is an absolute path, ~/<dataDir> otherwise. A relative value is ignored, not refused.
function stateRoot(env = process.env) {
  const v = env[BRAND.homeVariable] || "";
  return path.isAbsolute(v) ? v.replace(/\/+$/, "") || "/" : path.join(os.homedir(), BRAND.dataDir);
}

module.exports = { BRAND, stateRoot };
