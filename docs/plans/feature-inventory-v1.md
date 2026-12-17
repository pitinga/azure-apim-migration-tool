---
goal: "Design a read-only dual-instance APIM inventory"
version: "1.14"
date_created: "2026-12-15"
last_updated: "2026-12-17"
owner: "contributor"
status: Completed offline
tags: [inventory, security, m1]
---

> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1 — Read-only inventory implementation

## 1. Requirements and constraints
- REQ-001: inventory both explicitly selected APIM ARM resource IDs; reject identical IDs after normalization. No assumption about SKU or shared subscription.
- SEC-001: only allowlisted HTTPS ARM GET operations, including pagination. No secret actions (including listSecrets and listValue), data-plane calls or resource mutations. No Azure access from public CI.
- SEC-002: never write raw ARM payloads, tokens, keys, passwords, credentials, named-value contents or policy bodies to logs or inventory. Policy bodies may be examined in memory to derive references; values and hard-coded credentials must not be persisted. All derived metadata remains private.
- SEC-003: output to an explicit local private directory outside the Git working tree, resolving links/reparse points and rejecting unverified paths. No telemetry, cloud uploads or automatic sync. Fail if a safe destination cannot be established; document operator responsibility for storage ACLs and backups.
- CON-001: target PowerShell 7.6 LTS, supported Azure CLI, and stable ARM REST 2024-05-01 baseline for documented catalog operations. Pester 6.3.0 and PSScriptAnalyzer 1.25.0 are pinned for development verification; CLI version and supported OS matrix are pending transport implementation. No preview fallback by default.
- PAT-001: separate transport, endpoint catalog, resource-specific projections and report serialization. No migration logic in M1.
- REQ-002: single self-extracting entry point, modular source, one canonical owner for shared values and explicit injected dependencies.
- SEC-005 (P0): zero Azure deletion, direct or indirect, in every phase and every engine; no exception, cleanup or destructive rollback. M1 remains GET-only. Any future write path needs preventive enforcement per [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification); unverified operations remain blocked.
- SEC-004: two local log streams derived from the same structured events: human-readable migration-private.log and minimized/pseudonymized migration-ai.jsonl for reviewed AI diagnostics, both outside Git. No automatic upload; strict allowlists, run-local aliases and fail-closed export. See ADR-0001 and architecture.

## 2. Implementation steps
| Stage | Description | Status | Date |
|---|---|---|---|
| M1-1 | Modular single-file distribution design | Accepted | 2026-12-15 |
| M1-2 | Central configuration design | Accepted | 2026-12-15 |
| M1-3 | Access prerequisites and permissions | Accepted | 2026-12-15 |
| M1-4 | Private text and minimized AI JSONL log formats | Accepted | 2026-12-15 |
| M1-5 | REST resource catalog, contract evidence, offline tests and engine assessment | Completed through M1-5.11. CLI 1.0.5 disqualified | 2026-12-16 |
| M1-6 | Implement shared Configuration.psm1 | [Completed](../specifications/configuration-v1.md). 10 configuration tests passed and analyzer clean | 2026-12-16 |
| M1-7 | Validate inputs; explicit subscription authentication and GET-only ARM transport | [Completed offline](../specifications/inventory-transport-v1.md) | 2026-12-16 |
| M1-8 | Typed event pipeline, private logs and minimized AI diagnostics | [Completed offline](../specifications/diagnostics-v1.md) | 2026-12-16 |
| M1-9 | Implement paginated inventory projections and collection outcomes | [Completed offline](../specifications/inventory-projections-v1.md) | 2026-12-16 |
| M1-10 | Child resource enumeration, relationship discovery and safe in-memory XML parsing | [Completed offline](../specifications/inventory-relationships-v1.md) | 2026-12-17 |
| M1-11 | Detect capabilities and record gaps | [Completed offline](../specifications/capabilities-v1.md) | 2026-12-17 |
| M1-12 | Generate private schema-versioned output | [Completed offline](../specifications/inventory-output-v1.md) | 2026-12-17 |
| M1-13 | Run synthetic tests and security review; document exact versions and coverage | [Completed offline](inventory-security-review-v1.md) | 2026-12-17 |
| M1-14 | Build and validate single-file package with synthetic inputs and safe extraction; final release gate M5 | [Completed offline](../../tests/README.md) | 2026-12-17 |

### M1-5 — REST resource catalog
| Substage | Description | Status/evidence |
|---|---|---|
| M1-5.1 | Identify resource types | 76 entries |
| M1-5.2 | Validate list/detail paths | 129 GET operations matched to documentation |
| M1-5.3 | Review stable contract versions | 2024-05-01 pinned; previews excluded |
| M1-5.4 | Identify hierarchy and candidate relationships | Parent and reference types recorded; actual resolution M1-10 |
| M1-5.5 | Map pagination and response shapes | Singleton and paged contracts recorded |
| M1-5.6 | Classify fields | Private leaf candidates, required fields and memory-only exclusions; projection validation M1-9 |
| M1-5.7 | Map SKU feature evidence | Documented partitions and M1-11 synthetic assessment. Live testing pending |
| M1-5.8 | Implement Resource-Catalog.psm1 | Implemented |
| M1-5.9 | Create and execute unit tests | 9/9 native tests; 20/20 Pester tests; 0 analyzer findings; 18/18 targeted mutations detected |
| M1-5.10 | Document coverage and limitations | Updated; unverified workspace gateway link explicit |
| M1-5.11 | Evaluate APIOps CLI feasibility against P0 zero-deletion invariant | [Assessment complete](architecture-apiops-cli-v1.md) — reject CLI 1.0.5 for runtime use. No live POC |

See the [versioned catalog contract](../specifications/resource-catalog-v1.md). M1-5.1 through M1-5.10 local catalog verification is complete; documented and unverified scopes remain distinct. M1-5.11 ended at static rejection. TEST-010 remains mandatory for future write candidates. Apply the issue register to M1-7 through M1-13 and later planning and execution. M1-6 through M1-14 are separate implementation stages.

GOAL-001: every catalog entry has a result, including unimplemented, unsupported or incomplete entries; M2 must refuse affected incomplete dependencies. No unsupported migration claim follows from a successful GET.

### Input and transport
Inventory CLI: Azure-APIm-Migration-Tool.ps1 -Mode Inventory -SourceResourceId <ARM-ID> -TargetResourceId <ARM-ID> -OutputDirectory <private-path>. Validate resource IDs as APIM service IDs, reject query/fragment/path ambiguity and canonical equality. Azure public cloud and same-tenant cross-subscription are initial design targets; other clouds and cross-tenant require separate validation. Obtain an ARM access token using Azure CLI for the explicit subscription; capture only in process, do not change default account or log command output. Use in-process HTTPS with authorization header; disable automatic redirects; validate pagination URL scheme, host, port, service/scope and allowed API version before attaching credentials. Treat continuation URLs as opaque after validation, detect loops, bound pages and retries, honor Retry-After with a cap for 429 and transient 5xx; distinguish 401, 403, 404 and invalid response. Never infer unsupported from HTTP status alone.

### Discovery catalog (service and eligible descendant projections implemented)
| Scope | Collections or metadata |
|---|---|
| Service | SKU, location, gateway and workspace presence, provisioning state; feature/limit assessment from documented tier matrix |
| Identity and access | users, groups, group-user memberships, products, product-API/group links, subscriptions (owner, scope, state; no keys) |
| API hierarchy | APIs, version sets, revisions/releases, operations, schemas, GraphQL resolvers, API/product/operation/service policies, API/product tags |
| Shared resources | named values (ID, display name, type, reference metadata only), fragments, backends, certificate metadata, loggers, diagnostics, authorization servers, OpenID providers, credential providers/connections/access policies, external caches, service schemas |
| Additional scopes | gateways, workspaces and workspace children when stable contracts are verified; otherwise explicit unknown/not implemented |
| External prerequisites | references to Key Vault, identities, Entra, endpoints and other dependencies only; no external service discovery or changes by default |

Do not assume list response is sufficient: validate each GET/list/detail contract; retain local ID and full ARM ID, parent and scope independently. Policy reference detection uses safe XML parsing (no DTD, no external entity resolution), without evaluating expressions. Unresolved dynamic expressions and unavailable content are explicit gaps. Preserve revision identity and current-revision status without flattening.

### Output contract (proposed)
Two private JSON files, source.json and target.json. Each envelope has schemaVersion, role, serviceIdentity, capturedAtUtc, status, capabilities, collections, resources, relationships, issues. Each collection has type, scope, state, pageCount, itemCount, completeness and safe diagnostic code. States: COMPLETE (zero items means verified empty), PARTIAL, DENIED, NOT_FOUND, UNSUPPORTED (positive evidence required), UNKNOWN, NOT_IMPLEMENTED, ERROR. Resources have type, localId, armId, parentId, scope, allowlisted metadata and field availability; relationships have from, to/reference, kind, required (true/false/unknown), resolution and provenance category. Capabilities distinguish documented, observed and unknown; record source/version and never infer write support from reads. A failed detail/page or ambiguous relationship prevents claiming complete inventory. No raw response/error body or URL in console; private metadata is not safe for Git. Serialize to private temporary files then publish atomically per file; identify pair/run consistency and partial failures. Exit 0 only for complete mandatory inventory; nonzero for invalid input, incomplete inventory or output failure. The launcher returns 2 for PARTIAL. Execution errors return nonzero. VerifyPackage is an independent offline mode.

## 3. Alternatives
- ALT-001: az rest is convenient but in-process HTTP offers tighter control of redirects, error bodies, token handling and GET allowlisting. Use Azure CLI only for authentication/context.
- ALT-002: full raw ARM exports are rejected because GET may return sensitive properties. Use explicit per-type projections; M2/M3 must address unavailable values securely, not guess equivalence.
- ALT-003: Az PowerShell modules or SDKs are not required for initial design; reconsider only if justified.

## 4. Dependencies
- DEP-001: supported PowerShell runtime, Azure CLI and pre-established full APIM read access on source and read/write access on destination for in-scope resources, including applicable authorized secret-reading actions for later migration/verification. M1 itself uses only GET on both instances. No permission creation, role assignment, repair or elevation; the operator establishes access before execution. Permanent authorization failures are reported and block affected operations without remediation.
- DEP-002: Pester 6.3.0 and PSScriptAnalyzer 1.25.0 pinned for catalog verification; execution passed with synthetic data only.
- DEP-003: endpoint-by-endpoint REST and capability matrix review; no claim of comprehensive discovery until validated.

## 5. Files
- FILE-001: src/Azure-APIm-Migration-Tool.ps1 — single source launcher; generated standalone distribution has the same basename.
- FILE-002: src/modules/Inventory-APIm.psm1 and necessary shared modules per [architecture](../architecture/overview.md); Configuration.psm1 owns shared defaults, Resource-Catalog.psm1 owns endpoint contracts.
- FILE-005: scripts/Build-Distribution.ps1 — deterministic package build, no operational inputs.
- FILE-003: tests/ — independent synthetic fixtures and tests.
- FILE-004: docs/specifications/ — versioned inventory and endpoint catalog specification before implementation.

## 6. Testing (synthetic service inventory tests passed, full gate pending)
- TEST-001: same normalized ID, malformed ID, wrong provider, different subscriptions and unknown tenant.
- TEST-002: empty collection, multiple pages, loop, invalid continuation host/scope, redirect, 429 retry and retry exhaustion; ensure transport never sends non-GET.
- TEST-003: 401/403/404, malformed JSON, failed detail, partial page; never report empty or complete incorrectly.
- TEST-004: synthetic key/password/token canaries in nested GET bodies, named values, policies and errors; verify absence from serialized output and diagnostic streams.
- TEST-005: private destination guard including relative paths, symlink/junction, output failure and interrupted run.
- TEST-006: revision identities, workspace scoping, owner mapping, tag/group/product links, dynamic XML references and unsafe XML. Include synthetic regression hypotheses from the reference study.
- TEST-007: mock both instance inventories with different tiers and unknown capabilities; assert no live connection in tests.
- TEST-008: dual logs (human-readable text and schema-validated JSONL, one object per line), synthetic sensitive canaries, opaque alias consistency, unknown fields, no raw text or mapping, fail-closed unsafe export, no transfer.
- TEST-009: centralized defaults, explicit dependencies, isolated imports, deterministic packaging, traversal/duplicate/corrupt archive rejection and cleanup.
- TEST-010 (P0 gate for all engine qualification): synthetic observation of all dispatched operations; zero destructive requests or effects, including product-created subscriptions/groups, implicit collection replacement and retries. Block unverified operations or potential guard bypass before Azure access. Full requirements in SECURITY.md. NOT RUN; runtime guard is not implemented.

## 7. Risks and assumptions
- RISK-001: tier and regional feature drift; pin contract versions and keep unknown capability blocking.
- RISK-002: concurrent changes during inventory; snapshots are not transactional. M2/M3 must revalidate drift.
- RISK-003: payloads can contain arbitrary sensitive data even in metadata fields; deny by default, do not promise automatic secret detection. Keep all operational output private.
- RISK-004: GET access may differ by resource type; incomplete data is explicit, never interpreted as absence.
- RISK-005: no rollback is necessary for Azure because M1 is read-only; local partial output must be identified and never consumed as complete.
- ASSUMPTION-001: the stable baseline covers core service resources; validate newer features separately.

## 8. References and approval
- [REST API](https://learn.microsoft.com/en-us/rest/api/apimanagement/)
- [API list](https://learn.microsoft.com/en-us/rest/api/apimanagement/apis/list-by-service?view=rest-apimanagement-2024-05-01)
- [Subscription list](https://learn.microsoft.com/en-us/rest/api/apimanagement/subscription/list?view=rest-apimanagement-2024-05-01)
- [Named value list](https://learn.microsoft.com/en-us/rest/api/apimanagement/named-value/list-by-service?view=rest-apimanagement-2024-05-01)
- [Tier features](https://learn.microsoft.com/en-us/azure/api-management/api-management-features)
- [Gateway capabilities](https://learn.microsoft.com/en-us/azure/api-management/api-management-gateways-overview)
- [Service limits](https://learn.microsoft.com/en-us/azure/api-management/service-limits)
- [PowerShell lifecycle](https://learn.microsoft.com/en-us/powershell/scripting/install/powershell-support-lifecycle?view=powershell-7.6)
- [Azure CLI account](https://learn.microsoft.com/en-us/cli/azure/account)
- [Pester](https://pester.dev/)
- [Independent reference research](apiops-reference-research.md)

Single-file modular distribution and dual local diagnostics direction accepted. Catalog, central configuration, GET-only transport, dual diagnostic modules, service projections, relationship discovery, offline capability assessment and private inventory output implemented. M1-13 source review completed offline. M1-14 passed offline on Linux. Native Windows and release validation remain open. No live Azure access in this iteration.
