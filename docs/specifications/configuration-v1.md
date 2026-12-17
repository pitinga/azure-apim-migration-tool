> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-6 — Inventory configuration v1

[Configuration.psm1](../../src/modules/Configuration.psm1) exports Get-ApimConfiguration. The launcher resolves it once per run and passes only the required read-only maps to consumers. The function performs no file, network, account or environment lookup. The module creates a fresh read-only root and fresh read-only sections containing scalar values. No write authorization is represented. The independent [catalog](resource-catalog-v1.md) owns methods, paths, API version and pagination keys.

```powershell
Import-Module ./src/modules/Configuration.psm1 -ErrorAction Stop
$config = Get-ApimConfiguration -Overrides @{ MaxRetries = 0 }
$config.Limits
```

## Effective limits

Only these four keys are accepted in an optional dictionary. Keys are ordinal case-insensitive. Duplicate, unknown and non-string keys fail. Values must be Int32 or Int64 within inclusive bounds. No implicit conversion, fallback on invalid input or echo of rejected values. The module returns Int32 values. These are initial project defaults, subject to transport testing.

| Limits key | Default | Range | Meaning |
|---|---:|---:|---|
| RequestTimeoutSeconds | 60 | 1–300 | Per request attempt |
| MaxRetries | 3 | 0–5 | Additional attempts after the first. Zero disables retries |
| MaxRetryDelaySeconds | 60 | 1–300 | Maximum wait per retry. Stop if Retry-After requires a longer wait |
| MaxPagesPerCollection | 1000 | 1–10000 | Includes the first page. A remaining continuation at the cap means incomplete |

## Consumer boundaries

- Mode is Inventory. ArmEndpoint is fixed to the public Azure ARM origin. No engine switch, method override, force, deletion or redirect option. No configuration can relax [P0](../../SECURITY.md). The future transport must independently enforce the GET-only gate.
- Files contains basenames for Source, Target, PrivateLog and AiLog plus the shared PendingSuffix. The output directory must be separately validated. This module creates no outputs. Never store credentials, identifiers or paths in overrides.
- Schemas provides initial Inventory, Event and AiLog version IDs. CollectionStates carries the eight plan states. Events and Errors provide initial shared codes. These are vocabulary for subsequent modules. M1-7 implements retries, authentication and read transport. M1-8 implements [event validation and diagnostic rendering](diagnostics-v1.md). M1-9 adds field availability and projection error codes. M1-12 implements [inventory file validation](inventory-output-v1.md).
- M1-7 receives run-specific resource IDs separately and validates normalized identity and subscription scope. A configuration snapshot alone cannot prove resource safety or inventory completeness.

## M2-6 private planning bounds

Files.Plan and Files.Approval specify plan.json and approval.json; both reuse PendingSuffix. Schemas.Plan and Schemas.Approval are initially 1. Planning.PlanLimitBytes is 64 MiB, ApprovalLimitBytes is 8 KiB, InventoryMaxAgeMinutes is 60, ApprovalScope is REVIEW_ONLY and ApprovalDecision is APPROVE_REVIEW_ONLY. These fixed read-only values are not transport overrides and cannot grant Azure permission. The local inventory age bound is exclusive; the future, expired or inconsistent inventory is rejected. See [M2-6](../plans/feature-selection-v1.md#m2-6--private-plan-and-review-only-approval).
