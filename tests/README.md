> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Tests

Testes automatizados, fixtures inteiramente sintéticas e utilitários de teste conforme stack; se a tecnologia usa testes junto ao código, preserve esse layout. Separe unit, integration e e2e quando necessário. Nomeie conforme framework; cubra regressão, falhas e critérios de aceite. Nunca derive fixtures de inventários ou evidências reais, mesmo anonimizados. Public CI only uses synthetic data and mocks; authorized live test evidence stays private. Consulte antes de alterar comportamento e atualize testes junto ao código. Registre somente comandos e resultados sintéticos efetivos no HANDOFF/PR.

## P0 — Zero-deletion acceptance gate (planned; NOT RUN)
No Azure write mode may be enabled until independently enforced deny-by-default non-destructive operation semantics and adversarial tests satisfy [SECURITY.md](../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification). Test direct DELETE, destructive actions, implicit cleanup of newly generated subscriptions and group associations, relationship removal/collection replacement, races, retries, partial failures, engine/subprocess guard bypass, and zero loss, overwrite or unauthorized mutation of existing resources. Use synthetic request recording and state models. Verify no forbidden operation is sent, not merely that a later report finds it. On failure retain resources, block execution, no cleanup or rollback by deletion. No live Azure in public CI. The current catalog tests do not establish this runtime guarantee.

## M1-5 catalog checks

Use PowerShell 7.6 LTS. Native smoke tests have no external module dependencies. Pester 6.3.0 is pinned for the unit suite and PSScriptAnalyzer 1.25.0 for static checks. See the [catalog contract](../docs/specifications/resource-catalog-v1.md) for evidence and limitations.

```powershell
pwsh -NoProfile -NonInteractive -File ./tests/Test-ResourceCatalog.ps1
pwsh -NoProfile -NonInteractive -Command 'Import-Module Pester -RequiredVersion 6.3.0; Invoke-Pester ./tests/Resource-Catalog.Tests.ps1 -CI'
pwsh -NoProfile -NonInteractive -Command '$ErrorActionPreference="Stop"; Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0; [void](Invoke-ScriptAnalyzer -ScriptDefinition "Export-ModuleMember -Function Get-SyntheticItem" -IncludeRule PSAvoidReservedCharInCmdlet); $issues = @(Invoke-ScriptAnalyzer -Path ./src -Recurse) + @(Invoke-ScriptAnalyzer -Path ./tests -Recurse); $issues; if ($issues.Count -gt 0) { exit 1 }'
```

## M1-6 configuration and catalog regression

Run from the repository root with the versions above. These offline tests require no Azure identity.

```powershell
pwsh -NoProfile -NonInteractive -Command 'Import-Module Pester -RequiredVersion 6.3.0 -ErrorAction Stop; Invoke-Pester -Path ./tests -CI'
```

Configuration tests cover defaults, override boundaries and types, snapshot isolation, rejected settings and catalog separation. They do not exercise a transport or write guard.

PowerShell 7.6.9 and PSScriptAnalyzer 1.25.0 intermittently threw an internal exception resolving Export-ModuleMember metadata on cold startup. The analyzer command initializes the affected rule on a synthetic declaration before scanning both trees with the full default rules. Treat any analyzer exception as a failed check.

M1-7 uses Pester mocks for CLI and ARM, plus an in-memory HTTP handler. No Azure login or network is required. The tests exercise eligible catalog routes, credentials, pagination, failure classification and bounded retries. The full P0 release gate remains pending.

M1-8 uses synthetic events and isolated test directories. Run the logging suite with Pester 6.3.0 using a private temporary volume outside Git. The Linux run covers Unix permission checks. Windows ACL behavior is unverified.

M1-9 adds Inventory-APIm.Tests.ps1. The tests use synthetic ARM pages, mocked credentials and private temporary log directories. They require no Azure login. See the [projection contract](../docs/specifications/inventory-projections-v1.md).

M1-10 adds Relationships.Tests.ps1 and terminal pagination coverage. Synthetic dual inventory cases exercise all 46 eligible types. See the [relationship contract](../docs/specifications/inventory-relationships-v1.md) for limits.

M1-11 adds Capabilities.Tests.ps1 and paired inventory assertions. After intermittent analyzer initialization exceptions, a full per-file default scan completed with DOTNET_PROCESSOR_COUNT=1 in the analyzer process. No rules were disabled.

M1-12 adds Inventory-Output.Tests.ps1 with isolated synthetic files. Coverage includes schema rejection, interrupted publication, conflicting writers, mixed runs, checksum changes and owner-only Unix access. Integration suites check confidential inventory content separately from the stricter log boundary. See the [file contract](../docs/specifications/inventory-output-v1.md).

## M1-13 offline review

Run in a trusted checkout on Linux with the pinned dependencies above. Use a trusted private temporary directory outside Git. Invoke-Coverage.ps1 creates a unique subdirectory there for the local XML report. It requires every discovered test to pass and every source module to appear in the measured commands. Any missed command fails the run, even if the displayed percentage rounds to 100%. The synthetic CLI process cases require an executable temporary directory with /bin/sh and /bin/sleep available. For the analyzer run set DOTNET_PROCESSOR_COUNT=1 before starting PowerShell. No production modules need that setting.

```powershell
pwsh -NoProfile -NonInteractive -File ./tests/Invoke-Coverage.ps1
if ($LASTEXITCODE -ne 0) { throw 'Synthetic review failed.' }
pwsh -NoProfile -NonInteractive -File ./tests/Test-ResourceCatalog.ps1
if ($LASTEXITCODE -ne 0) { throw 'Catalog checks failed.' }
Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0
$issues = @(foreach ($file in Get-ChildItem src,tests,scripts -Recurse -File -Include '*.ps1','*.psm1') { Invoke-ScriptAnalyzer -Path $file.FullName -ErrorAction Stop })
if ($issues.Count) { throw 'Analyzer findings require review.' }
```

The HTTP test substitutes an in-memory handler and the CLI fixture uses an isolated PATH. Do not use real credentials or operational fixtures. See the [review report](../docs/plans/inventory-security-review-v1.md) for tested versions and limits.


## M1-14 standalone tests

The full offline suite now requires Git and a trusted checkout with the launcher and modules tracked in the index. Use a clean checkout for reproducibility. Distribution.Tests.ps1 builds twice, compares source content, refuses overwrites, verifies standalone operation, tests ten damaged packages, checks cleanup and exercises missing CLI and synthetic CLI denial. Source and package JSON are compared structurally after excluding only run IDs, timestamps and pair digests.

On Linux, 262/262 Pester tests passed including 15 package tests. All 1,799 measured commands in the 13 modules executed. The launcher and build script have separate process and build tests outside that percentage. Nine catalog checks passed. PSScriptAnalyzer found zero issues in 29 PowerShell files. No live authentication, real Azure requests, native Windows verification, signing or release.

## M2-1 through M2-3

Run the same offline gate with all 14 modules tracked. Selection.Tests.ps1 and Relationships.Tests.ps1 exercise pair binding, private in-memory output, invalid selections, dependency traversal and the packaged AnalyzeSelection command without CLI access. A persisted synthetic service policy has four reachable dependencies after an explicit logger exclusion. The exclusion is reported, and the review remains blocked.

Linux, PowerShell 7.6.9, Pester 6.3.0. Passed 279/279 tests, 1,982/1,982 measured module commands, 9/9 native checks. PSScriptAnalyzer 1.25.0 clean on 31 PowerShell files. Build and launcher tests remain outside the module percentage.

## M2-4 scope review

Run the same offline coverage gate with all 15 modules tracked. Scope-Review.Tests.ps1, Selection.Tests.ps1 and Relationships.Tests.ps1 exercise recursive descendants, old revisions, missing collections, explicitly excluded children, relative link endpoints, duplicate or inconsistent links, view-only and link-only observations, target-only associations, policy scopes, group and subscription risks and aggregate-only output. Every review stays BLOCKED. Full scope evidence remains private and in memory.

On Debian 13 with PowerShell 7.6.9 and Pester 6.3.0, 286/286 tests passed with 2,357/2,357 analyzed module commands executed. Native catalog checks passed 9/9. PSScriptAnalyzer 1.25.0 reported zero findings on 33 PowerShell files. Standalone package verification passed. The launcher and build remain outside the module coverage percentage. No real Azure calls, Windows verification or live authorization assessment occurred.

## M2-5 compatibility review

Run the same strict offline coverage gate with all 16 modules tracked. Compatibility-Review.Tests.ps1 covers non-authorizing projection matches, relative references, differing fields and parents, observed exact-key collisions across IDs, missing collision keys, unknown and unsupported documented features, selected additive estimates above/at/below limits, missing counts, and direct/transitively blocked dependents including cycles. Selection.Tests.ps1 checks the same verified-pair integration and aggregate-only output. The tests use synthetic data only.

Final Debian 13/PowerShell 7.6.9/Pester 6.3.0 run: 291/291 tests, 2,646/2,646 measured module commands (100%); 9/9 native catalog checks. PSScriptAnalyzer 1.25.0: zero findings on 35 files. Standalone VerifyPackage passed. Final verification used network isolation and telemetry opt-out. Coverage is command coverage of the modules, not exhaustive branch/behavior coverage or a proof of safety for an unimplemented executor. No native Windows or Azure integration tests were run.

## M2-6 review-only approval

Plan-Approval.Tests.ps1 exercises private non-replacing plan output, WhatIf, malformed approval, exact digest binding, rehashed plan tampering, changed pair or selection, pending artifacts, oversized input, expired/future timestamps, Linux private permissions, canonical review serialization and independent packaged processes with no CLI. Valid acknowledgement still reports BLOCKED with Executable=false and exit 2. The final network-isolated Debian 13/PowerShell 7.6.9/Pester 6.3.0 run passed 319/319 cases and 2,794/2,794 measured module commands in 17 modules. Native checks passed 9/9 and PSScriptAnalyzer 1.25.0 found zero issues across all 37 files on a successful retry after an initialization exception. Standalone VerifyPackage passed. No native Windows or live Azure verification. M2-7 final offline gate and M2-8 Copilot review remain pending.

## M2-7 final offline verification

The complex synthetic graph and plan tests compare aggregate JSON, canonical plan digests and blocked status between module calls and independent packaged processes with no CLI. Recomputed inventory digests do not bypass route/type/parent validation. Tests exercise explicit exclusions, malformed packaged input, privacy of diagnostics, dangling pending siblings, linked plan/approval inputs and non-replacing publication. Debian 13, PowerShell 7.6.9, Pester 6.3.0: 333/333 synthetic tests, 2,839/2,839 measured commands (100%) in 17 modules; 9/9 native catalog checks; PSScriptAnalyzer 1.25.0 zero findings on 37 files. Final suite and standalone VerifyPackage passed with network isolation and telemetry opt-out. Coverage counts measured commands, not every branch, platform or possible Azure side effect. Native Windows and live Azure remain unverified. M2-8 Copilot review is the next required gate.

## M2-8 Copilot review follow-up

Added one-character and boundary-length APIM service name tests (`Boundaries.Tests.ps1`), read-only configuration list mutation checks (`Configuration.Tests.ps1`) and related-view `OutsideClosure` checks (`Scope-Review.Tests.ps1`) across two Copilot Lite review passes. Ubuntu 24.04 x86-64, PowerShell 7.6.11, Pester 6.3.0: 334/334 synthetic tests, 2,839/2,839 measured commands (100%) in 17 modules; 9/9 native catalog checks; PSScriptAnalyzer 1.25.0 zero findings on 37 files; standalone build and `VerifyPackage` passed (`PACKAGE_VERIFIED`) with telemetry opt-out. Native Windows and live Azure remain unverified.
