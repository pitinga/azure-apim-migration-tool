> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-7 — Inventory transport v1

**P0 — ZERO DELETIONS. GET ONLY ON BOTH SIDES.** No publisher, changes to permissions, secret actions, generic request interface or live authorization.

## Module boundary

[Arm-Client](../../src/modules/Arm-Client.psm1) exports Invoke-ApimInventoryRead. Supply SourceResourceId, TargetResourceId, Role (Source or Target), ResourceType and Data (a writable reference). Operation defaults to Discovery. Detail requires a documented operation. Identifiers must bind exactly the path placeholders. Only the bounded [configuration overrides](configuration-v1.md) are accepted. The client resolves fresh settings and a fresh [catalog](resource-catalog-v1.md) internally. Assessment-only, unknown and unverified operations are blocked before authentication.

Both IDs must be distinct public Azure APIM service paths. Comparison ignores case and an optional trailing slash. Subscription GUIDs must be nonempty. The accepted subset uses ASCII resource groups and service names. Route identifiers accept letters, digits, underscore, tilde, at sign, dot and hyphen, plus an optional numeric revision suffix for apiId. Traversal, embedded path separators and pre-encoded identifiers fail closed. Unsupported legitimate spellings may require a reviewed extension.

[Azure-Authentication](../../src/modules/Azure-Authentication.psm1) requires a trusted Azure CLI installation on PATH and an existing login. For each logical read it requests an ARM token using an explicit subscription without changing the default account. Different subscriptions require two successful CLI responses with matching nonempty tenant GUIDs. Each response must identify the requested subscription, Bearer type, a valid token string and a future expires_on epoch. This checks CLI metadata and trusts the installed CLI. No token refresh during pagination. Credentials and CLI streams are sensitive in memory. Do not record process dumps, debug traces or transcripts.

## Traversal and results

- Only HTTP GET to the configured public ARM origin is constructed. Cookies and redirects are disabled. An empty nextLink string closes traversal. Every nonempty continuation must have the exact original HTTPS origin and resource path, one matching api-version and only recognized pagination keys. The client passes the validated query through without rebuilding it. It rejects repeated URLs and enforces the page cap.
- Only 429, 500, 502, 503 and 504 are retried within the per-page budget. Retry-After accepts seconds or HTTP date. Invalid or excessive delays stop traversal. Without that header, backoff doubles from one second up to the configured ceiling.
- Status, Code, HttpStatus and Pages are the only returned summary fields. COMPLETE includes an empty collection. DENIED distinguishes 401 and 403 by code. NOT_FOUND identifies 404. NOT_IMPLEMENTED marks blocked operations. ERROR covers other initial failures. PARTIAL supersedes those failures after any accepted page. HTTP status alone never establishes SKU support.
- Data is cleared before validation and receives raw records only on COMPLETE. Keep this reference private in memory. Never display, log, export or upload it. The transport checks envelopes, not individual resource schemas. Completion proves traversal only. Projection, output path validation, logging and inventory orchestration remain separate stages.

## Evidence and limits

Offline checks cover synthetic CLI responses, eligible catalog paths, HTTP message construction in memory, malformed envelopes, unsafe pagination, partial failures and retry limits. Linux only. Windows launcher handling, live CLI and ARM behavior, large response memory use and package integration remain unverified. Live checks require separate authorization.
