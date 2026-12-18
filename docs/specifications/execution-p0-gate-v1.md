> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M3-1 — Execution P0 Gate & Write Contracts v1

**STATUS: Specified (M3-1). Azure writes remain BLOCKED until M3-2 (transport guard) and M3-3 (synthetic adversarial P0 qualification) pass.**

**RULE 1 — P0 / ZERO AZURE DELETIONS / NON-NEGOTIABLE.** Never delete, remove, purge, replace, overwrite, unlink, or cause the loss of any Azure resource, APIM configuration, data, or relationship in either instance, including service-generated resources and associations. Source is strictly read-only; destination is strictly additive create-only. When safety cannot be established and enforced before execution, BLOCK the affected operation.

Canonical security policy: [SECURITY.md](../../SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification).

---

## 1. M3 POC Create-Only Write Contracts (`api-version=2024-05-01`)

All target writes in the M3 POC slice (Developer Classic → Standard v2) are restricted to the 11 cataloged operations below. Every target request MUST target the validated destination APIM service ARM prefix under `https://management.azure.com` with `api-version=2024-05-01`.

### Hard Header Invariants (All Target `PUT` Requests)
- **`If-Match` is PERMANENTLY FORBIDDEN**: Azure APIM `2024-05-01` uses `If-Match` (including `If-Match: *`) to authorize updating/overwriting an existing entity. The P0 transport guard MUST reject any request containing an `If-Match` header.
- **Create-only precondition (`If-None-Match: *`)**: Required on all 8 entity `PUT` contracts (`NamedValue`, `User`, `Group`, `Api`, `Operation`, `ApiPolicy`, `Product`, `Subscription`). If the target entity already exists, ARM/APIM returns `412 Precondition Failed` (or `409 Conflict`), which triggers immediate fail-stop without overwrite or deletion.
- **Link-only additive `PUT` contracts**: `GroupMember`, `ProductApiLink`, and `ProductGroupLink` accept no request body and add a single association edge (`200 OK` if already linked, `201 Created` if newly linked) without modifying or removing sibling associations or entities. `If-Match` remains forbidden; live preflight `GET` verifies parent and endpoint existence before dispatch.

### Resource Contract Matrix

| Order | ResourceType | Method | Relative Path | Precondition | Query Params | LRO `202` | Allowlisted `properties` | Forbidden / Blocked | Side Effects & Notes |
| :---: | :--- | :---: | :--- | :--- | :--- | :---: | :--- | :--- | :--- |
| 1 | `NamedValue` | `PUT` | `/namedValues/{namedValueId}` | `If-None-Match: *` (no `If-Match`) | `api-version=2024-05-01` | Yes (`200`/`201`/`202`) | `displayName`, `value`, `secret`, `tags` | `keyVault` (Key Vault-backed Named Values are **BLOCKED** in M3 under `SEC-004`) | Secret values fetched transiently in memory via source `listValue`; never logged or persisted. |
| 2 | `User` | `PUT` | `/users/{userId}` | `If-None-Match: *` (no `If-Match`) | `notify=false`, `api-version=2024-05-01` | No (`200`/`201`) | `email`, `firstName`, `lastName`, `state`, `note`, `identities` | `password`, `confirmation`, `notify=true` | `notify=false` prevents unsolicited emails. Built-in admin user (`1`) excluded from creation unless explicitly verified. |
| 3 | `Group` | `PUT` | `/groups/{groupId}` | `If-None-Match: *` (no `If-Match`) | `api-version=2024-05-01` | No (`200`/`201`) | `displayName`, `description`, `type`, `externalId` | Built-in groups (`administrators`, `developers`, `guests`) and `type=system` **BLOCKED** from creation | Only custom/external groups are created; built-in groups are referenced/reused read-only. |
| 4 | `GroupMember` | `PUT` | `/groups/{groupId}/users/{userId}` | Link-only additive (no `If-Match`, empty body) | `api-version=2024-05-01` | No (`200`/`201`) | *(empty body)* | Any body payload; any `DELETE` | Strictly adds membership edge; cannot remove other members. |
| 5 | `Api` | `PUT` | `/apis/{apiId}` | `If-None-Match: *` (no `If-Match`) | `api-version=2024-05-01` | Yes (`200`/`201`/`202`) | `displayName`, `description`, `serviceUrl`, `path`, `protocols`, `subscriptionRequired`, `subscriptionKeyParameterNames`, `apiType`, `apiRevision`, `apiRevisionDescription`, `isCurrent`, `authenticationSettings` | `format`, `value`, `wsdlSelector`, `import` (OpenAPI/WSDL import **PERMANENTLY FORBIDDEN** on writes to prevent unmatched operation removal) | Metadata-only create; operations are created individually via `Operation` contract. |
| 6 | `ApiPolicy` | `PUT` | `/apis/{apiId}/policies/policy` | `If-None-Match: *` (no `If-Match`) | `api-version=2024-05-01` | No (`200`/`201`) | `format` (`rawxml` or `xml`), `value` | Non-singleton policy names (`policyId != 'policy'`); `xml-link`/`rawxml-link` external URLs | Staged **before** `Operation`, `ProductApiLink`, and `Subscription` to prevent an unguarded operational API exposure window. |
| 7 | `Operation` | `PUT` | `/apis/{apiId}/operations/{operationId}` | `If-None-Match: *` (no `If-Match`) | `api-version=2024-05-01` | No (`200`/`201`) | `displayName`, `method`, `urlTemplate`, `description`, `templateParameters`, `request`, `responses`, `policies` | Unlisted fields | Created under newly created target API after `ApiPolicy`; never replaces existing operations. |
| 8 | `Product` | `PUT` | `/products/{productId}` | `If-None-Match: *` (no `If-Match`) | `api-version=2024-05-01` | No (`200`/`201`) | `displayName`, `description`, `terms`, `subscriptionRequired`, `approvalRequired`, `subscriptionsLimit`, `state` | Unlisted fields | **Known APIM side effect**: creating a Product can auto-generate built-in `administrators` group association and/or default subscriptions. **MUST BE PRESERVED** — never deleted or cleaned up (Rule 1). |
| 9 | `ProductGroupLink` | `PUT` | `/products/{productId}/groups/{groupId}` | Link-only additive (no `If-Match`, empty body) | `api-version=2024-05-01` | No (`200`/`201`) | *(empty body)* | Any body payload; any `DELETE` | Strictly adds group association; preserves auto-generated `administrators` link. |
| 10 | `ProductApiLink` | `PUT` | `/products/{productId}/apis/{apiId}` | Link-only additive (no `If-Match`, empty body) | `api-version=2024-05-01` | No (`200`/`201`) | *(empty body)* | Any body payload; any `DELETE` | Strictly adds API association; staged after `ApiPolicy`. |
| 11 | `Subscription` | `PUT` | `/subscriptions/{sid}` | `If-None-Match: *` (no `If-Match`) | `notify=false`, `api-version=2024-05-01` | No (`200`/`201`) | `displayName`, `scope`, `ownerId`, `state`, `allowTracing`, `primaryKey`, `secondaryKey` | `sid = 'master'`; `scope = '/apis'` (all-APIs excluded by default in M3); `notify=true` | `scope` and `ownerId` remapped to target service-relative paths (`/products/{productId}`, `/apis/{apiId}`, `/users/{userId}`). Both keys transferred in memory from source `listSecrets`; never logged or persisted. |

---

## 2. Allowlisted Read-Only Source Secret Actions (`api-version=2024-05-01`)

Source remains strictly read-only. In addition to M1 `GET` operations, only the following two documented read-only `POST` actions are allowlisted — bounded by explicit `RoleModeMatrix` contracts in `Resource-Catalog.psm1` (`SubscriptionListSecrets` on `Source` in `Execute`/`Validate` and `Target` in `Validate` only; `NamedValueListValue` on `Source` in `Execute` only — never `Target + Execute`):

| ActionId | ResourceType | Method | Relative Path | Query Params | Response Fields Used | Required Azure Action |
| :--- | :--- | :---: | :--- | :--- | :--- | :--- |
| `SubscriptionListSecrets` | `Subscription` | `POST` | `/subscriptions/{sid}/listSecrets` | `api-version=2024-05-01` | `primaryKey`, `secondaryKey` | `Microsoft.ApiManagement/service/subscriptions/listSecrets/action` |
| `NamedValueListValue` | `NamedValue` | `POST` | `/namedValues/{namedValueId}/listValue` | `api-version=2024-05-01` | `value` | `Microsoft.ApiManagement/service/namedValues/listValue/action` |

### Forbidden Secret & Mutation Actions (Unconditionally Blocked)
- `regeneratePrimaryKey`, `regenerateSecondaryKey` (never mutate keys on source or target)
- Any `POST` action not explicitly listed in the table above (e.g., `backup`, `restore`, `applynetworkconfigurationupdates`, `tenant/configuration/deploy`, `generateSsoUrl`, `getSharedAccessToken`)
- Any `DELETE` or `PATCH` verb on either instance

### In-Memory Secret Hygiene
- Secret values returned by `listSecrets` and `listValue` MUST remain in memory only for the duration of the single resource creation or boolean equality check.
- Never write secret values to `plan.json`, `source.json`, `target.json`, `migration-private.log`, `migration-ai.jsonl`, stdout, stderr, warnings, or exception messages.
- Secret-read requests send an empty body (`Content-Length: 0`) and never place secrets in URLs, query strings, or CLI arguments.

---

## 3. Pre-Execution Transport Guard Contract (M3-2 — `Arm-Client.psm1`)

All outbound ARM HTTP calls MUST flow through a single deny-by-default gate immediately preceding the sole AST-pinned `$Client.SendAsync($request)` call in `src/modules/Arm-Client.psm1` (verified by `tests/Security-Boundary.Tests.ps1`).

Before constructing or dispatching any non-`GET` request, the guard MUST assert all of the following (fail-closed on any violation):
1. **Execution context**: Non-`GET` requests require an explicit, verified in-memory execution or validation context (never callable from `Inventory`, `AnalyzeSelection`, `CreatePlan`, or `VerifyApproval`).
2. **Role & verb binding**:
   - `Source`: only `GET` or allowlisted `SecretReadContracts` (`POST` with empty body).
   - `Target`: only `GET` (preflight/LRO polling/validation), allowlisted `SecretReadContracts` (`Validate` only), or allowlisted `WriteContracts` (`PUT` during `Execute` only).
   - `DELETE`, `PATCH`, `HEAD`, `OPTIONS`, and uncataloged `POST`/`PUT` are unconditionally rejected.
3. **Origin, path & redirect safety**:
   - Exact authority `https://management.azure.com`, no userinfo, no fragment, `AllowAutoRedirect = $false`, `UseCookies = $false`.
   - Path must begin with the exact validated source or target APIM service ARM ID and match the cataloged URI template with validated route segments (`Test-ApimResourceSegment`).
   - Query string must match the exact allowlisted parameters for that contract (including exact `api-version=2024-05-01` and `notify=false` where specified).
4. **Header & precondition enforcement**:
   - `If-Match` MUST be absent.
   - `If-None-Match: *` MUST be present for every contract where `Precondition = 'IfNoneMatchWildcard'`.
5. **Payload allowlist & forbidden-field check**:
   - Request JSON body (for entity creates) MUST contain only `properties` with keys strictly within the contract's `AllowedProperties` and zero keys in `ForbiddenProperties`.
   - Link-only contracts (`GroupMember`, `ProductApiLink`, `ProductGroupLink`) and secret-read actions MUST have an empty body.
6. **Plan-item binding**:
   - Every target `PUT` MUST reference an explicit, verified item stamped `PreflightVerified = $true` by the approved execution preflight (`Test-ApprovedPlanItem`), with canonical `;rev=`/`@` escaping (`[uri]::EscapeDataString`), `isCurrent` blocked on `;rev=` creates, and `Subscription.ownerId` matching `\A/users/[A-Za-z0-9_.~@-]+\z`.
7. **LRO (`202 Accepted`), HTTP `200` Tripwire & Retry fail-stop**:
   - LRO polling uses `GET` only against a validated `https://management.azure.com` polling URI (`Azure-AsyncOperation` or `Location`), respecting `Retry-After` delays, accepting `200`/`201` terminal resource bodies on `Location` polls, and failing closed (`UNCERTAIN_WRITE_OUTCOME` / `LRO_FAILED` / `LRO_TIMEOUT`) without retry.
   - HTTP `200` returned for an `IfNoneMatchWildcard` entity create fails closed as `UNCERTAIN` (`OVERWRITE_SUSPECTED`) rather than `CREATED`.
   - Permanent authorization failures (`401`/`403`) and precondition/conflict responses (`412`/`409`) are **never retried** and immediately trigger fail-stop.
   - Uncertain write outcomes (timeout, transport exception, `5xx` after dispatch) are **never blindly overwritten**; execution stops immediately and retains all resources.
8. **Run-scoped credential hygiene**:
   - `Get-ApimReadToken` caches `SecureString` copies per subscription in a run-scoped hashtable passed through `Execute` and `Validate` (`Azure-Authentication.psm1`, refreshed with a 120s expiry margin and disposed in `finally`) without extending storage or logging lifetime.

---

## 4. Execution Approval & Preflight Contract (M3-4 — `Plan-Approval.psm1`)

- M2's `APPROVE_REVIEW_ONLY` decision in `approval.json` remains permanently non-executable (`Executable = $false`) and MUST be rejected by `-Mode Execute`.
- Execution requires a separate explicit local approval file (`execution-approval.json`, owner-restricted ACLs, UTF-8 without BOM, max 8 KiB, no duplicate/extra properties) with:
  - `schemaVersion`: `1`
  - `decision`: `"APPROVE_EXECUTION_ADDITIVE_ONLY"`
  - `planSha256`: exact lowercase SHA-256 of `plan.json`
- Before the first target write, `-Mode Execute` MUST:
  1. Re-verify `plan.json` against the current private inventory pair and `selection.json` within the local freshness window.
  2. Verify zero unresolved blockers for the selected M3 slice.
  3. Run a live **read-only (`GET`-only) preflight** against source and target to confirm service identities, SKU compatibility, unchanged source items (projected metadata + derived `GroupMember` items from `GroupMember` graph relationships, while allowing single current `ApiRevision` defaults and `ID_OCCUPIED` built-in groups verified as `SkipExisting`), non-existence of target entities to be created, and property equivalence on non-link `SkipExisting` targets (`Test-ApimRecordEquivalence` intentionally skips secret `NamedValue.value` because ARM `GET` does not return secret values and `NamedValueListValue` is disallowed on `Target`; `Subscription` `primaryKey`/`secondaryKey` are verified separately during `Validate` via `KeysMismatched`).
  4. Verify both local log sinks (`migration-private.log` and `migration-ai.jsonl`) are writable, writing and flushing `RESOURCE_WRITE_STARTED` **before** dispatching each target write.

---

## 5. Official Documentation References & Verification Limits

Contracts above were verified against Microsoft Learn Azure API Management REST API (`api-version=2024-05-01`) documentation on 2026-12-17:
- `Named Value - Create Or Update` (`PUT /namedValues/{namedValueId}`) & `Named Value - List Value` (`POST .../listValue`)
- `User - Create Or Update` (`PUT /users/{userId}?notify=false`)
- `Group - Create Or Update` (`PUT /groups/{groupId}`) & `Group User - Create` (`PUT /groups/{groupId}/users/{userId}`)
- `Api - Create Or Update` (`PUT /apis/{apiId}`), `Api Operation - Create Or Update` (`PUT /apis/{apiId}/operations/{operationId}`), `Api Policy - Create Or Update` (`PUT /apis/{apiId}/policies/policy`)
- `Product - Create Or Update` (`PUT /products/{productId}`), `Product Api - Create Or Update` (`PUT /products/{productId}/apis/{apiId}`), `Product Group - Create Or Update` (`PUT /products/{productId}/groups/{groupId}`)
- `Subscription - Create Or Update` (`PUT /subscriptions/{sid}?notify=false`) & `Subscription - List Secrets` (`POST .../listSecrets`)

### Verification Limits
- Documentation verification establishes the intended REST contract, not live tenant behavior.
- Specifically, live `If-None-Match: *` enforcement across all 8 entity endpoints on Developer Classic and Standard v2 (as opposed to APIM's `If-Match`-omitted behavior) and actual service-generated side effects on `Product` creation remain **unverified against live Azure** until operator-authorized M3-8. If any endpoint rejects `If-None-Match: *` in live testing, execution MUST fail closed and that endpoint MUST be re-qualified before proceeding.
