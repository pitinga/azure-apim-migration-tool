> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-13 — Offline security review and coverage

**P0 — ZERO AZURE DELETIONS. GET ONLY.** No Azure write mode is qualified. [TEST-010](feature-inventory-v1.md) remains a release blocker for any future write path. This review covers the current unpackaged source only.

## Scope and result

Reviewed 2026-12-17 against baseline 7e3acae3c703e5f2ff040bf19199c61e7b965b38 and the changes accompanying this report. The baseline passed 199 Pester cases and executed 1,613 of 1,764 commands (91.44%). The revised suite passed 218 cases with no failures, skips or inconclusive results. All nine native catalog checks passed. PSScriptAnalyzer reported zero findings across 13 source modules and 11 test scripts using default rules and DOTNET_PROCESSOR_COUNT=1.

The synthetic environment used Debian GNU/Linux 13 x86-64, PowerShell 7.6.9, .NET 10.0.14, Pester 6.3.0 and PSScriptAnalyzer 1.25.0. All Azure responses and credentials were synthetic. The executable CLI fixture was a local shell stub. No installed Azure CLI version, live service, Windows host or packaged launcher was qualified.

## Findings and corrections

| Boundary | Reproduced finding or review observation | Change and verification |
| --- | --- | --- |
| Pagination and selectors | Some string comparisons ignored embedded control or format characters. A malformed query key reached a second synthetic read. | Exact resource and query key matching, bounded selector syntax and rejection of decoded control and format characters in values. Tests stop the malformed continuation after one page. |
| CLI token metadata | Noncanonical bearer and subscription strings and differently cased duplicate fields could pass checks. | Ordinal comparisons, canonical tenant GUID check and case-insensitive duplicate detection. Tests cover malformed output, process failure, timeout and stderr capture. |
| Pending diagnostics | On Linux a pending path could be substituted while the stream remained open. | Compute incremental SHA-256 over expected UTF-8 records including line endings. Verify private and pending bytes and permissions before the move, then check published AI bytes. The substitution case fails closed and preserves both files. |
| HTTP dispatch | The last send helper relied on upstream URL checks. | Verify the configured ARM authority before attaching authorization. The public reader still validates exact service, operation path, API version and pagination parameters. |

## Dispatch evidence

An in-memory HTTP handler observed 79 eligible GET operations for each role, 158 total with no request body. The test checked the selected service, catalog path, version, method and authorization scheme. The other 146 type/operation/role combinations made no token request or HTTP dispatch. A separate test checks that the production handler disables cookies and redirects. Retry tests include malformed and excessive delays, HTTP date recovery, 429 exhaustion and permanent errors.

The [source checks](../../tests/Security-Boundary.Tests.ps1) inspect command invocations and selected method calls. The current source has one HTTP send site, one token process start and two no-overwrite local file moves. Each of the 13 modules was imported alone in a fresh runspace. These tests are regression checks. They cannot establish that arbitrary code changes or third-party processes are safe.

## M1-13 follow-up — exact command coverage

On 2026-12-17 the offline suite increased from 218 to 247 passing tests relative to 19f1dd0c962459e06d9322775cdbd7eae71ceb21. No failures, skips or inconclusive cases. Pester recorded **1,799 of 1,799 commands across all 13 modules (100%)**. Nine native checks passed and static analysis reported zero findings across 26 scripts and modules. The environment and versions above were unchanged.

The gate checks exact counts and module paths without exclusions. A separate two-command synthetic module with one unexecuted command caused the gate to fail despite a passing test. The denominator changed after separating CLI process construction, Windows ACL access and diagnostic field validation. Diagnostics now check required keys before alias allocation. Additional tests cover malformed projections, incomplete relationships, revisions, inconsistent pairs, pending files, failed stream cleanup and throttling.

Windows launcher arguments and ACL decisions were exercised with synthetic inputs. Linux tests verified that the native Windows identity and ACL calls fail on an unsupported platform. Native Windows execution, actual Azure behavior and exhaustive branch coverage remain unverified. No Azure write operation was added.

## Initial M1-13 Pester command coverage (19f1dd0)

| Module | Executed | Missed | Coverage |
| --- | ---: | ---: | ---: |
| Anonymization.psm1 | 69 | 9 | 88.46% |
| Arm-Client.psm1 | 198 | 5 | 97.54% |
| Azure-Authentication.psm1 | 66 | 12 | 84.62% |
| Capabilities.psm1 | 179 | 1 | 99.44% |
| Configuration.psm1 | 112 | 0 | 100.00% |
| Inventory-APIm.psm1 | 459 | 16 | 96.63% |
| Inventory-Fields.psm1 | 46 | 2 | 95.83% |
| Inventory-Output.psm1 | 235 | 40 | 85.45% |
| Logging.psm1 | 75 | 1 | 98.68% |
| Private-Storage.psm1 | 41 | 17 | 70.69% |
| Relationships.psm1 | 169 | 12 | 93.37% |
| Resource-Catalog.psm1 | 6 | 0 | 100.00% |
| Resource-Identity.psm1 | 15 | 2 | 88.24% |
| **Total** | **1,670** | **117** | **93.45%** |

This metric counts Pester-analyzed commands. It does not measure all branches, operating systems, API behavior or data combinations. Inventory-Output and Private-Storage merit further testing, especially malformed envelope combinations, platform ACLs and storage failure paths. The catalog is embedded data, so its six commands do not measure the completeness of its resource contracts.

## Acceptance evidence

| Plan cases | Result |
| --- | --- |
| TEST-001 to TEST-003 | Synthetic identity, authentication, pagination, retry and failure classification passed. |
| TEST-004 and TEST-008 | Secret canaries, private projections, diagnostics, alias handling, substitutions and malformed events passed. |
| TEST-005 | Linux private path, permission, interruption, pair integrity and concurrent file cases passed. Windows junction and ACL behavior remains unverified. |
| TEST-006 and TEST-007 | Synthetic revisions, relationships, scope blocks, XML and capability gaps passed. Workspace descendants remain blocked. |
| TEST-009 | Source imports and shared configuration tested. Package integrity, extraction and parity remain M1-14. |
| TEST-010 | NOT RUN. No write engine or runtime write guard is implemented. |

## Residual risks

- Use a trusted local directory and trusted ancestry throughout execution. Checks and digests cannot exclude all filesystem races, authenticate the producer or protect against later edits. A failed run can leave private files and must never be shared.
- The CLI executable, module files, host and process environment must be trusted. No live authentication, role setup, credential renewal or Windows launcher validation occurred.
- Legitimate metadata may itself contain sensitive text. No automatic external transfer is authorized. The diagnostic file still requires review and organizational permission.
- Coverage remains 46 of 76 resource types per side. The aggregate stays PARTIAL. Static dependency extraction and tier evidence cannot establish full migration safety.

See [reproduction commands](../../tests/README.md#m1-13-offline-review). Keep reports and operational outputs outside Git.
