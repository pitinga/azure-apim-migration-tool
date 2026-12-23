> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Roadmap

## Objective
Selective, dependency-aware migration between Azure API Management instances across any source and target service tier. Classic-to-v2 is the priority, not a design restriction.

| Milestone | Scope | Status |
|---|---|---|
| M0 | Public-safe governance, requirements and independent reference research | Governance documented; initial reference study recorded |
| M1 | Read-only modular inventory, capability detection, relationships and dual local diagnostics | M1-1 through M1-5 complete. [M1-5.11](docs/plans/architecture-apiops-cli-v1.md) rejected CLI 1.0.5. [M1-6](docs/specifications/configuration-v1.md) complete. [M1-7](docs/specifications/inventory-transport-v1.md) complete offline. [M1-8](docs/specifications/diagnostics-v1.md) complete offline. [M1-9](docs/specifications/inventory-projections-v1.md) complete offline. [M1-10](docs/specifications/inventory-relationships-v1.md) complete offline. [M1-11](docs/specifications/capabilities-v1.md) complete offline. [M1-12](docs/specifications/inventory-output-v1.md) complete offline. [M1-13](docs/plans/inventory-security-review-v1.md) complete offline. [M1-14](scripts/README.md) complete offline. Native Windows, live validation and M5 release gates remain open |
| M2 | Selection, recursive dependencies, compatibility and approved plan | [M2-1 through M2-8](docs/plans/feature-selection-v1.md) complete offline (Copilot Lite review triaged and fixed; 16 larger files noted as potentially unreviewed by Lite mode). Ready for M3 planning/authorization |
| M3 | Controlled generic Developer Classic to Standard v2 proof of concept | [M3-1 through M3-8](docs/plans/feature-execution-v1.md) complete — offline implementation, standalone CLI, cross-model reviews, offline matrix CI ([ci.yml](.github/workflows/ci.yml)), and operator-authorized non-production live POC validated across all 11 M3 resource types (including subscription key preservation, idempotent rerun, and zero deletions) |
| M4 | Selective, idempotent migration engine & interactive TUI selection | In progress (M4-1/M4-2/M4-3 implemented; M4-4.4 TUI and 100% combined command-coverage baseline verified; eight candidates remain disabled; M4-5.1/5.2 identity preflight verified with 100% combined command coverage; M4-5.3 read reuse and throttle control verified, optional paired GETs tested offline; M4-5.4 and fresh matrix pending) — [M4 plan](docs/plans/feature-m4-v1.md): offline cross-platform PowerShell TUI (`-Mode Select`) over the private inventory pair plus expanded strictly-additive write contracts (Policies & Tags complete) and operational hardening |
| M5 | Comparative validation, security review, single-file packaging and release readiness | [M5-1 to M5-5](docs/plans/feature-m5-v1.md): offline snapshot comparison and private operator checklist implemented; final CI, independent review, live tests and release authorization pending |
| M6 | Expanded cross-SKU and same-tier compatibility | Proposed |

## M1 stages

See the [M1 plan](docs/plans/feature-inventory-v1.md) for numbered M1-1 through M1-14 stages and M1-5 subtasks, status and evidence. The [catalog contract](docs/specifications/resource-catalog-v1.md) contains current endpoint coverage and limits.

## Acceptance gates
**P0 — ZERO AZURE DELETIONS / NO EXCEPTIONS.** No direct or indirect deletion in either APIM, including resources generated during migration and their relationships. No source mutations; no overwrites, rollback by removal, cleanup or unverified destination writes. A preventive, fail-closed [security gate](SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification) is mandatory before enabling any engine for writing. APIOps CLI publish remains blocked for Azure writes; preserve both subscription keys and effective access where supported; block unresolved mandatory dependencies and incompatible features; synthetic tests and mocks only in public CI. Actual operational evidence remains private, not in this roadmap. Maintain an explicit compatibility matrix distinguishing verified and unverified scenarios.

## Maintenance
Record scope, milestones and decisions without duplicating the canonical issue queue. Use docs/plans for detailed plans. No invented dates, approvals or test results. See HANDOFF.md for requirements and current checkpoint. License, exact stack versions and release procedure remain pending.
