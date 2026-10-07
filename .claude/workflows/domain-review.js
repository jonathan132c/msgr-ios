export const meta = {
  name: "domain-review",
  description: "Review the current diff across msgr-ios's domains, adversarially verify each finding, then run the quality gate.",
  phases: [{ title: "Review" }, { title: "Verify" }, { title: "Gate" }],
};

// Domains generated from the project's subsystems — each reviews only its own paths.
const DOMAINS = [
  {
    "key": "core-model",
    "paths": [
      "Sources/MsgrCore/",
      "Tests/MsgrCoreTests/"
    ],
    "desc": "MsgrCore: pure value types and invariants with NO dependencies (BuildInfo, DeviceName; later the protocol/session and contact model). Hotspots: Sources/MsgrCore/DeviceName.swift (trim + 50-char cap + nil-on-blank invariant, score 13) and Sources/MsgrCore/BuildInfo.swift (single source of the marketing version, dotted triple). Owns its XCTest suite under Tests/MsgrCoreTests. This is the bottom of the dependency graph and the future home of security-sensitive session/identity types: it must never import SwiftUI, MsgrDesign, or MsgrAppShell."
  },
  {
    "key": "design-system",
    "paths": [
      "Sources/MsgrDesign/"
    ],
    "desc": "MsgrDesign: design tokens as Swift constants — the MsgrColor palette (hex values are the design source of truth; nothing outside Tokens.swift spells a color) and MsgrFont family names (Bricolage Grotesque display, Hanken Grotesk body, JetBrains Mono mono). Hotspot: Sources/MsgrDesign/Tokens.swift (highest-churn file, score 28) — review every palette/font change against the design source and check no new Color literal appears elsewhere. May depend only on MsgrCore."
  },
  {
    "key": "app-shell",
    "paths": [
      "Sources/MsgrAppShell/",
      "App/"
    ],
    "desc": "The UI shell: Sources/MsgrAppShell (ShellView, later navigation + composition root) plus the thin @main entry App/MsgrApp.swift, which must stay thin (it shows ShellView and nothing else). Hotspots: Sources/MsgrAppShell/ShellView.swift (score 14) and App/MsgrApp.swift (score 11). Colors/fonts must come from MsgrDesign tokens only. Future sensitive screens (conversations, linking, recovery) must block screenshots/screen recording — weakening that is a security review."
  },
  {
    "key": "build-and-gate",
    "paths": [
      "Package.swift",
      "project.yml",
      "Makefile",
      ".swiftlint.yml",
      ".swiftformat",
      ".gitignore",
      ".github/"
    ],
    "desc": "Build configuration and the gate that enforces the module layering, toolchain and style invariants. Hotspot: Package.swift (score 27) — it ENCODES the downward-only dependency graph (Core <- Design <- AppShell), the iOS 17 / macOS 14 platform floor (macOS build keeps swift test simulator-free), and the Swift 6 tools version; any new target or dependency edge (especially a third-party UI framework or LibSignalClient, which is AGPL-3.0) needs explicit scrutiny. Also project.yml (xcodegen app target: bundle id, Swift 6 strict concurrency, Info.plist keys incl. UILaunchScreen and ITSAppUsesNonExemptEncryption), Makefile (`make gate`; absent lint/format tools skip, never fail), .swiftlint.yml/.swiftformat (style rules), and .gitignore (keeps generated Msgr.xcodeproj and App/Info.plist out of git). CI is .github/workflows/claude-quality-gate.yml (`swift build && swift test` on macos-latest)."
  }
];

// Quality-gate command string — emitted as a JSON string literal so it is safe
// regardless of what characters the gate commands contain.
const GATE_CMDS = "make gate";

const FINDINGS_SCHEMA = {
  type: "object",
  properties: {
    findings: {
      type: "array",
      items: {
        type: "object",
        properties: {
          title:    { type: "string" },
          file:     { type: "string" },
          severity: { type: "string" },
          detail:   { type: "string" },
        },
        required: ["title", "file", "severity"],
      },
    },
  },
  required: ["findings"],
};

const VERDICT_SCHEMA = {
  type: "object",
  properties: { real: { type: "boolean" }, reason: { type: "string" } },
  required: ["real", "reason"],
};

if (!DOMAINS.length) {
  log("No domains configured for domain-review.js — nothing to review.");
  return { confirmed: [], gate: null, clean: true };
}

log("Reviewing the current diff across " + DOMAINS.length + " domain(s).");

phase("Review");
phase("Verify");

const results = await pipeline(
  DOMAINS,
  (d) => agent(
    "Review the current git diff (run git diff and git diff --staged; if both are empty, diff against the merge-base with the default branch) for changes under these paths: " + d.paths.join(", ") + ". Domain: " + d.desc + ". Report only real correctness, contract, or invariant defects in these paths — skip style. If the diff does not touch your paths, return an empty findings array.",
    { label: "review:" + d.key, phase: "Review", model: "sonnet", schema: FINDINGS_SCHEMA }
  ),
  (review, d) => parallel((review && review.findings ? review.findings : []).map((f) => () =>
    agent(
      "Adversarially verify this review finding against the actual diff. Default to real=false unless you can confirm it from the diff. Finding: " + JSON.stringify(f),
      { label: "verify:" + d.key, phase: "Verify", model: "sonnet", schema: VERDICT_SCHEMA }
    ).then((v) => ({ ...f, domain: d.key, verdict: v }))
  ))
);

const confirmed = results.flat().filter(Boolean).filter((f) => f.verdict && f.verdict.real);

phase("Gate");
const gate = await agent(
  "Run the project quality gate and report pass/fail with any failing output. Commands: " + GATE_CMDS + ". Do not fix anything — just report precisely.",
  { label: "quality-gate", phase: "Gate", model: "haiku", schema: { type: "object", properties: { passed: { type: "boolean" }, details: { type: "string" } }, required: ["passed"] } }
);

return { confirmed, gate, clean: confirmed.length === 0 && gate.passed };
