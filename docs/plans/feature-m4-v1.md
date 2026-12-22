> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M4 — Selective, Idempotent Migration Engine & Interactive TUI Selection

## 1. Purpose
M4 delivers two operator capabilities on top of the M3 P0-qualified engine:
1. **Interactive offline TUI selection (`-Mode Select`)** over an existing private inventory pair (`source.json` + `target.json`), eliminating manual `selection.json` editing.
2. **Expanded strictly-additive write contracts** beyond the 11 M3 POC resource types, plus operational hardening for preflight identity-provider checks and inventory read performance.

All M4 work preserves **Rule 0** (public-safe generic/synthetic artifacts only) and **Rule 1** (P0 zero Azure deletions, strictly additive `If-None-Match: *` creates, no overwrites, no destructive rollbacks).

## 2. Stages

| Stage | Scope | Target Modules / Contracts | Acceptance Gate |
|---|---|---|---|
| **M4-1** | Pure offline TUI selection model (`New-ApimTuiSelectionState`, filtering, toggling, eligible quick-select, dependency closure preview via `Get-ApimSelectionReview`, atomic `selection.json` export bound to `pairSha256`) | `src/modules/Select-TuiModel.psm1`, `src/modules/Private-Storage.psm1` (`Write-ApimPrivateFile`), `src/modules/Plan-Migration-APIm.psm1` (`-SelectionOverride`) | Complete — zero Azure calls; unit-tested in `tests/Select-Tui.Tests.ps1` |
| **M4-2** | Zero-dependency cross-platform PowerShell 7.6+ terminal UI (`-Mode Select`) with injectable I/O for headless testing | `src/modules/Select-Tui.psm1`, `src/Azure-APIm-Migration-Tool.ps1`, `scripts/Build-Distribution.ps1` | Complete — AST allowlist, `Distribution.Tests.ps1`, `PACKAGE_VERIFIED`, `>= 99.0%` coverage |
| **M4-3** | Policy & Tag write contracts (`OperationPolicy`, `ProductPolicy`, `Tag`, `TagApiLink`, `TagProductLink`, `TagOperationLink`, `ApiTagDescription`) | `Resource-Catalog.psm1`, `Plan-Approval.psm1`, `Execute-Migration-APIm.psm1`, `Validate-Migration-APIm.psm1` | Complete — `Test-ResourceCatalog.ps1`, `Resource-Catalog.Tests.ps1`, `Plan-Approval.Tests.ps1`, `M4-ExtendedContracts.Tests.ps1` |
| **M4-4** | Extended APIM resource write contracts (`ApiSchema`, `ApiVersionSet`, `ApiRelease`, `Backend`, `Logger`, `ServiceDiagnostic`, `ApiDiagnostic`, `PolicyFragment`) | `Resource-Catalog.psm1`, `Plan-Approval.psm1`, `Execute-Migration-APIm.psm1`, `Validate-Migration-APIm.psm1` | `Test-ResourceCatalog.ps1`, `P0-ZeroDeletion.Tests.ps1`, synthetic E2E |
| **M4-5** | Operational hardening: preflight `IdentityProvider` verification before `User` writes with external identities; read-only `-Mode Inventory` performance improvements (`HttpClient` reuse / bounded safe parallelism) | `Plan-Approval.psm1`, `Arm-Client.psm1`, `Inventory-APIm.psm1` | `PSSA_FINDINGS=0`, Pester 0 failures, `>= 99.0%` coverage, CI green on `ubuntu-24.04` & `windows-latest` |

## 3. P0 / Rule 1 & Security Invariants
- **Offline selection**: `Select-TuiModel.psm1` and `Select-Tui.psm1` perform zero network or Azure CLI calls.
- **Private storage**: `selection.json` writes go through `Private-Storage.psm1` (`Write-ApimPrivateFile`), enforcing `Assert-ApimPrivateDirectory` and `Assert-ApimPrivateAccess` before and after opening the target file, without expanding the pinned `.Delete`/`.Move`/`.ReplaceFile` AST allowlist in `tests/Security-Boundary.Tests.ps1`.
- **Single-file packaging**: Every new module is explicitly listed in `scripts/Build-Distribution.ps1` and verified via `Distribution.Tests.ps1`.
- **Zero Azure deletions**: Every M4-3/M4-4 write contract must enforce `If-None-Match: *`, `SkipExisting` on equivalence, and block-on-drift without overwrite or delete.
