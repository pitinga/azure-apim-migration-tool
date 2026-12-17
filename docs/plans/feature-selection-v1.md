---
goal: "Review an explicit selection and dependencies offline"
version: "1.2"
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

Microsoft Learn documents [policy scopes and inheritance](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-policies), including the effect of subscription scope on product policies, and [developer groups and product visibility](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-create-groups). The review applies these as conservative risks. It does not compute runtime authorization, prove policy equivalence, approve subscription key use, or create permissions. M2-5 adds compatibility and conflict observations below. M2-6 must bind explicit approval to a private plan.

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

## 6. Testing

TEST-001 — Run the [full offline suite](../../tests/README.md). Include a real synthetic M1 pair, exclusions, cyclic and shared dependencies, malformed requests, missing evidence and a fresh process with no Azure CLI.

## 7. Risks and assumptions

RISK-001 — Input hashes cannot establish provenance or freshness. Use only trusted local files. Missing children, exact effective policies, access equivalence, unsupported resources and credentials remain unresolved even after scope review. The graph reflects captured edges only. Connected access context may be large, and runtime and large-inventory performance are unverified. Rollback consists of reverting the code change. No Azure action is involved.

## 8. Related specifications

[Security](../../SECURITY.md) · [M1](feature-inventory-v1.md) · [Relationships](../specifications/inventory-relationships-v1.md)
