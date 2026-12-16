> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Azure APIM Migration Tool

Dependency-aware, selective migration tool for Azure API Management instances across service tiers, designed to preserve resource IDs, relationships, policies and subscription keys where supported.

## Goals
- Support selection of any source and destination SKU, prioritizing Classic-to-v2 migrations.
- Inventory both instances, resolve transitive dependencies, detect incompatible resources and produce an explicitly approved migration plan.
- Preserve source integrity, avoid automatic overwrites/deletes, and prevent unintended expansion of API access.
- Transfer eligible credentials securely without exposing them in logs or artifacts.

M1 implementation is in progress. The [read-only resource catalog](docs/specifications/resource-catalog-v1.md) is implemented; no inventory executor, migration implementation or supported SKU combination has yet been validated. Implementation direction: PowerShell 7 and Azure ARM REST APIs, distributed as one self-extracting Azure-APIm-Migration-Tool.ps1 with modular .psm1 source. Separate human-readable private logs (migration-private.log) and minimized structured AI diagnostic logs (migration-ai.jsonl) are planned; no automatic transfer and no publication of real logs, even anonymized. See [architecture](docs/architecture/overview.md). License is pending. This project is independent of Azure APIOps; APIOps is a research reference, not a code base or dependency.

## Prerequisites
The executing identity must already have complete APIM configuration read access on the source and complete APIM configuration read/write access on the destination for all resources in scope, including the documented secret-reading actions needed during authorized migration and verification. Ordinary read permissions alone may not cover these actions. Provisioning, assigning, repairing or elevating Azure permissions (RBAC, roles, identities or external access policies) is strictly outside scope. The operator is responsible for establishing access beforehand; the tool handles authorization failures explicitly, does not retry permanent permission denials, and blocks affected operations without modifying permissions. Available write privileges never authorize source changes, target overwrites/deletions or unapproved writes.

## Navigation
- [AGENTS.md](AGENTS.md): mandatory governance.
- [HANDOFF.md](HANDOFF.md): requirements, current checkpoint and next steps.
- [ROADMAP.md](ROADMAP.md): milestones.
- [docs/](docs/README.md): architecture, decisions, plans, guides and specifications.
- [src/](src/README.md), [tests/](tests/README.md), [scripts/](scripts/README.md): implementation, validation and automation.
- [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), [CHANGELOG.md](CHANGELOG.md): contribution, security and releases.

Do not submit real environment configurations, inventories, logs or evidence even if masked. Reproduce problems with independently generated synthetic fixtures. No public CI access to real cloud instances.
