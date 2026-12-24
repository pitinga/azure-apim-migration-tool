> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never publish real environment data or evidence, even when anonymized. Operational files remain private and outside Git. [AGENTS.md](../../AGENTS.md) applies without exception.

# M5 — Comparative validation and release readiness

M5 may advance offline while M4 review and operator testing remain open. It does not enable any additional write contracts or authorize deployment.

**P0 — ZERO DELETIONS, OVERWRITES OR INDIRECT LOSS. NO EXCEPTIONS.** The comparison is a detective control, not a replacement for preventive runtime guards. The absence of observed loss is not proof of zero deletion.

| Stage | Scope | Acceptance |
|---|---|---|
| M5-1 | Offline, before/after comparative inventory validation | Verify both private inventory pairs, chronology and role binding; report counts for retained, missing, changed and added records/relationships; distinguish unavailable evidence; no network, writes, identifiers or secrets in the report |
| M5-2 | Synthetic regression and operator validation procedure | Run isolated unit, integration, standalone-package and P0 tests; document live acceptance without exposing real evidence |
| M5-3 | Security and independent review | Verify P0 boundaries, file integrity, privacy, no new writes; independent review of final M4/M5 head and resolution of findings before release |
| M5-4 | Single-file distribution | Deterministic build, verified extraction, manifest/hash checks, pinned dependencies, Linux/Windows CI; no public operational artifacts |
| M5-5 | Release decision | All gates satisfied, supported scope documented, license decision, operator-authorized live verification and explicit authorization to release |

## M5-1 — Snapshot comparison

`Validate-Migration-APIm.psm1` exposes `Compare-ApimInventorySnapshot`. The launcher offers `-Mode CompareInventory` with two explicit private directories. Both must contain independently captured source/target pairs using the same schema and the same source and target service identities; the baseline must precede the later snapshot. Pair digests detect accidental corruption, not malicious re-signing or Azure authenticity. File access and envelope validation reuse the existing private inventory boundary. Comparison never contacts Azure and does not create, change or remove inventory files.

Resources are compared by type, ARM identity and parent identity, with metadata, references and field availability checked structurally. Relationships compare endpoints, kind, resolution and evidence; ordering of provenance and link ID lists is irrelevant. Only two complete collections (or two complete relationship graphs) are comparable. Counts are per role, not per service name or resource ID. Unavailable collections are not assumed empty. Deferred collections and unresolved edges are reported separately.

| Result | Meaning | Exit |
|---|---|---|
| OBSERVED_MATCH | No observed loss/change on either side or addition on source, within compared evidence; target additions are separately counted, **not** validated against approval | 0 |
| DRIFT | Observed missing or changed record/relationship, or source addition; takes precedence over incomplete evidence | 2 |
| INCOMPLETE | No observed drift, but collection/relationship evidence is incomplete or unresolved | 2 |
| INVALID_INPUT | Invalid, mismatched, duplicated or incorrectly ordered snapshot evidence | 2 |

Missing mandatory CLI arguments or package failures return exit 1. Every result explicitly indicates that P0 is not certified and secrets were not compared. Even a match may have deferred collections, unobserved fields, unobservable changes, transient delete/recreate, non-atomic captures or concurrent external mutations, unverified target additions, and gaps outside the inventory model. This tool never repairs drift. Run existing approved-plan validation separately, including in-memory secret verification where supported. Do not use the aggregate output as authorization to execute.

## M5-2 — Private operator checklist (NOT RUN)

Current scope is limited to the 18 already-enabled write contracts. The eight M4 candidates (`ApiSchema`, `ApiVersionSet`, `ApiRelease`, `Backend`, `Logger`, `ServiceDiagnostic`, `ApiDiagnostic`, `PolicyFragment`) remain blocked. Inventory coverage is not write coverage. Do not interpret tier compatibility metadata as proven behavior.

Use the same verified standalone package for the whole validation. Keep all inventory directories, plans, execution results and diagnostics outside Git; do not post them on public GitHub even with masking.

1. Verify the package with `-Mode VerifyPackage`.
2. With pre-existing source read and target read/write permissions, capture a baseline inventory into a new private directory using `-Mode Inventory`. Review gaps and block affected operations.
3. Select explicitly approved resources, review dependencies and compatibility, and complete the existing additive approval process. Do not enable blocked contracts. Execute only in an authorized non-production environment and monitor the preventive P0 checks. Stop on any uncertainty or failure; no destructive rollback.
4. Run the existing `-Mode Validate` for the approved selection and verify supported subscription keys in memory. It is not a complete state verification.
5. Capture both services again into a distinct private directory, then compare:

```powershell
pwsh -NoProfile -NonInteractive -File ./Azure-APIm-Migration-Tool.ps1 -Mode CompareInventory -BaselineInventoryDirectory $BeforeDirectory -InventoryDirectory $AfterDirectory
```

6. Investigate every reported drift or gap privately. Verify expected target additions against the approved plan; verify source is unchanged. Re-run only the approved additive workflow when justified and repeat fresh inventory/validation. Observe service-generated resources, access relationships and existing resources explicitly; a snapshot match alone is insufficient.
7. Record results privately for human review. Never publish operational evidence. Do not declare M5 complete until independent review, final CI, live tests and release decision are satisfied.

### Command reference

Run each phase separately; do not turn these commands into an unattended sequence. Set the variables locally with authorized test inputs, use private directories, review the results between steps, and retain the baseline unchanged. The AnalyzeSelection result is a review-only assessment. The explicit execution approval switch is for the operator's independently reviewed, authorized additive scope only.

```powershell
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode VerifyPackage
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode Inventory -SourceResourceId $SourceResourceId -TargetResourceId $TargetResourceId -OutputDirectory $BeforeDirectory
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode Select -InventoryDirectory $BeforeDirectory
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode AnalyzeSelection -InventoryDirectory $BeforeDirectory
# Only after explicit operator review and authorization:
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode Execute -InventoryDirectory $BeforeDirectory -ApproveExecution -OutputDirectory $ExecutionLogDirectory
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode Validate -InventoryDirectory $BeforeDirectory -OutputDirectory $ValidationLogDirectory
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode Inventory -SourceResourceId $SourceResourceId -TargetResourceId $TargetResourceId -OutputDirectory $AfterDirectory
pwsh -NoProfile -File ./Azure-APIm-Migration-Tool.ps1 -Mode CompareInventory -BaselineInventoryDirectory $BeforeDirectory -InventoryDirectory $AfterDirectory
```

## M5-3 — Independent review remediation (2026-12-23)

Review findings are tracked by their identifiers below. Publish only generic conclusions and independently synthetic test results, never the review input or operational evidence.

| Stage | Findings | Disposition |
|---|---|---|
| M5-3.1 | REV-008 | Remove raw exception details from launcher output, inventory error callbacks and plan/approval progress. Preserve fixed codes and a fixed stale-inventory hint. Synthetic canary regression tests cover normal and Debug output. |
| M5-3.2 | REV-004, REV-007 | Add native Windows ACL tests for explicit and inherited foreign grants, plus revision identity acceptance and rejection cases. Windows execution requires native CI. Neither change opens a write path. |
| M5-3.3 | REV-010, REV-011 | Encode selection content before truncation; flush the existing exclusive handle to disk. Invalid encoding cannot damage the prior selection. Power-loss or I/O interruption is not crash-atomic; retain the digest guard rather than introduce an unqualified path-replacement race. Existing Unicode text-element handling remains conservative; native terminal rendering stays open. |
| M5-3.4 | REV-001, REV-002, REV-003 | Provider-side atomic conflict semantics and service-generated side effects still require independent, private qualification. All eight candidate contracts remain blocked. Do not attempt a destructive conflict experiment or publish real evidence. |
| M5-3.5 | REV-012, REV-016 | Snapshot comparison role/capture-order tests and M5 offline comparison already exist; retain regression coverage. Live/release acceptance is not complete. |
| M5-3.6 | REV-005, REV-006, REV-009, REV-013 through REV-015, REV-017 | Unimplemented resource coverage and cross-tenant support remain scoped follow-up. Token lifetime hygiene relies on existing finally/disposal boundaries; no demonstrated leak requires a lifecycle change. Signing and license require an owner decision. Copilot substantive review remains pending due to quota. APIOps CLI remains rejected for writes; reassess only with new evidence and explicit scope. |

**Release gate:** no approval by inference from offline tests. Require native CI, independent review of corrections, private live qualification where safe, and explicit owner authorization. No Azure access or write-scope expansion in this remediation.

### M5-3.7 — Independent differential review and additional remediation

- Review base: `8623e93b29660825aaec70e285e60f6e20c319dc`. The [CI matrix](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51402078674) passed: Linux 453/453, Windows 440/453 (13 established platform skips), no failures. Exact union of measured commands: 5,445/5,445. Native ACL tests ran as part of the Windows suite.
- A separate review agent inspected the corrected diff and reproduced one additional medium-severity confidentiality issue with a synthetic HTTP response: an arbitrary alphanumeric provider error code could reach execution progress and output. The original exception-message fixes remain valid. No new P0 bypass was identified in the reviewed diff; this is not provider-side qualification.
- Remediation: central read-only allowlist of recognized ARM diagnostic codes; output only canonical values after exact ordinal matches. Unknown, non-string or case-variant codes become `UNKNOWN_ARM_ERROR`; local exceptions use `TRANSPORT_FAILED` rather than arbitrary exception type names. Retain HTTP status and existing stop classification. Added synthetic canaries for both provider code and message, including normal execution progress, result and both logs. No REST endpoint, method, header or enabled write contract changed.
- This independent agent review is distinct from Copilot; the latter remains blocked by quota. Provider behavior, native terminal rendering, release authenticity and license decisions remain open.

### M5-3.8 — Local selection crash-consistency investigation

- Verified the existing exclusive-handle/SHA-256 guard against a competing .NET open and invalid encoding. Added synthetic interruption-image tests: truncated selection JSON blocks both TUI load and planning; neither silently replaces the invalid file. Existing plan/approval digest binding must remain unchanged.
- A network-isolated Linux experiment with independently synthetic files demonstrated that a pathname can be replaced using same-directory `File.Move(..., overwrite: true)` while a handle opened with `FileShare.None` still refers to the old contents. The locked handle read the old value and the path read the new value. A check on the former handle therefore does not establish a compare-and-swap on the path. [File.Move API contract](https://learn.microsoft.com/dotnet/api/system.io.file.move) offers overwrite, not an expected-digest condition.
- Decision: retain the in-place exclusive digest check, strict pre-encoding and durable flush. Do not introduce temporary-file replacement, an unqualified journal, lockfile protocol, or a new dependency in this milestone. A cooperative transaction design would need to update all readers/writers and qualify recovery, durability, same-filesystem semantics and non-cooperative editors on each supported OS/filesystem. No universal crash-atomic or malicious-concurrent-writer guarantee is made. Hard-link aliases are not reliably detected by existing link checks; use private, single-owner directories with ordinary non-aliased files and no parallel external edits.
- If a save is interrupted or the selection is invalid, stop rather than attempting execution. Retain the damaged local run for private investigation and capture a fresh inventory in a separate private directory; reselect and review explicitly. No automatic repair, destructive rollback, or reuse of a stale approval. REV-010 remains a documented limitation, not a fully solved durability problem.

## M5-4 — Verified standalone preview checkpoint (2026-12-23)

The native [CI matrix](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51330040913) passed at code commit `fabff3956dd417340926e3c6036628d190c50bd1` with 450 Linux tests, 437 Windows tests and 13 established platform skips, zero failures and 100% combined command coverage. Rebuilt the single-file unsigned preview from verified source/build blob hashes with no network; byte-identical to the previous isolated build. Package verification passed. SHA-256: `a94f6d58d594c04f120d423ffe5f15cad28cebd36dda1c52d13798ea408185a1`. This is a test preview, not a release. Verify the hash and independently trusted source provenance before use. Do not bypass execution policy or other security controls. Independent review is open (Copilot reported insufficient quota); live acceptance and release approval remain NOT RUN.

### M5-4 — Remediated standalone preview

The corrected preview incorporates M5-3.7. Two isolated builds from the same reviewed Git index were byte-identical; both returned `PACKAGE_VERIFIED`. Independently compared all 21 embedded module bytes and SHA-256 manifest entries against their staged source blobs and verified the archive digest. Package SHA-256: `532d1c46a9dd9b79f7f76b5772e7a924fa5534b59791b3871c36d1238e119eaf`. This supersedes the earlier unsigned test preview. The user must verify source provenance and the checksum before testing; no execution-policy bypass, public release, automatic migration or private operational evidence. Current native CI and authorized live acceptance remain required.
