> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Resource catalog v1 — M1-5

## Status

Implemented as a pure PowerShell data module in [Resource-Catalog.psm1](../../src/modules/Resource-Catalog.psm1). REST contracts were reviewed against Microsoft Learn on 2026-12-16. The catalog contains 76 entries, 75 documented discovery operations and 129 documented GET operations including details. One entry (WorkspaceGatewayLink) has no verified service-scoped endpoint and is explicitly non-executable. This is contract and feature evidence only; no Azure access, runtime SKU compatibility or migration support is established.

The PowerShell 7.6 LTS line is the runtime target. The [Microsoft ARM versions index](https://learn.microsoft.com/en-us/azure/templates/microsoft.apimanagement/allversions) lists newer preview versions. Use the verified stable baseline 2024-05-01; no automatic preview or version fallback. PowerShell module import and nine native offline tests passed in PowerShell 7.6.9. The pinned development tools are [Pester 6.3.0](https://www.powershellgallery.com/packages/Pester/6.3.0) and [PSScriptAnalyzer 1.25.0](https://www.powershellgallery.com/packages/PSScriptAnalyzer/1.25.0). The strengthened 20-case Pester suite passed with no skipped or failed tests; PSScriptAnalyzer reported no findings across src and tests. Both packages were retrieved from PowerShell Gallery and their SHA-512 digests matched the gallery metadata. They were loaded from an isolated development directory, with no runtime dependency added.

## Consumer contract

`Get-ApimResourceCatalog` returns one independent ordered hashtable each time. It performs no import-time or invocation-time network, Azure, filesystem or credential actions. No shared mutable catalog state is retained. The catalog is data only and is the canonical source for the operation paths, REST version, method and feature evidence. The transport resolves an independent catalog directly to prevent caller-supplied route changes.

| Field | Meaning |
|---|---|
| CatalogVersion | Schema version of this data contract |
| ApiVersion, Method | Single stable baseline and GET method inherited by every documented operation |
| DocumentationRoot | Microsoft Learn REST documentation root; append operation Documentation and the pinned version view parameter |
| Pagination | Collection item, continuation, and reported count field names |
| IdentityFields | Minimum identity fields for each IdentityKind |
| UnknownFieldDisposition | Exclude by default |
| TierEvidence | Versioned review date, SKU families, published service limit baselines and source for [M1-11](capabilities-v1.md) |
| Features | Documented feature-level supported/unsupported SKU partitions and source URLs; unknown SKU stays unknown |
| Resources | Ordered entries defined below |

| Resource field | Meaning |
|---|---|
| ResourceType, ParentType, Scope | Typed identity, hierarchy and service/workspace boundary |
| ContractStatus | Documented or Unverified; neither establishes tenant access |
| AssessmentOnly | Deeper scope assessment required before collection; report explicit NOT_IMPLEMENTED/UNKNOWN until supported |
| Feature | Feature evidence key or null if a feature matrix does not establish applicability |
| IdentityKind, RelatedResourceType | ARM object, related-resource view, or revision summary; RelatedResourceType is set only for the related-resource view |
| Discovery, Detail | Relative Path, Shape and Documentation; null means no verified/necessary operation in this catalog |
| MetadataFields | Candidate exact scalar or validated leaf paths for private inventory; allow only after type and value validation |
| SelectionLabelFields | Optional User private selection label paths included in MetadataFields by the catalog factory; excluded from offline reuse projection comparison, not from live source drift checks |
| ReferenceFields | Candidate structured reference field to resource type; validate actual identity and scope |
| RequiredFields | Additional project-required fields for useful discovery, on the combined list/detail result; absent or ambiguous fields cause an explicit completeness gap, even if an Azure contract permits omission |
| MemoryOnlyFields | Illustrative known sensitive/unstructured fields excluded from persistent metadata and logs; not exhaustive and not permission to retrieve secrets |
| DependencyCandidates | Candidate target categories for future relationship resolution, not actual dependency edges or automatic scope expansion |

The catalog is never a serializer. The [M1-9 projection](inventory-projections-v1.md) must allow only explicitly validated scalar leaf fields and supported reference values; it must never persist arbitrary objects, raw payloads, secret values, policy bodies or unknown fields. RequiredFields may include in-memory policy content needed to derive references; this requirement never authorizes persistence. Even private metadata can contain confidential information. AI logging uses a separate typed allowlist, never these metadata fields. No catalog function builds a request URL or accepts arbitrary external URLs.

### Scope and traversal

- Resolve the source/target APIM service ARM IDs independently. Append only a catalog operation path after validating and encoding each specific identifier in the future ARM client; do not replace arbitrary placeholders with unchecked strings. Bind the exact parent identity and, for workspace descendants, the workspace ID. A service GET has an empty suffix and Singleton shape.
- For PagedCollection, require the documented collection value array; follow nextLink only after validating HTTPS authority, exact permitted service/collection scope and API version. Limit pages, detect loops and retry transient errors within configured bounds. Count is informational, not evidence of completeness. A failed page, required-field failure or detail lookup is explicit partial/unknown/error. A zero item result is COMPLETE only after successful traversal.
- Resource IDs and related-resource identities must preserve service/workspace context. Policy detail uses the literal policy suffix; revision summaries use apiId and apiRevision, not an ARM resource id/name/type triple. Preserve the revision suffix and use the documented API detail operation for the exact revision when needed. Do not treat releases as an alternative revision enumeration.
- ProductApi/ProductGroup and API/Product/Operation tags return related resources. Explicit apiLinks/groupLinks/tag links are distinct ARM resources, with reference fields under properties. Inventory must deduplicate equivalent relationships while retaining link identity and provenance; no double counting or silent expansions.
- Workspace child paths are separately documented, including apiLinks and groupLinks. They must never be constructed by blindly prefixing service endpoints. Root workspace and self-hosted gateway presence can be assessed using documented GETs; workspace children and gateway associations require explicit deeper-scope assessment. The default managed gateway exists independently of the self-hosted gateway list. Workspace-specific gateway infrastructure/link coverage is unverified, never inferred from a 404.
- External infrastructure, Key Vault, Entra, network/DNS, certificate sources, portal and traffic cutover remain separate assessment only. No external resource calls or permission changes are authorized by this catalog.

## Coverage

| Group | Entries |
|---|---:|
| Service-scope regular discovery, including service and workspace/gateway roots | 46 |
| Additional-scope assessment, including unverified workspace gateway link | 30 |
| Total | 76 |

The full per-entry endpoint and documentation list lives in the module. Selected contract differences:

- [API revisions](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-revision/list-by-service?view=rest-apimanagement-2024-05-01) and [API detail](https://learn.microsoft.com/en-us/rest/api/apimanagement/apis/get?view=rest-apimanagement-2024-05-01).
- [Product API association](https://learn.microsoft.com/en-us/rest/api/apimanagement/product-api/list-by-product?view=rest-apimanagement-2024-05-01), [explicit product API link](https://learn.microsoft.com/en-us/rest/api/apimanagement/product-api-link/list-by-product?view=rest-apimanagement-2024-05-01) and [workspace product API link](https://learn.microsoft.com/en-us/rest/api/apimanagement/workspace-product-api-link/list-by-product?view=rest-apimanagement-2024-05-01).
- [Operation policy detail](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-operation-policy/get?view=rest-apimanagement-2024-05-01), [named value detail](https://learn.microsoft.com/en-us/rest/api/apimanagement/named-value/get?view=rest-apimanagement-2024-05-01) and [authorization server list](https://learn.microsoft.com/en-us/rest/api/apimanagement/authorization-server/list-by-service?view=rest-apimanagement-2024-05-01). Even GET may return credential-bearing properties.
- [Tier features](https://learn.microsoft.com/en-us/azure/api-management/api-management-features), [gateway capabilities](https://learn.microsoft.com/en-us/azure/api-management/api-management-gateways-overview) and [workspaces](https://learn.microsoft.com/en-us/azure/api-management/how-to-create-workspace). Documented feature support does not establish REST access, individual resource compatibility, quota availability or write support. Use explicit Unknown for unverified capabilities.

## Verification

From the repository root with an existing PowerShell 7.6 installation:

```powershell
pwsh -NoProfile -NonInteractive -File ./tests/Test-ResourceCatalog.ps1
pwsh -NoProfile -NonInteractive -Command 'Import-Module Pester -RequiredVersion 6.3.0; Invoke-Pester ./tests/Resource-Catalog.Tests.ps1 -CI'
pwsh -NoProfile -NonInteractive -Command '$ErrorActionPreference="Stop"; Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0; [void](Invoke-ScriptAnalyzer -ScriptDefinition "Export-ModuleMember -Function Get-SyntheticItem" -IncludeRule PSAvoidReservedCharInCmdlet); $issues = @(Invoke-ScriptAnalyzer -Path ./src -Recurse) + @(Invoke-ScriptAnalyzer -Path ./tests -Recurse); $issues; if ($issues.Count -gt 0) { exit 1 }'
```

The native suite tests actual module import and exports, relative paths, method/version, pagination metadata, parent chains, revision identity, explicit links, workspace scope, sensitive-field exclusions, required-field disposition, documented feature partitions and independent catalog instances. No Azure account, tokens, private files or network are required. An independent local static consistency check matched every documented path and pagination flag to the reviewed Microsoft Learn operations. It is not a substitute for live compatibility testing, which remains outside this milestone. The catalog cannot perform requests, sanitize inventory values, resolve relationships or validate a migration yet.

## Targeted synthetic mutation review

Starting from a passing baseline at commit 42585ec8bfa16cbb1cb9f4d5ab74ce2e035a88b0, test copies of the catalog were independently mutated one invariant at a time. No production module changes were needed. The initial combined suites detected 11 of 18 intentional mutations; seven mutations survived. The Pester suite was strengthened to test workspace detail scope, assessment restrictions, complete and disjoint feature partitions, operation response shapes, documented association targets, known feature references and catalog snapshot coverage. Existing checks for sensitive-field ancestors, required fields, and acyclic hierarchy were also extended.

| Mutation category | Representative intentional changes |
|---|---|
| Boundary and version | method post, preview version, secret action, unknown field disposition |
| Secrets and required fields | secret exposed, secret ancestor exposed, policy fragment exclusion removed, required field undeclared |
| Scope and hierarchy | workspace detail scope escape, unverified endpoint exposed, parent cycle, workspace assessment bypassed |
| Contract and feature consistency | contradictory sku, wrong response shape, unknown reference type, unknown feature reference, wrong related resource type, lost catalog entry |

The strengthened Pester suite detected all 18 of 18 intentional mutations; zero survived and zero were invalid. Pester command coverage is 100 percent (6 of 6 analyzed commands in the data-only production module). That metric does not demonstrate the correctness of every literal contract or Azure behavior. The targeted campaign is bounded and is not an exhaustive mutation or fuzzing campaign. Raw test outputs, dependency packages and mutant modules are not stored in the repository. This closes the M1-5 local catalog verification gate while keeping unverified Azure capabilities explicit.

## Remaining work

[M1-5.11](../plans/architecture-apiops-cli-v1.md) completed with a negative CLI qualification. [M1-6 configuration](configuration-v1.md) implemented separately. Catalog success does not establish the [P0 zero-deletion execution gate](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification). Complete the workspace gateway association contract (or retain explicit unknown), refine resource field projections against contracts during M1-9, implement the ARM client, diagnostics and feature assessment in subsequent steps. Unknown capabilities, incomplete data and unverified child scopes must block dependent migration actions. No claim of complete APIM inventory or release readiness.
