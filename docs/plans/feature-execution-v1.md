---
goal: "Design and qualify a strictly additive, P0-guarded M3 execution POC (Developer Classic to Standard v2)"
version: "1.0"
date_created: "2026-12-17"
last_updated: "2026-12-17"
owner: "contributor"
status: Planned
tags: [execution, security, p0, m3, poc]
---

> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M3 — Controlled Generic Execution POC (Developer Classic to Standard v2)

## 1. Requirements & Constraints

- **SEC-001 (RULE 1 — P0 / ZERO AZURE DELETIONS)**: Never delete, remove, purge, replace, overwrite, unlink, or cause the loss of any Azure resource, APIM configuration, data, or relationship in either instance, including service-generated resources and associations. No override, force flag, cleanup, or destructive rollback.
- **SEC-002 (Fail-closed preventive gate)**: No Azure write mode may be enabled until an independently enforced deny-by-default pre-execution boundary and synthetic adversarial test suite satisfy [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification).
- **SEC-003 (Source read-only & secret safety)**: Source remains strictly read-only. Secret retrieval is limited to explicitly allowlisted documented read-only POST actions (`listSecrets` for selected subscriptions; `listValue` for eligible APIM-stored Named Values) only during authorized execution, kept in memory, never logged, persisted, printed, or passed via CLI arguments.
- **SEC-004 (No permission or infrastructure mutation)**: The tool never creates, assigns, alters, or elevates Azure RBAC, Managed Identities, Key Vault policies, networking, DNS, or developer portal settings.
- **REQ-001 (M3 POC resource slice)**: Support a minimal linked generic slice for Developer Classic to Standard v2: Named Value (plain and APIM-stored secret), User, custom Group, GroupMember, API, Operation, ApiPolicy, Product, ProductApiLink, ProductGroupLink, and Subscription (preserving both primary and secondary keys; built-in all-access excluded by default).
- **REQ-002 (Strict ordering & exposure safety)**: Create dependencies before dependents and stage policies/access controls before exposing APIs or activating subscriptions.
- **REQ-003 (Idempotency & fail-stop)**: Re-running against an already-migrated target must never overwrite or delete; on failure or uncertain HTTP effect, stop further writes, retain all created and pre-existing resources, and report safely.
- **CON-001 (Authorization & privacy)**: Live POC execution requires separate explicit operator authorization on dedicated non-production test instances; all live inventories, plans, logs, and evidence remain strictly outside Git (Rule 0).

## 2. Implementation Steps

| Stage | Acceptance | State |
| --- | --- | --- |
| M3-1 | Define exact versioned create-only write contracts, allowlisted secret-read actions, concurrency preconditions and side-effect audit for the M3 POC slice | Planned |
| M3-2 | Implement deny-by-default P0 pre-execution transport guard in `Arm-Client.psm1` blocking all forbidden verbs, actions, scopes, overwrites and unmediated paths | Planned |
| M3-3 | Pass synthetic adversarial P0 zero-deletion test suite (`tests/P0-ZeroDeletion.Tests.ps1`) with request recording, state model, 100% module coverage and zero analyzer findings | Planned |
| M3-4 | Add explicit execution-approval contract (distinct from `APPROVE_REVIEW_ONLY`) and live read-only preflight drift revalidation before any write | Planned |
| M3-5 | Implement `Execute-Migration-APIm.psm1` for the M3 POC slice with dependency ordering, in-memory secret transfer, audit-log fail-stop and safe partial-failure handling | Planned |
| M3-6 | Implement `Validate-Migration-APIm.psm1` for static post-migration comparison, secret-safe key equality verification and opt-in runtime check contract | Planned |
| M3-7 | Integrate M3 modules into deterministic standalone packaging, pass offline E2E parity/coverage/lint gates and complete GitHub Copilot code review triage | Planned |
| M3-8 | Operator-authorized live generic POC (Developer Classic to Standard v2) verifying linked slice, both subscription keys, negative auth, idempotent rerun and zero deletions (private evidence only) | Planned |

### Stage details

#### M3-1 — P0 write-contract catalog & side-effect audit
- **GOAL-001**: Every M3 write or secret-read operation has a pinned, documented ARM REST contract in `Resource-Catalog.psm1` with explicit method, URI template, API version, create-only precondition (e.g., `If-None-Match: *` where supported by ARM/APIM), payload allowlist, and verified non-destructive provider side-effect notes.
- Explicitly verify and document provider side effects (for example, APIM Product creation auto-generating subscriptions or group associations must be preserved, never cleaned up; existing APIs must never be reimported via OpenAPI because unmatched operations can be removed).
- Any M3 resource whose create-only non-overwrite contract cannot be established and enforced must be marked `BLOCKED` until verified.

#### M3-2 — Independent P0 pre-execution transport guard
- **GOAL-002**: Centralize all outbound ARM HTTP calls in `Arm-Client.psm1` behind a single fail-closed gate invoked before `HttpClient.SendAsync`.
- Source role allows only `GET` and explicitly allowlisted read-only secret actions (`listSecrets`, `listValue`) when executing an approved migration/verification step.
- Target role allows only catalog-approved create-only operations bound to an approved plan item, with mandatory create-only precondition headers/semantics and strict host/path/redirect validation.
- Reject `DELETE`, `PATCH`, arbitrary `POST` (including `regeneratePrimaryKey` / `regenerateSecondaryKey`), unapproved paths, force/override flags, and any CLI/subprocess write path.

#### M3-3 — P0 synthetic adversarial qualification gate
- **GOAL-003**: Satisfy the mandatory pre-write gate in [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification) using synthetic HTTP request recording and an in-memory APIM state model.
- Cover: direct `DELETE`, delete-like/regeneration actions, implicit cleanup of service-generated subscriptions and group associations on product creation, collection replacement / unlink / OpenAPI reimport, concurrent target creation (`412`/`409`), transient retries, partial failures, safe resumption, audit-log write failures, and attempted bypass via direct invocation or alternate flags.
- Assert zero forbidden calls dispatched and zero loss, overwrite, or unauthorized mutation of pre-existing or service-generated state.

#### M3-4 — Execution approval & preflight drift revalidation
- **GOAL-004**: Keep M2's `APPROVE_REVIEW_ONLY` strictly non-executable. Introduce a distinct, explicit execution approval contract bound to the exact `plan.json` SHA-256, short freshness window, and explicit non-default `-Mode Execute` invocation.
- Before the first target write, run a read-only preflight check against source and target to confirm identities, SKU capabilities, absence of target conflicts (or verified equivalence where permitted), and zero drift from the approved plan; fail closed on any discrepancy.

#### M3-5 — `Execute-Migration-APIm.psm1` (M3 POC slice)
- **GOAL-005**: Execute approved M3 slice creations in dependency-safe order: Named Values → Users, custom Groups, GroupMembers → API, Operations → Products, ProductApiLinks, ProductGroupLinks → ApiPolicy (staged before exposure) → Subscriptions last.
- Retrieve source subscription keys (`listSecrets`) and eligible secret Named Values (`listValue`) transiently in memory only during execution; transfer directly to target create-only payloads without persisting, logging, or printing values.
- Require healthy private audit logging (`migration-private.log` + minimized `migration-ai.jsonl`) before each write; on audit-log or HTTP failure/uncertainty, stop further writes immediately and retain all resources.

#### M3-6 — `Validate-Migration-APIm.psm1`
- **GOAL-006**: Compare source and target metadata, hierarchy, relationships, and policies for the migrated M3 slice; verify primary and secondary subscription key equality privately in memory (boolean outcome only, zero secret output).
- Keep runtime data-plane checks (positive and negative authorization) separate and explicitly opt-in, never automatic.

#### M3-7 — Standalone packaging, offline E2E parity & Copilot review
- **GOAL-007**: Add new M3 modules to `scripts/Build-Distribution.ps1` allowlist, verify deterministic packaging and `VerifyPackage`, pass 100% module command coverage (`tests/Invoke-Coverage.ps1`), native catalog checks, PSScriptAnalyzer zero findings, and synthetic E2E parity between source modules and standalone package.
- Complete GitHub Copilot code review on the M3 PR head, triage and fix actionable findings, and rerun all offline gates before authorizing M3-8.

#### M3-8 — Controlled generic live POC (Developer Classic → Standard v2)
- **GOAL-008**: On operator-authorized non-production test instances only, run Inventory → Plan → Review/Approve → Execute → Validate for the minimal M3 slice, verify both subscription keys and negative authorization, repeat execution to verify idempotency, and confirm zero deletions in either instance. Keep all operational artifacts outside Git.

## 3. Alternatives

- **ALT-001 — Third-party execution engine (APIOps CLI 1.0.5)**: Rejected in [M1-5.11](architecture-apiops-cli-v1.md) due to Rule 1 conflict (implicit cleanup on product creation and unmediated write path). Direct guarded ARM REST execution in PowerShell 7 remains the only qualified approach.
- **ALT-002 — Reusing `APPROVE_REVIEW_ONLY` for execution**: Rejected to prevent accidental execution of a review-only acknowledgement; execution requires a separate explicit decision vocabulary and live preflight drift checks.

## 4. Dependencies

- **DEP-001**: Merged M1+M2 baseline on `main` (`dd6ea47`), including verified offline inventory, selection, scope, compatibility, review-only approval, and standalone packaging.
- **DEP-002**: Official Azure APIM REST API documentation (`2024-05-01` or pinned verified stable version per operation) confirming create-only `If-None-Match: *` and side-effect semantics for every M3 resource type before M3-1 completion.
- **DEP-003**: Dedicated non-production Developer Classic and Standard v2 test instances with operator-provisioned read (source) and read/write + secret-read (target/source) permissions are required ONLY for M3-8 (never for M3-1 through M3-7 or public CI).

## 5. Planned Files

- **FILE-001**: `docs/plans/feature-execution-v1.md` — this M3 implementation plan.
- **FILE-002**: `docs/specifications/execution-p0-gate-v1.md` — P0 write-contract and pre-execution guard specification (M3-1/M3-2).
- **FILE-003**: `src/modules/Resource-Catalog.psm1` — versioned M3 create-only write contracts and allowlisted secret-read actions (M3-1).
- **FILE-004**: `src/modules/Configuration.psm1` — execution status/error/event codes and approval vocabulary (M3-1/M3-4).
- **FILE-005**: `src/modules/Arm-Client.psm1` — deny-by-default P0 pre-execution transport guard (M3-2).
- **FILE-006**: `src/modules/Execute-Migration-APIm.psm1` — M3 additive execution engine (M3-5).
- **FILE-007**: `src/modules/Validate-Migration-APIm.psm1` — post-migration comparison and secret-safe verification (M3-6).
- **FILE-008**: `src/Azure-APIm-Migration-Tool.ps1` & `scripts/Build-Distribution.ps1` — `Execute` / `Validate` CLI modes and allowlisted packaging (M3-5/M3-7).
- **FILE-009**: `tests/P0-ZeroDeletion.Tests.ps1`, `tests/Execute-Migration.Tests.ps1`, `tests/Validate-Migration.Tests.ps1` — synthetic adversarial P0 and offline E2E tests (M3-3/M3-5/M3-6/M3-7).

## 6. Testing

- **TEST-001 (Offline P0 & unit/coverage gate)**: `tests/Invoke-Coverage.ps1` (100% command coverage across all source modules, zero skips/failures), `tests/Test-ResourceCatalog.ps1`, `PSScriptAnalyzer 1.25.0` (zero findings), and standalone `VerifyPackage`.
- **TEST-002 (P0 adversarial gate)**: Synthetic HTTP recorder and state model proving zero forbidden calls and zero deletion/overwrite/cleanup across all scenarios in [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification).
- **TEST-003 (Live POC — M3-8 only, private)**: Operator-authorized non-production test run; results stay outside Git.

## 7. Risks & Assumptions

- **RISK-001 (Provider side effects on PUT)**: Certain APIM `PUT` operations may overwrite existing entities if `If-None-Match: *` is ignored by a specific endpoint. Mitigation: verify exact ARM/APIM contract per M3 resource in M3-1 and block any endpoint lacking enforceable create-only semantics.
- **RISK-002 (Partial failure leaving created target resources)**: Network or permission errors mid-run can leave earlier resources created. Mitigation: stop immediately, retain all resources (never delete/rollback), and rely on idempotent re-planning/resumption.
- **RISK-003 (Secret exposure in exceptions/logs)**: In-memory key transfer could leak via error records or verbose streams. Mitigation: sanitize all exceptions, avoid secret-bearing command lines, and test with synthetic secret canaries across both log sinks.
- **ASSUMPTION-001**: APIM `2024-05-01` (or pinned stable version) supports `If-None-Match: *` create-only semantics and explicit primary/secondary key creation on subscriptions across Developer Classic and Standard v2; must be verified against official Azure REST docs in M3-1 before coding writes.

## 8. Related Specifications / Further Reading

- [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification)
- [Architecture overview](../architecture/overview.md)
- [Resource catalog v1](../specifications/resource-catalog-v1.md)
- [M1 inventory plan](feature-inventory-v1.md) · [M2 offline planning](feature-selection-v1.md)
- [M1-5.11 APIOps CLI evaluation](architecture-apiops-cli-v1.md)
