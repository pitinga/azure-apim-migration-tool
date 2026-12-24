> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Handoff — Azure APIM Migration Tool

## Status
M1, M2, and M3 completed (M3-1 through M3-8, including operator-authorized non-production live POC across all 11 M3 resource types with zero deletions). M4 offline implementation complete on `feature/m4-tui-and-extended-contracts`: M4-1 (`Select-TuiModel.psm1`), M4-2 (`Select-Tui.psm1`, `-Mode Select`), M4-3 (Policy & Tag write contracts: 18 active contracts total), M4-4 preventive candidate gate (8 candidates remain blocked in `CandidateWriteContracts`), M4-5 (identity preflight, session HTTP client reuse, optional `-MaxDetailConcurrency`, Unicode TUI hardening), and M4-6.1–6.6 (bounded 1–8 detail GETs, incremental TUI rendering, API-root mandatory closure, private user labels on schema 2, optional access separation, target logger mapping gate, release-history separation, and Windows offline coverage). Linux CI matrix for combined 100% coverage, independent Copilot review (quota), and private operator live acceptance remain open. This document contains product-level planning only; never add real deployment information or operational evidence. License, remaining dependency versions and extended API contracts remain pending. The catalog pins the stable 2024-05-01 baseline.

## M5 offline preparation

See [M5-1 through M5-5](docs/plans/feature-m5-v1.md). The offline `CompareInventory` mode compares independently validated before/after inventory pairs on both sides and reports only aggregate changes and evidence gaps. No Azure access, new write contracts, or release authorization. The private operator checklist is ready for bundled testing. A match does not certify P0 or authorize additions; secret checks remain in the existing approved-plan validation. Final matrix, independent review, live acceptance and release decision remain open.

## P0 — ZERO DELETIONS / NO EXCEPTIONS
**RULE 1 — P0 / ZERO AZURE DELETIONS / NON-NEGOTIABLE.** NEVER DELETE, REMOVE, PURGE, REPLACE OR CAUSE THE LOSS OF ANY AZURE RESOURCE, APIM CONFIGURATION, DATA OR RELATIONSHIP IN EITHER INSTANCE, INCLUDING SERVICE-GENERATED RESOURCES AND ASSOCIATIONS. No exception, no override, no force flag, no cleanup, no destructive rollback, no cascade or indirect deletion, regardless of permissions, plan approval, retry, failure, or engine. Source is read-only; destination is strictly additive with approved, verified non-destructive creates or reuse of equivalent existing resources. When safety cannot be established and enforced before execution, BLOCK the affected operation. A migration may fail or remain incomplete; deletion is never an acceptable outcome.

Canonical enforcement requirements: [SECURITY.md](SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification). APIOps CLI publisher is BLOCKED for Azure writes; the [M1-5.11](docs/plans/architecture-apiops-cli-v1.md) assessment rejected version 1.0.5 for both migration and M1 inventory. M3 additive execution is implemented and had scoped operator-authorized non-production validation. M4 extensions remain subject to final qualification; no additional write operation is authorized by M5.

## Objective and scope
Build a dependency-aware, selective configuration migration tool between distinct Azure API Management instances, preserving resource IDs, relationships, effective policies and subscription keys where supported. Any source and destination SKU, including same-tier migrations, is within the design scope. Classic-to-v2 is the priority; Developer Classic to Standard v2 is the first planned **generic** compatibility scenario. Consumption, Classic (Developer, Basic, Standard, Premium), and v2 (Basic v2, Standard v2, Premium v2) must be capability-checked rather than assumed equivalent. Workspaces, additional gateway types, region-specific features and cross-tenant access require assessment. This is not an in-place SKU upgrade or infrastructure provisioning tool. Track planned, tested, unsupported and unknown compatibility independently; do not promise full support.

## Requirements
- REQ-00: Rule 0 is absolute. Public content is generic and synthetic only. Operational files remain local and outside Git; no real data in public CI, even redacted.
- REQ-01: Source always read-only, including no key regeneration; documented read-only secret retrieval POST actions are permitted only during authorized execution.
- REQ-02: Preserve local IDs where supported; map full ARM IDs and environment-specific references explicitly.
- REQ-03: Preserve both original keys of selected subscriptions; never print or persist them.
- REQ-04: Resolve direct and transitive dependencies and relationship semantics.
- REQ-05: Reviewable plan and explicit approval before target writes; no silent additions.
- REQ-06: Reuse equivalent target resources; conflicts block; no overwrite or replacement.
- REQ-07 (P0 / Rule 1): ZERO direct or indirect deletion in either instance, including newly created or service-generated resources and relationships. No destructive rollback, cleanup, force or exception. Unknown effect blocks execution.
- REQ-08: No plaintext secret persistence, secret-bearing command lines, credential logs or telemetry.
- REQ-09: Idempotent, resumable execution; distinguish partial failures and safe retries.
- REQ-10: Detect actual SKU, gateway and resource compatibility and quotas; fail closed on unknown mandatory capability.
- REQ-11: No automatic network, DNS, identity, RBAC, Key Vault or infrastructure changes.
- REQ-12: Do not broaden API access, group membership, subscription scopes or effective authorization.
- REQ-13: ARM control-plane operations should work independently of private data-plane reachability; runtime tests are separate and authorized.
- REQ-14: Preserve target service infrastructure and developer portal settings.
- REQ-15: Verify configuration, relationships and credentials without disclosing them; distinguish runtime checks from static comparison.
- REQ-16: Block affected migration when mandatory dependencies are missing, unsupported, unapproved or unresolved.
- REQ-17: Explicit source/target selection across subscriptions where authorized; reject source=target. Cross-tenant support is not yet verified.
- REQ-18: Single self-extracting PowerShell entry point with separately maintained .psm1 modules; shared constants and parameters have one canonical owner.
- REQ-20: Execution identity must already have complete source APIM read access and destination APIM read/write access for scoped resources, including applicable authorized secret-reading actions. Permission provisioning, repair and elevation are out of scope; authorization failures block affected operations.
- REQ-19: Generate parallel private and minimized/pseudonymized AI diagnostic logs locally; fail closed on unsafe export. Rule 0 applies to both; no automatic transfer.

## Inventory scope (discovery catalog, not an implementation claim)
Inventory both instances, handle ARM pagination, distinguish unsupported, absent, unknown and permission-denied results. Never treat an error as an empty collection.

| Resource | Considerations |
|---|---|
| Users | IDs, profile/state, supported identity mappings; existing passwords not portable via public API |
| Groups | Custom and external groups, memberships; map built-in groups |
| Products | State, subscription requirements, approvals, limits, API/group links and access exposure |
| APIs | IDs, paths, service URLs, protocols, API type, subscription header/query; OpenAPI alone is insufficient |
| Subscriptions | ID, owner if present, scope, state, both keys; built-in all-access excluded by default |
| Policies | Global, product, API, operation, and applicable workspace/resolver scope; preserve inheritance and ordering |
| Named Values | Plain, secret, Key Vault; map ID and display name; all values potentially sensitive |
| Policy Fragments | XML and transitive references |
| Backends | URL, TLS, credentials, pools, supported features |
| Certificates | References and thumbprints; non-exportable private keys require approved original sources |
| API Version Sets | Versioning scheme and version relationships |
| Tags | Definitions and associations |
| Loggers / Diagnostics | Service and API settings, logger dependencies, credentials |
| Authorization Servers / OpenID Providers | Metadata, endpoints, client configuration and credential reconfiguration |
| Credential Manager | Providers, connections, access policies; reauthorization may be required |
| External Caches | Redis configuration, secret and network prerequisites |
| Shared Schemas | Service-level schemas and references |

Subordinate resources: operations, schemas, revisions, releases/current revision, GraphQL resolvers and policies; API/product/group/user/tag relationships, subscription owner/scope, API and service diagnostics. Discover workspace-specific resources and assess support before migration. Preserve local IDs including revision suffixes where supported; verify revision ordering with actual API contracts.

External assessment only by default: Key Vault, Managed Identities, RBAC, Entra applications/groups, external endpoints, DNS, network rules, certificate sources, Application Insights, Event Hubs, Redis, Azure Monitor diagnostic settings. Portal content, custom domains, networking, service scaling/regions, self-hosted gateway infrastructure and traffic cutover are not automatically migrated.

## Dependency resolver
Build a typed directed graph from resource relationships, policy XML, fragments, structured REST properties and supported references. Deduplicate and resolve recursively; detect cycles, missing dependencies, incompatible target resources and ambiguous/dynamic references. Record reason and required/optional status for each edge. Do not silently expand product API membership, group membership or subscription scope. A selected resource may have required dependencies proposed for explicit approval; rejected mandatory dependency blocks the affected resource. Use topological order or explicit safe multi-phase handling for valid cycles. Report unresolved expressions rather than guessing.

Detect Named Value tokens such as {{ExampleValue}} by displayName and ID mapping; fragment-id, backend-id, certificate-id/thumbprint, logger-id, schema-id, credential provider/connection references, managed identity, OpenID/JWKS, send-request and other external URLs. Validate effective policy inheritance per section and subscription scope; product policies do not apply uniformly to API/all-API subscriptions. Global policy changes can affect unrelated APIs and require separate approval. Inspect policies and backend payloads for hard-coded secrets; never publish their real content.

Plan actions: CREATE, SKIP (verified equivalent), CONFLICT, BLOCKED, UNSUPPORTED, REVIEW (unknown/external prerequisite). Never equate a matching name with matching configuration. Existing secret equality must be verified securely or reported unknown; no secret values in plans. Plan includes schema version, selected source and target identities (local only), capabilities, mappings, dependency reasons, actions and explicit approval. Revalidate target and plan drift before writes; require verified enforceable create-only/non-destructive contracts, including concurrency. If not provable, block. No reconcile-by-removal or destructive rollback.

## Credentials and execution safety
Retrieve selected keys via documented listSecrets action only at execution; transfer both values to supported target create contracts. Retrieve eligible APIM-stored Named Values via listValue when needed. Preserve Key Vault reference semantics and verify target identity/access separately. Never convert linked secrets into plain values automatically. Avoid secrets in CLI arguments, shell history, debug traces, files or exception text; evaluate authenticated in-process HTTPS transport. Do not regenerate source keys or overwrite built-in all-access. Verify equality privately without exposing values. Use least privilege, bounded retries, Retry-After, pagination, asynchronous-operation polling and scoped error handling. Stage security policies and access controls before exposing migrated APIs or activating subscriptions. No live cloud access from public CI.

## KISS implementation — accepted direction
One self-extracting `Azure-APIm-Migration-Tool.ps1` distribution; source implementation in independently testable .psm1 modules. Inventory-APIm.psm1 (M1), Plan-Migration-APIm.psm1 (M2), Execute-Migration-APIm.psm1 (M3/M4), and validation as a distinct responsibility. Central Configuration.psm1 owns shared defaults and constants; Resource-Catalog.psm1 owns endpoint-specific contracts. Explicit dependency injection, Clean Code, DRY, SRP, appropriate SOLID and no mutable global state. Proposed package format and module details: [ADR-0001](docs/adr/adr-0001-single-file-modular-distribution.md) and [architecture](docs/architecture/overview.md).

Outputs: private inventory, plan, reports, private operational text log (migration-private.log) and separately minimized/pseudonymized AI diagnostic JSONL (migration-ai.jsonl), all outside Git. No secret logging, automatic transmission or public CI data; even anonymized operational logs remain forbidden on GitHub. Manual AI sharing only after validation, review and applicable authorization. Development plugins: [.agents/skills/README.md](.agents/skills/README.md).

## Execution ordering
Inventory and approve plan; verify external prerequisites; create shared resources in graph order; users/groups/memberships; version sets and API definitions/operations/schemas/revisions; products and authorized associations; policies and effective access controls before exposure; subscriptions last; compare destination and perform separately authorized safe runtime checks. Do not use a blind fixed sequence if dependencies require another order. No traffic cutover or infrastructure mutation in default execution.

## Reference research — independent implementation
Azure APIOps (https://github.com/Azure/apiops) is a historical public research reference. Its successor [APIOps CLI](https://github.com/Azure/apiops-cli) 1.0.5 failed Rule 1 qualification. Study documented capabilities, architecture, public issues/PRs and limitations; record pinned links, verified observations and independent test hypotheses. Do not copy, translate, port or adapt source code or tests, fork it, or add it as a dependency. Derive requirements from official Azure contracts and this project's objectives, and implement independently. Test edge cases and regressions rather than inheriting assumptions or bugs. Initial documentary research is recorded in [docs/plans/apiops-reference-research.md](docs/plans/apiops-reference-research.md); no APIOps audit, adoption or reproduced defects are claimed.

## Roadmap and acceptance
M1 read-only inventory: detect both tiers/capabilities, enumerate metadata/hierarchy/relationships, handle pagination, permission errors and unsupported resources.
M2 dependency planner: selective plan, transitive closure, conflict detection, rejected dependencies, cycles, dynamic references, no writes.
M3 controlled generic POC: Developer Classic to Standard v2; minimal linked user/group/product/API/operation/policy/Named Value/subscription; verify both keys and negative authorization, repeat execution; use explicitly authorized test instances only and keep evidence private.
M4 executor: broaden resource support, retry/partial-failure handling, safe create/reuse, no overwrite/delete.
M5 validation and release readiness: public synthetic tests, independent security review, documentation, compatibility matrix and approved license.
M6 proposed broader compatibility: same-tier, reverse direction, Consumption and further v2 combinations.

## Pending decisions and next step
License; remaining runtime/dependency compatibility and extended REST contracts; inventory schema evolution and selection UX; workspace/cross-tenant coverage; nonportable credentials and historical revisions; safe staging/conflict resolution; integration test approach. M1-5 catalog implementation was authorized. M1-14 passed offline. Next is M2-8 GitHub Copilot code review of the final M2-7 head before M3. Retain GET-only inventory. Do not invoke the CLI publisher against Azure; no engine adoption or live POC approved. See the numbered [M1 implementation plan](docs/plans/feature-inventory-v1.md) and [resource catalog contract](docs/specifications/resource-catalog-v1.md). Separate authorization is required for live Azure access. Update HANDOFF after each iteration with public-safe project status only.

## Public references
- https://learn.microsoft.com/en-us/azure/api-management/api-management-features
- https://learn.microsoft.com/en-us/azure/api-management/api-management-gateways-overview
- https://learn.microsoft.com/en-us/azure/api-management/v2-service-tiers-overview
- https://learn.microsoft.com/en-us/rest/api/apimanagement/
- https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-policies
- https://learn.microsoft.com/en-us/azure/api-management/api-management-policies
- https://github.com/Azure/apiops
- https://github.com/Azure/apiops-cli
- https://github.com/Azure/apiops-cli/pull/310

## Iteration checkpoint — 2026-12-15
- Baseline commit: 10353ef79961ca386a234b320781e544e1ec946b.
- Initial public APIOps documentation, release and issue-topic research recorded; independent regression hypotheses identified.
- M1 design proposed, including GET-only transport, private output, collection states and acceptance tests. Approval pending.
- No code implementation, tests, cloud access or migration. Tests: NOT RUN. License and exact dependencies remain pending.
- Review branch: feature/m1-inventory-design; no merge or release authorized.

## Iteration checkpoint — modular distribution and diagnostics
- Baseline commit: 64694b75755e30b7f7c703d3d030da260025b7ca.
- Accepted product direction recorded in ADR-0001; detailed architecture proposed; M1 plan and governance synchronized.
- Ten requested development plugin names registered; use subject to availability and relevance. No private plugin sources published.
- No implementation, packaging, tests or Azure operations; tests NOT RUN. Remaining design details: exact CLI, package signing/authentication, endpoint catalog, versions, output schema and log validation.
- Next: finalize M1 endpoint catalog and implementation interfaces; implement only after applicable design approval. Review remains on feature/m1-inventory-design; no merge or release.

## Iteration checkpoint — access prerequisites
- Baseline commit: 636bf5aa05a730b626069f2b67fa19691741449b.
- Operator-provided source read and destination read/write access established as mandatory prerequisite; no Azure permission management in scope. Existing read-only source and approved target-create restrictions unchanged.
- JSONL versus text LOG discussed; private text LOG plus structured AI JSONL is a proposal only, awaiting format decision. Existing architecture filenames remain unchanged.
- Documentation only; tests NOT RUN. No permission changes, Azure access, implementation, merge or release. Next: finalize M1 catalog and interfaces.

## Iteration checkpoint — logging formats
- Baseline commit: 189a2bf462e73fa7e1be1750cb73f611a3fdf559.
- Accepted: migration-private.log for human-readable local diagnostics and migration-ai.jsonl for structured minimized/pseudonymized AI diagnostics. Both derive from one typed event pipeline; no duplicated logging logic.
- Rule 0 unchanged. No automatic transfer or publishing of either log. Implementation and tests NOT RUN. No Azure access, merge or release.
- Next: finalize M1 endpoint catalog and interfaces.

## Iteration checkpoint — 2026-12-16 — M1-5
- Baseline commit: e514657ced71f4e52adbe043131531e55ca61a7f (feature/m1-inventory-design, draft PR #1).
- M1-1 through M1-4 accepted at design level; M1-5 implemented and native verification passed. Numbered M1-1 to M1-14 and M1-5.1 to M1-5.10 recorded in the M1 plan.
- First source module: Resource-Catalog.psm1, 76 entries, 129 documented GET operations at stable REST 2024-05-01. Workspace child/gateway association assessment remains explicit, including an unverified non-executable WorkspaceGatewayLink. No inventory execution or migration compatibility claims.
- Verification: PowerShell 7.6.9 module import and 9/9 native offline tests PASS; independent static comparison verified 129 documented operation paths, pagination, hierarchy, references, excluded fields and feature partitions. Pester 6.3.0 suite (16 cases) parser PASS; execution NOT RUN (Pester unavailable). PSScriptAnalyzer NOT RUN (unavailable). One native regression caught omitted fragment-content exclusion; corrected and rerun successfully. No cloud access or operational data.
- M1-5 remains in verification pending Pester/lint; M1-6 centralized configuration next. No merge or release. Public content is entirely generic and independently authored; no operational artifacts.

## Iteration checkpoint — 2026-12-16 — M1-5 verification
- Baseline commit: 42585ec8bfa16cbb1cb9f4d5ab74ce2e035a88b0 (feature/m1-inventory-design, draft PR #1).
- Downloaded Pester 6.3.0 and PSScriptAnalyzer 1.25.0 from PowerShell Gallery; package SHA-512 matched official gallery metadata. Loaded in an isolated development directory; no runtime dependency added.
- Baseline original suite: 16/16 Pester and 9/9 native tests PASS. Targeted synthetic mutation review detected 11/18 changes across the original combined suites; seven undetected mutations prompted strengthened Pester assertions. Production module unchanged.
- Final: PowerShell 7.6.9, 20/20 Pester and 9/9 native tests PASS, 0 skipped or failed. Pester command coverage 6/6 (100 percent) in the catalog data module only; PSScriptAnalyzer 1.25.0 reported 0 findings across src and tests. The strengthened Pester suite detected all 18 of 18 intentional mutations; zero survived and zero were invalid. Tests used only generic catalog data and synthetic mutations; no Azure access, permissions change, private data or public raw artifacts.
- M1-5 local catalog verification completed; WorkspaceGatewayLink remains explicitly unverified/non-executable. Next M1-6 Configuration.psm1; no merge or release.

## Iteration checkpoint — 2026-12-16 — P0 zero deletion
- Baseline commit: 10ab9edda61441c8224e83fba9c85784e96a5b52 (feature/m1-inventory-design, draft PR #1).
- Accepted non-negotiable product invariant: zero deletion, direct or indirect, in either APIM, including newly created and service-generated resources and relationships; no exception or destructive rollback. Strictly additive writes only, with mandatory preventive enforcement and fail-closed behavior. Rule 0 confidentiality remains absolute.
- Reviewed public merged [APIOps CLI PR #310](https://github.com/Azure/apiops-cli/pull/310) and the 1.0.5 changelog. Documented publisher behavior for newly created products includes removing product-scoped auto-created subscriptions; the PR also describes product-group cleanup. This is documentary evidence, not a reproduced live defect. Therefore APIOps CLI publish is blocked for all Azure writes pending independently enforceable proof of safe operations. No reliance on omitting --delete-unmatched or on dry-run alone.
- M1-5.11 engine assessment recorded as pending before M1-6; no adoption or live POC approved. P0 gates carried into governance, security, architecture, roadmap and test plan. Documentation only; no runtime/test changes, new tests NOT RUN. Prior catalog test results unchanged. No Azure access, permission changes, merge or release.

## Iteration checkpoint — 2026-12-16 — M1-5.11

- Baseline f92993a6f9588fe480f60031dd01bef6020c3cd4 on feature/m1-inventory-design. [M1-5.11](docs/plans/architecture-apiops-cli-v1.md) completed by static disqualification against P0. Reviewed upstream 1.0.5 at 129fb326e6878c2bedd45e8ae4ccb8526de688a4, mapped 76 catalog entries, analyzed 25 open issues and screened 18 open PRs.
- New product cleanup can remove subscriptions and group links outside unmatched deletion reporting. Inventory can lose error-state distinctions and download specifications outside ARM. Reject the CLI for runtime use. Block OpenAPI reimport over existing APIs even through REST. No write engine is approved.
- Offline catalog retest passed 9/9 native and 20/20 Pester. Research register coverage checked independently. No CLI execution, integration POC, P0 runtime tests, Azure access, permission changes, merge or release. No upstream code imported. Next M1-6 with GET-only M1 and no CLI dependency.

## Iteration checkpoint — 2026-12-16 — M1-6

- Baseline d69f37d44c928a8ca02a1106f7f68e3e1294cd63 on feature/m1-inventory-design. Added [Configuration.psm1](src/modules/Configuration.psm1) and [contract](docs/specifications/configuration-v1.md). Read-only per-call settings, four bounded numeric overrides, fixed inventory mode, public ARM endpoint, file names, schema version IDs and shared state/event/error codes. Defaults are initial engineering choices pending transport validation. No new runtime dependencies.
- PowerShell 7.6.9 offline verification passed 10 configuration and 20 catalog Pester 6.3.0 tests, 9 native catalog checks and zero PSScriptAnalyzer 1.25.0 findings across src and tests. Pester command coverage for Configuration alone was 80/80. No live access or operational data.
- Next M1-7. No transport, logging implementation, runtime P0 proof, packaging, cross-platform verification, Azure operations, permission changes, merge or release. APIOps CLI remains excluded. Neither input settings nor operator approval may authorize deletion.
- The analyzer intermittently failed on cold start during command metadata resolution. Three complete scans passed after a synthetic rule initialization step documented in tests/README.md. No project rule was suppressed.

## 2026-12-16 — M1-7 offline implementation

- Baseline commit: 7a0db481573a6976e85ce61f4c5039f6df13e881 (feature/m1-inventory-design, draft PR #1).
- Implemented [GET-only inventory transport](docs/specifications/inventory-transport-v1.md), explicit subscription credentials, tenant checks, service identity validation, pagination, bounded retries and shared error codes.
- PowerShell 7.6.9 on Linux. Pester 6.3.0 passed 55/55 synthetic tests including 25 new cases. Native catalog checks passed 9/9. After a cold-start analyzer exception, PSScriptAnalyzer 1.25.0 completed per-file scans of source and tests with zero findings. A separate synthetic CLI process verified arguments and captured streams offline.
- No live Azure access, Windows validation, permission changes, migration, merge or release. P0 remains mandatory. No deletion or write path. Next M1-8 typed events and dual local diagnostics.

## 2026-12-16 — M1-8 local diagnostics

- Baseline commit: 501b4d4d79448e10da7899fe1f9cd394de176a0d (feature/m1-inventory-design, draft PR #1).
- Implemented [dual logging](docs/specifications/diagnostics-v1.md) with strict per-event fields, independent local renderers, run-local aliases and fail-closed publication. Added ignore rules for final and pending AI output. Neither output belongs in Git.
- Linux, PowerShell 7.6.9. Pester 6.3.0 passed 88/88 synthetic tests including 33 logging cases. Native catalog checks passed 9/9. Following intermittent initialization exceptions, PSScriptAnalyzer 1.25.0 completed all 12 source and test files with zero findings.
- Windows ACL behavior and inventory producer integration remain unverified. No Azure access, AI transfer, migration, merge or release. P0 unchanged. Next M1-9 paginated inventory projections and collection outcomes.

## 2026-12-16 — M1-9 service inventory

- Baseline commit: 1ffb1024a829a4f714ede6ec99631e2ad6e75875 (feature/m1-inventory-design, draft PR #1).
- [Service projections](docs/specifications/inventory-projections-v1.md) cover the service and 21 direct collections. Shared identity checks, paired in-memory inventory and typed collection logs implemented. The remaining 54 catalog entries per side are explicitly deferred or unverified. Aggregate PARTIAL is expected.
- Linux, PowerShell 7.6.9. Pester 6.3.0 passed 128/128 synthetic tests including 40 inventory cases. Native catalog checks passed 9/9. PSScriptAnalyzer 1.25.0 completed all 15 source and test files with zero findings.
- No Windows or live Azure validation, permission changes, migration, transfer of logs, merge or release. P0 unchanged. Next M1-10 child enumeration, relationship discovery and safe in-memory XML parsing.

## 2026-12-17 — M1-10 descendants and relationships

- Baseline commit: f5033dc7e7f5f797463b05a351b330d3ad44dd49 (feature/m1-inventory-design, draft PR #1).
- Implemented [child discovery and relationship resolution](docs/specifications/inventory-relationships-v1.md), exact revision checks, bounded in-memory XML analysis and empty terminal continuation support. Each side now covers 46 types. The 30 assessment-only or unverified types remain blocked. Aggregate PARTIAL is expected.
- Linux, PowerShell 7.6.9. Pester 6.3.0 passed 148/148 synthetic tests, including 19 relationship cases and a new pagination case. Native catalog checks passed 9/9. An explicit length check fixed the oversized XML regression. After an intermittent initialization exception, PSScriptAnalyzer 1.25.0 completed all 17 source and test files with zero findings.
- Static references do not prove dependency closure. No Windows validation, Azure access, permission changes, migration, log transfer, merge or release. P0 unchanged. Next M1-11 capability detection and gap reporting.

## 2026-12-17 — M1-11 capability assessment

- Baseline commit: 0d9e1d531eb1af5463912513088a0538146adf3b (feature/m1-inventory-design, draft PR #1).
- [Offline assessment](docs/specifications/capabilities-v1.md) now separates read evidence, documented support and unknowns, compares usage across eight SKU mappings and records seven published limit scenarios. No additional requests or write paths. The 30 deferred or unverified types remain blocked.
- Linux, PowerShell 7.6.9. Pester 6.3.0 passed 177/177 synthetic tests including 28 capability cases and a reserved gateway check. Native catalog checks passed 9/9. After intermittent initialization exceptions, PSScriptAnalyzer 1.25.0 completed all 19 files with zero findings using DOTNET_PROCESSOR_COUNT=1.
- Effective quotas, runtime compatibility, Windows and live Azure remain unverified. No migration, permission changes, log transfer, merge or release. P0 unchanged. Next M1-12 private versioned inventory files.

## 2026-12-17 — M1-12 private inventory files

- Baseline commit: 6074e45355535323b631b60554bd6589d2151174 (feature/m1-inventory-design, draft PR #1).
- Implemented [private output v1](docs/specifications/inventory-output-v1.md), shared private storage and field checks, pair integrity verification, protected pending names and no-overwrite publication. Each file moves separately. Never use a singleton or a pending file. Successful integrity checks can still describe a PARTIAL inventory.
- Linux, PowerShell 7.6.9. Pester 6.3.0 passed 199/199 synthetic tests including 22 file cases. Native catalog checks passed 9/9. PSScriptAnalyzer 1.25.0 completed all 23 files with zero findings using DOTNET_PROCESSOR_COUNT=1. The final digest recheck detects changes during the second move.
- Windows ACLs, large inventories, Azure and packaging remain unverified. No permissions changed on Azure, no migration, operational data transfer, merge or release. P0 unchanged. Next M1-13 synthetic security review and coverage evidence.

## 2026-12-17 — M1-13 offline review

- Baseline commit: 7e3acae3c703e5f2ff040bf19199c61e7b965b38 (feature/m1-inventory-design, draft PR #1).
- [Security review and coverage](docs/plans/inventory-security-review-v1.md). Hardened ARM selectors, pagination and dispatch, CLI metadata and diagnostic file verification. The synthetic handler recorded 158 bodyless GET requests across 79 eligible operations per role. Added isolated import and source boundary tests.
- Debian 13 x86-64, PowerShell 7.6.9, .NET 10.0.14, Pester 6.3.0. Passed 218/218 synthetic tests with 1,670/1,787 commands covered (93.45%). Native checks passed 9/9. PSScriptAnalyzer 1.25.0 found zero issues in 24 files with DOTNET_PROCESSOR_COUNT=1.
- No real Azure access, operational evidence transfer, permission changes, merge or release. TEST-010, Windows, actual CLI and packaged execution remain unverified. No write mode approved. Next M1-14 deterministic single-file packaging and safe extraction tests.

## 2026-12-17 — M1-13 exact coverage gate

- Base 19f1dd0c962459e06d9322775cdbd7eae71ceb21, feature/m1-inventory-design, draft PR #1. Added [mandatory offline coverage checks](tests/README.md#m1-13-offline-review) and [follow-up evidence](docs/plans/inventory-security-review-v1.md).
- Linux, PowerShell 7.6.9, Pester 6.3.0. All 247 tests passed, 1,799/1,799 commands covered across 13 modules. Native catalog 9/9, PSScriptAnalyzer 1.25.0 clean on 26 files. Verified rejection of a synthetic coverage shortfall.
- Windows behavior simulated only. No live Azure access, write authorization, merge or release. P0 zero deletions remains mandatory. TEST-010 remains open. Resource coverage remains 46/76 eligible per side. Next M1-14 single-file packaging and extraction validation.

## 2026-12-17 — M1-14 standalone inventory

- Base 57eb4e4c543967cb93139af7bdb2e607f98dd051 on feature/m1-inventory-design, draft PR #1. Added the [build](scripts/README.md), launcher and [distribution tests](tests/README.md). Keep generated scripts outside Git. VerifyPackage runs offline. Inventory remains GET-only, returns 2 for PARTIAL and preserves the 46/76 scope.
- PowerShell 7.6.9 on Debian 13, Git 2.56.1, Pester 6.3.0. Passed 262/262 including 15 distribution tests, 9/9 native checks and 1,799/1,799 measured commands across 13 modules. PSScriptAnalyzer 1.25.0 clean on 29 files. Same-platform builds matched. Ten invalid packages rejected. Compared both inventories under synthetic CLI denial.
- No Azure access, credential or permission changes, merge, signing or release. Windows, live integration, TEST-010 and M5 release qualification remain open. Next M2 offline selection and dependency planning. P0 zero Azure deletions remains mandatory.

## 2026-12-17 — M2-1 through M2-3

- Base efd53013ca980a61a2a577caeea1fc42f86e4304 on feature/m1-inventory-design, draft PR #1. Added [offline selection review](docs/plans/feature-selection-v1.md) in the standalone package. Validated snapshots, exact include/exclude IDs, transitive outgoing edges, cycles, unavailable dependencies and target ID observations. Summary only on the pipeline, private details by reference. Always BLOCKED, no executable plan.
- Debian 13, PowerShell 7.6.9, Pester 6.3.0. Passed 279/279 tests, 1,982/1,982 measured commands in 14 modules, 9/9 native checks. PSScriptAnalyzer 1.25.0 clean on 31 files. Standalone verification passed.
- No real Azure access, write permissions, merge or release authorized by this stage. P0 zero deletions remains mandatory. Native Windows and live integration unverified. Next M2-4 child, policy, link and access semantics before compatibility, conflicts and approval.

## 2026-12-17 — M2-4 scope review

- Base 65bd1d958624741d8cb24c696617bcf7e7974149 on feature/m1-inventory-design, draft PR #1. Added Selection-Scope.psm1 and [scope review evidence](docs/plans/feature-selection-v1.md#m2-4--scope-review). Review both sides' recursive observed children and revision scopes, explicit link endpoint dependencies, view/link discrepancies, connected product/group/member/subscription relationships, global and conditional policies and incomplete access collections. No silent expansion of approved selection; all results remain BLOCKED.
- Debian 13, PowerShell 7.6.9, Pester 6.3.0. Passed 286/286 tests, 2,357/2,357 measured commands across 15 modules, 9/9 native checks. PSScriptAnalyzer 1.25.0 clean on 33 files. Standalone VerifyPackage passed. No actual Azure calls or permission changes, operational data transfer, merge, signing or release.
- Effective policies and access equality are unverified. Native Windows and live integration remain pending. P0 ZERO AZURE DELETIONS remains mandatory. Next M2-5 compatibility, quotas, conflicts, equivalence and blocked dependents. No writes approved.

## 2026-12-17 — M2-5 compatibility review

- Base 8ed4187983ef899876d5700e63358833b79e65a1 on feature/m1-inventory-design, draft PR #1. Added Selection-Compatibility.psm1, centralized feature/collision evidence in the resource catalog and shared physical resource indexing. AnalyzeSelection now reviews selected and inferred items against documented SKU feature evidence, exact mapped IDs, persisted projection differences, potential alternate-ID collisions, selected additive published-limit scenarios and direct/transitive dependency blockers. Detailed IDs, counts and reason codes remain private; output is aggregate only.
- Debian 13, PowerShell 7.6.9, Pester 6.3.0: 291/291 offline tests, 2,646/2,646 commands measured across 16 modules, 9/9 native catalog checks. PSScriptAnalyzer 1.25.0 reported zero findings on 35 files. Final suite and package verification ran with network isolation and telemetry opt-out. Standalone VerifyPackage passed. No live Azure calls, Azure writes, permission changes, merge, signing or release.
- M2-5 is complete offline only. A projection match cannot prove equivalence; a published limit is not effective capacity. Collision review is limited to observed exact keys, with case-insensitive conservative matching. No automatic selection expansion, conflict resolution or reuse. Workspaces, unselected descendants, policies, access, secrets, operation side effects, native Windows and live Azure remain unverified. P0 ZERO AZURE DELETIONS. Next M2-6: private plan, explicit immutable-content-bound approval and freshness checks; approval does not authorize writes.

## 2026-12-17 — M2-6 private review plan

- Base 20c4e9e35a29fa1ffd5d02125386a3ee5bd9b358 on feature/m1-inventory-design, draft PR #1. Added Plan-Approval.psm1 and standalone CreatePlan / VerifyApproval modes. A private deterministic plan.json binds the exact inventory pair, selection bytes and full blocked review. The operator must separately provide approval.json with the exact plan SHA-256 and APPROVE_REVIEW_ONLY decision. Verification reconstructs the expected plan from the current validated local snapshots, checks expiry and digest, and never emits a write permission or execution token. Plan publication is non-replacing; private pending artifacts block reuse. Configuration owns file names, schema versions, size bounds, age and decision vocabulary. The initial local inventory age bound is strictly less than 60 minutes; this is not live freshness.
- Debian 13, PowerShell 7.6.9, Pester 6.3.0: 319/319 tests, 2,794/2,794 module commands (100%) in 17 modules; 9/9 native catalog checks; PSScriptAnalyzer 1.25.0 found zero issues across 37 PowerShell files after retrying an analyzer initialization exception. Final tests and package verification ran with network isolation and telemetry opt-out. Standalone VerifyPackage passed; synthetic cross-process plan parity and approval checks returned blocked exit 2. No live Azure access or writes, operational data transfer, permission changes, merge, signing or release.
- Every result remains BLOCKED and non-executable. Approval is an unsigned local review acknowledgement, not proof of signer identity, trusted timestamp or current Azure state. M2-7 final offline validation is next. At the user's request, M2-8 is a mandatory GitHub Copilot review gate before M3: request review of the final M2 PR head, inspect and triage findings, fix applicable issues and rerun the quality gates. PR #1 had no recorded review submissions or requested reviewer at the M2-6 check. Copilot review is pending, not yet requested. Do not merge, release or send any private evidence. P0 ZERO AZURE DELETIONS.

## 2026-12-17 — M2-7 final offline verification

- Base 112cd8661ec076387744820602c60676bd0c5ac1 on feature/m1-inventory-design, draft PR #1. Hardened persisted identity validation against catalog routes, parent scopes, explicit revisions, related views and reserved singleton identities. AnalyzeSelection now emits the same machine-readable aggregate JSON as the other offline planning modes. Tested rehashed identity substitutions, complex graph package/module parity and identical plan digests, linked and competing plan paths, generic packaged errors and preservation of existing inputs. All outputs remain BLOCKED and non-executable.
- Debian 13, PowerShell 7.6.9, Pester 6.3.0: 333/333 synthetic tests, 2,839/2,839 measured commands (100%) in 17 modules; 9/9 native catalog checks; PSScriptAnalyzer 1.25.0 zero findings on 37 files. Final suite and standalone VerifyPackage passed with network isolation and telemetry opt-out. No live Azure access or writes, permission changes, operational data transfer, signing, merge or release.
- Next M2-8: request one Copilot review on the resulting M2 head and record the actual request and findings in PR #1. No completed review has been observed. Triage findings and rerun gates before M3; keep the PR draft and do not alter repository settings. Native Windows, large inventories, provenance, live compatibility and effective access remain unverified. P0 ZERO AZURE DELETIONS.

## 2026-12-17 — M2-8 Copilot review gate

- Base ac4c5f3d777b17e2175ac0ca735a5537a61c44c8 and follow-up b223a82a3774a67aa18c067373c66f4062a2f7b1 on feature/m1-inventory-design, draft PR #1. Two GitHub Copilot Lite reviews (`copilot-pull-request-reviewer[bot]`) were completed:
  - Review `6390464826` (`2026-12-17T11:40:43Z`, commit `ac4c5f3d`): 1 medium finding (`discussion_r4961549942`) on one-character APIM service names in `src/modules/Resource-Identity.psm1` (confirmed resolved in the second review); 16 larger files noted as potentially unreviewed under Lite effort.
  - Review `6398042815` (`2026-12-17T18:53:26Z`, commit `b223a82a`): 2 medium findings (`discussion_r4967450231` mutable arrays in `src/modules/Configuration.psm1`; `discussion_r4967450307` related-resource views added to `OutsideClosure` in `src/modules/Selection-Scope.psm1`) and 1 low finding (`discussion_r4967450377` inconsistent M2-8 status across `docs/plans/feature-selection-v1.md`, `ROADMAP.md` and PR #1 description).
- Triaged and fixed all four findings: allowed 1–50 character APIM service names in `src/modules/Resource-Identity.psm1` (`tests/Boundaries.Tests.ps1`), wrapped `AccessEvidenceTypes` and `AccessEdgeKinds` with `[Array]::AsReadOnly` in `src/modules/Configuration.psm1` (`tests/Configuration.Tests.ps1`), restricted `OutsideClosure` to physical descendants in `src/modules/Selection-Scope.psm1` (`tests/Scope-Review.Tests.ps1`), and reconciled M2-8 status across project documents and PR #1 description.
- Ubuntu 24.04 x86-64, PowerShell 7.6.11, Pester 6.3.0: 334/334 synthetic tests, 2,839/2,839 measured commands (100%) in 17 modules; 9/9 native catalog checks; PSScriptAnalyzer 1.25.0 zero findings on 37 files; standalone build and `VerifyPackage` passed (`PACKAGE_VERIFIED`) with telemetry opt-out.
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release; PR #1 remains draft. Native Windows, large inventories, provenance, live compatibility, effective access and the Lite-skipped files remain unverified beyond the offline test/lint gates. P0 ZERO AZURE DELETIONS remains mandatory. Next: authorize and plan M3 (controlled generic Developer Classic to Standard v2 POC).

## 2026-12-17 — PR #1 merged and M3 planning handoff (`feature/m3-execution-poc`)

- Merged PR #1 (`feature/m1-inventory-design` → `main`) via merge commit `dd6ea47` after completing M1-1 through M2-8 offline (baseline `37d0ff6` / `dd6ea47`: 334/334 synthetic Pester tests, 2,839/2,839 measured commands in 17 modules, 9/9 native catalog checks, 0 PSScriptAnalyzer findings on 37 files, standalone `VerifyPackage` passed).
- Created and pushed branch `feature/m3-execution-poc` from `main` (`dd6ea47`).
- Authored an initial draft of the [M3 execution POC and P0 zero-deletion gate plan](docs/plans/feature-execution-v1.md) (stages M3-1 through M3-8) and updated [docs/plans/README.md](docs/plans/README.md) and [ROADMAP.md](ROADMAP.md). Documentation-only iteration; no code or runtime behavior changed; offline test suite NOT RUN in this step.
- **Limitation recorded for local continuation**: this draft was authored in a remote session where local-only development skills listed in [.agents/skills/README.md](.agents/skills/README.md) (`engineering-governance-skills`, `superpowers`, `microsoft-azure-skills`, `security-quality-skills`, `trailofbits`, `github-skills`) were not available.
- No live Azure access or writes, permission changes, operational data transfer, signing or release. P0 ZERO AZURE DELETIONS remains mandatory and blocks any write mode until M3-1 through M3-3 pass.
- **Next step (local session)**: checkout `feature/m3-execution-poc`, review and refine [docs/plans/feature-execution-v1.md](docs/plans/feature-execution-v1.md) using the local planning, governance, Azure and security skills, confirm approval, and then begin **M3-1** (official Azure APIM REST create-only contract and side-effect verification + `docs/specifications/execution-p0-gate-v1.md`).

## 2026-12-17 — M3 plan approved & M3-1 complete offline (`feature/m3-execution-poc`)

- Base `a112669` on `feature/m3-execution-poc`. Refined [docs/plans/feature-execution-v1.md](docs/plans/feature-execution-v1.md) (v1.1 → v1.2) using local skills (`engineering-governance-skills`, `superpowers:writing-plans`, `microsoft-azure-skills`, `security-quality-skills`), incorporating AST dispatch-boundary invariants, 6 mandatory Review Focus failure modes, trust boundaries, interfaces, and explicit non-destructive recovery policy. Plan approved by user.
- Completed **M3-1** offline:
  - Verified official Microsoft Learn Azure APIM REST API (`2024-05-01`) create-only and secret-read contracts for all 11 M3 resource types plus `listSecrets` and `listValue`. Documented the critical `If-Match` prohibition (APIM uses `If-Match` for overwrites; permanently forbidden in the P0 guard), `If-None-Match: *` create-only preconditions on entities, empty-body additive `PUT` for link edges, `notify=false` on `User`/`Subscription`, LRO `202` on `NamedValue`/`Api`, Key Vault Named Value and OpenAPI import prohibitions, and Product auto-generated side-effect preservation.
  - Authored [docs/specifications/execution-p0-gate-v1.md](docs/specifications/execution-p0-gate-v1.md) and indexed it in [docs/specifications/README.md](docs/specifications/README.md).
  - Extended `src/modules/Resource-Catalog.psm1` (`WriteContracts`, `SecretReadContracts`, `ForbiddenActions`) and `src/modules/Configuration.psm1` (`Files.ExecutionApproval`, `Schemas.ExecutionApproval`, read-only `Execution` section, execution/validation `Events` and P0 `Errors`) via TDD (`tests/Resource-Catalog.Tests.ps1`, `tests/Configuration.Tests.ps1`).
- Verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0 installed in CurrentUser scope with explicit authorization):
  - `tests/Test-ResourceCatalog.ps1`: 9/9 native catalog checks passed.
  - `tests/Resource-Catalog.Tests.ps1` + `tests/Configuration.Tests.ps1`: 34/34 passed (4 new M3-1 tests verified RED → GREEN).
  - `PSScriptAnalyzer 1.25.0`: 37 files scanned, 0 findings.
  - `tests/Invoke-Coverage.ps1` on native Windows: 324 passed, 13 skipped (Linux-only Unix permission / `/bin/sh` cases; 99.34% of 2,871 commands in 17 modules); `tests/Distribution.Tests.ps1` re-verified after staging changes to Git index. Linux 100% no-skip coverage run remains required for full M3-7/PR gate.
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. P0 ZERO AZURE DELETIONS remains mandatory and blocks all write modes until M3-2 and M3-3 pass.
- **Next step**: **M3-2** — implement the deny-by-default P0 pre-execution transport guard in `src/modules/Arm-Client.psm1` (preserving the single AST-pinned `SendAsync` dispatch site in `tests/Security-Boundary.Tests.ps1`).

## 2026-12-17 — M3-2 complete offline (`feature/m3-execution-poc`)

- Base `5f38480` on `feature/m3-execution-poc`. Implemented the deny-by-default P0 pre-execution transport guard in `src/modules/Arm-Client.psm1` via TDD:
  - Added internal last-mile `Invoke-ArmGuardedHttp` holding the **sole** `[Net.Http.HttpRequestMessage]::new($httpMethod, $Address)` and `$Client.SendAsync($request)` dispatch site across all 17 modules (AST-pinned in `tests/Security-Boundary.Tests.ps1`), blocking `DELETE`/`PATCH`/`HEAD`/`OPTIONS`, `If-Match`, missing `If-None-Match: *` when required, forbidden action paths (`regeneratePrimaryKey`, `regenerateSecondaryKey`, etc.), and non-empty `POST` bodies.
  - Exported `Invoke-ApimSecretRead` (allowlisted `SubscriptionListSecrets` and `NamedValueListValue` `POST` actions in `Execute`/`Validate` modes only, returning filtered secret fields only in memory via `[ref]$Data` and never in summary output).
  - Exported `Invoke-ApimTargetCreate` (cataloged create-only `PUT` bound to an approved `APPROVE_EXECUTION_ADDITIVE_ONLY` plan item and exact `TargetArmId`, enforcing `If-None-Match: *` on entities, empty body on links, `notify=false` on `User`/`Subscription`, payload allowlist + forbidden-property checks, blocked identifiers and `/apis` scope rejection, `GET`-only LRO `202` polling on ARM authority, and immediate fail-stop without retry on `412`/`409`/`401`/`403`/`3xx`/`5xx`).
- Verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - `tests/Arm-Client.Tests.ps1` + `tests/Security-Boundary.Tests.ps1` + `tests/Boundaries.Tests.ps1`: **57/57 passed**, **455/455 commands (100%)** in `src/modules/Arm-Client.psm1`.
  - `PSScriptAnalyzer 1.25.0`: 37 files scanned, 0 findings.
  - `tests/Distribution.Tests.ps1`: verified against staged Git index after M3-2 edits.
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. Write modes remain **BLOCKED** until M3-3 passes.
- **Next step**: **M3-3** — implement the synthetic adversarial P0 zero-deletion qualification gate (`tests/P0-ZeroDeletion.Tests.ps1`) with HTTP request recording and an in-memory APIM state model.

## 2026-12-17 — M3-3 complete offline (`feature/m3-execution-poc`, Draft PR #2)

- Base `aae1c18` on `feature/m3-execution-poc`. Pushed M3-1 (`5f38480`) and M3-2 (`aae1c18`) and opened Draft PR #2. Requested GitHub Copilot review (`6399972522`, `2026-12-17T20:50:09Z`), which did not run due to exhausted user review quota (gate remains pending).
- Completed **M3-3** offline via TDD (`tests/P0-ZeroDeletion.Tests.ps1` + sharp-edge hardening in `src/modules/Arm-Client.psm1`):
  - Built `P0RecorderState` + `P0StateRecordingHandler` in `tests/P0-ZeroDeletion.Tests.ps1` exercising: last-mile guard blocking of forbidden verbs (`DELETE`/`PATCH`/`HEAD`/`OPTIONS`/`TRACE`), header smuggling (`If-Match`, `X-HTTP-Method-Override`, `X-Method-Override`, non-wildcard `If-None-Match`), unlisted/key-regeneration `POST` actions, full 11-resource additive slice with pre-existing resource preservation and Product service-generated side-effect preservation (`administrators` group link + auto-generated subscription), OpenAPI reimport & `xml-link`/`rawxml-link` policy blocking, `system` group blocking, broad/source-scoped subscription blocking, approval bypass blocking, `412`/`409`/`504` fail-stop without retries, idempotent link rerun (`201`→`200`), synthetic secret-canary isolation and fail-closed log sink checks (`Write-ApimDiagnosticLog`), and static AST zero-bypass verification across all 17 modules.
  - Hardened 5 sharp edges in `src/modules/Arm-Client.psm1` (strict `If-None-Match: *` header allowlist, strict `POST` path allowlist from `SecretReadContracts`, `Group` `type=system` rejection, `ApiPolicy` `rawxml`/`xml` format allowlist, and strict service-relative `Subscription` `scope` allowlist).
- Verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - `tests/P0-ZeroDeletion.Tests.ps1` + `tests/Arm-Client.Tests.ps1` + `tests/Security-Boundary.Tests.ps1` + `tests/Boundaries.Tests.ps1`: **63/63 passed**, **469/469 commands (100%)** in `src/modules/Arm-Client.psm1`.
  - `tests/Test-ResourceCatalog.ps1`: **9/9** native catalog checks passed.
  - `PSScriptAnalyzer 1.25.0`: **38 files scanned, 0 findings**.
  - `tests/Distribution.Tests.ps1`: verified against staged Git index after M3-3 edits.
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. Execution engine (`M3-5`) and approval (`M3-4`) remain unimplemented until M3-4/M3-5.
- **Next step**: **M3-4** — implement distinct execution-approval contract (`execution-approval.json` / `APPROVE_EXECUTION_ADDITIVE_ONLY`) in `Plan-Approval.psm1` and live read-only (`GET`-only) preflight drift revalidation.

## 2026-12-17 — M3-4 complete offline (`feature/m3-execution-poc`, Draft PR #2)

- Base `09a16f9` on `feature/m3-execution-poc`. Implemented **M3-4** in `src/modules/Plan-Approval.psm1` via TDD (`tests/Plan-Approval.Tests.ps1`):
  - Refactored approval parsing into shared `Read-ApprovalEnvelope`, keeping `Export-ApimReviewPlan` and `Test-ApimReviewApproval` (`APPROVE_REVIEW_ONLY`, `Executable = $false`) intact.
  - Exported `Test-ApimExecutionApproval` requiring `execution-approval.json` with `decision = "APPROVE_EXECUTION_ADDITIVE_ONLY"`, exact `plan.json` SHA-256 match against reconstructed canonical plan, freshness window, zero unresolved issues/cycles, M3 POC slice eligibility, zero hard compatibility/projection blockers, and zero blocked identifiers — returning `Status = 'APPROVED_PREFLIGHT_REQUIRED'`, `Executable = $false` until preflight passes.
  - Exported `Invoke-ApimExecutionPreflight` running live `GET`-only checks (`Invoke-ApimInventoryRead`) across Source and Target services and all planned items (including Discovery-only link edges `ProductApiLink`, `ProductGroupLink`, `GroupMember` via `Resolve-ExecutionIdentifiers`), classifying `NOT_OBSERVED` → `Create` and verified `ID_OCCUPIED` → `SkipExisting`, and failing closed (`PREFLIGHT_DRIFT` / `ACCESS_DENIED`) on any live drift or permission failure.
- Verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - `tests/Plan-Approval.Tests.ps1` + `tests/Security-Boundary.Tests.ps1`: **37/37 executed passed** (3 Linux-only permission tests skipped), **388/388 commands (100%)** in `src/modules/Plan-Approval.psm1`.
  - `PSScriptAnalyzer 1.25.0` and `tests/Distribution.Tests.ps1` verified against staged Git index.
- **Next step**: **M3-5** — streaming dual audit logs (`Anonymization.psm1` / `Logging.psm1`) and `Execute-Migration-APIm.psm1`.

## 2026-12-17 — M3-5 complete offline (`feature/m3-execution-poc`, Draft PR #2)

- Base `c24954c` on `feature/m3-execution-poc`. Implemented **M3-5** offline (`Execute-Migration-APIm.psm1` + streaming `Logging.psm1` / `Anonymization.psm1` sessions):
  - Extended `src/modules/Logging.psm1` and `src/modules/Anonymization.psm1` with `Open-ApimDiagnosticSession`, `Write-ApimDiagnosticRecord`, and `Close-ApimDiagnosticSession` (`-Phase 'Inventory'|'Execute'|'Validate'`, plus `-Abort` handle-safe abort path) preserving non-replacing atomic `.pending` publication and strict pseudonymized event allowlists.
  - Created `src/modules/Execute-Migration-APIm.psm1` exporting `Invoke-ApimMigrationExecution`: re-verifies `Test-ApimExecutionApproval` and `Invoke-ApimExecutionPreflight`, opens required dual audit logging before any target call, orders items `1..11` with ordinal case-insensitive `TargetArmId` tie-breaking, skips verified `SkipExisting` items, blocks Key Vault Named Values, transfers secret Named Values (`listValue`) and Subscription `primaryKey`/`secondaryKey` (`listSecrets`) strictly in memory, remaps `scope`/`ownerId` service prefixes to target-relative paths, and fail-stops without deletions or rollback on any HTTP/LRO/audit failure.
  - Registered `Execute-Migration-APIm` (18th module) in `scripts/Build-Distribution.ps1`, `tests/Security-Boundary.Tests.ps1`, and `tests/Distribution.Tests.ps1`.
- Verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - `tests/Logging.Tests.ps1` + `tests/Execute-Migration.Tests.ps1` + `tests/Security-Boundary.Tests.ps1` + `tests/Distribution.Tests.ps1`: **100% command coverage (406/406)** across `Anonymization.psm1`, `Logging.psm1`, and `Execute-Migration-APIm.psm1`, 0 PSScriptAnalyzer findings.
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. P0 ZERO AZURE DELETIONS remains mandatory.
- **Next step**: **M3-6** — implement `Validate-Migration-APIm.psm1` (read-only post-migration comparison and secret-safe key verification).

## 2026-12-17 — M3-6 complete offline (`feature/m3-execution-poc`, Draft PR #2)

- Base `8e2e9a9` on `feature/m3-execution-poc`. Implemented **M3-6** offline (`Validate-Migration-APIm.psm1`):
  - Created `src/modules/Validate-Migration-APIm.psm1` exporting `Invoke-ApimMigrationValidation`: compares all 11 selected M3 resource types between live `Source` and `Target` via `GET`-only `Invoke-ApimInventoryRead`, preserves and ignores extra APIM service-generated associations on `Product`s, skips secret fields in property diffs, compares Subscription `primaryKey` and `secondaryKey` strictly in memory via `[Security.Cryptography.CryptographicOperations]::FixedTimeEquals` and `Invoke-ApimSecretRead -Mode Validate` with immediate byte-array clearing (`[Array]::Clear`), emits boolean-only match/mismatch outcomes without leaking secret canaries, keeps runtime checks opt-in (`SKIPPED_NOT_REQUESTED` / `DEFERRED_REQUIRES_LIVE_GATEWAY`), and streams dual `Validate` audit logs with handle-safe `-Abort` handling.
  - Registered `Validate-Migration-APIm` (19th module) in `scripts/Build-Distribution.ps1`, `tests/Security-Boundary.Tests.ps1`, and `tests/Distribution.Tests.ps1`.
- Verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - `tests/Validate-Migration.Tests.ps1` + `tests/Security-Boundary.Tests.ps1` + `tests/Distribution.Tests.ps1`: **100% command coverage (274/274)** in `Validate-Migration-APIm.psm1`, 0 PSScriptAnalyzer findings.
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. P0 ZERO AZURE DELETIONS remains mandatory.
- **Next step**: **M3-7** — wire `-Mode Execute` and `-Mode Validate` into `src/Azure-APIm-Migration-Tool.ps1`, verify full offline suite, coverage, PSSA, standalone `VerifyPackage`, and update PR #2.

## 2026-12-17 — M3-7 offline gates complete (`feature/m3-execution-poc`, Draft PR #2)

- Base `b340e65` on `feature/m3-execution-poc`. Implemented **M3-7** offline:
  - Wired `-Mode Execute` and `-Mode Validate` (with opt-in `[switch] $IncludeRuntimeCheck`) into `src/Azure-APIm-Migration-Tool.ps1`, enforcing required inputs (`InventoryDirectory`, `OutputDirectory`), `az` CLI presence check, compact JSON status output, and non-zero exit code on non-complete/non-match outcomes.
  - Added standalone isolated package fail-closed negative tests for `Execute` and `Validate` modes in `tests/Distribution.Tests.ps1`, and added explicit `Logging.psm1` import in `tests/Execute-Migration.Tests.ps1` `BeforeAll` for test-order independence.
  - Updated [docs/plans/feature-execution-v1.md](docs/plans/feature-execution-v1.md) and [ROADMAP.md](ROADMAP.md).
- Full offline verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - All 19 test files (`tests/*.Tests.ps1`): **358/358 executed passed**, 0 failed, 13 skipped (Linux-only `/bin/sh` stub and Unix file-mode cases).
  - Code coverage across all 19 modules (`src/modules/*.psm1`): **3,901/3,920 commands executed (99.52%)**; all 17 cross-platform modules (including all M3 modules `Arm-Client`, `Configuration`, `Resource-Catalog`, `Plan-Approval`, `Anonymization`, `Logging`, `Execute-Migration-APIm`, `Validate-Migration-APIm`) achieved **100% (0 missed)**, with remaining 19 missed lines solely in Linux-skipped branches of `Azure-Authentication.psm1` (14) and `Private-Storage.psm1` (5).
  - `tests/Test-ResourceCatalog.ps1`: **9/9** native catalog checks passed.
  - `PSScriptAnalyzer 1.25.0`: **42 files scanned, 0 findings**.
  - Standalone build (`scripts/Build-Distribution.ps1`) + `-Mode VerifyPackage`: **PACKAGE_VERIFIED** (exit 0).
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. P0 ZERO AZURE DELETIONS remains mandatory.
- **Pending gates before M3-8 live POC**: (1) cross-model final code review (Claude Sonnet/Opus) requested by user, (2) GitHub Copilot PR #2 review once quota resets (prior request `6399972522` hit quota exhaustion), (3) Linux 100% no-skip coverage run, and (4) explicit operator authorization for dedicated non-production live M3-8 POC.

## 2026-12-17 — Cross-model review triage & Batch 1 fixes (`A1`–`A6`, `M1`)

- Conducted an independent full-repository read-only cross-model review (`M1`–`M3`) on `feature/m3-execution-poc` (`e92161c`), confirming zero deletion paths, zero `If-Match`/`PATCH`/`DELETE` bypasses, zero unallowlisted `POST` actions, and identifying high/medium/low contract & reliability gaps to remediate in three batches.
- **Batch 1 remediations completed offline**:
  - **A1**: Updated `Invoke-ApimTargetCreate` in `src/modules/Arm-Client.psm1` and added `OVERWRITE_SUSPECTED` in `src/modules/Configuration.psm1` so HTTP `200` on `IfNoneMatchWildcard` entity PUTs fails closed as `UNCERTAIN` (`OVERWRITE_SUSPECTED`), covered by adversarial `P0-ZeroDeletion.Tests.ps1` and `Arm-Client.Tests.ps1` cases.
  - **A2**: Hardened `Test-ApimExecutionApproval` (`src/modules/Plan-Approval.psm1`) to reject `DEPENDENCY_CYCLE` / `WORKSPACE_COVERAGE_UNKNOWN` global blockers, Source `OutsideClosure` child gaps (such as unselected `ApiPolicy`), `INCONSISTENT`/`UNRESOLVED`/`MISSING_EDGE` associations, and non-HTTP `Api` types.
  - **A3**: Allowed pre-existing built-in groups (`administrators`/`developers`/`guests`) with `ID_OCCUPIED` in `Test-ApimExecutionApproval` to resolve to `SkipExisting` in preflight while preserving strict creation blocking.
  - **A4**: Exported `Get-ApimDerivedGroupMember` from `Plan-Approval.psm1` to derive canonical `<svc>/groups/<groupId>/users/<userId>` execution and validation items from `GroupMember` graph relationships across preflight and `Validate-Migration-APIm.psm1`.
  - **A5**: Enforced live `Service` ARM ID, SKU name match, and projected Source metadata drift checks inside `Invoke-ApimExecutionPreflight`.
  - **A6 & M1**: Swapped `Resource-Catalog.psm1` write ordering so `ApiPolicy` (`Order = 6`) executes before `Operation` (`Order = 7`), mapped `Api.properties.type` → `apiType` in `Execute-Migration-APIm.psm1` (blocking non-`http` APIs in both executor and guard), and compared `Api.properties.type` in `Validate-Migration-APIm.psm1`.
- Verification on native Windows (`143/143` executed unit/boundary/approval/executor/validator tests passed, `3` Linux-only skipped, `9/9` `Test-ResourceCatalog.ps1`, `0` PSScriptAnalyzer findings across 12 Batch 1 files, standalone `Distribution.Tests.ps1` verified). Next: Batch 2 (`M2`–`M15`, `B1`, `B2`, `B6`) and Batch 3 (`M11`, `M13`, `.gitattributes`, E2E test).

## 2026-12-17 — Batch 2 fixes (`M2`–`M15`, `B1`, `B2`, `B6`)

- Base `c77100d` on `feature/m3-execution-poc`. Remediated medium/low reliability, security-boundary, and DRY findings offline:
  - **M2 / M4 / M15**: Added `RESOURCE_WRITE_STARTED` pre-PUT audit record (`Configuration.psm1`, `Anonymization.psm1`, `Execute-Migration-APIm.psm1`), stopped-target ID propagation (`StoppedTargetId`), and explicit count verification preventing silent item drops outside `Order 1..11`.
  - **M3 / M5 / M6 / M8**: Added per-item fail-closed `try`/`catch` handlers in preflight (`Plan-Approval.psm1`) and executor (`Execute-Migration-APIm.psm1`), strict `RoleModeMatrix` on secret reads (`Resource-Catalog.psm1`, `Arm-Client.psm1`), unforgeable `PreflightVerified` gating, strict `Subscription.ownerId` and `;rev=` `isCurrent` guards, and canonical `[uri]::EscapeDataString` path formatting across preflight and guard.
  - **M7 / B1**: Hardened `Invoke-ArmGuardedHttp` ARM service path + `api-version=2024-05-01` validation, respected `Retry-After` headers safely under `Set-StrictMode`, accepted `Location` LRO 200/201 resource bodies, and mapped non-200/201/202 poll faults to `UNCERTAIN_WRITE_OUTCOME`.
  - **M9 / M10 / M12 / M14 / B6**: Consolidated `Resolve-ApimExecutionIdentifier`, `Invoke-ApimLiveResourceCheck` (leaf/endpoint link matching), `Test-ApimRecordEquivalence` (key-sorted `-Depth 32` canonical JSON), and `Get-ApimDerivedGroupMember` in `Plan-Approval.psm1` for reuse by `Validate-Migration-APIm.psm1`; enforced equivalence on non-link `SkipExisting` targets and single-read inventory/plan snapshotting.
  - **B2**: Expanded AST boundary checks in `tests/Security-Boundary.Tests.ps1` (`GetAsync`/`GetStringAsync`/`GetByteArrayAsync`/`GetStreamAsync` and `[IO.File]::Copy`).
- Verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0): `233/233` executed tests passed across 12 Batch 2 test suites (`7` Linux-only skips), **1,906/1,906 commands (100%)** across all 8 modified M3 modules, `9/9` `Test-ResourceCatalog.ps1`, `0` PSScriptAnalyzer findings. Next: Batch 3 (`M11` run-scoped token cache, `M13` launcher/ACL hardening, `B4` `.gitattributes`, and offline E2E test).

## 2026-12-17 — Batch 3 fixes (`M11`, `M13`, `B4`, E2E test & spec sync)

- Base `191b99e` on `feature/m3-execution-poc`. Completed final offline hardening, integration bug fixes exposed by real end-to-end testing, and specification synchronization:
  - **M11**: Added run-scoped `TokenCache` support (`SecureString` `.Copy()` reuse with 120s refresh margin and zero AST-sensitive `.Remove` calls) and `Clear-ApimTokenCache` in `src/modules/Azure-Authentication.psm1`, threaded `-TokenCache` across `Arm-Client.psm1`, `Plan-Approval.psm1`, `Execute-Migration-APIm.psm1`, and `Validate-Migration-APIm.psm1` with `finally` disposal, and verified cache hit/refresh/disposal in `tests/Azure-Authentication.Tests.ps1`.
  - **M13 & B4**: Added repository `.gitattributes` (`* text=auto eol=lf`), added `Test-WindowsElevated` to `src/modules/Private-Storage.psm1` (registered in `scripts/Build-Distribution.ps1` bootstrap and covered in `tests/Boundaries.Tests.ps1`) so elevated Windows Administrators (`S-1-5-32-544`) are accepted alongside the current user SID, and hardened `src/Azure-APIm-Migration-Tool.ps1` to emit completed output before temp-dir cleanup and warn rather than discard `$status` on cleanup failure.
  - **M2→M3 E2E integration & spec sync (`tests/M3-EndToEnd.Tests.ps1`)**: Added transport-only synthetic ARM state E2E tests covering real `Invoke-ApimInventory` → `Get-ApimSelectionReview` → `Export-ApimReviewPlan` → `execution-approval.json` → `Invoke-ApimMigrationExecution` → `Invoke-ApimMigrationValidation` → idempotent rerun (`Created = 0`, `0` PUTs, `0` deletions) and non-current `ApiRevision` blocking. Fixed two real M2→M3 integration blockers exposed by E2E execution: (1) allowed single current `ApiRevision` (`isCurrent = $true`) defaults in `OutsideClosure` while continuing to block unselected non-current revisions (`Plan-Approval.psm1`), and (2) normalized `Subscription` `properties.scope` by service prefix inside `Test-ProjectionMatch` (`Selection-Compatibility.psm1`). Updated [docs/specifications/execution-p0-gate-v1.md](docs/specifications/execution-p0-gate-v1.md).
- Full offline verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - All 20 test files (`tests/*.Tests.ps1`): **362/362 executed passed**, `0` failed, `13` skipped (Linux-only CLI stub & Unix file-mode cases).
  - Code coverage across all 19 modules (`src/modules/*.psm1`): **4,125/4,144 commands executed (99.54%)**; all 17 cross-platform modules achieved **100% (`0` missed)**, with remaining `19` missed commands solely in Linux-skipped branches of `Azure-Authentication.psm1` (`14`) and `Private-Storage.psm1` (`5`).
  - `tests/Test-ResourceCatalog.ps1`: **9/9** passed; `PSScriptAnalyzer 1.25.0`: **43 files scanned, 0 findings**; standalone `scripts/Build-Distribution.ps1` + `-Mode VerifyPackage`: **PACKAGE_VERIFIED** (exit 0).
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. P0 ZERO AZURE DELETIONS remains mandatory.
- **Next gates before M3-8 live POC**: (1) Linux 100% no-skip Pester verification run, (2) GitHub Copilot PR #2 review once quota resets if desired, and (3) explicit operator authorization for a dedicated non-production live M3-8 POC (verifying live `If-None-Match: *` across all 8 entity endpoints, `type`/`apiType` mapping, link names, LRO headers, and elevated Windows ACLs).

## 2026-12-18 — Post-diff-review hardening (`feature/m3-execution-poc`)

- Base `60b4129` on `feature/m3-execution-poc`. Closed all 5 offline findings (2 Medium, 3 Low) from the cross-model diff review (`e92161c..60b4129`):
  - **Medium #1 (Preflight & Executor fail-closed audit closure)**: Wrapped the `Service` discovery check inside `try`/`catch` in `Invoke-ApimExecutionPreflight` (`src/modules/Plan-Approval.psm1`) returning `BLOCKED` (`PREFLIGHT_DRIFT`), and added a `catch` block to the outer execution `try`/`finally` in `Invoke-ApimMigrationExecution` (`src/modules/Execute-Migration-APIm.psm1`) so unexpected preflight faults close dual audit logs cleanly via `Resolve-AuditStoppedResult`.
  - **Medium #2 (Built-in group `GroupMember` guard)**: Added `["administrators", "developers", "guests"]` to `GroupMember.BlockedIdentifiers` in `src/modules/Resource-Catalog.psm1` and validated derived `GroupMember` items in `Test-ApimExecutionApproval` (`src/modules/Plan-Approval.psm1`), blocking new membership creations on built-in groups while keeping already-existing memberships eligible for `SkipExisting`.
  - **Low #3 (`SkipExisting` secret equivalence boundary)**: Documented in [docs/specifications/execution-p0-gate-v1.md](docs/specifications/execution-p0-gate-v1.md) that `Test-ApimRecordEquivalence` skips secret `NamedValue.value` (not exposed on ARM `GET`; `NamedValueListValue` disallowed on `Target`) and `Subscription` keys (verified separately in `Validate`).
  - **Low #4 (`Test-SourceMetadataDrift` canonicalization)**: Switched `Test-SourceMetadataDrift` (`src/modules/Plan-Approval.psm1`) to `ConvertTo-CanonicalEquivalenceValue` (`-Depth 32`, key-sorted canonical JSON) to prevent key-order false drift.
  - **Low #5 (Uppercase subscription GUIDs)**: Updated `Invoke-ArmGuardedHttp` ARM service path regex (`[0-9a-fA-F-]{36}`) in `src/modules/Arm-Client.psm1`.
  - **E2E link check**: Asserted absence of `If-None-Match` on link `PUT`s in `tests/M3-EndToEnd.Tests.ps1`, and added regression tests in `tests/Plan-Approval.Tests.ps1`, `tests/Execute-Migration.Tests.ps1`, and `tests/Arm-Client.Tests.ps1`.
- Full offline verification on native Windows (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - All 20 test files (`tests/*.Tests.ps1`): **362/362 executed passed**, `0` failed, `13` skipped (Linux-only CLI stub & Unix file-mode cases).
  - Code coverage across all 19 modules (`src/modules/*.psm1`): **4,134/4,153 commands executed (99.54%)**; all 17 cross-platform modules at **100% (`0` missed)**, remaining `19` missed solely in Linux-skipped branches.
  - `tests/Test-ResourceCatalog.ps1`: **9/9** passed; `PSScriptAnalyzer 1.25.0`: **43 files scanned, 0 findings**; standalone `scripts/Build-Distribution.ps1` + `-Mode VerifyPackage`: **PACKAGE_VERIFIED** (exit 0).
- No live Azure access or writes, permission changes, operational data transfer, signing, merge or release. P0 ZERO AZURE DELETIONS remains mandatory.
- **Next step**: Linux no-skip Pester verification and explicit operator authorization for a dedicated non-production live M3-8 POC.

## 2026-12-18 — Offline CI matrix workflow (`.github/workflows/ci.yml`)

- Added [.github/workflows/ci.yml](.github/workflows/ci.yml) (`ubuntu-24.04` + `windows-latest`, `permissions: contents: read`, SHA-pinned `actions/checkout`, SHA-256 verified PowerShell `7.7.1`, pinned `Pester 6.3.0` and `PSScriptAnalyzer 1.25.0`) executing `Test-ResourceCatalog.ps1`, `PSScriptAnalyzer`, full 20-file Pester + 19-module coverage (`SkippedCount -eq 0` enforced on Linux), and standalone `Build-Distribution.ps1` + `-Mode VerifyPackage` using 100% synthetic/mocked data (Rule 0). Updated [ROADMAP.md](ROADMAP.md) M3 status.

## 2026-12-18 — Interactive TUI selection added to M4 roadmap

- Updated **M4** in [ROADMAP.md](ROADMAP.md) to include a zero-dependency cross-platform PowerShell TUI (`-Mode Select`) over the private inventory pair so operators can interactively select resources, inspect transitive dependencies and target conflicts, and generate `selection.json` safely without hand-editing JSON.

## 2026-12-21 — Simplified standalone CLI defaults & single-command M3-8 flow

- Added `Export-ApimDefaultSelection` (auto-generating full eligible M3 `selection.json` excluding built-in groups, Key Vault Named Values, `master`/all-APIs Subscriptions, and non-HTTP APIs) and `Export-ApimExecutionApproval` (`plan.json` + SHA-256 bound `execution-approval.json`) in `src/modules/Plan-Approval.psm1`.
- Simplified [src/Azure-APIm-Migration-Tool.ps1](src/Azure-APIm-Migration-Tool.ps1) with a private default work root (`$env:LOCALAPPDATA\APIm-Migration-Tool-Work` + `latest.txt` pointer), automatic `-Mode Inventory` `selection.json` generation, and `-ApproveExecution` / `-RefreshInventory` switches so `Execute`, `Validate`, and idempotent reruns run in single commands without manual file wiring.
- Verification (`tests/Plan-Approval.Tests.ps1`, `tests/Security-Boundary.Tests.ps1`, `tests/Distribution.Tests.ps1` + all 20 test suites): **363/363 executed passed**, `0` failed, `13` Linux-only skips, **4,206/4,225 (`99.55%`)** coverage (`100%` on all 17 cross-platform modules), `9/9` `Test-ResourceCatalog.ps1`, `0` PSScriptAnalyzer findings across 43 files.

## 2026-12-21 — `-Debug` progress, short RG/name params & script-relative private work root

- Added secret-safe real-time `Write-Verbose` progress (streamed automatically when `-Debug` is passed, without interactive prompts) across `Azure-APIm-Migration-Tool.ps1`, `Inventory-APIm.psm1`, `Plan-Approval.psm1`, `Execute-Migration-APIm.psm1`, and `Validate-Migration-APIm.psm1` (`Write-Verbose` allowlisted in `tests/Security-Boundary.Tests.ps1`).
- Added short operator parameters (`-SourceResourceGroup`, `-SourceName`, `-TargetResourceGroup`, `-TargetName`, optional `-SubscriptionId`/`-SourceSubscriptionId`/`-TargetSubscriptionId` defaulting to active `az account show`), moved default `APIm-Migration-Tool-Work` relative to `$PSScriptRoot` with automatic owner-only Windows/Linux ACLs, and added structured path/issue summaries when `-OutputDirectory` is omitted.
- Full offline verification (`363/363` executed Pester passed, `0` failed, `13` Linux-only skips; `4,220/4,239` = `99.55%` coverage / `100%` cross-platform; `9/9` `Test-ResourceCatalog.ps1`; `0` PSScriptAnalyzer findings across 43 files).

## 2026-12-21 — Live M3-8 REST contract fixes, `.runtime` work-dir extraction & colored timestamped console logging

- **Live Azure APIM REST contract fixes (synthetic-tested offline)**:
  - `src/modules/Arm-Client.psm1` (`Test-PageAddress`): normalized optional `:443` port and compared ARM base prefix case-insensitively on `nextLink` continuation URLs while keeping `:444` and all unsafe characters/query keys blocked.
  - `src/modules/Inventory-APIm.psm1` (`Read-InventoryScope`): accepted both top-level and parent-scoped `id`/`type` on `RelatedResource` collections (`GroupMember`, `ProductApi`, `ProductGroup`), normalizing `ArmId` to canonical related ARM IDs.
  - `src/modules/Inventory-APIm.psm1` (`Read-ApiRevision`): accepted service-relative `apiId` (`/apis/{apiId};rev={n}`) in addition to full ARM IDs.
  - `src/modules/Inventory-APIm.psm1` (`ConvertTo-InventoryResource`): allowed `Detail` records to supersede `Discovery` stubs on Policy `MemoryOnlyFields` and `properties.format` without raising false `CONFLICTING_FIELD`, preserving `CONFLICTING_FIELD` on non-policy fields.
  - `src/modules/Inventory-Fields.psm1` (`Test-InventoryScalar`): accepted service-root `properties.scope` (`/` and `$ServiceId`/`$ServiceId/`) for built-in `master` subscriptions (while `Export-ApimDefaultSelection` and `Arm-Client` continue blocking `'master'` and root scopes from M3 writes).
- **UX & Logging improvements**:
  - `src/Azure-APIm-Migration-Tool.ps1`: extracted verified modules under `APIm-Migration-Tool-Work\.runtime\apim-modules-<id>` (cleaned in `finally`), silenced `Import-Module -Verbose:$false -Debug:$false`, added timestamped ANSI color-coded `[INFO |OK   |WARN |ERROR|DEBUG]` console logging via `[Console]::Out.WriteLine`, wired `-OnProgress` callbacks into `Invoke-ApimInventory`, `Invoke-ApimMigrationExecution`, and `Invoke-ApimMigrationValidation`, and replaced the one-line JSON dump on default-path `-Mode Inventory` with a readable summary of Source/Target counts, incomplete collections, and artifact paths.
- **Full offline verification** (PowerShell 7.7.1, Pester 6.3.0, PSScriptAnalyzer 1.25.0):
  - All 20 test files (`tests/*.Tests.ps1`): **366/366 executed passed**, `0` failed, `13` skipped (Linux-only).
  - Code coverage across all 19 modules (`src/modules/*.psm1`): **4,274/4,293 commands executed (`99.56%`)**; all 17 cross-platform modules at **100% (`0` missed)**, remaining `19` missed solely in Linux-skipped branches.
  - `tests/Test-ResourceCatalog.ps1`: **9/9** passed; `PSScriptAnalyzer 1.25.0`: **0** findings across `src/`, `scripts/`, and `tests/`.

## 2026-12-21 — Live log tailing, Inventory token caching, `ApiRevision`/`Subscription` fixes & safe `[DEBUG]` diagnostics

- **Real-time log streaming & performance**:
  - `src/modules/Private-Storage.psm1` (`Open-ApimPrivateWriter -AllowReadShare`) & `src/modules/Logging.psm1`: enabled `[IO.FileShare]::Read` and `BaseStream.Flush($true)` on `migration-private.log` so operators can tail logs live (`Get-Content -Wait -Tail`) during execution.
  - `src/modules/Inventory-APIm.psm1` (`Invoke-ApimInventory`): streamed `COLLECTION_FINISHED` records live per collection instead of buffering per role, and added per-run `$tokenCache` + `Clear-ApimTokenCache` in `finally`.
- **Live APIM REST contract & `[DEBUG]` diagnostics**:
  - `src/modules/Inventory-APIm.psm1` (`Read-ApiRevision`): accepted current-revision detail `id` matching `$Parent.ArmId` without `;rev=`.
  - `src/modules/Inventory-Fields.psm1` (`Test-InventoryScalar`): accepted empty `properties.displayName` and trailing `/` on `properties.scope`.
  - `src/modules/Inventory-Output.psm1` & `src/modules/Inventory-APIm.psm1`: added secret-safe `-OnErrorDetail` and `[DEBUG]` HTTP/projection failure diagnostics.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`366/366` passed, `0` failed, `13` Linux-only skips, `99.49%` coverage).

## 2026-12-21 — `OUTPUT_FAILED` root-scope edge fix, `GroupMember` external-group filter & `[DEBUG]` field/identity diagnostics

- **Root-cause fixes from live M3-8 run**:
  - `src/modules/Relationships.psm1` (`Resolve-ApimRelationship`): normalized root/trailing-slash `Subscription.properties.scope` (`/` and `$ServiceId/`) to `$ServiceId` (`AllApis`, `RESOLVED`), resolving `OUTPUT_FAILED: Invalid segment.` in `Assert-ScopedId`.
  - `src/modules/Inventory-APIm.psm1` (`Read-InventoryType`): skipped `external` AAD groups (`properties.type -cne 'external'`) when listing `GroupMember`, preventing HTTP 400 on `GET /groups/{id}/users`.
  - `src/modules/Inventory-APIm.psm1` (`ConvertTo-InventoryResource`, `Read-InventoryScope`): added secret-safe `[DEBUG]` `field=<path>` and `identity-mismatch reason=<segment|id-or-type>` diagnostics (zero values/IDs).
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`366/366` passed across all 20 files, `0` failed, `13` Linux-only skips, `100%` coverage on all 17 cross-platform modules).

## 2026-12-21 — `properties.displayName`, `Tag`/`ApiTagDescription` segment & unsupported-SKU `Gateway` fixes

- **Live M3-8 inventory fixes**:
  - `src/modules/Inventory-Fields.psm1` (`Test-InventoryScalar`): validated `properties.displayName` as display text (up to 4096 chars, blocking binary control chars while allowing whitespace/tabs/newlines/format marks), resolving `INVALID_FIELD` on `Subscription` and `Operation`.
  - `src/modules/Resource-Identity.psm1` (`Test-ApimResourceSegment`): allowed spaces/Unicode/punctuation in APIM segments (encoded via `EscapeDataString` on transport) while blocking empty/whitespace-only, `.`, `..`, `/`, `\`, `?`, `#`, `%`, `[\p{Cc}\p{Cf}]`, and `;` (except `;rev=[0-9]+` with `-AllowRevision`), resolving `IDENTITY_MISMATCH` on `Tag` and `ApiTagDescription`.
  - `src/modules/Inventory-APIm.psm1` (`Read-InventoryType`): treated `HTTP_FAILED` (e.g. HTTP 400) on a service-level feature resource whose observed `Service` SKU is listed in `Features[<Feature>].UnsupportedSkus` (such as `Gateway` on `StandardV2`) as verified empty (`COMPLETE`, `0`), while still failing closed on `ACCESS_DENIED`/`AUTHENTICATION_FAILED`.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`366/366` passed across all 20 files, `0` failed, `13` Linux-only skips), and standalone `VerifyPackage` (`PACKAGE_VERIFIED`).

## 2026-12-21 — Empty `properties.urlTemplate` & URL-encoded `TagOperationLink` identity normalization

- **Live M3-8 inventory fixes**:
  - `src/modules/Inventory-Fields.psm1` (`Test-InventoryScalar`): allowed empty string `""` for `properties.urlTemplate` (matching `properties.path`), resolving `INVALID_FIELD` on `Operation`.
  - `src/modules/Inventory-APIm.psm1` (`Test-ResourceIdentity`, `Read-InventoryScope`): accepted URL-encoded (`[uri]::EscapeDataString`) parent slots and resource names in ARM `id`, normalized `ArmId` to canonical unencoded form for deduplication and output (`Assert-ScopedId`), and refined `identity-mismatch reason=` diagnostics into `segment`, `type`, or `id`, resolving `IDENTITY_MISMATCH` on `TagOperationLink`.
  - `tests/Inventory-APIm.Tests.ps1`: added unit tests for empty `properties.urlTemplate`, `reason=segment|type|id`, and `%20`-encoded `TagOperationLink` normalization.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`366/366` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.57%` coverage).

## 2026-12-21 — Out-of-scope (`NOT_IMPLEMENTED`) & `DYNAMIC` policy expressions as `WARN` (preserving `COMPLETE`)

- **Behavior & UX**:
  - `src/modules/Inventory-APIm.psm1` (`Invoke-ApimInventory`): kept `inventory.Status` and `RelationshipState` as `COMPLETE` when the only non-complete items are out-of-scope (`NOT_IMPLEMENTED`) collections or `DYNAMIC` policy expressions, emitting `WARN` progress diagnostics for dynamic expressions while preserving `DYNAMIC` edges in `relationships` for per-item review.
  - `src/modules/Capabilities.psm1` (`Get-SideCapability`, `Get-ApimCapabilityAssessment`): excluded `NOT_IMPLEMENTED` collections from `INCOMPLETE_COLLECTION` and excluded `NO_FEATURE_EVIDENCE` from `Comparison.HasGaps` (while keeping real gaps such as `DENIED`/`ERROR`/`PARTIAL`, `WORKSPACE_COVERAGE_UNKNOWN`, `TARGET_FEATURE_*`, `EVIDENCE_CONFLICT`, `UNKNOWN_SKU`, and limit blockers fail-closed).
  - `src/Azure-APIm-Migration-Tool.ps1` (`Write-InventorySummary`): reported out-of-scope (`NOT_IMPLEMENTED`) collection counts and `DYNAMIC` policy expression counts as `WARN` lines in the summary.
  - Updated `tests/Capabilities.Tests.ps1`, `tests/Inventory-APIm.Tests.ps1`, `tests/Inventory-Output.Tests.ps1`, `tests/Plan-Approval.Tests.ps1`, and `tests/Selection.Tests.ps1`.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`367/367` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.52%` coverage).

## 2026-12-21 — Nested preflight metadata drift, built-in `User/1` `SkipExisting`, and CLI relative-path/`-Debug` fixes

- **Live M3-8 preflight & CLI fixes**:
  - `src/modules/Plan-Approval.psm1` (`Get-NestedRecordValue`, `Test-SourceMetadataDrift`): walked nested `.` metadata paths (e.g. `properties.subscriptionKeyParameterNames.header`, `.query`) during live preflight source-drift checks.
  - `src/modules/Plan-Approval.psm1` (`Invoke-ApimExecutionPreflight`): added `-OnProgress` secret-safe `[DEBUG]` drift-reason logging (`src-missing`, `src-meta-drift`, `tgt-now-exists`, `tgt-missing`, `tgt-not-equiv`, `exception`) and allowed `ID_OCCUPIED` built-in service-generated `User/1` (`$ids['userId'] -ceq '1'`) to resolve as `SkipExisting` when present on Target.
  - `src/modules/Execute-Migration-APIm.psm1` (`Invoke-ApimMigrationExecution`): forwarded `-OnProgress` to `Invoke-ApimExecutionPreflight`.
  - `src/Azure-APIm-Migration-Tool.ps1` (`Resolve-DefaultInventoryDirectory`, `catch`): normalized relative `-InventoryDirectory` paths with `[IO.Path]::GetFullPath` and logged `"Failure detail: $($_.Exception.Message)"` when `-Debug` is active.
  - `tests/Plan-Approval.Tests.ps1`: added unit test covering nested `Api` metadata in `Test-SourceMetadataDrift`, built-in `User/1` `SkipExisting` on `ID_OCCUPIED`, and safe `[DEBUG]` drift-reason logging.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`368/368` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.30%` coverage).

## 2026-12-21 — Inventory freshness TTL (`480` min) & `[DEBUG]` plan failure diagnostics

- **Behavior & diagnostics**:
  - `src/modules/Configuration.psm1`: increased `Planning.InventoryMaxAgeMinutes` from `60` to `480` (8 hours; live preflight still re-verifies every selected item live against Source and Target before any Target write).
  - `src/modules/Plan-Approval.psm1` (`Export-ApimReviewPlan`, `Export-ApimExecutionApproval`) & `src/Azure-APIm-Migration-Tool.ps1`: added `-OnProgress` forwarding and emitted secret-safe `[DEBUG]` `[Plan] <exception>` detail before throwing `PLAN_FAILED`.
  - `tests/Plan-Approval.Tests.ps1`: updated expiry test to use `$settings.Planning.InventoryMaxAgeMinutes + 1` and added unit test verifying `[Plan] Stale inventory.` `[DEBUG]` logging.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`369/369` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.30%` coverage).

## 2026-12-21 — Secret-safe `HttpStatus` & `ArmErrorCode` diagnostics on failed Target writes

- **Diagnostics & safety**:
  - `src/modules/Arm-Client.psm1` (`Invoke-ArmGuardedHttp`, `Invoke-ApimTargetCreate`): extracted only a validated top-level `error.code` token (`^[A-Za-z0-9_.-]{1,80}$`) into `ArmErrorCode` (or exception type name on transport failure), never storing or logging `error.message` or raw error bodies.
  - `src/modules/Execute-Migration-APIm.psm1` (`Resolve-AuditStoppedResult`, `Invoke-ApimMigrationExecution`): emitted `[ERROR] [Execute] <ResourceType> stopped: status=... code=... http=... armError=...` via `-OnProgress` and included non-null `HttpStatus`/`ArmErrorCode` on the returned stop summary using `[ordered]@{}` (preserving `Security-Boundary.Tests.ps1` command allowlists).
  - `tests/Execute-Migration.Tests.ps1`: added unit test verifying `HttpStatus = 500`, `ArmErrorCode = 'InternalServerError'`, `[ERROR]` progress output, and zero leakage of `error.message` or secrets.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`370/370` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.24%` coverage).

## 2026-12-21 — Idempotent preflight resume (`REQ-09`: `NOT_OBSERVED` + equivalent Target -> `SkipExisting`)

- **Preflight idempotency**:
  - `src/modules/Plan-Approval.psm1` (`Invoke-ApimExecutionPreflight`): when a planned `Create` (`TargetEvidence -ceq 'NOT_OBSERVED'`) item is found on live Target and `Test-ApimRecordEquivalence` confirms it matches live Source, promoted it to `SkipExisting` (logging `[INFO] [Preflight] <Type> already exists on Target and matches Source -> SkipExisting`) instead of blocking with `PREFLIGHT_DRIFT`; non-equivalent existing Target resources still fail closed with `PREFLIGHT_DRIFT`.
  - `tests/Plan-Approval.Tests.ps1`: updated Case 2 to verify equivalent Target promotion to `SkipExisting` and non-equivalent `PREFLIGHT_DRIFT` blocking.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`370/370` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.04%` coverage).

## 2026-12-22 — Preflight `EMAIL_CONFLICT` detection & PowerShell-relative `-InventoryDirectory` fix

- **Preflight & CLI fixes**:
  - `src/modules/Configuration.psm1` & `src/modules/Plan-Approval.psm1` (`Invoke-ApimExecutionPreflight`): added live Target `User` email uniqueness check for `NOT_OBSERVED` `User` items; if another Target `userId` already owns the trimmed email (case-insensitive), fails closed with `BLOCKED` / `EMAIL_CONFLICT` and a secret-safe `[ERROR]` diagnostic before any `PUT` is attempted.
  - `src/Azure-APIm-Migration-Tool.ps1` (`Resolve-DefaultInventoryDirectory`): resolved explicit `-InventoryDirectory` paths via `$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath` so relative paths honor PowerShell's working directory instead of the process base directory.
  - `tests/Plan-Approval.Tests.ps1`: added unit test verifying `EMAIL_CONFLICT` blocking and zero email leakage.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`371/371` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.09%` coverage).

## 2026-12-22 — Actionable `[ERROR]` approval/plan diagnostics & clean `exit 1` in launcher

- **Diagnostics & CLI UX**:
  - `src/modules/Plan-Approval.psm1` (`Export-ApimReviewPlan`, `Test-ApimExecutionApproval`) & `src/modules/Execute-Migration-APIm.psm1`: forwarded `-OnProgress` into `Test-ApimExecutionApproval`, emitted `[ERROR] [Plan] Failed: ...` and `[ERROR] [Approval] Rejected: ...` with actionable reasons (including expired inventory TTL, issue/cycle counts, and child scope gaps) before throwing.
  - `src/Azure-APIm-Migration-Tool.ps1`: replaced raw PowerShell exception stack trace on failure with a clean `[ERROR]` console log (`$failure ($detail)`), preserving stderr contract and exiting with code `1`.
  - `tests/Plan-Approval.Tests.ps1`: updated `[ERROR]` log assertions for stale inventory and unapproved execution state.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`371/371` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.09%` coverage).

## 2026-12-22 — Validation/equivalence parity for built-in `User/1` & APIM `StandardV2` `User.identities` (`Aad,Basic`)

- **Equivalence & validation fixes**:
  - `src/modules/Plan-Approval.psm1` (`Test-ApimRecordEquivalence`): allowed Target `User.identities` to contain service-generated `Basic` entries alongside preserved non-`Basic` (`Aad`) identities when Source has no `Basic` identity, while still failing closed if any Source identity is missing or altered.
  - `src/modules/Validate-Migration-APIm.psm1` (`Invoke-ApimMigrationValidation`): skipped `Test-ApimRecordEquivalence` for built-in system `User/1` (matching `Invoke-ApimExecutionPreflight`) and emitted `[WARN] [Validate] Drift on <Type>` on real drift.
  - `tests/Plan-Approval.Tests.ps1` & `tests/Validate-Migration.Tests.ps1`: added unit tests for `User.identities` (`Aad` vs `Aad,Basic`, missing/wrong `Aad`), built-in `User/1` `MATCH`, and `[WARN]` drift progress output.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`371/371` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.10%` coverage).

## 2026-12-22 — Allow service-generated `Subscription.displayName` when Source `displayName` is empty

- **Equivalence fix**:
  - `src/modules/Plan-Approval.psm1` (`Test-ApimRecordEquivalence`): allowed APIM service-generated `Subscription.displayName` on Target when Source `Subscription.displayName` is absent or whitespace-only, while still failing closed on any non-empty `displayName` mismatch.
  - `tests/Plan-Approval.Tests.ps1`: added unit assertions covering empty vs non-empty `Subscription.displayName`.
- **Verification**: `Test-ResourceCatalog.ps1` (`9/9`), `PSScriptAnalyzer 1.25.0` (`0` findings), Pester `6.3.0` (`371/371` passed across all 20 files, `0` failed, `13` Linux-only skips, `99.10%` coverage).

## 2026-12-22 — M3 milestone closed (`M3-8` live POC complete)

- **Milestone M3-8**: Operator-authorized non-production live POC validated end-to-end across all 11 M3 resource types (`NamedValue`, `User` including preserved `Aad` identities and built-in `User/1`, `Group`, `GroupMember`, `Api`, `ApiPolicy`, `Operation`, `Product`, `ProductGroupLink`, `ProductApiLink`, and `Subscription` with dual-key preservation), including post-migration validation (`MATCH`), idempotent rerun (`0` new writes), and zero Azure deletions (Rule 1).
- **Next**: Merge `feature/m3-execution-poc` into `main` and open `feature/m4-tui-and-extended-contracts` for M4 planning.

## 2026-12-22 — M4-1 & M4-2: Offline Interactive TUI Selection (`-Mode Select`)

- **Plan & Governance**:
  - Added [M4 plan](docs/plans/feature-m4-v1.md) (Rule 0 header, M4-1 through M4-5 stages, P0/Rule 1 invariants) and linked it in [docs/plans/README.md](docs/plans/README.md) and [ROADMAP.md](ROADMAP.md).
- **Implementation**:
  - `src/modules/Private-Storage.psm1`: added `Write-ApimPrivateFile` (enforces `Assert-ApimPrivateDirectory` and `Assert-ApimPrivateAccess` before/after opening, zero `Delete`/`Move`/`ReplaceFile` calls).
  - `src/modules/Plan-Migration-APIm.psm1`: added optional `-SelectionOverride` to `Get-ApimSelectionReview` for offline dependency-closure previews without reading `selection.json` from disk.
  - `src/modules/Select-TuiModel.psm1`: implemented pure offline TUI state model (`New-ApimTuiSelectionState`, `Get-ApimTuiVisibleItem`, `Set-ApimTuiFilter`, `Switch-ApimTuiSelection`, `Select-ApimTuiEligible`, `Clear-ApimTuiSelection`, `Get-ApimTuiPreview`, `Save-ApimTuiSelection`).
  - `src/modules/Select-Tui.psm1`, `src/Azure-APIm-Migration-Tool.ps1`, `scripts/Build-Distribution.ps1`: implemented zero-dependency cross-platform PowerShell 7.6+ terminal UI (`Format-ApimTuiScreen`, `Invoke-ApimSelectionTui`), wired `-Mode Select`, and added `Select-Tui` & `Select-TuiModel` to the single-file distribution allowlist (21 modules).
  - `tests/Select-Tui.Tests.ps1`, `tests/Security-Boundary.Tests.ps1`, `tests/Distribution.Tests.ps1`: added synthetic offline TUI model/screen/keybinding tests and updated module count checks to 21.
- **Verification**:
  - `Test-ResourceCatalog.ps1`: `9/9` passed.
  - `PSScriptAnalyzer 1.25.0`: `0` findings.
  - `Pester 6.3.0`: `377/377` passed across all 21 files (`0` failed, `13` Linux-only skips on Windows), `99.00%` coverage (`4937/4987`).
  - Standalone build (`Build-Distribution.ps1` + `-Mode VerifyPackage`): `PACKAGE_VERIFIED`.
- **Next**: Push `feature/m4-tui-and-extended-contracts`, verify GitHub Actions CI matrix (`ubuntu-24.04` & `windows-latest`), then proceed to M4-3 (Policy & Tag write contracts).

## 2026-12-22 — M4-3: Policy & Tag Strictly-Additive Write Contracts

- **Contracts & Engine**:
  - `src/modules/Resource-Catalog.psm1`: added `WriteContracts` Orders 12–18 (`OperationPolicy`, `ProductPolicy`, `Tag`, `TagApiLink`, `TagProductLink`, `TagOperationLink`, `ApiTagDescription`) on `2024-05-01` with `IfNoneMatchWildcard` on entities, `LinkOnlyAdditive` (empty-body PUT) on Tag links, and `If-Match` forbidden.
  - `src/modules/Plan-Approval.psm1` (`Resolve-ApimExecutionIdentifier`, `Invoke-ApimLiveResourceCheck`): added identifier extraction and live link matching for `TagApiLink`, `TagProductLink`, and `TagOperationLink` (including full `apis/{apiId}/operations/{operationId}` path matching to avoid cross-API `operationId` collisions).
  - `src/modules/Execute-Migration-APIm.psm1`: replaced the fixed `1..11` order loop with dynamic `$maxOrder` derived from `WriteContracts`.
- **Tests**:
  - `tests/Resource-Catalog.Tests.ps1`: updated contract count/order assertions (`18`, `1..18`).
  - `tests/Plan-Approval.Tests.ps1`: added M4-3 identifier/link-matching tests and preflight item-loop exception coverage; updated `Export-ApimDefaultSelection` expected count (`5` -> `6`) now that `Tag` is eligible.
  - `tests/M4-ExtendedContracts.Tests.ps1`: added transport-only E2E test covering all 7 M4-3 types (`COMPLETE` execution, `If-None-Match: *` and empty-body link verification, `MATCH` validation, and idempotent rerun).
- **Verification**:
  - `Test-ResourceCatalog.ps1`: `9/9` passed.
  - `PSScriptAnalyzer 1.25.0`: `0` findings.
  - `Pester 6.3.0`: `380/380` passed across all 22 files (`0` failed, `13` Linux-only skips on Windows), `99.20%` coverage (`4977/5017`).
  - Standalone build (`Build-Distribution.ps1` + `-Mode VerifyPackage`): `PACKAGE_VERIFIED`.
- **Next**: Push `feature/m4-tui-and-extended-contracts` and proceed to M4-4 (`ApiSchema`, `ApiVersionSet`, `ApiRelease`, `Backend`, `Logger`, `ServiceDiagnostic`, `ApiDiagnostic`, `PolicyFragment`).

## 2026-12-22 — M4-4.1–M4-4.3: preventive P0 qualification gate

- Base `840080f294e57d16458609986fbf639e993585fd` on `feature/m4-tui-and-extended-contracts`. The proposed eight new dispatch contracts were not yet qualified against Rule 1. Microsoft documents that API releases are associated with current revision activation and rollback; a new release ID does not protect the parent API. See [M4 qualification gate](docs/plans/feature-m4-v1.md#4-m4-4-qualification-gate-2026-12-22).
- M4-4.1: reviewed all eight documented create/update contracts; no atomic create-only safety assumed from an HTTP header or simulated success. M4-4.2: moved the proposals to `CandidateWriteContracts`; 18 existing M3/M4-3 active contracts retained. Candidates are inventory/review-only; default selection, TUI eligibility, approval, and ARM dispatch use the active allowlist exclusively. Removed candidate-only execution and equivalence rewriting while disabled.
- M4-4.3: synthetic adversarial test checks all eight candidates before token/transport acquisition, including a provider that would modify parent API state if a PUT escaped; manual selection/approval cannot bypass the gate. Fixed stale TUI/catalog assertions and declared the TUI array output type.
- Offline reference run before changes: 392/395 passed, three failures, 4,985/5,039 commands covered (98.93%). Final offline Linux run: PowerShell 7.6.9, Pester 6.3.0, **396/396 tests passed, zero failures, zero skips**, 5,005/5,026 commands (99.58%), 21 source modules. Native catalog 9/9, PSScriptAnalyzer 1.25.0 zero findings (including informational), standalone `PACKAGE_VERIFIED`. All tests isolated from the network and independently synthetic. Exact 100% gate is **not** met; 21 uncovered commands include Windows ACL elevation, real console/default I/O, error-code handling and drift diagnostics. No coverage exclusions added; no threshold lowered.
- M4-4.4: pending individual qualification, exact coverage and Windows/CI verification. Do not enable unsafe candidates or close M4. Initial M4-5.1 public documentation review recorded (identity-provider GET routes and secret/tenant constraints); M4-5 code remains pending. No real Azure requests, operational evidence, merge, release or Copilot review in this checkpoint.

## 2026-12-22 — M4-4.4: TUI hardening and exact coverage checkpoint

- Base `ef004921ef1557b54275bdf360661f175a2fabb6`. Reviewed the current TUI model, renderer, keyboard handling, shared selection parser, private file storage and execution boundaries. Fixed exclusion loss, silent reset after invalid/stale input, blocked-resource selection, concurrent selection changes, misleading readiness labels, terminal control characters, narrow-terminal shortcuts and unsafe exception display. Retained local-only selection, planner approval boundaries and the 18 active contracts; all eight candidate contracts remain unavailable for writes.
- Fixed the ARM secret-read response object to retain the provider error code and classify denial correctly. No additional REST routes, methods, write permissions or policies.
- Offline validation with independent synthetic fixtures: PowerShell 7.6.9 and Pester 6.3.0, **402/402 tests passed**, zero failures/skips across 22 files; **5,085/5,086 commands (99.98%)** across 21 source modules. Catalog 9/9; PSScriptAnalyzer 1.25.0 zero findings; standalone `PACKAGE_VERIFIED`. Native Linux PTY verified select/review/save at 100×24 and reopen/quit at 40×12 with unchanged bytes. No exclusions or lowered coverage threshold.
- Remaining gap: native Windows administrator-role check in `Private-Storage.psm1`. Native Windows CI and combined actual command coverage are not yet verified; 100% gate remains open. The exclusive selection-file digest guard is not crash-atomic; wide Unicode display width has not been validated. No real Azure requests, private operational artifacts, merge, release or new Copilot review.
- Next: Windows/CI verification and individual candidate P0 qualification where defensible, then M4-5. Do not enable any candidate or close M4 on simulated or incomplete evidence. See [M4 plan](docs/plans/feature-m4-v1.md#m4-44--tui-review-and-hardening).

## 2026-12-22 — M4-4.4: native Windows CI console-handle regression

- Operator authorized draft PR [#3](https://github.com/pitinga/azure-apim-migration-tool/pull/3), validation only, no merge. Initial [CI run](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51155142850) at `92c39852ab6c8642d5cdf8097b5c50a60d583e2e`, PowerShell 7.7.1: Linux green (402/402, zero skips, 5,085/5,086 commands, 99.98%, package verified); Windows catalog and PSSA green, but headless console dimensions threw "The handle is invalid" (388 passed, 1 failed, 13 platform skips, 5,061/5,086 commands, 99.51%). The previously missed Windows administrator-role command was executed. The failed test precludes acceptance despite complementary coverage.
- Fix: move console dimension reads into a guarded injectable probe; fallback to bounded dimensions if unavailable or zero, without enabling any input or Azure access. Added deterministic invalid-handle regression to the existing TUI test. Local isolated focused run: 11/11 TUI tests, zero skips or failures; zero PSScriptAnalyzer findings in the two changed PowerShell files. Full Linux/Windows rerun pending on the corrected commit; no coverage exclusions, threshold changes, additional write contracts or real Azure traffic. Keep the draft open and do not merge.

- Second [CI run](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51156447425), commit `ec801f902ae2411ed55283b00d22c342f89c84a2`: the Windows TUI regression passed, but both platforms correctly rejected the dynamic call operator in the console probe via the existing AST security test. Linux 401 passed/1 failed/0 skipped, Windows 388 passed/1 failed/13 skipped. Replaced the call operator with the existing TUI callback convention, `InvokeReturnAsIs()`, with no allowlist or security-test changes. Local focused regression 30/30 (including all distribution, security-boundary and TUI tests), no failures/skips, PSSA zero and `PACKAGE_VERIFIED`. A full local run started before staging this fix detected the expected package/index mismatch; the staged focused distribution rerun passed. Repeat the complete CI matrix at the new commit; do not accept the earlier failed CI results.


## 2026-12-22 — M4-4.4 matrix acceptance and M4-5.1–M4-5.2 identity preflight

- [CI run 51157380638](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51157380638), commit `f7e5576f965ce9570d0601aec9758de26f14b239`: both native jobs green. Linux 402 passed, 0 failed, 0 skipped, 5,089/5,090 commands; Windows 389 passed, 0 failed, 13 existing platform-specific skips, 5,070/5,090 commands. Exact combined coverage: 5,090/5,090 (100%) because the missed command lists are disjoint. No exclusions/threshold reductions. This is command coverage at the M4-4.4 baseline; it is not proof of complete branch coverage or candidate safety. The eight candidates remain blocked.
- M4-5.1: official ARM 2024-05-01 contract review established the dedicated single-provider GET route, opaque user IDs, configuration limits, and destructive semantics of the `deleted` user state. M4-5.2: cataloged fixed read-only `AadIdentityProvider` singleton (not inventory, write or secret-read enabled); added fixed error codes and shared fail-closed verification before planning a new user and again before its guarded PUT. Explicit unsafe user states, malformed identities, unsupported providers and uncertain tenant configurations are blocked. Only matching single-tenant Aad configurations with supported authority, valid client IDs and target MSAL/MSAL-2 qualify; different client IDs are allowed. Basic/absent identities bypass provider reads; equivalent existing users are skipped. No provider mutation or secret read; no new write contracts.
- All evidence is independently synthetic and network-isolated. Final isolated full Linux run: 414/414 passed, zero failures/skips, 5,194/5,195 commands (99.98%); the sole command not executed is the Windows-native administrator-role check in Private-Storage.psm1. Catalog 9/9, 47 PowerShell files analyzed with zero PSScriptAnalyzer findings, standalone package `PACKAGE_VERIFIED`. Final current matrix and exact combined coverage pending. See [M4 plan](docs/plans/feature-m4-v1.md#m4-52--fail-closed-user-identity-preflight) for safety conditions and limitations.
- Next: M4-5.3 offline performance profiling and safe read-only optimization. M4-5.4 requires exact current combined coverage, native CI and independent review. Keep draft PR #3 unmerged; do not qualify any disabled candidate, perform real Azure requests, or close/release M4 without evidence. Provider metadata does not prove user membership, identity uniqueness, application authorization or resolution of Azure-side errors.


## 2026-12-22 — M4-5.2 CI acceptance and M4-5.3 performance hardening

- Base `547ca2af90cefbe6cea95080ac3d683e98b35136`. [M4-5.2 CI run 51162300944](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51162300944) green Linux and Windows; Linux 414 passed, 0 failures/skips, 5,194/5,195 commands, Windows 401 passed, 0 failures, 13 established platform-specific skips, 5,175/5,195. Disjoint missed commands give 5,195/5,195 (100%) combined at that commit.
- M4-5.3.1/.2: synthetic baseline and run-owned read-only HTTP client reused for both roles; per-request authorization, reviewed no-cookie/no-redirect handler, independent standalone calls, finally dispose, reject generic client or mismatched timeout. Avoid unused catalog construction at GET/PUT HTTP guard. Active 18 write contracts and all 8 disabled candidates unchanged.
- M4-5.3.3: bounded concurrency not qualified; remain serial because mutable token/cache/hints, parent dependencies, central diagnostics and cross-request throttling require explicit worker isolation and deterministic coordination. No concurrent or write dispatch introduced. M4-5.3.4: terminal HTTP 429 blocks further collection HTTP and token acquisition across the pair until a new operator inventory; bounded existing retry policy retained, successful retry allows subsequent collections.
- M4-5.3.5: network-isolated 200-request synthetic comparison reduced client constructions/disposals from 200 to 1 (99.5% fewer) with 200 GETs and equivalent empty responses. Warm-round medians varied (981 ms baseline vs 871–1272 ms optimized); no demonstrated wall-time or memory gain across runs, peak working set about 225 vs 229–239 MiB. No real network speed claim. Detailed methodology and limitations in [M4 plan](docs/plans/feature-m4-v1.md#m4-53--read-only-inventory-performance).
- Final isolated Linux regression: 419/419 Pester tests, zero failures/skips; 5,211/5,212 measured commands (99.98%), sole missed command is the Windows-native administrator-role check in Private-Storage.psm1. Earlier base initializer instrumentation missed an executed handler call; explicit reviewed-handler factory refactor resolved it without coverage exclusions. Catalog 9/9, PSScriptAnalyzer 0 findings on 47 files; standalone `PACKAGE_VERIFIED`. No real Azure requests or private evidence, no new dependencies, merge or release. Native current matrix and combined exact gate pending. Next M4-5.4 independent review and current matrix; concurrency remains unqualified, not silently enabled.

## 2026-12-23 — M4-5.3.3 bounded inventory detail reads

- [Baseline CI](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51236329543) at `8f278ff1fc9e56123d264189bdb64c0a70df9b6e` passed. Linux 419 passed, zero skips, Windows 406 passed and 13 platform skips. Combined command coverage 5,212/5,212.
- Implemented optional `-MaxDetailConcurrency 2` exclusively in Inventory. An early default-on experiment failed legacy planning fixtures expecting one detail per call. The default remains 1 for compatibility. Dedicated paired-mode tests and a network-isolated synthetic integration benchmark verify ordered matching, draining and bounded throttling. See the [M4 plan](docs/plans/feature-m4-v1.md) for methodology and limits.
- The same 22 GETs returned 21 ordered group IDs in both modes. Warm medians were 1061 and 589 ms with simulated 40 ms latency. No real Azure access. No new write operations or candidate activations.
- Final network-isolated Linux regression passed 433/433 tests with zero skips. Measured 5,296/5,297 commands (99.98%), missing only the Windows administrator-role check. Catalog 9/9, PSScriptAnalyzer zero findings on 47 files, standalone package verified. Current matrix and independent review belong to M4-5.4. Keep PR #3 in draft. No release or merge.

## 2026-12-23 — M5-1/M5-2 offline preparation

- M4 baseline `1c03d3782a76c879ecdb8179172c6e218df015d1`: [CI run 51238450433](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51238450433) succeeded on both native runners. Linux 433/433, 5,296/5,297 measured commands; Windows 420/433, 13 established Linux-only skips, 5,277/5,297. Disjoint missed-command lists establish 5,297/5,297 combined coverage at that baseline. Independent M4-5.4 review remains pending.
- Added `-Mode CompareInventory` to the existing launcher and validation module: role-bound private pair verification, strict capture order, observed resource and relationship comparison, deferred/unknown coverage, aggregate output only. No changes to ARM dispatch, approved writes, storage or diagnostic logging. Neither secret comparison nor P0 certification is implied. Target additions are counted, not authorized. The private operator checklist and numbered M5 plan are ready.
- Initial full regression detected two new Sort-Object calls rejected by the existing static command allowlist. Replaced them with ordinal in-memory array sorting; did not broaden the allowlist, exclusions or coverage thresholds. Final targeted regression passed 68/68, including the unchanged static dispatch boundary and standalone package tests. Catalog 9/9; PSScriptAnalyzer Error/Warning zero findings on 47 files using the same processor-count setting as CI; package verified. Independent security review and live operator acceptance are NOT RUN. All test data independently synthetic; no Azure requests.
- Keep draft PR #3 unmerged. No new candidate contracts, license decision, release or live testing authorized.
- Final network-isolated Linux full regression: 448/448 passed, zero failures or skips, 5,420/5,421 measured commands (99.98%), sole missed command the Windows administrator-role check. Final native Windows run, exact combined coverage and independent review remain pending.

## 2026-12-23 — M4-5.4 autonomous offline continuation

- Baseline `73a0d084e83c21eebb10b66543e87bb2bef86450`: native [CI run 51241763190](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51241763190) passed. Linux 448/448, 5,420/5,421 commands; Windows 435/448, 13 established platform skips, 5,401/5,421. Disjoint missed-command lists establish 100% combined actual command coverage (5,421/5,421), not branch coverage. Both runners verified package and reported zero PSSA findings.
- M4-5.4.1: hardened TUI Unicode truncation and Backspace handling with complete text elements, display replacement for unmatched surrogate code units, conservative width bounds, existing ASCII/control sanitization unchanged. Added two synthetic tests. This is not a universal terminal-cell-width algorithm; real Windows terminal rendering is still NOT RUN. No selection or authorization semantics changed.
- M4-5.4.2: refreshed all eight Microsoft Learn 2024-05-01 Create Or Update request-header contracts and recorded individual qualification prerequisites in the [M4 plan](docs/plans/feature-m4-v1.md#m4-54--final-offline-hardening-and-independent-review-2026-12-23). Atomic create-only enforcement is not established, so all eight candidates remain disabled; ApiRelease activation remains outside scope. No Azure calls or new dependencies/write contracts. Existing tests verify candidate rejection before dispatch, not actual provider safety.
- Final network-isolated Linux suite: 450/450 passed, zero failures/skips, 5,442/5,443 measured commands (99.98%), sole missed native Windows administrator-role check. Catalog 9/9; PSScriptAnalyzer Error/Warning zero findings on 47 files; standalone package verified. New native matrix and independent review pending; retain draft PR #3 without merge or release. Only independently synthetic public evidence.

## 2026-12-23 — M4-5.4 final matrix and M5-4 preview checkpoint

- [CI run 51330040913](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51330040913) succeeded for code commit `fabff3956dd417340926e3c6036628d190c50bd1`. Linux 450/450 passed, Windows 437/450 passed with 13 established platform-specific skips, zero failures; 5,442/5,443 and 5,423/5,443 commands respectively. The actual missed-command lists are disjoint, so exact combined command coverage is 5,443/5,443 (100%). PSScriptAnalyzer zero Error/Warning findings on 47 files and package verification passed on both runners. No thresholds or exclusions changed.
- Copilot review request on draft PR #3 returned a review-system comment reporting insufficient quota (2026-12-23T12:16:56Z); no substantive review or review threads. M4-5.4.3 remains open; do not mark it approved or repeat a request without evidence of renewed quota.
- M5-4: rebuilt the unsigned standalone preview from the verified launcher, all 21 modules and build-script blob hashes at the code commit above. It is byte-identical to the previous isolated deterministic build; `-Mode VerifyPackage` succeeded without network. SHA-256 `a94f6d58d594c04f120d423ffe5f15cad28cebd36dda1c52d13798ea408185a1`. Prepared for the operator's later combined M4/M5 tests, not a published release or a grant of execution authority.
- All eight candidate write contracts remain blocked; no source or target Azure calls, no changes to code or Azure permissions in this documentation checkpoint, no merge/release. Final independent review, authorized non-production live validation, native terminal rendering and release/license decision remain open.

## 2026-12-23 — M5-3 independent review remediation

- Base `dbbb2d14b544751ed8b8c0329cdc9b99af428770`. See [M5 plan](docs/plans/feature-m5-v1.md#m5-3--independent-review-remediation-2026-12-23) for dispositions of REV-001 through REV-017. The independent review input remains private; no operational evidence is published.
- Removed raw exception detail from launcher, inventory output/progress and plan/approval progress. Fixed codes and a fixed stale-inventory hint remain; synthetic failure canaries demonstrate no raw detail in normal or Debug console output. Added revision identity rejection cases and native Windows ACL explicit/inherited grant tests. Selection writes now pre-encode strict UTF-8 before truncating and flush the exclusive stream; existing digest checks remain. Power-loss crash atomicity is not established.
- Final network-isolated Linux suite: 453/453 tests passed, zero failures/skips; 5,444/5,445 measured commands (99.98%). Sole missed command is Windows-native administrator-role check. Catalog 9/9; PSScriptAnalyzer zero Error/Warning findings on 47 files; standalone `PACKAGE_VERIFIED` (unsigned preview build SHA-256 `f807d7e3cc4e90a9819fb84a41831b80f8a1d15d60799417f3cabfb6725d6488`). Current native matrix, exact combined coverage and Windows ACL tests pending CI. The prior preview hash is superseded by the corrected build, not a release.
- No Azure requests, no new write contracts, no change to P0, no merge or release. All eight candidates remain blocked. Provider conflict/side-effect qualification, real terminal rendering, cross-tenant/resource-scope expansion and owner decisions for signing/license remain open. The draft PR must retain its review and live acceptance gates.

## 2026-12-23 — M5-3.7 / M5-3.8 / M5-4

- Verified previous base `8623e93b29660825aaec70e285e60f6e20c319dc` [CI #34](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51402078674): Linux 453/453, Windows 440/453 with 13 established platform-specific skips; zero failures, disjoint missed-command lists establish 5,445/5,445 (100%) combined commands. Windows ACL tests passed.
- M5-3.7: independent differential review identified and reproduced an additional medium confidentiality issue in arbitrary ARM error codes, using only a synthetic HTTP handler. Fixed with centralized immutable exact-match diagnostic allowlist and fixed unknown/transport codes. Independent agent re-review confirmed no raw value escapes the tested boundary and no new P0 regression in the changed code; this is not GitHub Copilot approval. Expanded regression coverage of response, console/result and log canaries; no endpoint, verb, header, write contract or approval gates changed.
- M5-3.8: investigated crash-atomic local selection storage. Synthetic Linux rename experiment disproved pathname protection by an exclusive old-file handle. Preserve exclusive digest check and strict UTF-8 pre-encoding; tests cover competing writer refusal and truncated-selection rejection by TUI and planning. No crash-atomic, hard-link or arbitrary external writer guarantee; document operator safeguards and fresh capture/reselection instead of automatic repair. See [M5 plan](docs/plans/feature-m5-v1.md#m5-38--local-selection-crash-consistency-investigation).
- Final network-isolated Linux: 455/455 tests passed, zero failures/skips; 5,454/5,455 measured commands (99.98%), sole missed native Windows administrator-role check. Catalog 9/9; PSScriptAnalyzer 0 Error/Warning findings on 47 files. Current native CI/combined command coverage pending.
- M5-4: two isolated byte-identical standalone preview builds, `PACKAGE_VERIFIED`; independently verified archive digest and all 21 module bytes against Git index and manifest. SHA-256 `532d1c46a9dd9b79f7f76b5772e7a924fa5534b59791b3871c36d1238e119eaf`. Unsigned test preview only; do not confuse with release authorization.
- No Azure requests, new write contracts, real operational evidence, changes to permissions, merge or release. All eight candidates remain blocked. Remaining gates: current CI, operator-controlled safe provider qualification and native terminal rendering, Copilot quota, signing/license decisions and release authorization.

## 2026-12-24 — M4-6 throughput and operator-centered selection

- Base `6d70fae690a08de9eab0617aa1ae72a43e05ac15`. Added M4-6.1 through M4-6.6 to the [M4 plan](docs/plans/feature-m4-v1.md#m4-6--inventory-throughput-and-operator-centered-selection).
- M4-6.1: bounded independent singleton detail GET batches, 1–8 (default 1; private operator qualification pending). Single coordinator drains, validates and projects in request order. No concurrent JSON writers, no change in request scope or writes. Synthetic handler barrier verifies 8 in flight, mixed throttle/denial stops subsequent requests, no partial results. Synthetic benchmark: 24 GETs, simulated 40 ms latency, three runs per setting; median 1/4/8 concurrency 1172/312/157 ms. Not a whole-inventory or live service speedup estimate.
- M4-6.2: applied PowerShell Skills 0.4.0 powershell-tui guidance; incremental changed-row terminal output, full redraw on first frame or resize, column reserve, clearer shortcuts and human-readable write/target states, qualified ancestor labels. Native Windows terminal acceptance pending.
- M4-6.3–6.5 remain open: root-level API selection enforced by planner and approval, mandatory dependencies and optional access modeled separately, volatile-only user labels, explicit destination logger mapping. Do not hide gaps or treat unsupported children as optional. All eight previously blocked candidate contracts remain blocked. Release/current revision activation is not enabled. No Azure calls, real operational evidence, merge or release.
- Final network-isolated Linux regression: 459/459 passed, zero failures/skips, 5,536/5,537 measured commands (99.98%); only the Windows-native administrator-role check is missing. Catalog 9/9; PSScriptAnalyzer zero Error/Warning findings on 47 files; standalone PACKAGE_VERIFIED. Native matrix and exact combined coverage remain pending on the new commit. Existing static security command allowlist unchanged.

## 2026-12-24 — M4-6.3 API-root mandatory selection

- API root is the selection unit in the TUI and generated default selection. The planner expands observed physical descendants and reverse API/operation tag links; mandatory shared dependencies follow the existing dependency graph. A shared resource does not authorize selecting another API. A current-revision alias is evidence, not a second write.
- Existing selection envelope preserved. Legacy root-plus-child selections fold in TUI memory and are saved only when requested; isolated API-child selections require explicit reselection. Existing plans/approvals must be regenerated after selection changes. Missing, excluded, unresolved or unsupported mandatory items block approval; unsupported descendants remain visible in review, not as optional toggles.
- Source API child collection and tag association evidence must be complete. No new write contracts, release activation, Azure calls or permission changes. All eight candidates remain blocked.
- Conservative scope gate can block a selected API if a shared Tag also has links outside the selected closure. Service-wide inherited policy parity, target-specific logger mapping, optional access defaults and live snapshot drift/completeness are not established by this change. Keep these gates and limitations explicit for M4-6.5/M4-6.6; do not silently migrate unrelated APIs.
- PowerShell Skills 0.4.0 (powershell-tui), Superpowers 7.1.0, Trail of Bits, GitHub, Engineering Governance and Security Quality skills applied. Draft PR #3 remains unmerged; no release.
- Network-isolated Linux regression: 466/466 tests, zero failures/skips; 5,656/5,668 measured commands (99.79%). Eleven missed commands besides the native Windows administrator-role check remain open (defensive approval gates, non-API/missing-reference guards and successful interactive preview). Do not claim 100% combined coverage. Catalog 9/9, PSScriptAnalyzer zero Error/Warning findings on 47 files; standalone PACKAGE_VERIFIED.
- Independent read-only differential review found no new demonstrated fail-open or Rule 0/P0 regression; confirmed the shared-Tag conservative blockade and pre-existing inherited-policy/live-state limitations. No Copilot approval; no live validation. Retain the draft and M4-6.6 coverage and acceptance gates.


## 2026-12-24 — M4-6.4 private user selection labels

- Base `f356b29371d50dd09bd9c2d9f88e0a856573a713`: [CI run 51595744964](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51595744964) completed successfully. Exact combined coverage remains open.
- Operator explicitly authorized name and email persistence in the private inventory JSON, superseding the volatile-only proposal. User email, first name and last name are optional catalog metadata for both roles. Identity-provider identifiers, notes and passwords stay excluded. No extra GETs. TUI displays and filters by label or ID; identity binding, live preflight and P0 remain unchanged. Offline compatibility status excludes the new labels, while source metadata drift still checks values present in the snapshot.
- Inventory schema 2 is required; keep schema 1 files privately, recapture both roles into a fresh private directory and create new selection/plan/approval. Both diagnostic schemas remain unchanged. Synthetic tests exercise missing/blank labels, invalid/control values, private role-bound JSON, filter, ID-only selection and absence from diagnostics and progress. No runtime dependencies added.
- PowerShell Skills 0.4.0 (TUI, Pester and security) and Superpowers TDD/verification applied. No Azure calls, new write contracts, release or permission changes. M4-6.5/M4-6.6 remain open.
- Final network-isolated Linux regression: 470/470 tests passed, zero failures or skips; 5,674/5,686 measured commands (99.79%). All 18 additional measured commands covered; same 12 missed commands as M4-6.3. Catalog 9/9, PSScriptAnalyzer 0 Error/Warning findings on 47 files, standalone PACKAGE_VERIFIED. The original pure-catalog structural test caught an unnecessary member invocation; corrected implementation without changing that guard. Native matrix, exact combined coverage, Copilot and private operator validation remain pending.

## 2026-12-24 — M4-6.5 & M4-6.6 offline completion

- Base `aee59ab`. Implemented M4-6.5 optional access separation (`OptionalAccessTypes` excluded by default from `Export-ApimDefaultSelection` and unfiltered `Select-ApimTuiEligible`, exposed via `-IncludeOptionalAccess` and explicit TUI access-type filtering, `Optional access` badge in `Select-Tui`, and `OptionalAccess` count in `Get-ApimSelectionReview` / `Get-ApimTuiPreview`), target-specific `Logger` mapping hard-block (`TARGET_LOGGER_MAPPING_REQUIRED` for `Logger`, `ApiDiagnostic`, `ServiceDiagnostic`, and `Logger`-dependent items), and `ApiRelease` history separation (`ReleaseHistoryCount` / `ReleaseHistory` tracked as inventory evidence without `OutsideClosure` blocking, while direct `ApiRelease` selection is blocked with `RELEASE_ACTIVATION_EXCLUDED` and non-current `ApiRevision` continues to block).
- Closed all remaining Windows-reachable uncovered commands (`Plan-Approval.psm1`, `Plan-Migration-APIm.psm1`, `Resource-Identity.psm1`, `Select-Tui.psm1`) with synthetic tests.
- Windows offline verification (PowerShell 7.7.1): `Test-ResourceCatalog.ps1` `9/9` passed; `PSScriptAnalyzer 1.25.0` `0` Error/Warning findings across `47` files; standalone `Build-Distribution.ps1` + `-Mode VerifyPackage` returned `PACKAGE_VERIFIED` (`EXIT=0`); Pester `6.3.0` `462/475` passed (`0` failed, `13` established Linux-only skips), `5,713/5,733` commands (`99.65%`), with **zero** Windows-reachable missed commands (all 20 missed commands are the Linux-only `Azure-Authentication` and `Private-Storage` branches).
- No Azure calls, no new write contracts (all 8 M4-4 candidates remain disabled), no merge or release. Remaining gates: Linux CI matrix run to confirm 100% combined cross-platform command coverage, independent Copilot review (subject to quota), and private operator live acceptance (M5-2).

## 2026-12-24 — M4-6.7 guided 7-step TUI wizard & Product bundle ownership

- Enhanced `-Mode Select` (`Select-TuiModel.psm1`, `Select-Tui.psm1`) into a 7-step topological wizard (`1. APIs -> 2. Products -> 3. Subscriptions -> 4. Groups -> 5. Users -> 6. NamedValues -> 7. Review`) with reactive dependency propagation, fixed-dependency locking (`[F]`), target reuse/conflict detection, `Why:` reason inspector, and `NO_COLOR`/`TERM=dumb`-safe ANSI styling.
- Added `Get-ApimProductBundleIndex` in `Resource-Identity.psm1` and expanded selected `Product` roots in `Plan-Migration-APIm.psm1` (`Get-DependencyReview`) so owned `ProductPolicy`, `ProductApiLink`, `ProductGroupLink`, and `TagProductLink` resources are included automatically without breaking isolated physical-link review.
- Windows offline verification (PowerShell 7.7.1): `Test-ResourceCatalog.ps1` `9/9` passed; `PSScriptAnalyzer 1.25.0` `0` Error/Warning findings across `47` files; standalone `Build-Distribution.ps1` + `-Mode VerifyPackage` returned `PACKAGE_VERIFIED` (`EXIT=0`); Pester `6.3.0` `465/478` passed (`0` failed, `13` established Linux-only skips), `6,626/6,646` commands (`99.70%`), with **zero** Windows-reachable missed commands (all 20 missed commands are the Linux-only `Azure-Authentication` and `Private-Storage` branches).
- No Azure calls, no new write contracts (all 8 M4-4 candidates remain disabled), no merge or release. Remaining gates: Linux CI matrix run for exact combined 100% command coverage, independent Copilot review (subject to quota), and private operator live acceptance (M5-2).
