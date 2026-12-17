---
title: "ADR-0001: Single-file distribution and modular PowerShell architecture"
status: Accepted
date: "2026-12-15"
authors: "contributors"
tags: [architecture, packaging, powershell, security]
supersedes: ""
superseded_by: ""
---

> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# ADR-0001: Single-file distribution and modular PowerShell architecture

## Status
Accepted product direction: one self-extracting entry point, PowerShell modules, centralized configuration, decoupled implementation and parallel anonymized diagnostics for authorized AI analysis. Implementation details below are proposals until validated. M1-5 catalog implementation is present; the launcher, distribution, remaining runtime modules and release are pending.

## Context
Simplify acquisition and execution without sacrificing maintainability, testability or confidentiality. Operational data remains private under Rule 0, including anonymized diagnostics.

## Decision
- Distribute one `Azure-APIm-Migration-Tool.ps1`. Develop independent `.psm1` modules, including `Inventory-APIm.psm1`, rather than three standalone phase scripts.
- The entry point owns parameter binding, validation, dependency composition, phase selection and lifecycle; it must not contain migration domain logic. See [architecture](../architecture/overview.md).
- Centralize shared constants/defaults and effective parameter resolution in one configuration module; centralize resource-specific REST contracts in one catalog. Pass validated context and dependencies explicitly; no mutable global state, duplicate defaults or cyclic imports.
- Generate `migration-private.log` (human-readable text) and `migration-ai.jsonl` (minimized, pseudonymized structured AI diagnostics) from the same typed events at the same time. Formats accepted. [Local modules implemented in M1-8](../specifications/diagnostics-v1.md). Service inventory integration added in M1-9. No automatic external transfer; explicit review and authorization before sharing with an approved AI service. No exceptions to Rule 0.
- Apply Clean Code, DRY, SRP, appropriate SOLID, high cohesion and low coupling; avoid speculative abstraction.

## Consequences
- POS-001: one artifact to download, while source and tests remain independently maintainable.
- POS-002: one owner per shared value and explicit interfaces enable refactoring and mocks.
- NEG-001: packaging introduces integrity, extraction, cleanup and reproducibility requirements; embedded hashes detect corruption but do not independently authenticate a modified launcher.
- NEG-002: pseudonymization reduces disclosure but cannot guarantee anonymity; topology, rare errors and combinations may permit re-identification. Human review and organizational authorization remain necessary.

## Alternatives
- ALT-001: separate scripts or module installation; rejected as primary delivery because it increases user setup.
- ALT-002: monolithic handwritten script; rejected because it couples phases and impedes testing.
- ALT-003: post-process unrestricted text logs; rejected because unknown fields and secret-bearing exceptions may escape filtering.
- ALT-004: automatic AI upload or publication; rejected under confidentiality and explicit consent requirements.

## Implementation notes
Proposed deterministic build embeds allowlisted module archive and manifest, with integrity checks, safe local extraction and explicit imports. Package authentication/signing strategy to be decided before release. Public build/test inputs must be independently synthetic only. No code generation or live cloud access in this decision iteration.

## References
- [Architecture overview](../architecture/overview.md)
- [M1 plan](../plans/feature-inventory-v1.md)
- [Security policy](../../SECURITY.md)
