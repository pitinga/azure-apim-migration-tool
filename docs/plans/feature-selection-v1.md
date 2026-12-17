---
goal: "Review an explicit selection and dependencies offline"
version: "1.4"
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
| M2-4 | Review child coverage, explicit links, access implications and effective policy evidence by resource type | Complete offline |
| M2-5 | Evaluate mandatory capabilities, quotas, conflicts, equivalence and blocked dependents | Complete offline |
| M2-6 | Generate a private reviewable plan, bind explicit approval to its immutable content and require freshness checks | Complete offline |
| M2-7 | Verify negative cases, deterministic results, confidentiality and package parity before further stages | Complete offline |
| M2-8 | Request GitHub Copilot code review of the final M2 PR head, triage findings and reverify applicable fixes before M3 | Complete offline |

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

Valid analysis returns an aggregate JSON summary and exit 2. Invalid input produces an error and nonzero exit. Issues counts unresolved or rejected outgoing edges. HasCycle, inventory gaps and target evidence are separate. Zero issues never grants authorization. AnalyzeSelection creates no plan, logs or approval files. The separate CreatePlan and VerifyApproval modes are described below.

For local inspection from the checkout, hold detailed data in memory. Treat the entire result as private.

```powershell
Import-Module ./src/modules/Plan-Migration-APIm.psm1 -Force
$details = $null
Get-ApimSelectionReview -Directory $privateDirectory -Data ([ref]$details)
```

## 5. Files and semantics

FILE-001 — Inventory-Output verifies the pair. Configuration owns the input filename and size bound. Plan-Migration-APIm indexes both sides and follows outgoing edges with a queue. It reports cycles by counting incoming edges and visiting zero-degree nodes. Service parent edges supply context. All-APIs scope requires separate access review. Items distinguish explicit roots and inferred dependencies.

The mapped target ID replaces the service prefix only. UNKNOWN means the target collection is incomplete. ID_OCCUPIED means a matching ID was observed. NOT_OBSERVED only describes a complete collection in this snapshot. None permits creation, replacement or reuse.

### M2-4 — Scope review

The private in-memory review now includes Scope.Source and Scope.Target, each containing the following independent observations. The output does not approve any association or enlarge the explicit selection.

| Field | Meaning |
| --- | --- |
| Children | Recursively observed physical descendants by parent and catalog type, including revision-specific children. Related views are recorded as associations and are not traversed as physical children. CollectionState preserves incomplete reads. Observed and OutsideClosure contain private IDs. Excluded records explicit source objections. |
| Associations | Relevant incoming and outgoing association evidence. Connected access relationships are reviewed in both directions to surface product/API access, groups, membership and subscription scope. All-APIs subscriptions are flagged without traversing to every API. Tag relationships are reviewed as associations. |
| Policies | The union of observed policy scopes mapped to both service identities, including global, product, API, operation and resolver scopes. Each has its own collection state and observed policy IDs. Product policies are conditional. EffectiveState is always UNKNOWN because policy bodies and runtime evaluation context are unavailable. |
| Access | Access-related collection states and categorized observations for API/product subscription requirements, groups, users, subscriptions and credential access policies. Broad access and missing evidence require review. |

A physical link selected by exact ID contributes its parent and referenced endpoint as dependency candidates, even when the M1 graph represents the logical relationship as an edge between endpoints. An endpoint may be explicitly excluded or unavailable. The scope review separately inspects link IDs, relative references, endpoints and view provenance. BOTH_OBSERVED indicates that the view and link are present in the snapshot. VIEW_ONLY, LINK_ONLY, INCONSISTENT, UNRESOLVED and MISSING_EDGE indicate evidence requiring additional review. ExplicitLinks identifies only source link IDs explicitly requested by the operator. Related views, inferred endpoints, and target observations convey no approval.

SourceScope and TargetScope in the aggregate summary count observed associations, association gaps, policy scopes, incomplete policy collections, access review items, incomplete access collections, children outside the dependency closure and incomplete child collections. Counts describe observations, so overlapping scopes or incomplete collection states can be counted repeatedly. A target-only observation may require review even when the source has no matching association. No effective-access equality or safe-create conclusion follows. The command still returns BLOCKED and exit 2.

Microsoft Learn documents [policy scopes and inheritance](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-policies), including the effect of subscription scope on product policies, and [developer groups and product visibility](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-create-groups). The review applies these as conservative risks. It does not compute runtime authorization, prove policy equivalence, approve subscription key use, or create permissions. M2-5 adds compatibility and conflict observations below. M2-6 binds a review-only acknowledgment to a private plan, without write authorization.

### M2-5 — Compatibility review

The private Compatibility object adds items, quota scenarios, and global blockers to the original graph and scope evidence. No data is persisted or sent to Azure, GitHub or AI at runtime. The console returns only aggregate counts.

| Evidence | Interpretation |
| --- | --- |
| SourceFeature / TargetFeature | The published SKU feature matrix for the resource's documented feature. Developer accounts (users/groups) and observed API kinds WebSocket/gRPC get additional conservative rules. gRPC on classic is unknown because its documented support is qualified; other unmapped API kinds remain unknown. SUPPORTED is documentation evidence only, not a verified migration or runtime operation. |
| Projection | UNKNOWN for incomplete target read; NOT_OBSERVED for an absent ID in a complete collection; occupied IDs are compared using persisted fields and availability, parent and service-relative references. PROJECTION_MATCH_UNVERIFIED, PROJECTION_DIFFERENT or TYPE_MISMATCH are descriptive, never reuse approval. Memory-only and missing data stay unavailable. |
| CollisionIds | Potential alternate-ID collisions among candidates or with observed target items: API path, Named Value display name, operation method and URL template within the same mapped API/revision. Keys are compared conservatively, ignoring case. Missing key evidence in either candidate or relevant observed target type is a blocker. This is not a comprehensive APIM uniqueness or overlap model; versioned/revision paths, parameterized routes, and link equivalence require further review. |
| Quotas | One row per type in the selected dependency closure. SelectedCount includes explicit roots and inferred dependencies. AdditiveEstimate sums the complete target count and all selected candidates, without subtracting occupied IDs or assuming reuse. AT/ABOVE/BELOW use only the documented published baseline when both count and limit exist; otherwise UNKNOWN. |
| Reasons / DependencyBlockers | Direct evidence blockers (unknown or unsupported features, incomplete source or target evidence, occupied IDs, potential collisions, quota concerns, dependency issues, child and association gaps) and immediate dependencies that are directly or transitively blocked. Propagation terminates even on cycles. A direct blocker does not necessarily mean the migration is impossible. |
| GlobalBlockers | Relationship gaps, workspace coverage, cycles, child/association scope gaps, unknown effective policies and access-review context. Not every global blocker is attributable to one candidate. |

Published quota scenarios are service-only and not actual create counts or effective quotas. They exclude unselected children, incomplete workspace scope, automatic APIM side effects and unobserved resources; API operations across revisions/versions may affect actual counts. Even BELOW or zero collision findings cannot prove capacity or safety. M1's whole-source scenario is not reused as a selected-resource quota. EffectiveQuota and WriteSupport are always UNKNOWN; ReuseAuthorized and Executable are always false. Even a complete reason-free candidate cannot authorize execution. All results remain BLOCKED with exit 2.

The published feature/limit references are [tier features](https://learn.microsoft.com/en-us/azure/api-management/api-management-features), [gateway features](https://learn.microsoft.com/en-us/azure/api-management/api-management-gateways-overview) and [service limits](https://learn.microsoft.com/en-us/azure/api-management/service-limits), reviewed December 17, 2026. The separate PlanningEvidence rules in the resource catalog do not change the M1 persisted inventory contract. No new ARM endpoint or operation was added.

### M2-6 — Private plan and review-only approval

CreatePlan accepts the existing trusted private inventory directory. The current inventory pair must pass M1 verification and the selection must pass M2 validation. A plan can describe a PARTIAL inventory, but remains BLOCKED.

```powershell
pwsh -NoProfile -NonInteractive -File ./Azure-APIm-Migration-Tool.ps1 -Mode CreatePlan -InventoryDirectory $privateDirectory
```

The plan is UTF-8 without BOM, schema v1, indented JSON with normalized LF endings. It includes the same in-memory pair digest and capture time, source/target service identities, exact selection byte digest and included/excluded IDs, dependency and scope evidence, compatibility and blocker observations. Object keys and observation arrays are sorted ordinally for deterministic comparison; arrays describe sets of observations, not execution order. The plan also records REVIEW_ONLY approval scope and the active inventory age bound. No raw resource payload or secret is included. Treat the entire plan and digest as private.

The tool creates plan.json.pending exclusively with private access, checks its complete digest and moves it to plan.json without replacement. Existing plan, approval or pending paths (including links) block creation. There is no automatic cleanup on failure. Keep interrupted artifacts private and use a new trusted directory with fresh verified inputs. The exported module function Export-ApimReviewPlan supports WhatIf without writing. The standalone mode is an explicit creation request. It writes only the private plan, never approval.json.

Read the plan locally, including all blockers and inferred dependencies; do not edit it. If the operator explicitly acknowledges the review, compute its SHA-256 locally:

```powershell
(Get-FileHash -LiteralPath (Join-Path $privateDirectory 'plan.json') -Algorithm SHA256).Hash.ToLowerInvariant()
```

Manually create approval.json in the same private directory with owner-restricted access, UTF-8 without BOM and exactly these three properties. The digest is a placeholder, not a real approval. No automatic approval is allowed.

```json
{
  "schemaVersion": 1,
  "decision": "APPROVE_REVIEW_ONLY",
  "planSha256": "<lowercase SHA-256 of the reviewed plan.json bytes>"
}
```

```powershell
pwsh -NoProfile -NonInteractive -File ./Azure-APIm-Migration-Tool.ps1 -Mode VerifyApproval -InventoryDirectory $privateDirectory
```

VerifyApproval checks strict approval shape (duplicate, additional or invalid fields rejected), pending paths, private access and bounded byte snapshots. It checks the exact lowercase SHA-256 against the current plan bytes; then independently reconstructs the expected plan from the currently verified pair and selection and requires the same digest. A rehashed but altered plan, selection edits (including whitespace), changed inventory pair or changed review evidence fail verification. Never reopen inputs to use them for execution; this stage cannot execute anything.

The initial fixed, conservative freshness bound is strictly less than 60 minutes from the inventory's capturedAtUtc through local generation and verification. Future/expired timestamps are rejected. The inventory timestamp is assigned during output preparation after collection, not the age of every cloud read. The bound is a local clock check only: it cannot prove live source/target freshness, file provenance, operator identity or signature. The trust boundary is the local operator and private directory; the file digest does not defend against an actor who can rewrite every trusted input. Live revalidation and actual create qualification are separate future gates; no override or force option exists.

The configuration limits plan.json to 64 MiB and approval.json to 8 KiB; these are byte-size limits, not a bound on all computation or memory during review. Both standalone modes return a small JSON status with no private IDs/digests, exit 2 even for successful creation or acknowledgment, and fail nonzero with a generic error on invalid input. Successful VerifyApproval means ReviewApproved=true, Status=BLOCKED and Executable=false. It is not permission to migrate, reuse, overwrite, delete, or approve changes in Azure. An unsigned decision is not an execution authorization or a transferable token.

### M2-7 — Final offline verification

Persisted resources must match the catalog route and parent scope for their physical type, related view or revision. Reject forged type/route combinations even with recomputed pair checksums, reserved managed gateway identities, non-singleton policy names and revision suffixes on non-API identities. This is a structural validation, not proof of provenance, complete edge evidence or live state. The verified inventory must still come from a trusted private directory.

AnalyzeSelection, CreatePlan and VerifyApproval emit aggregate JSON only. A complex synthetic graph including explicit physical links, old API revisions, service policy dependencies and an explicitly excluded logger exercises module and independently extracted package parity, exact plan SHA-256 equality, and no reuse or execution authorization. Invalid packaged operations return a generic failure; no private input, identity or digest is printed and existing files are retained. Tests also cover dangling pending links, linked review inputs and competing plan publication.

Debian 13, PowerShell 7.6.9, Pester 6.3.0: 333/333 synthetic tests, 2,839/2,839 measured commands (100%) in 17 modules; 9/9 native catalog checks; PSScriptAnalyzer 1.25.0 zero findings on 37 files. Final suite and standalone VerifyPackage passed with network isolation and telemetry opt-out. Native Windows, large-inventory performance, live Azure and actual side effects remain unverified. P0 ZERO AZURE DELETIONS remains mandatory. No migration engine, permissions change, merge, signing or release.

### M2-8 — Copilot review gate

At the end of M2, after the M2-7 validation passes, request one GitHub Copilot code review of the final M2 head in the existing draft PR. Only public-safe source and synthetic tests may be reviewed; never include operational files or logs in the PR. Record the reviewed commit, review status and findings, triage each actionable finding and rerun the offline gates after applicable fixes. If Copilot cannot be requested or no review is delivered, report the blocker; do not represent the gate as passed or silently substitute another reviewer. No merge or release is authorized. M3 must not start before this gate is resolved.

Completed on draft PR #1 across two Copilot Lite review passes (`copilot-pull-request-reviewer[bot]`): review `6390464826` (`2026-12-17T11:40:43Z`, commit `ac4c5f3d777b17e2175ac0ca735a5537a61c44c8`, 1 medium finding `discussion_r4961549942` on one-character APIM service names, confirmed resolved in pass 2; 16 larger files noted as potentially unreviewed under Lite effort) and review `6398042815` (`2026-12-17T18:53:26Z`, commit `b223a82a3774a67aa18c067373c66f4062a2f7b1`, 2 medium findings `discussion_r4967450231` and `discussion_r4967450307` plus 1 low finding `discussion_r4967450377`). Triaged and fixed all four findings: accepted valid 1–50 character APIM service names in `src/modules/Resource-Identity.psm1` (`tests/Boundaries.Tests.ps1`), exposed `AccessEvidenceTypes` and `AccessEdgeKinds` as read-only collections in `src/modules/Configuration.psm1` (`tests/Configuration.Tests.ps1`), restricted `OutsideClosure` to physical descendants in `src/modules/Selection-Scope.psm1` (`tests/Scope-Review.Tests.ps1`), and reconciled M2-8 status across docs and PR #1 description. Reran offline gates on Ubuntu 24.04 x86-64, PowerShell 7.6.11, Pester 6.3.0, PSScriptAnalyzer 1.25.0: 334/334 synthetic tests, 2,839/2,839 measured commands (100%) in 17 modules, 9/9 native catalog checks, zero analyzer findings on 37 files and standalone `VerifyPackage` passed. PR #1 remains draft; no merge, release or Azure write is authorized.

## 6. Testing

TEST-001 — Run the [full offline suite](../../tests/README.md). Include a real synthetic M1 pair, exclusions, cyclic and shared dependencies, malformed requests, missing evidence, review-only approval, digest tampering, age expiry and fresh processes with no Azure CLI.

## 7. Risks and assumptions

RISK-001 — Input hashes cannot establish provenance or freshness. Use only trusted local files. Missing children, exact effective policies, access equivalence, unsupported resources and credentials remain unresolved even after scope review. The graph reflects captured edges only. Connected access context may be large, and runtime and large-inventory performance are unverified. Rollback consists of reverting the code change. No Azure action is involved.

## 8. Related specifications

[Security](../../SECURITY.md) · [M1](feature-inventory-v1.md) · [Relationships](../specifications/inventory-relationships-v1.md)
