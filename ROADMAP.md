> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Roadmap

## Objective
Selective, dependency-aware migration between Azure API Management instances across any source and target service tier. Classic-to-v2 is the priority, not a design restriction.

| Milestone | Scope | Status |
|---|---|---|
| M0 | Public-safe governance, requirements and independent reference research | Governance documented; initial reference study recorded |
| M1 | Read-only modular inventory, capability detection, relationships and dual local diagnostics | Modular distribution direction accepted; detailed design pending review |
| M2 | Selection, recursive dependencies, compatibility and approved plan | Planned |
| M3 | Controlled generic Developer Classic to Standard v2 proof of concept | Planned |
| M4 | Selective, idempotent migration engine | Planned |
| M5 | Comparative validation, security review, single-file packaging and release readiness | Planned |
| M6 | Expanded cross-SKU and same-tier compatibility | Proposed |

## Acceptance gates
No source mutations; no unauthorized destination changes; no automatic overwrite/delete; preserve both subscription keys and effective access where supported; block unresolved mandatory dependencies and incompatible features; synthetic tests and mocks only in public CI. Actual operational evidence remains private, not in this roadmap. Maintain an explicit compatibility matrix distinguishing verified and unverified scenarios.

## Maintenance
Record scope, milestones and decisions without duplicating the canonical issue queue. Use docs/plans for detailed plans. No invented dates, approvals or test results. See HANDOFF.md for requirements and current checkpoint. License, exact stack versions and release procedure remain pending.
