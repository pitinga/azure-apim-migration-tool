> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-11 — Capability evidence and inventory gaps v1

**P0 — ZERO DELETIONS. NO WRITE AUTHORIZATION.** The assessment uses only private in-memory inventory projections and the local catalog. No cloud queries or external transfers occur during assessment.

## Contract

[Get-ApimCapabilityAssessment](../../src/modules/Capabilities.psm1) takes Source and Target from the [paired inventory](inventory-relationships-v1.md). Invoke-ApimInventory automatically attaches Capabilities and Issues to each side and Comparison to the pair. The existing GET results remain intact. Keep these objects, their counts and their metadata out of both diagnostic streams and all public surfaces.

The [catalog](../../src/modules/Resource-Catalog.psm1) records a dated evidence version and source URLs alongside the REST and catalog versions. Reviewed on 2026-12-17 against Microsoft Learn for [tier features](https://learn.microsoft.com/en-us/azure/api-management/api-management-features), [gateways](https://learn.microsoft.com/en-us/azure/api-management/api-management-gateways-overview) and [service limits](https://learn.microsoft.com/en-us/azure/api-management/service-limits). Review the snapshot again before relying on it for planning.

- A single complete service projection supplies the SKU. Canonical matching ignores letter case. Unknown or unavailable SKU names yield UNKNOWN.
- Features covers workspaces, self-hosted gateways, credential manager, external cache and policies across eight catalog SKUs. SUPPORTED describes the feature category only. It cannot establish support for specific policy statements, network paths, gateway runtimes or individual resources.
- Each of the 76 Collections entries records the feature where mapped, Documented tier support, ReadState, Presence and Count. PRESENT and EMPTY require a complete consistent array and count. NO_PARENT distinguishes an empty result with no child request. Unavailable or inconsistent counts remain null with UNKNOWN presence. Denial, a missing resource or a failed page never establish tier incompatibility.
- The built-in managed gateway is separate from the optional self-hosted gateway collection. ManagedGateway.Observed remains UNKNOWN. An unexpected reserved managed identifier fails the gateway collection before a detail lookup.
- Issues identify unknown SKUs, incomplete reads, populated resources with no feature mapping, contradictions between tier documentation and observed resources, and incomplete relationships. Comparison.Issues highlights features actually present at source whose target support is negative or unknown. A denied source read cannot establish that a feature is in use.
- Comparison.HasGaps aggregates both side issue lists and comparison issues. Gaps keep the run PARTIAL. Even without detected gaps, WriteSupport and EffectiveQuota remain UNKNOWN. No compatibility approval is inferred.

## Published limit scenarios

The baseline covers operations, named values, loggers, products, subscriptions, users and self-hosted gateways. The classic Premium gateway limit does not apply to PremiumV2. Unpublished or inapplicable values stay null. Tag counting, managed identities and workspace gateway ratios are outside this estimate because the inventory does not establish comparable units.

For each baseline, AdditiveEstimate sums completed source and target counts, assuming no reuse. ABOVE, AT and BELOW compare that scenario with the published target limit. UNKNOWN retains a missing limit or missing count. AT and ABOVE raise issues for review. No recommendation to delete or consolidate resources is generated.

The scope is SERVICE_ONLY. Nonempty or unverified workspaces raise WORKSPACE_COVERAGE_UNKNOWN. The estimate cannot certify capacity. Reuse, incomplete workspace data, instance-specific classic limits, regional availability and provider rollout can change the actual result. Scale units do not multiply these published per-instance figures.

## Verification

Synthetic Linux tests cover the eight SKU mappings, unknown and stale service metadata, conflicting observations, denied reads, missing feature coverage, managed gateway separation, absent quotas, workspace gaps and additive boundaries. Live Azure, Windows and actual enforcement remain unverified. No resources, permissions or operational settings were changed.

## M2-5 use in selection review

The M1 comparison remains unchanged. The separate [M2-5 compatibility review](../plans/feature-selection-v1.md#m2-5--compatibility-review) uses the verified per-type target inventory count and published limit for the selected dependency closure only. It does not infer quota or safe writes from the baseline, grant feature support from collection readability, or infer equivalence from matching projected metadata. PlanningEvidence in the catalog captures the limited additional documented developer-account and gateway API-kind rules and observed collision fields. All write support and effective quota stay UNKNOWN.
