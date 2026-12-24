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
| **M4-1** | Pure offline TUI selection model (`New-ApimTuiSelectionState`, filtering, toggling, eligible quick-select, dependency closure preview via `Get-ApimSelectionReview`, private `selection.json` export bound to `pairSha256` with an exclusive digest check) | `src/modules/Select-TuiModel.psm1`, `src/modules/Private-Storage.psm1` (`Write-ApimPrivateFile`), `src/modules/Plan-Migration-APIm.psm1` (`-SelectionOverride`) | Complete — zero Azure calls; unit-tested in `tests/Select-Tui.Tests.ps1` |
| **M4-2** | Zero-dependency cross-platform PowerShell 7.6+ terminal UI (`-Mode Select`) with injectable I/O for headless testing | `src/modules/Select-Tui.psm1`, `src/Azure-APIm-Migration-Tool.ps1`, `scripts/Build-Distribution.ps1` | Implemented — AST allowlist, `Distribution.Tests.ps1`, `PACKAGE_VERIFIED`; exact coverage baseline verified at M4-4.4; repeat for subsequent changes |
| **M4-3** | Policy & Tag write contracts (`OperationPolicy`, `ProductPolicy`, `Tag`, `TagApiLink`, `TagProductLink`, `TagOperationLink`, `ApiTagDescription`) | `Resource-Catalog.psm1`, `Plan-Approval.psm1`, `Execute-Migration-APIm.psm1`, `Validate-Migration-APIm.psm1` | Implemented — `Test-ResourceCatalog.ps1`, `Resource-Catalog.Tests.ps1`, `Plan-Approval.Tests.ps1`, `M4-ExtendedContracts.Tests.ps1`; exact coverage baseline verified at M4-4.4; repeat for subsequent changes |
| **M4-4** | Extended APIM resource write contracts (`ApiSchema`, `ApiVersionSet`, `ApiRelease`, `Backend`, `Logger`, `ServiceDiagnostic`, `ApiDiagnostic`, `PolicyFragment`) | `Resource-Catalog.psm1`, `Plan-Approval.psm1`, `Execute-Migration-APIm.psm1`, `Validate-Migration-APIm.psm1` | `Test-ResourceCatalog.ps1`, `P0-ZeroDeletion.Tests.ps1`, synthetic E2E; **blocked pending individual P0 qualification** (see section 4) |
| **M4-5** | Operational hardening: preflight `IdentityProvider` verification before `User` writes with external identities; read-only `-Mode Inventory` performance improvements (`HttpClient` reuse / bounded safe parallelism) | `Plan-Approval.psm1`, `Arm-Client.psm1`, `Inventory-APIm.psm1` | `PSSA_FINDINGS=0`, Pester 0 failures, `100%` combined actual command coverage (zero Linux skips; only established platform-specific Windows skips), CI green on `ubuntu-24.04` & `windows-latest` |

## 3. P0 / Rule 1 & Security Invariants
- **Offline selection**: `Select-TuiModel.psm1` and `Select-Tui.psm1` perform zero network or Azure CLI calls.
- **Private storage**: `selection.json` writes go through `Private-Storage.psm1` (`Write-ApimPrivateFile`), enforcing `Assert-ApimPrivateDirectory` and `Assert-ApimPrivateAccess` before and after opening the target file, without expanding the pinned `.Delete`/`.Move`/`.ReplaceFile` AST allowlist in `tests/Security-Boundary.Tests.ps1`.
- **Single-file packaging**: Every new module is explicitly listed in `scripts/Build-Distribution.ps1` and verified via `Distribution.Tests.ps1`.
- **Zero Azure deletions**: Every M4-3/M4-4 write contract must enforce `If-None-Match: *`, `SkipExisting` on equivalence, and block-on-drift without overwrite or delete.

## 4. M4-4 qualification gate (2026-12-22)

**P0: NEVER DELETE, OVERWRITE, REPLACE, ACTIVATE, OR OTHERWISE CHANGE AN EXISTING AZURE RESOURCE AS AN INDIRECT EFFECT OF A MIGRATION.** A success response or a mocked HTTP 201 is not proof of safety.

The eight M4-4 proposals are preserved in `CandidateWriteContracts` in the canonical resource catalog. They are **inventory/review only**, not members of the active `WriteContracts` allowlist. Default selection, TUI eligibility, execution approval and the last-mile ARM guard all continue to derive authority exclusively from `WriteContracts`. Manual selection or a forged approval cannot enable a candidate.

| Candidate | Blocking issue / qualification required |
|---|---|
| ApiRelease | Making a revision current changes traffic behavior of an existing API. An absent release ID does not make this safe. Exclude activation from migration; retain release metadata in inventory. |
| ApiVersionSet | Establish atomic create-only provider behavior and dependency ordering before API creation. |
| ApiSchema | Establish atomic create-only behavior and parent revision isolation; distinguish schema creation from schema replacement or API import. |
| Backend | Qualify credentials, proxy and nested external references; omission of confidential fields is not proof of equivalence. |
| Logger | Qualify credentials and external destinations without transferring secrets into public artifacts or connecting to the original telemetry sink by accident. |
| ServiceDiagnostic | A service-wide diagnostic can change telemetry for existing APIs. Do not enable it without proof of isolation and approved privacy constraints. |
| ApiDiagnostic | Can alter logging or data exposure on an existing API; verify isolation and destination mapping. |
| PolicyFragment | Verify references, secret-safe payloads and creation order ahead of dependent policies; no external policy links. |

Official references (ARM 2024-05-01):
- [API revisions and changing the current revision](https://learn.microsoft.com/en-us/azure/api-management/api-management-get-started-revise-api)
- [API Release List By Service (revision activation and rollback semantics)](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-release/list-by-service?view=rest-apimanagement-2024-05-01)
- [API Release Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-release/create-or-update?view=rest-apimanagement-2024-05-01)
- [API Schema Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-schema/create-or-update?view=rest-apimanagement-2024-05-01)
- [API Version Set Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-version-set/create-or-update?view=rest-apimanagement-2024-05-01)
- [Backend Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/backend/create-or-update?view=rest-apimanagement-2024-05-01)
- [Logger Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/logger/create-or-update?view=rest-apimanagement-2024-05-01)
- [Service Diagnostic Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/diagnostic/create-or-update?view=rest-apimanagement-2024-05-01)
- [API Diagnostic Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-diagnostic/create-or-update?view=rest-apimanagement-2024-05-01)
- [Policy Fragment Create or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/policy-fragment/create-or-update?view=rest-apimanagement-2024-05-01)

The reviewed versioned create-or-update documentation describes `If-Match` for updates but does not establish atomic `If-None-Match: *` enforcement on these endpoints. Do not infer provider behavior from a mock, status-code check after dispatch, or a preceding GET.

Next: qualify each candidate individually against P0 before moving it into the active list. A separate explicitly authorized isolated non-production validation is required if documentary evidence cannot establish safety; no live Azure access is authorized by this plan. The original 18 active M3/M4-3 contracts are unchanged by this checkpoint. This does not certify their behavior for every SKU or future provider version.

### M4-4 continuation

1. **M4-4.1 — Contract/risk review:** complete for the initial eight proposals; release activation disqualified.
2. **M4-4.2 — Preventive gate:** separate candidate and active contracts; keep candidate operations unavailable to execution.
3. **M4-4.3 — Offline regression:** validate the catalog, default selection, TUI, execution approval, direct boundary, existing M4-3 contracts and package.
4. **M4-4.4 — Qualification, TUI review and exact coverage:** TUI and exact coverage baseline verified at commit `f7e5576f965ce9570d0601aec9758de26f14b239`; all eight candidates remain disabled pending individual P0 qualification. No coverage exclusions or threshold relaxation.

#### M4-4.4 — TUI review and hardening

- Reuse the planner's strict selection-envelope parser; preserve explicit exclusions and reject stale, malformed or unknown selections instead of silently resetting them. Empty selections may be opened for editing but cannot be saved or planned. Ineligible pre-existing selections may be removed, not newly selected or saved.
- Verify the inventory pair again before saving. Reject changed selections with an exclusive file handle and SHA-256 comparison before truncation; require a new file if no selection existed. This is a concurrent-change guard, **not** crash-atomic file replacement. Invalid/incomplete saved data fails validation on reopening. Use only a private, single-owner working directory with ordinary non-aliased files; close other editors before saving. See the [crash-consistency investigation](feature-m5-v1.md#m5-38--local-selection-crash-consistency-investigation) for limits and safe recovery.
- Display blocking reasons before resource labels; sanitize control/format characters; keep all shortcuts visible at 40 columns; ignore edits and saves below 40×12 until resized. Preview describes dependency graph clearance only, never execution authorization. Errors use fixed operator-safe messages instead of exposing exception details.
- Retain the active allowlist of 18 write contracts. No Azure dispatch changes; the eight candidates remain inventory/review only. A separate ARM response fix preserves a documented secret-read error code when present, rather than misclassifying a denial as a transport failure.
- Native Linux PTY smoke test of the built single-file tool: select, review, save at 100×24; reopen and quit at 40×12 without modifying the selection. Synthetic offline fixtures only. Wide Unicode grapheme/cell-width layout and native Windows terminal behavior have not been validated.
- Verification: 402/402 Pester tests, no failures or skips, 5,085/5,086 commands (99.98%), catalog 9/9, zero PSScriptAnalyzer findings, `PACKAGE_VERIFIED`. The one missed command is the native Windows administrator-role check in `Private-Storage.psm1`; the test invokes real native identity/ACL methods on Windows. Linux cannot execute that command. Verify the Windows matrix and calculate actual cross-platform command coverage before closing this gate. No new Azure write candidate has been qualified.

- Subsequent native matrix [run 51157380638](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51157380638) at `f7e5576f965ce9570d0601aec9758de26f14b239`: Linux 402/402, zero skips, 5,089/5,090 commands; Windows 389 passed, zero failures, 13 existing platform-specific skips, 5,070/5,090 commands. The missing command lists are disjoint: 5,090/5,090 combined actual commands (100%), both jobs green. This is command coverage, not branch coverage, and applies only to that commit. Draft PR #3 remains unmerged.

### M4-5 continuation (in progress)

- **M4-5.1 (complete):** investigate target identity-provider read contracts and fail-closed preflight for external user identities.
- **M4-5.2 (implemented offline):** implement and test identity-provider verification without writing identity-provider configuration or exposing identity/tenant data.
- **M4-5.3 (serial baseline verified, optional paired GETs implemented offline):** profile read-only inventory, qualify safe client reuse and evaluate bounded concurrency without changing request scope or authorization.
- **M4-5.4:** complete offline regression, exact coverage, CI matrix and independent review before milestone closure.

#### M4-5.1 — Initial read-contract research

The existing `CredentialProvider` (`/authorizationProviders`) and `OpenIdConnectProvider` catalog entries do not represent developer portal identity providers. The documented ARM 2024-05-01 identity-provider resources are:

- [List By Service](https://learn.microsoft.com/en-us/rest/api/apimanagement/identity-provider/list-by-service?view=rest-apimanagement-2024-05-01): GET `/identityProviders`, paginated.
- [Get](https://learn.microsoft.com/en-us/rest/api/apimanagement/identity-provider/get?view=rest-apimanagement-2024-05-01): GET `/identityProviders/{identityProviderName}`.
- [User Create Or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/user/create-or-update?view=rest-apimanagement-2024-05-01): user identities expose an opaque provider identifier and a provider name, not a guaranteed tenant ID.
- [Microsoft Entra ID developer portal configuration](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-aad): supports Standard v2 and uses MSAL; allowed tenant configuration matters.

Implementation constraints: read required provider configuration only for planned new external-identity users; reuse the existing guarded GET boundary; block unknown provider, absent/incomplete/denied reads, and unresolved tenant compatibility. Do not create or update identity providers, request `listSecrets`, infer tenants from email or opaque identity IDs, treat matching client IDs as mandatory, or persist provider secrets, client IDs or tenant identifiers in diagnostic logs. Existing equivalent users remain read-only skips. Provider configuration alone cannot prove that a user creation will succeed; an HTTP 502 must remain a fail-stop outcome, not trigger a fallback or identity conversion.


#### M4-5.2 — Fail-closed user identity preflight

- Introduced a separate, read-only singleton contract in the resource catalog for `GET /identityProviders/aad` (stable ARM 2024-05-01). This is not an inventory resource, a write contract, or a secret-read contract. Only existing guarded ARM read transport can dispatch it; no arbitrary provider name or path.
- For a planned new user, reject invalid identity shapes, duplicate providers, unsupported external providers and unsafe states. The documented [User Create Or Update](https://learn.microsoft.com/en-us/rest/api/apimanagement/user/create-or-update?view=rest-apimanagement-2024-05-01) user state `deleted` removes identities and related entities; it is forbidden even if a new user ID is requested. Only explicit `active`, `blocked`, `pending` or omission are accepted.
- With no external identities or with Basic only, no provider queries are needed. With Aad, both service-scoped provider records must match the expected ID, name, type and provider kind, contain valid application GUIDs, use the same supported authority hostname, and specify the same single valid tenant label (GUID or DNS-style name). The optional sign-in tenant must be empty or match that label. The target must use MSAL or MSAL-2. Client IDs can differ. Multiple tenants, unresolved aliases, unsupported providers, absent/malformed metadata or failed reads block the creation. No Graph, identity conversion, provider updates or secret requests.
- The planner checks before it approves a new user creation, clears stale preflight authorization, and stops the whole proposed execution on a block. The final ARM create barrier independently rechecks immediately before PUT; previously equivalent users are still read-only skips. A successfully checked external-user create incurs up to four provider GETs (two preflight, two last-mile); future optimization must preserve the independent final check. No changes to the active 18 write-contract allowlist or eight disabled candidates.
- Only fixed diagnostic codes escape the check. Provider configuration is kept transiently in memory; neither raw response bodies nor tenants, client IDs, opaque identities, or secrets are returned in the diagnostic result. Tests use independently generated synthetic metadata and mocked transport.
- Limitations: this verifies configured single-tenant compatibility, not the user's actual tenant membership, identity uniqueness across every target user, application permissions, secret validity, authentication success, provider-side atomicity or future configuration changes. It is not proof that an Entra user PUT will succeed on Standard v2 or that a 502 is resolved. No live requests were made. Fail closed on uncertain evidence; never retry via a different identity or provider.
- Verification: final isolated full Linux suite 414/414, zero failures/skips, 5,194/5,195 commands (99.98%). The sole unexecuted command is the native Windows administrator-role check in Private-Storage.psm1. Catalog 9/9, PSScriptAnalyzer zero findings, standalone package verified. Fresh exact cross-platform coverage and independent review remain pending.


#### M4-5.3 — Read-only inventory performance

M4-5.2 native [CI run 51162300944](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51162300944), commit `547ca2af90cefbe6cea95080ac3d683e98b35136`, passed both jobs: Linux 414/414, no skips, 5,194/5,195 commands; Windows 401/414, 13 existing platform-specific skips, 5,175/5,195 commands. The missed commands are disjoint; combined measured command coverage was 5,195/5,195 (100%). No exclusions added.

1. **M4-5.3.1 — Baseline:** a network-isolated synthetic transport workload of 200 sequential cataloged User collection GETs per round, returning empty valid collection envelopes. A synthetic HttpMessageHandler counts constructions, dispatches and disposals; synthetic SecureString tokens; PowerShell 7.6.9. Four rounds, first treated as warm-up, same status/data assertions and route/method checks.
2. **M4-5.3.2 — Reuse:** the inventory invocation owns one read session across both roles, disposed in finally. Standalone reads retain a per-call lifetime. A dedicated HTTP client type is constructed by the existing guarded handler factory; a generic externally supplied HttpClient or mismatched timeout is refused before token acquisition. Cookie handling and redirect following remain disabled. Authorization is assigned on each individual request; no default bearer header, persistent token or response-body cache. Avoid rebuilding the full catalog at the HTTP guard for GET/PUT: only the POST action check uses it there. All existing route, scope, pagination and write guards remain. No session reuse for writes or secret reads.
3. **M4-5.3.3 — Initial serial checkpoint (superseded below).** Concurrency was initially deferred. Inventory traversals have parent/revision dependencies; token cache and role/collection hints are mutable, progress/logging and private publication are single-owner, and retry limits currently apply per request. Safe workers would require isolated authorization/cache ownership, deterministic merge, global throttling coordination and cancellation/drain tests. A parallel implementation has not been measured or qualified; effective concurrency remains one. Do not introduce arbitrary parallel dispatch or change the write paths to improve throughput.
4. **M4-5.3.4 — Throttling:** retain existing bounded Retry-After/backoff policy and retry budget. On a terminal 429 the read session blocks subsequent collection requests for the remainder of that run, before token acquisition or HTTP dispatch, including the other role. Return incomplete/failed evidence rather than false emptiness. A successful retry does not block later collections. No automatic fresh session or retry of writes. The conservative stop applies to the whole pair, not only a subscription. Start a new inventory only after the operator has addressed the throttle.
5. **M4-5.3.5 — Benchmark and regression:** synthetic CPU/allocation microbenchmark only, not a real Azure latency or throughput claim. Baseline: 200 clients, 200 GETs, 200 disposals per round; optimized: 1 client, 200 GETs, 1 disposal per round (99.5% fewer client constructions), with identical successful empty results. Initial elapsed samples (ms): baseline 1898/1451/981/927; optimized 1307/1187/871/776. Renamed factory repeat 1661/1152/904/834; final reviewed-handler factory repeat 1264/1159/1367/1272. Warm-round median varied from 871 to 1272 ms vs baseline 981 ms. Peak process working set was about 225 vs 229–239 MiB; no demonstrated memory or wall-time improvement across runs. Timing is indicative only, not controlled for runner load, and the mock deliberately has no TCP/TLS or Azure service latency. Connection reuse, DNS behavior and speed with a large live inventory remain unverified. No real Azure calls.

Public reference: [HttpClient lifetime guidelines](https://learn.microsoft.com/en-us/dotnet/fundamentals/networking/http/httpclient-guidelines), [ARM throttling and Retry-After](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/request-limits-and-throttling). Run-owned pooling avoids an unbounded process-wide pool; no additional DNS connection rotation is implemented in this checkpoint. Existing request timeout/limits remain unchanged. The independent synthetic benchmark is not runtime tooling. Final local Linux regression: 419/419, zero failures/skips, 5,211/5,212 measured commands (99.98%); sole missed command is Windows-native administrator-role check. Catalog 9/9, PSSA zero findings, package verified. Current native matrix and combined 100% gate pending.

#### M4-5.3.3 — Optional paired inventory GETs (2026-12-23)

The [serial baseline CI](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51236329543) passed at `8f278ff1fc9e56123d264189bdb64c0a70df9b6e`. Linux executed 5,211/5,212 commands and Windows executed 5,192/5,212. The missed lists are disjoint. Both jobs verified the package.

- `-Mode Inventory -MaxDetailConcurrency 2` permits two simultaneous asynchronous GETs for adjacent detail records in one service, scope and resource type. Default 1 retains serial behavior. Only cataloged singleton detail templates with distinct validated bindings qualify. Discovery, continuation pages, revision resolution, verification, secret reads and writes retain their previous execution paths.
- The coordinator acquires a token and initiates both HTTP tasks through the existing guard. Each request owns its authorization header. No PowerShell worker shares mutable caches, logs or projections. The coordinator waits for and disposes both responses and requests in input order. Response identities must match discovery before publication. A failure can leave one sibling already in flight. No incomplete collection is published as complete.
- When only one response fails, the existing bounded retry policy applies to that request after both settle. Two failed responses end the pair without retry. A terminal 429 blocks subsequent reads across the inventory, including when its sibling faults. Timeouts apply to each request. The design waits for outstanding work rather than cancelling the shared client.
- Integration benchmark with synthetic groups, 40 ms simulated latency per GET, one discovery plus 21 details per run. After one warm-up per mode, serial samples were 1093, 1061, 1012 ms and paired samples were 635, 589, 588 ms. Median elapsed time fell 44.5% for this workload. Each run preserved the 21 IDs in order, issued 22 GETs, reached peak concurrency 1 or 2 as configured and finished with zero active tasks. Process peak working set rose from 245 to 277 MiB across the shared test process. No isolated memory comparison or live Azure speed claim.
- Local tests exercise out-of-order completion, transport faults, sibling throttling, retry and suppression, serial fallback, odd tails, invalid bindings, foreign records, missing and swapped responses. Native CI and independent review remain separate M4-5.4 checks.

### M4-5.4 — Final offline hardening and independent review (2026-12-23)

- Native matrix [run 51241763190](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51241763190) at `73a0d084e83c21eebb10b66543e87bb2bef86450`: Linux 448/448, Windows 435/448 (13 established Linux-only skips), zero failures, PSSA zero findings, package verified. Linux covered 5,420/5,421; Windows 5,401/5,421. The actual missed-command lists have an empty intersection: 5,421/5,421 (100%) combined command coverage. This is the pre-hardening baseline; rerun the matrix on subsequent changes.
- **M4-5.4.1 — Unicode terminal rendering:** preserve the existing ASCII layout; truncate only at complete text-element boundaries, replace unmatched surrogate code units for display, retain control/format sanitization. Non-ASCII display width is deliberately overestimated (two cells per UTF-16 unit in a non-ASCII text element), not a universal terminal-width algorithm. This can truncate names earlier than necessary but avoids splitting surrogate pairs or combining sequences. Backspace removes a whole text element from the search filter. No selection authorization or Azure dispatch changes. Synthetic tests cover wide characters, emoji, combining marks, unmatched surrogates, minimum terminal dimensions and actual filter key sequences. Native Windows terminal glyph widths remain unverified.
- **M4-5.4.2 — Candidate qualification refresh:** rechecked the eight linked Microsoft Learn 2024-05-01 Create Or Update references above. Their request-header tables describe ETag-based update conditions; they do not document atomic create-only enforcement of `If-None-Match: *`. A preceding GET cannot eliminate a race. No provider request or write candidate is qualified by this evidence. Keep the existing eight candidate contracts outside the write allowlist. The candidate gate's synthetic end-to-end and last-mile rejection tests remain mandatory.

| Candidate | Additional prerequisite before any activation |
| --- | --- |
| ApiSchema | Evidence of schema-only creation in the exact revision with no replacement, API import or mutation of existing schemas |
| ApiVersionSet | Evidence that creation alone does not convert an existing API, change paths or modify version memberships; dependency scheduling |
| ApiRelease | Keep inventory-only: making a revision current changes the live API behavior; do not migrate release activation |
| Backend | Explicit destination-only URL and resource mapping, credential/proxy handling without persistence, no existing backend overwrite |
| Logger | Explicit approved destination sink and credential handling; no source telemetry routing |
| ServiceDiagnostic | Prove absence of effects on existing service APIs and unauthorized telemetry/data exposure |
| ApiDiagnostic | Prove parent/diagnostic isolation and no change to existing API logging behavior; destination logger mapping |
| PolicyFragment | Prove isolated creation, dependency ordering and bounded policy-reference/secret handling |

The table is a qualification backlog, not authorization to run provider experiments. Even a successful isolated test would not by itself establish a universal safety guarantee. No destructive test, cleanup, replacement, rollback, or live Azure action is scheduled by this checkpoint. Keep P0 absolute.

- **M4-5.4.3 — Independent review:** request review on the final draft PR head; triage actual findings and resolve relevant ones before closure. Request acceptance is not a completed review. Native terminal testing and bundled authorized non-production acceptance remain open.

- Final native [CI run 51330040913](https://github.com/pitinga/azure-apim-migration-tool/actions/runs/51330040913), code commit `fabff3956dd417340926e3c6036628d190c50bd1`: Linux 450/450, Windows 437/450 (13 established skips), zero failures, package verified and PSSA zero findings on both runners. The 1 Linux-only miss and 20 Windows-only misses are disjoint, giving 5,443/5,443 combined commands (100%). Copilot returned insufficient quota rather than a substantive review; independent review and operator live acceptance remain open. Do not enable any of the eight candidate contracts.


## M4-6 — Inventory throughput and operator-centered selection

P0 remains absolute: ZERO AZURE DELETIONS, NO SOURCE MUTATIONS, NO OVERWRITES. No candidate write contract is enabled by this work.

| Stage | Scope |
|---|---|
| M4-6.1 | Bounded asynchronous singleton-detail GET batches (1–8), ordered coordinator projection, no concurrent JSON writers, drain before retries and global throttle stop. Serial default until private provider validation. |
| M4-6.2 | Incremental terminal row rendering, clear keyboard commands, readable target/write status and API parent labels. Apply the PowerShell Skills 0.4.0 TUI guidance. Native terminal acceptance remains required. |
| M4-6.3 | Design API-root selection and mandatory closure in the planner, not just in the screen. Include operations, policies, schemas, revisions, tag descriptions, physical associations and required shared dependencies. Preserve existing selection envelopes or reject incompatible old selections explicitly. Missing, excluded, unqualified or ambiguous required items block the entire API. No silent partial migration. |
| M4-6.4 | Human-readable name and email labels in the private inventory JSON (operator authorized 2026-12-24); offline TUI rendering and search. Missing labels show an unavailable label. No label values in logs or public evidence. |
| M4-6.5 | Separate optional access migration (subscriptions, users and access relationships) from mandatory API completeness. Qualify target-specific logger mapping; do not infer identity or overwrite a logger. Treat release history and current revision activation separately; do not replay releases automatically. |
| M4-6.6 | Synthetic regression, exact combined command coverage, security review and private operator validation. Compare 1/4/8 concurrency, completeness, throttling and native rendering. |

An API release publishes or changes the current revision; it is not an ordinary additive copy. See [revisions](https://learn.microsoft.com/azure/api-management/api-management-revisions) and [release list](https://learn.microsoft.com/rest/api/apimanagement/api-release/list-by-service?view=rest-apimanagement-2024-05-01). No change to activation qualification. API ownership is distinct from shared dependencies and optional access. A root-only UI without corresponding planner and approval enforcement is insufficient. Existing child-scope gates must remain fail-closed throughout this work.

### M4-6.3 — API-root selection (offline implementation)

Select an API once. The shared ownership index includes its physical descendants and reverse tag links; shared dependencies are resolved through the existing graph. The TUI hides independent toggles for owned children, displays their count, and previews blocked plans. Planner and approval enforce the same closure, including for hand-edited selections. Do not automatically expand an API reached only from an access resource. Current revision aliases remain evidence only; historical release/revision resources without qualified contracts block approval. Source child collections and tag evidence must be complete.

Retain the selection envelope. An old selection with its API root and owned children is normalized in memory; saving explicitly persists the root-only selection. An isolated child selection requires explicit reselection. Recreate the plan and approval for any changed selection. Existing direct access selections remain possible until M4-6.5 separates optional access defaults.

The conservative shared Tag child-scope gate may block approval for a selected API when unrelated links exist. Do not remove that gate without qualified evidence. Inherited service-level policy equivalence, live drift, target completeness and logger mapping are not proved by this offline implementation. M4-6.6 must retain private operator validation and exact combined coverage gates. No new writes or Azure requests.


### M4-6.4 — User labels (offline implementation)

Operator approved storing User email, first name and last name in both private JSON inventories. The TUI shows available labels with the original ID and supports case-insensitive filtering by label or ID. No extra GETs; blank or missing labels are optional. The label order is email, first name, last name, to make email visible before a narrow row truncates. Selection is still ID-bound and saves no additional labels; IDs can themselves contain identifying text. Duplicate labels never imply identity equivalence. Offline reuse projection comparison excludes the new display labels to preserve existing preflight authority; live source metadata drift and existing live user identity/equivalence checks remain in force. No new writes or permission changes.

Inventory schema 2 is required. Schema 1 inventories must not be silently upgraded; selections, plans and approvals bound to an old inventory pair must not be reused. Capture a new pair in a fresh private directory. Keep the old files private; no automatic deletion. Both log schemas stay unchanged. Never include raw label values in diagnostics or public evidence.


### M4-6.5 & M4-6.6 — Optional access separation, logger mapping gate, release-history separation & offline coverage (2026-12-24)

- **Optional access separation (`Configuration.psm1`, `Plan-Approval.psm1`, `Plan-Migration-APIm.psm1`, `Select-TuiModel.psm1`, `Select-Tui.psm1`):** `OptionalAccessTypes` (`User`, `Group`, `GroupMember`, `Product`, `ProductPolicy`, `ProductGroupLink`, `ProductApiLink`, `TagProductLink`, `Subscription`) are excluded from `Export-ApimDefaultSelection` unless `-IncludeOptionalAccess` is passed. In the TUI, `OptionalAccess` items display an `Optional access` badge, are skipped by unfiltered `Select-ApimTuiEligible`, and are reported separately in `Get-ApimTuiPreview.OptionalAccess` and `Get-ApimSelectionReview`. Filtering to a specific access type in the TUI still permits marking visible eligible items of that type.
- **Target-specific logger mapping gate (`Configuration.psm1`, `Selection-Compatibility.psm1`, `Plan-Approval.psm1`):** `Logger`, `ApiDiagnostic`, `ServiceDiagnostic`, and items referencing a `Logger` receive `TARGET_LOGGER_MAPPING_REQUIRED` and are hard-blocked in `Test-ApimExecutionApproval` so destination logger identities are never inferred by name or overwritten. All eight M4-4 candidates remain disabled in `CandidateWriteContracts`.
- **Release history separation (`Plan-Migration-APIm.psm1`, `Selection-Compatibility.psm1`, `Plan-Approval.psm1`, `Select-TuiModel.psm1`):** `ApiRelease` records in an API bundle are counted in `ReleaseHistoryCount` / `ReleaseHistory` as inventory evidence only and are not enqueued or blocked as `OutsideClosure` children, while non-current `ApiRevision` records continue to block. Direct `ApiRelease` selection is explicitly blocked with `RELEASE_ACTIVATION_EXCLUDED`.
- **M4-6.6 Windows offline verification:** PowerShell 7.7.1 on Windows, `Test-ResourceCatalog.ps1` `9/9`, `PSScriptAnalyzer 1.25.0` `0` Error/Warning findings across 47 files, standalone `Build-Distribution.ps1` + `-Mode VerifyPackage` `PACKAGE_VERIFIED`, Pester `6.3.0` `462/475` passed (`0` failed, `13` established Linux-only skips), `5,713/5,733` commands (`99.65%`) with **zero** Windows-reachable missed commands (all 20 missed commands are the Linux-only `Azure-Authentication` / `Private-Storage` branches).
- **Remaining gates:** Linux CI matrix run to confirm 100% combined cross-platform command coverage, independent Copilot review (subject to quota), and operator-authorized private non-production live validation (1/4/8 concurrency, throttling, native terminal rendering).

### M4-6.7 — Guided 7-Step Wizard TUI & Product Bundle Ownership (2026-12-24)

- **Product bundle ownership (`Resource-Identity.psm1`, `Plan-Migration-APIm.psm1`):** `Get-ApimProductBundleIndex` maps owned physical Product children (`ProductPolicy`, `ProductApiLink`, `ProductGroupLink`) and reverse `TagProductLink` entries to their owning Product. Selecting a `Product` root in `selection.json` expands its owned bundle automatically in `Get-DependencyReview`, while direct physical-link selection still respects isolated link review boundaries.
- **Guided 7-step topological wizard (`Select-TuiModel.psm1`):** Orders selection into 7 steps (`1. APIs -> 2. Products -> 3. Subscriptions -> 4. Groups -> 5. Users -> 6. NamedValues -> 7. Review`) with reactive cascading recalculation:
  1. **APIs:** Selecting an API includes its owned hierarchy and reports reused target child counts; target conflicts (`TARGET_CONFLICT`), alternate-key collisions (`TARGET_COLLISION`), and unsupported children (`UNSUPPORTED_CHILD`) block the API.
  2. **Products:** Auto-preselected when all linked APIs are selected (`>= 1` API); blocked when any linked API is unselected (`UNSELECTED_API`) or standalone (`NO_LINKED_APIS`).
  3. **Subscriptions:** Auto-preselected when `properties.scope` targets a selected API or Product; blocked when targeting unselected items (`UNSELECTED_SCOPE`) or `/apis`.
  4. **Groups:** Custom groups linked to selected Products are locked `[F]` (`Locked = $true`); unlinked groups are blocked (`UNLINKED_GROUP`).
  5. **Users:** Users assigned as `ownerId` of selected Subscriptions are locked `[F]`; members of selected custom Groups are pre-selected as optional `[x]`; unlinked users are blocked (`UNLINKED_USER`).
  6. **NamedValues & Auto-Tags:** Named Values referenced by selected API/Product policies are locked `[F]`; unreferenced Named Values stay blocked (`UNREFERENCED_NAMED_VALUE`) unless a selected API/Product has a `DYNAMIC` policy expression (unlocking optional `[ ]` selection); referenced `Tags` are auto-locked behind the scenes.
  7. **Review:** Consolidated summary (`APIs`, `Products`, `Subs`, `Groups`, `Users`, `NamedValues`, `AutoTags`, `New`, `Reused`, `Unknown`) and full selected-item list before saving.
- **Friendly visual UX (`Select-Tui.psm1`):** Stepper bar (`[1.APIs(N)] > ...`), `[x]`/`[ ]`/`[F]`/`[!]` markers, target reuse/new/conflict badges (`= Reused on target`, `+ New on target`, `! Conflict on target`), cursor-row `Why:` reason inspector, step shortcuts (`Tab`/`Shift+Tab`/`n`/`b`/`Left`/`Right`/`1`..`7`), and `NO_COLOR`/`TERM=dumb`-safe ANSI styling on live console output.
- **Windows offline verification:** PowerShell 7.7.1 on Windows, `Test-ResourceCatalog.ps1` `9/9`, `PSScriptAnalyzer 1.25.0` `0` Error/Warning findings across 47 files, standalone `Build-Distribution.ps1` + `-Mode VerifyPackage` `PACKAGE_VERIFIED` (`EXIT=0`), Pester `6.3.0` `465/478` passed (`0` failed, `13` established Linux-only skips), `6,626/6,646` commands (`99.70%`), with **zero** Windows-reachable missed commands.
