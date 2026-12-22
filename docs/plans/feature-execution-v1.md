---
goal: "Design and qualify a strictly additive, P0-guarded M3 execution POC (Developer Classic to Standard v2)"
version: "1.2"
date_created: "2026-12-17"
last_updated: "2026-12-17"
owner: "contributor"
status: In progress
tags: [execution, security, p0, m3, poc]
---

> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M3 — Controlled Generic Execution POC (Developer Classic to Standard v2)

## 1. Requirements & Global Constraints

### Core Requirements
- **SEC-001 (RULE 1 — P0 / ZERO AZURE DELETIONS)**: Never delete, remove, purge, replace, overwrite, unlink, or cause the loss of any Azure resource, APIM configuration, data, or relationship in either instance, including service-generated resources and associations. No override, force flag, cleanup, or destructive rollback.
- **SEC-002 (Fail-closed preventive gate)**: No Azure write mode may be enabled until an independently enforced deny-by-default pre-execution boundary and synthetic adversarial test suite satisfy [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification).
- **SEC-003 (Source read-only & secret safety)**: Source remains strictly read-only. Secret retrieval is limited to explicitly allowlisted documented read-only POST actions (`listSecrets` for selected subscriptions; `listValue` for eligible APIM-stored Named Values) only during authorized execution or verification, kept transiently in memory, never logged, persisted, printed, or passed via CLI arguments.
- **SEC-004 (No permission or infrastructure mutation)**: The tool never creates, assigns, alters, or elevates Azure RBAC, Managed Identities, Key Vault policies, networking, DNS, or developer portal settings. Permanent authorization failures (`401`/`403`) block affected operations without retry.
- **REQ-001 (M3 POC resource slice)**: Support a minimal linked generic slice (11 resource types) for Developer Classic to Standard v2: `NamedValue` (plain and APIM-stored secret; Key Vault-backed excluded/blocked in M3), `User`, custom `Group` (built-in groups `administrators`/`developers`/`guests` never created), `GroupMember`, `Api`, `Operation`, `ApiPolicy`, `Product`, `ProductApiLink`, `ProductGroupLink`, and `Subscription` (preserving both primary and secondary keys; built-in `/subscriptions/master` and all-access subscriptions excluded by default).
- **REQ-002 (Strict ordering & exposure safety)**: Create dependencies before dependents and stage policies/access controls before exposing APIs or activating subscriptions.
- **REQ-003 (Idempotency, fail-stop & non-destructive recovery)**: Re-running against an already-migrated target must never overwrite or delete; on failure, audit-log error, or uncertain HTTP/LRO effect, stop further writes immediately, retain all created and pre-existing resources, and report safely. **Rollback policy**: no destructive rollback is ever permitted; recovery is strictly forward-only via fresh inventory, re-planning, and idempotent resumption after operator review.
- **CON-001 (Authorization & privacy)**: Live POC execution requires separate explicit operator authorization on dedicated non-production test instances; all live inventories, plans, approvals, logs, and evidence remain strictly outside Git (Rule 0).

### Global Engineering Constraints
- **GLB-001 (Toolchain baseline)**: PowerShell 7.6 LTS (`#Requires -Version 7.6`, `Set-StrictMode -Version Latest`), Pester `6.3.0`, PSScriptAnalyzer `1.25.0` (zero findings), and APIM ARM REST baseline `2024-05-01` (or pinned verified stable per-operation version in `Resource-Catalog.psm1`).
- **GLB-002 (Single HTTP & subprocess dispatch invariant)**: `tests/Security-Boundary.Tests.ps1` AST checks must continue to pin `Arm-Client.psm1` as the **sole** outbound HTTP dispatch site (`HttpClient.SendAsync`) and `Azure-Authentication.psm1` as the **sole** token subprocess (`$process.Start()`). No `DeleteAsync`, `PatchAsync`, `PostAsync`, `PutAsync`, or unmediated CLI/SDK write paths anywhere in `src/modules/`.
- **GLB-003 (Architecture & module hygiene)**: Shared defaults/constants/codes live in `Configuration.psm1`; REST contracts live in `Resource-Catalog.psm1`; no circular dependencies, no import-time I/O, explicit Verb-Noun exports, immutable/read-only config collections, and 100% module command coverage (`tests/Invoke-Coverage.ps1`).
- **GLB-004 (Deterministic single-file distribution)**: `scripts/Build-Distribution.ps1` packages only explicitly allowlisted Git index blobs; source modules and extracted standalone package must achieve E2E parity and pass `VerifyPackage`.

## 2. Trust Boundaries & Review Focus

### Trust Boundaries
1. **Local Private Directory (`Private-Storage.psm1`)**: Owner-restricted ACLs, no symlinks/reparse points, bounded byte snapshots, non-replacing atomic moves (`[IO.File]::Move(..., $false)`). Protects `source.json`, `target.json`, `selection.json`, `plan.json`, `approval.json` / `execution-approval.json`, `migration-private.log`, and `migration-ai.jsonl`.
2. **In-Memory Secret Boundary**: Bearer tokens (`[securestring]`), source `primaryKey`/`secondaryKey`, and secret `NamedValue` values live strictly in memory for the minimum duration needed; never persisted, printed, or emitted to exceptions/warnings/logs.
3. **Outbound ARM HTTP Boundary (`Arm-Client.psm1`)**: Deny-by-default pre-execution guard validating role (`Source`/`Target`), catalog operation ID, HTTP verb, ARM authority (`https://management.azure.com`), disabled redirects/cookies, exact `api-version`, target service ARM prefix, mandatory create-only precondition (`If-None-Match: *` where supported), payload allowlist, and binding to a verified approved plan item.

### Review Focus (Mandatory Edge Cases & Failure Modes)
Each high-risk failure mode below MUST have dedicated synthetic tests in its owning stage:
1. **Endpoint-specific `If-None-Match: *` & overwrite semantics (M3-1, M3-2, M3-3)**: Verify per M3 resource type whether APIM `2024-05-01` enforces `If-None-Match: *` on `PUT` (especially link endpoints `ProductApiLink`, `ProductGroupLink`, `GroupMember` and singleton `ApiPolicy`). Block any endpoint whose non-overwrite guarantee cannot be established and enforced.
2. **Service-generated side effects on Product / API creation (M3-1, M3-3, M3-6)**: Creating a `Product` in APIM can auto-create built-in group associations (e.g., `administrators`) or subscriptions. Assert these are **preserved**, never deleted/unlinked, and do not cause false-positive failures during validation or idempotent reruns.
3. **Uncertain HTTP / LRO (`202 Accepted`) outcomes & retry safety (M3-2, M3-3, M3-5)**: A timeout or `504` after a `PUT` may mean the target resource was actually created; retrying with `If-None-Match: *` returning `412 Precondition Failed` (or `409 Conflict`) must **never** overwrite, delete, or silently assume equivalence — it must fail-stop and require operator review.
4. **Secret canary leakage across all streams (M3-3, M3-5, M3-6)**: Inject synthetic secret canaries into `listSecrets`, `listValue`, and simulated HTTP/runtime exceptions; assert zero occurrences in `migration-private.log`, `migration-ai.jsonl`, stdout, stderr, warning streams, and execution/validation reports.
5. **Approval bypass, TOCTOU & live target drift (M3-2, M3-3, M3-4)**: Reject `APPROVE_REVIEW_ONLY` in `-Mode Execute`, tampered `plan.json`/`selection.json`/inventory bytes, expired freshness window, live target drift detected at preflight (new target conflict or SKU mismatch), and direct invocation of write helpers without a verified approval context.
6. **Audit-log sink failure mid-execution (M3-3, M3-5)**: Simulate private audit-log write/flush failure before or between target writes; assert execution stops immediately without dispatching the next target write and retains all created resources.

## 3. Implementation Steps

| Stage | Acceptance | State |
| --- | --- | --- |
| M3-1 | Verify official APIM `2024-05-01` create-only REST contracts, secret-read actions, LRO/precondition behavior and side-effect audit for all 11 M3 resource types; author `docs/specifications/execution-p0-gate-v1.md` and extend `Resource-Catalog.psm1` | Complete offline |
| M3-2 | Implement deny-by-default P0 pre-execution transport guard in `Arm-Client.psm1` (preserving single AST-pinned `SendAsync` site) blocking all forbidden verbs, actions, scopes, overwrites, redirects and unmediated paths | Complete offline |
| M3-3 | Pass synthetic adversarial P0 zero-deletion test suite (`tests/P0-ZeroDeletion.Tests.ps1`) with HTTP request recording, in-memory APIM state model, AST boundary checks, 100% module coverage and zero analyzer findings | Complete offline |
| M3-4 | Add explicit execution-approval contract (distinct from `APPROVE_REVIEW_ONLY`) in `Plan-Approval.psm1`/`Configuration.psm1` and live read-only preflight drift revalidation before any target write | Complete offline |
| M3-5 | Implement `Execute-Migration-APIm.psm1` for the M3 POC slice with strict dependency ordering, ARM ID remapping, in-memory secret transfer, audit-log fail-stop and safe partial-failure handling | Complete offline |
| M3-6 | Implement `Validate-Migration-APIm.psm1` for static post-migration comparison, secret-safe key equality verification (boolean only) and opt-in runtime check contract | Complete offline |
| M3-7 | Integrate M3 modules into `src/Azure-APIm-Migration-Tool.ps1` and `scripts/Build-Distribution.ps1`, pass offline E2E parity/coverage/lint/AST gates and complete GitHub Copilot code review triage | Offline gates complete; cross-model & Copilot review pending |
| M3-8 | Operator-authorized live generic POC (Developer Classic to Standard v2) verifying linked slice, both subscription keys, negative auth, idempotent rerun and zero deletions (private evidence only) | Planned |

### Stage Details, Interfaces & Verification

#### M3-1 — P0 write-contract catalog & side-effect audit
- **GOAL-001**: Produce [docs/specifications/execution-p0-gate-v1.md](../specifications/execution-p0-gate-v1.md) and extend `src/modules/Resource-Catalog.psm1` so every M3 write and secret-read operation has a pinned, official-doc-verified ARM REST contract: HTTP method, relative URI template, `api-version` (`2024-05-01` or pinned verified version), create-only precondition (`If-None-Match: *` or verified link-only idempotent semantics), LRO expectation (`200`/`201`/`202`), explicit payload property allowlist, ARM ID remap rules (`scope`, `ownerId`), and documented provider side effects.
- **Explicit M3-1 verification checklist**:
  - Verify official Microsoft Learn REST API docs (`2024-05-01`) for all 11 M3 write endpoints plus `POST .../listSecrets` and `POST .../listValue`.
  - Document APIM provider side effects: Product creation auto-generating built-in group associations/subscriptions (must be preserved, never cleaned up); OpenAPI import/reimport permanently forbidden on existing APIs; built-in groups and `/subscriptions/master` excluded from creation; Key Vault-backed Named Values marked `BLOCKED` in M3.
  - Any M3 resource whose create-only non-overwrite contract cannot be established and enforced must be marked `BLOCKED` in the catalog until verified.
- **Interfaces**:
  - Produces: Read-only `WriteContracts` and `SecretReadContracts` sections in `Get-ApimResourceCatalog` (`Resource-Catalog.psm1`), plus execution status/error/event codes in `Configuration.psm1`.
- **Verification**: `tests/Test-ResourceCatalog.ps1`, `tests/Resource-Catalog.Tests.ps1`, `tests/Configuration.Tests.ps1`, `tests/Invoke-Coverage.ps1` (100%), PSScriptAnalyzer (0 findings).

#### M3-2 — Independent P0 pre-execution transport guard
- **GOAL-002**: Centralize all outbound ARM HTTP calls in `src/modules/Arm-Client.psm1` behind a single fail-closed gate invoked immediately before the sole `HttpClient.SendAsync` call.
- **Guard rules**:
  - `Source` role: allows only `GET` and explicitly allowlisted read-only secret actions (`listSecrets`, `listValue`) when executing an approved execution/validation context.
  - `Target` role: allows only catalog-approved create-only operations bound to a verified approved plan item, with mandatory create-only precondition header (`If-None-Match: *` where required by contract), strict ARM authority (`https://management.azure.com`), disabled redirects/cookies, exact `api-version`, exact target service ARM prefix, and allowlisted payload fields only.
  - Unconditionally rejects `DELETE`, `PATCH`, arbitrary `POST` (including `regeneratePrimaryKey` / `regenerateSecondaryKey`), unapproved paths/segments, force/override flags, and any CLI/subprocess write path.
  - Bounded retry policy: never blind-retry a write on uncertain network/5xx failure without surfacing `412`/`409` or uncertain state as fail-stop; never retry permanent `401`/`403`.
- **Interfaces**:
  - Consumes: `Get-ApimResourceCatalog`, `Get-ApimConfiguration`, `Resource-Identity.psm1`, `Azure-Authentication.psm1`.
  - Produces: Guarded `Invoke-ApimSecretRead` and `Invoke-ApimTargetCreate` (exact names finalized in `execution-p0-gate-v1.md`) in `Arm-Client.psm1`; updated AST pin in `tests/Security-Boundary.Tests.ps1` proving single `SendAsync` dispatch and zero forbidden HTTP/subprocess methods.
- **Verification**: `tests/Arm-Client.Tests.ps1`, `tests/Security-Boundary.Tests.ps1`, `tests/Invoke-Coverage.ps1` (100%), PSScriptAnalyzer (0 findings).

#### M3-3 — P0 synthetic adversarial qualification gate
- **GOAL-003**: Satisfy the mandatory pre-write qualification gate in [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification) via `tests/P0-ZeroDeletion.Tests.ps1` using a synthetic HTTP request recorder and an in-memory APIM state model.
- **Adversarial scenarios required**:
  - Direct `DELETE`, `PATCH`, `regeneratePrimaryKey`/`regenerateSecondaryKey`, and unallowlisted `POST` actions.
  - Implicit cleanup attempts on product creation (service-generated subscriptions and `administrators` group associations must remain intact).
  - Collection replacement, unlink, OpenAPI reimport, and unapproved payload field injection.
  - Concurrent target creation (`412 Precondition Failed` / `409 Conflict`), timeout/5xx uncertain write outcomes, transient retries, partial failures, and safe resumption.
  - Audit-log write failure before/during target write, secret canary leakage checks, and attempted bypass via direct invocation, alternate flags, or cross-service ARM paths.
- **Exit gate**: Zero forbidden calls dispatched; zero loss, overwrite, or unauthorized mutation of pre-existing or service-generated state; 100% module coverage; zero analyzer findings. **No write execution code (M3-5) may be enabled until M3-3 passes.**

#### M3-4 — Execution approval & preflight drift revalidation
- **GOAL-004**: Keep M2's `APPROVE_REVIEW_ONLY` strictly non-executable. Introduce a distinct, explicit execution approval contract (e.g., `decision: "APPROVE_EXECUTION_ADDITIVE_ONLY"` in a dedicated local file or schema-versioned approval contract finalized in `execution-p0-gate-v1.md`) bound to the exact `plan.json` SHA-256, short local freshness window, and explicit non-default `-Mode Execute` invocation.
- **Live read-only preflight**: Before the first target write, run a read-only (`GET`-only) preflight check against live source and target to confirm service identities, SKU capabilities, zero drift on selected source items, absence of new target conflicts (or verified equivalence where permitted), and zero unresolved blockers; fail closed on any discrepancy.
- **Interfaces**:
  - Consumes: `Plan-Approval.psm1`, `Plan-Migration-APIm.psm1`, `Inventory-APIm.psm1`, `Arm-Client.psm1`.
  - Produces: `Test-ApimExecutionApproval` and `Invoke-ApimExecutionPreflight` (exact names finalized in `execution-p0-gate-v1.md`) returning a verified in-memory execution context (never serialized as a reusable token).
- **Verification**: `tests/Plan-Approval.Tests.ps1` (negative tests proving `APPROVE_REVIEW_ONLY` is rejected for execution, digest/selection/inventory tampering, stale window, and live drift fail-closed).

#### M3-5 — `Execute-Migration-APIm.psm1` (M3 POC slice)
- **GOAL-005**: Execute approved M3 slice creations in dependency-safe, exposure-safe order:
  1. `NamedValue` (plain and APIM-stored secret via in-memory `listValue`)
  2. `User` and custom `Group`
  3. `GroupMember`
  4. `Api` and `Operation`
  5. `ApiPolicy` (staged before product exposure)
  6. `Product`, `ProductGroupLink`, `ProductApiLink` (preserving any service-generated associations)
  7. `Subscription` last (via in-memory `listSecrets`, remapping `scope` and `ownerId` to target ARM IDs, preserving both `primaryKey` and `secondaryKey`)
- **Fail-stop & audit invariants**:
  - Require healthy dual logging (`migration-private.log` + minimized `migration-ai.jsonl`) before each target write; if required private audit logging fails, stop further writes immediately.
  - On any HTTP failure, `412`/`409` conflict, LRO failure, or uncertain outcome, stop further writes immediately, retain all created and pre-existing resources (never delete/rollback), and emit a sanitized aggregate status + private execution summary.
- **Interfaces**:
  - Consumes: Verified execution context from M3-4, `Arm-Client.psm1`, `Resource-Catalog.psm1`, `Logging.psm1`, `Configuration.psm1`.
  - Produces: `Invoke-ApimMigrationExecution` in `src/modules/Execute-Migration-APIm.psm1`.
- **Verification**: `tests/Execute-Migration.Tests.ps1` covering full M3 slice ordering, ARM ID remapping, secret canary hygiene, LRO `202` handling, partial-failure fail-stop, idempotent rerun, and audit-log failure stop.

#### M3-6 — `Validate-Migration-APIm.psm1`
- **GOAL-006**: Perform read-only post-migration comparison of source and target metadata, hierarchy, relationships, and policies for the migrated M3 slice; verify primary and secondary subscription key equality transiently in memory (boolean match/mismatch outcome only, zero secret output or persistence).
- Keep runtime data-plane checks (positive and negative authorization against gateway URLs) separate and explicitly opt-in, never automatic.
- **Interfaces**:
  - Consumes: `Arm-Client.psm1`, `Resource-Catalog.psm1`, `Logging.psm1`, `Configuration.psm1`.
  - Produces: `Invoke-ApimMigrationValidation` in `src/modules/Validate-Migration-APIm.psm1`.
- **Verification**: `tests/Validate-Migration.Tests.ps1` covering match, drift/mismatch, missing target resource, key-equality boolean-only output (secret canary assertions), and opt-in runtime check isolation.

#### M3-7 — Standalone packaging, offline E2E parity & Copilot review
- **GOAL-007**: Wire `-Mode Execute` and `-Mode Validate` into `src/Azure-APIm-Migration-Tool.ps1`, add `Execute-Migration-APIm` and `Validate-Migration-APIm` to `scripts/Build-Distribution.ps1` allowlist, update `tests/Security-Boundary.Tests.ps1` module count and AST assertions, and verify:
  - Deterministic standalone packaging and `VerifyPackage` (`PACKAGE_VERIFIED`).
  - 100% module command coverage (`tests/Invoke-Coverage.ps1`), zero skipped/failed Pester tests, `tests/Test-ResourceCatalog.ps1`, and PSScriptAnalyzer `1.25.0` zero findings across all files.
  - Synthetic offline E2E parity between source modules and extracted standalone package.
  - GitHub Copilot code review on the M3 PR head: record reviewed commit/findings, triage and fix actionable findings, and rerun all offline gates before authorizing M3-8.

#### M3-8 — Controlled generic live POC (Developer Classic → Standard v2)
- **GOAL-008**: On operator-authorized dedicated non-production test instances only (never production, never CI):
  - Run `Inventory` → `AnalyzeSelection` → `CreatePlan` → manual execution approval → `Execute` → `Validate` for the minimal M3 slice.
  - Verify both primary and secondary subscription keys, positive and negative runtime authorization, idempotent rerun (no overwrites/deletions), and zero deletions in either instance (including service-generated resources).
  - Keep all operational inventories, plans, approvals, logs, and evidence strictly outside Git (Rule 0); record only generic pass/fail and compatibility matrix updates in public docs.

## 4. Alternatives

- **ALT-001 — Third-party execution engine (APIOps CLI 1.0.5)**: Rejected in [M1-5.11](architecture-apiops-cli-v1.md) due to Rule 1 conflict (implicit cleanup on product creation and unmediated write path). Direct guarded ARM REST execution in PowerShell 7 remains the only qualified approach.
- **ALT-002 — Reusing `APPROVE_REVIEW_ONLY` for execution**: Rejected to prevent accidental execution of a review-only acknowledgement; execution requires a separate explicit decision vocabulary and live read-only preflight drift checks.
- **ALT-003 — Destructive rollback on partial failure**: Permanently rejected under Rule 1 (P0 Zero Azure Deletions). Partial failures stop forward progress and preserve all state for operator review and idempotent resumption.

## 5. Dependencies

- **DEP-001**: Merged M1+M2 baseline on `main` (`dd6ea47`), including verified offline inventory, selection, scope, compatibility, review-only approval, AST security-boundary tests, and standalone packaging.
- **DEP-002**: Official Azure APIM REST API documentation (`2024-05-01` or pinned verified stable version per operation) confirming create-only `If-None-Match: *`, LRO, and side-effect semantics for every M3 resource type before M3-1 completion.
- **DEP-003**: Dedicated non-production Developer Classic and Standard v2 test instances with operator-provisioned read (source), secret-read (`listSecrets`/`listValue`), and read/write (target) permissions are required **only** for M3-8 (never for M3-1 through M3-7 or public CI).

## 6. Planned Files

- **FILE-001**: `docs/plans/feature-execution-v1.md` — this M3 implementation plan.
- **FILE-002**: `docs/specifications/execution-p0-gate-v1.md` — P0 write-contract, execution-approval, and pre-execution guard specification (M3-1/M3-2/M3-4).
- **FILE-003**: `src/modules/Resource-Catalog.psm1` — versioned M3 create-only write contracts and allowlisted secret-read actions (M3-1).
- **FILE-004**: `src/modules/Configuration.psm1` — execution status/error/event codes and execution-approval vocabulary (M3-1/M3-4).
- **FILE-005**: `src/modules/Arm-Client.psm1` — deny-by-default P0 pre-execution transport guard (M3-2).
- **FILE-006**: `src/modules/Plan-Approval.psm1` — distinct execution-approval verification and preflight drift binding (M3-4).
- **FILE-007**: `src/modules/Execute-Migration-APIm.psm1` — M3 additive execution engine (M3-5).
- **FILE-008**: `src/modules/Validate-Migration-APIm.psm1` — post-migration comparison and secret-safe verification (M3-6).
- **FILE-009**: `src/Azure-APIm-Migration-Tool.ps1` & `scripts/Build-Distribution.ps1` — `Execute` / `Validate` CLI modes and allowlisted packaging (M3-7).
- **FILE-010**: `tests/P0-ZeroDeletion.Tests.ps1`, `tests/Execute-Migration.Tests.ps1`, `tests/Validate-Migration.Tests.ps1`, plus updates to `tests/Security-Boundary.Tests.ps1`, `tests/Arm-Client.Tests.ps1`, `tests/Plan-Approval.Tests.ps1`, and `tests/Distribution.Tests.ps1` (M3-1 through M3-7).

## 7. Testing

- **TEST-001 (Offline P0 & unit/coverage gate)**: `tests/Invoke-Coverage.ps1` (100% command coverage across all source modules, zero skips/failures), `tests/Test-ResourceCatalog.ps1`, `tests/Security-Boundary.Tests.ps1` (AST dispatch pin), `PSScriptAnalyzer 1.25.0` (zero findings), and standalone `VerifyPackage`.
- **TEST-002 (P0 adversarial gate)**: Synthetic HTTP recorder and in-memory APIM state model in `tests/P0-ZeroDeletion.Tests.ps1` proving zero forbidden calls and zero deletion/overwrite/cleanup across all scenarios in [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification) and Section 2 Review Focus.
- **TEST-003 (Live POC — M3-8 only, private)**: Operator-authorized non-production test run; all artifacts and evidence stay outside Git.

## 8. Risks & Assumptions

- **RISK-001 (Provider side effects / `If-None-Match: *` gaps on `PUT`)**: Certain APIM `PUT` endpoints (especially association links or singleton policies) may ignore `If-None-Match: *` or overwrite existing entities. Mitigation: verify exact ARM/APIM `2024-05-01` contract per M3 resource in M3-1 and mark any endpoint lacking enforceable create-only semantics as `BLOCKED`.
- **RISK-002 (Partial failure leaving created target resources)**: Network, LRO, or permission errors mid-run can leave earlier resources created. Mitigation: stop immediately, retain all resources (never delete/rollback), and rely on fresh inventory + idempotent re-planning/resumption.
- **RISK-003 (Secret exposure in exceptions/logs/streams)**: In-memory key transfer could leak via error records, verbose/warning streams, or unhandled exceptions. Mitigation: sanitize all exceptions, avoid secret-bearing command lines, clear transient buffers, and test with synthetic secret canaries across all outputs and both log sinks.
- **RISK-004 (Native Windows parity)**: M1/M2 offline gates ran on Linux (Debian/Ubuntu); native Windows PowerShell 7.6 execution and ACL/path behavior in `Private-Storage.psm1` should be exercised locally during M3 offline verification.
- **ASSUMPTION-001**: APIM `2024-05-01` (or pinned stable version) supports `If-None-Match: *` create-only semantics and explicit `primaryKey`/`secondaryKey` creation on subscriptions across Developer Classic and Standard v2; must be verified against official Microsoft Learn REST docs in M3-1 before coding any writes.

## 9. Related Specifications / Further Reading

- [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification)
- [Architecture overview](../architecture/overview.md)
- [Resource catalog v1](../specifications/resource-catalog-v1.md)
- [M1 inventory plan](feature-inventory-v1.md) · [M2 offline planning](feature-selection-v1.md)
- [M1-5.11 APIOps CLI evaluation](architecture-apiops-cli-v1.md)
