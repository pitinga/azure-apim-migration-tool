> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Architecture overview — proposed implementation

Product direction accepted; exact internal interfaces, module boundaries, CLI flags and packaging details below remain subject to implementation review. M1-5 provides the resource catalog. M1-6 adds [read-only configuration](../specifications/configuration-v1.md) and offline tests. M1-7 adds [GET-only transport](../specifications/inventory-transport-v1.md) with explicit subscription selection. M1-9 adds [service inventory projections](../specifications/inventory-projections-v1.md). M1-10 adds [child discovery and private relationship graphs](../specifications/inventory-relationships-v1.md). M1-11 adds [offline capability assessment](../specifications/capabilities-v1.md). M1-12 adds [private versioned output](../specifications/inventory-output-v1.md). M1-14 adds the [offline-tested standalone build](../../scripts/README.md). [M2 selection review](../plans/feature-selection-v1.md) consumes verified inventory snapshots without Azure access. Selection-Scope reviews physical descendants, observed associations, effective policy evidence and access risks independently of the selection closure. Every review is blocked.

## Distribution and source layout
```text
src/
  Azure-APIm-Migration-Tool.ps1
  modules/
    Configuration.psm1
    Azure-Authentication.psm1
    Arm-Client.psm1
    Resource-Catalog.psm1
    Dependency-Resolver.psm1
    Logging.psm1
    Anonymization.psm1
    Inventory-APIm.psm1
    Plan-Migration-APIm.psm1
    Execute-Migration-APIm.psm1
    Validate-Migration-APIm.psm1
scripts/
  Build-Distribution.ps1
tests/
  ...
```
The build reads 15 explicitly named regular Git index blobs and the launcher template. It copies the private storage access checks from the parsed storage module into the bootstrap. ZIP entries use fixed order, attributes and timestamps. Reproducibility was checked with identical input on the same runtime and platform. The archive digest is checked before opening the ZIP. Each entry must match its manifest position exactly, have zero external attributes and contain between one byte and one MiB. Each module is hashed in memory and checked again on disk before import. Explicit module dependencies load from the extracted directory. Cleanup only targets the files created by this invocation and a nonrecursive directory removal. A trusted host and temporary directory ancestry are required. Forced termination or unexpected files can leave a private temporary directory behind.

The source launcher is maintained separately from the generated standalone release asset of the same basename. Do not check in generated payloads by default. The build must take only explicit tracked public-safe source paths; no operational files, environment dumps or local untracked files. The build uses a deterministic ZIP encoded in Base64 with an embedded file manifest and SHA-256 hashes. Normalize entry ordering and metadata and verify output equivalence. The launcher extracts to an exclusive, access-restricted local temporary directory, verifies the manifest, rejects unexpected entries, absolute paths, traversal, links, duplicates, excessive sizes and corrupted content, imports via explicit absolute paths in dependency order, and cleans up only its own temporary directory in finally. Fail before Azure access on packaging errors. No runtime code downloads, execution-policy bypass, automatic prerequisite install or privilege elevation. Validate PowerShell/Azure CLI prerequisites. A package hash inside the launcher is not proof of authenticity; publish independently verifiable release integrity metadata and assess signing before release.

## Responsibilities and dependencies
| Module | Responsibility |
|---|---|
| Configuration | Central defaults, shared constants, validated effective configuration, version/schema IDs, retry/limit policy and shared status/error/event codes |
| Azure-Authentication | Explicit subscription context, token acquisition, no global account change |
| Arm-Client | Authorized HTTP transport, deny-by-default operation/scope/payload and non-destructive semantics gate, pagination, bounded retries, sanitized error classification |
| Resource-Catalog | Single source for resource types, endpoint templates, per-operation API versions, capabilities and projection rules |
| Dependency-Resolver | Typed edges, dependency resolution and graph validation |
| Logging | Typed events, private local log sink and safe projection orchestration; no Azure logic |
| Anonymization | Pure allowlisted projection, alias assignment and validation for AI diagnostics |
| Inventory-APIm | Read-only inventory and collection outcomes |
| Plan-Migration-APIm | Selection, compatibility, conflict and dependency plan |
| Execute-Migration-APIm | Approved strictly additive target-only operations through the P0 gate; transient credential handling |
| Validate-Migration-APIm | Static and separately authorized runtime verification |

The launcher composes dependencies and resolves CLI defaults once. Lower layers must not import higher-level phase modules; no circular dependencies or import-time I/O. Expose only intentional Verb-Noun functions; validate inputs and return structured objects. Inject narrow dependencies (configuration, transport, event sink) explicitly rather than using a mutable global service locator. Keep credentials separate from general configuration. Shared defaults are defined once in Configuration; resource-specific values belong to Resource-Catalog; packaging bootstrap constants needed before import are generated from their canonical source rather than manually duplicated. Use immutable values or defensive copies at boundaries. Local algorithm-specific literals need not be centralized. Apply DRY, SRP, SOLID where useful, small functions, descriptive names, explicit error handling, and mockable side effects; no speculative module proliferation. Modules listed are candidate boundaries; implement only those needed at each milestone.

## P0 — Non-destructive execution boundary
**ZERO DELETIONS, INCLUDING INDIRECT REMOVAL OF DATA AND RELATIONSHIPS, IN EITHER APIM. NO EXCEPTIONS.** The [security policy](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification) is the canonical acceptance contract. Source is read-only. Target is create-only or reuse of verified equivalent resources, with enforceable concurrency protection. Target writes require explicit approved plan plus preventive allowlist of exact contract/scope/payload and non-destructive side effects; fail closed on unknowns. Neither credentials nor dry runs bypass the gate. On failure retain all Azure resources, stop additional writes and report; no cleanup or destructive rollback.

[M1-5.11](../plans/architecture-apiops-cli-v1.md) rejected APIOps CLI 1.0.5 for both execution and inventory. Keep M1 GET-only via ARM. No existing API may be reimported via OpenAPI because unmatched operations can be removed. Any CLI/SDK/subprocess used must be independently constrained before Azure requests are sent, with no unmediated credential or write path. APIOps CLI publish is currently blocked for all Azure writes: its documented product-creation cleanup conflicts with P0 ([PR #310](https://github.com/Azure/apiops-cli/pull/310)). Even an extract/read-only candidate must be reviewed against M1 GET-only, private-output and secret-handling requirements. If a candidate cannot be forced to comply, use only verified safe direct operations or mark the resource unsupported. No second full engine is assumed.

## Access prerequisites
The executing identity must already have complete APIM configuration read access on the source and complete APIM configuration read/write access on the destination for all resources in scope, including the documented secret-reading actions needed during authorized migration and verification. Ordinary read permissions alone may not cover these actions. Provisioning, assigning, repairing or elevating Azure permissions (RBAC, roles, identities or external access policies) is strictly outside scope. The operator is responsible for establishing access beforehand; the tool handles authorization failures explicitly, does not retry permanent permission denials, and blocks affected operations without modifying permissions. Available write privileges never authorize source changes, target overwrites/deletions or unapproved writes.

Inventory uses GET only on both instances, regardless of available write or secret-reading permissions. This prerequisite does not require Owner or permission-administration privileges, and is not a claim that a particular built-in role covers every resource. External prerequisites must be established by the operator separately. No permission-discovery or remediation engine is planned; actual access failures are classified in the normal transport error handling.

## Entry point
Proposed single CLI with explicit Inventory, Plan, Execute and Validate modes (exact parameter sets pending). No implicit migration or target write. Execution requires explicit plan approval and drift checks. Inventory and Plan remain read-only. Local output directory must be private, outside Git, with validated path and permissions. See M1 plan.

## Two parallel local logging streams

M1-8 implements the [local event contract](../specifications/diagnostics-v1.md) for both sinks. M1-9 integrates inventory start, collection and finish events.
Emit one structured event from business logic, then independently project it into two sinks; parallel means two simultaneous outputs, not a requirement for threads. Neither sink writes secrets or raw payloads. Private operational log can retain authorized identifiers and detailed structured context; still redact credentials and suppress raw exceptions, headers, payloads, policies, named-value contents and command lines. Keep operational inventory and reports separate. Accepted formats: `migration-private.log` (human-readable text with fixed message templates and escaped/sanitized fields) and `migration-ai.jsonl` (UTF-8, one schema-validated JSON object per line, strict typed field allowlists). Both are rendered from the same typed event pipeline, never by parsing or redacting the private text log after the fact. Both remain outside Git, with restrictive permissions. No automatic transmission, telemetry, cloud sync or CI artifact upload. Never package logs.

AI diagnostics use an explicit per-event allowlist of bounded typed fields: event/schema version, phase, approved operation category, resource category, run-local random alias, coarse result/error classification, retry count and optional coarse duration/count buckets only when useful and approved. No free-text errors, unknown fields, raw request/response, URLs, IPs, domains, real names, tenant/subscription/ARM IDs, emails, users, timestamps, paths, file names from the environment, credential material, policy text or configuration values. Use fixed diagnostic codes and generic templates, never regex replacement alone. Unknown fields/events are dropped or the AI export is marked invalid and blocked; do not fall back to private content.

Assign opaque random per-run aliases in memory, consistently for the same canonical resource identity and references within that run; no reversible identifier or unsalted hash of low-entropy names. Do not persist the alias mapping or export keys. Omit or coarsen relationship detail, precise counts and timing by default to limit fingerprinting; only diagnostic relationships needed for troubleshooting may appear after review. Distinguish aliases by resource type and instance role where permitted. Cross-run linkage is not enabled by default. This is pseudonymization plus minimization, not a guarantee of irreversible anonymity. Even derived logs are real operational evidence and forbidden in all public GitHub surfaces. Before any manual AI sharing, validate the output schema, review residual inference risk, and obtain applicable organizational authorization for the destination; share only the approved AI log, never the private log or mapping. No external AI service integration is required.

If anonymization fails, fail closed on the AI sink, mark export invalid and do not share it; report generic failure locally without sensitive values. If required private audit logging fails during execution, stop further target writes safely. Test log handling with independent synthetic canaries including nested secrets, arbitrary errors, Unicode, encoded identifiers, alias collisions, malformed events, unknown fields, file path escapes, output failures, and correlation consistency. Tests must assert no forbidden values in either inappropriate sink, no alias mapping persisted and no network or public publication.

## Acceptance gates
P0 is release-blocking: synthetic adversarial guard, concurrency, partial-failure/retry, and before/after state-preservation tests are mandatory before any Azure write mode is enabled. See security policy. Source module import and generated package must exhibit equivalent behavior with synthetic mocks; check deterministic packaging, integrity failures, malicious archive entries, path safety, cleanup and offline execution excluding authorized ARM calls. Test independent modules with Pester and static analysis with a pinned supported PSScriptAnalyzer version after verification. Verify no duplicated shared defaults or hidden dependencies. PowerShell 7.6 LTS, Pester 6.3.0 and PSScriptAnalyzer 1.25.0 are selected and verified for the catalog. Catalog native and Pester checks passed; analyzer reported no findings. Remaining runtime/dependency versions and CI strategy are pending. [M1-13](../plans/inventory-security-review-v1.md) records the source review and synthetic coverage. M1-14 [offline package tests](../../tests/README.md) cover Linux. Signing and release qualification remain pending. See the [catalog contract](../specifications/resource-catalog-v1.md).
