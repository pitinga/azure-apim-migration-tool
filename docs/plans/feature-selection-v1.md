---
goal: "Review an explicit selection and dependencies offline"
version: "1.0"
date_created: "2026-12-17"
last_updated: "2026-12-17"
owner: "contributor"
status: In progress
tags: [planning, security, m2]
---

> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M2 — Offline planning

## 1. Requirements and constraints

- REQ-001 — Only accept explicit source identifiers bound to one verified inventory pair. Show discovered dependencies separately. No silent expansion of approved scope.
- SEC-001 — **ZERO AZURE DELETIONS.** No cloud requests, credentials, permission changes, migration operations or automatic approval. Keep all inputs and private results outside Git.
- CON-001 — Every review remains BLOCKED and non-executable. M1 metadata omits sensitive properties, so identity matches cannot establish equivalence.

## 2. Implementation steps

| Stage | Acceptance | State |
| --- | --- | --- |
| M2-1 | Validate the existing inventory once and return that same in-memory snapshot with the digest | Complete offline |
| M2-2 | Bind explicit inclusion and exclusion lists to that snapshot and reject invalid requests | Complete offline |
| M2-3 | Review reachable outgoing dependencies, exclusions, unresolved edges, cycles and target ID observations | Complete offline |
| M2-4 | Review child coverage, explicit links, access implications and effective policies by resource type | Pending |
| M2-5 | Evaluate mandatory capabilities, quotas, conflicts, equivalence and blocked dependents | Pending |
| M2-6 | Generate a private reviewable plan, bind explicit approval to its immutable content and require freshness checks | Pending |
| M2-7 | Verify negative cases, deterministic results, confidentiality and package parity before further stages | Pending |

## 3. Input and alternatives

Use the trusted private inventory directory containing source.json and target.json. Create selection.json locally with the same private access restrictions. Use UTF-8 without BOM, at most 1 MiB. The exact three properties are required. The following placeholders illustrate the structure only.

```json
{
  "pairSha256": "<pairSha256 from this inventory>",
  "include": ["<full ArmId from source resources>"],
  "exclude": []
}
```

Use at least one included ID. Both lists accept only known source resource IDs, with ordinal case-insensitive comparison. Unknown IDs, repeated entries, overlapping lists, service roots, duplicate properties and extra fields fail closed. Related views do not introduce selectable identities. Excluding an ID records an objection to its inclusion. It cannot remove any data. ALT-001 — Avoid passing selections on the command line or selecting all resources by default.

## 4. Dependencies and usage

DEP-001 — Use the [M1 inventory contract](../specifications/inventory-output-v1.md) and a trusted PowerShell 7.6 build. This mode needs no Azure login or CLI.

```powershell
pwsh -NoProfile -NonInteractive -File ./Azure-APIm-Migration-Tool.ps1 -Mode AnalyzeSelection -InventoryDirectory $privateDirectory
```

Valid analysis returns an aggregate summary and exit 2. Invalid input produces an error and nonzero exit. Issues counts unresolved or rejected outgoing edges. HasCycle, inventory gaps and target evidence are separate. Zero issues never grants authorization. The standalone command creates no plan, logs or approval files.

For local inspection from the checkout, hold detailed data in memory. Treat the entire result as private.

```powershell
Import-Module ./src/modules/Plan-Migration-APIm.psm1 -Force
$details = $null
Get-ApimSelectionReview -Directory $privateDirectory -Data ([ref]$details)
```

## 5. Files and semantics

FILE-001 — Inventory-Output verifies the pair. Configuration owns the input filename and size bound. Plan-Migration-APIm indexes both sides and follows outgoing edges with a queue. It reports cycles by counting incoming edges and visiting zero-degree nodes. Service parent edges supply context. All-APIs scope requires separate access review. Items distinguish explicit roots and inferred dependencies.

The mapped target ID replaces the service prefix only. UNKNOWN means the target collection is incomplete. ID_OCCUPIED means a matching ID was observed. NOT_OBSERVED only describes a complete collection in this snapshot. None permits creation, replacement or reuse.

## 6. Testing

TEST-001 — Run the [full offline suite](../../tests/README.md). Include a real synthetic M1 pair, exclusions, cyclic and shared dependencies, malformed requests, missing evidence and a fresh process with no Azure CLI.

## 7. Risks and assumptions

RISK-001 — Input hashes cannot establish provenance or freshness. Use only trusted local files. Missing children, policy inheritance, link semantics, unsupported resources and credentials remain unresolved. The graph only reflects captured outgoing edges. Rollback consists of reverting the code change. No Azure action is involved.

## 8. Related specifications

[Security](../../SECURITY.md) · [M1](feature-inventory-v1.md) · [Relationships](../specifications/inventory-relationships-v1.md)
