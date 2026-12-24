> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-9 — Service inventory projections v1

**P0 — ZERO DELETIONS. GET ONLY FOR BOTH SERVICES.** Offline verification only. Live access requires separate authorization. No credential actions, publisher, permission changes or external dependency lookups.

## Internal module contract

[Inventory-APIm.psm1](../../src/modules/Inventory-APIm.psm1) consumes the [catalog](resource-catalog-v1.md), [transport](inventory-transport-v1.md), [settings](configuration-v1.md) and [diagnostic pipeline](diagnostics-v1.md). The transport and inventory share [resource identity validation](../../src/modules/Resource-Identity.psm1).

- Invoke-ApimInventoryCollection requires SourceResourceId, TargetResourceId, Role, ResourceType and a writable Data reference. Overrides accepts the bounded inventory settings. The function returns a collection summary and clears Data before processing. Only a complete result populates Data with a private array.
- Invoke-ApimInventory requires both service IDs, an existing trusted private Directory outside Git and a writable Data reference. It applies the same Overrides to reads and diagnostics. It returns the overall state. After diagnostic closure Data contains Status, Source and Target. Each side has Collections and Resources dictionaries keyed by catalog type. Keep all these objects private. Never pipe Data to a log or publish it.
- The producer emits one start, one collection outcome per catalog type per side and one finish. It passes only fixed categories and the private service identity for aliasing. Per-attempt transport events are not wired. A logging failure terminates the run without returning the inventory.

## Coverage and outcomes

The initial scope is Service and 21 immediate service collections. Discovery uses the bounded paginated reader. Each listed item with a documented detail operation receives a separate GET, including the literal service policy path. Calls are sequential. Large inventories may require many CLI token acquisitions and detail requests. Discovery pages and projected resources are buffered in memory.

| Field | Interpretation |
| --- | --- |
| Type, Scope | Canonical catalog values |
| PageCount | Accepted discovery pages, excluding detail GETs |
| ItemCount | Projected count on success, otherwise null |
| State, Code | Collection state and optional shared reason |
| Completeness | True only on COMPLETE |

An empty collection requires successful traversal. A failed page or detail, repeated ARM ID, mismatched scope or resource identity, malformed field, conflicting list/detail values or missing required data blocks the entire collection. No partial resource array is released. Successful independent collections remain available. Failed discovery retains its transport state. Deferred scopes report NOT_IMPLEMENTED with DEFERRED_SCOPE. Unknown contracts use UNVERIFIED_OPERATION. M1-9 initially deferred 54 types. [M1-10](inventory-relationships-v1.md) adds 24 child types in paired runs. The remaining 30 keep the aggregate PARTIAL. Never infer SKU incompatibility from these outcomes.

## Data boundary

Identity must match the selected service, catalog route, name and ARM type. An explicit API revision suffix must agree with apiRevision. Do not flatten revision identities. Type, LocalId, ArmId, ParentId and Scope are separate fields. The service itself has no parent.

Metadata and References are flat maps keyed by catalog leaf path. Only validated scalar fields are copied. Optional absent or null values are MISSING. PRESENT includes false, zero and an empty root API path. Required policy bodies and service schema documents are checked in memory and marked MEMORY_ONLY. No document content is returned. Schema presence does not establish semantic validity. Supported references are local routes or matching scoped ARM IDs. Unrecognized formats can conservatively produce a gap.

Private metadata can contain sensitive user-authored strings. Field selection cannot detect arbitrary secrets embedded in legitimate names or other allowed fields. Neither diagnostics nor public evidence may include metadata. M1-10 implements bounded policy parsing, descendant discovery and relationship resolution. [M1-11](capabilities-v1.md) separates managed and self-hosted gateway evidence and compares tier baselines. [M1-12](inventory-output-v1.md) publishes both private projections after validation.

### User selection labels (M4-6.4)

With operator authorization, the User projection includes optional `properties.email`, `properties.firstName` and `properties.lastName` in private Metadata. Existing list/detail GETs provide the values; no additional requests are necessary. Blank and absent labels are MISSING; malformed or conflicting populated values fail closed under existing scalar and collection rules. Identity providers, opaque identities, notes and passwords remain excluded. The TUI can filter by either label or the canonical ID. Labels cannot authorize reuse, select an identity by similarity or bypass live user equivalence and drift checks. Names and email addresses are not written to either diagnostic stream.

## Evidence

Synthetic PowerShell tests exercise all 22 eligible types with nonempty examples, two roles, successful pagination, a denied continuation, failed detail, conflicting fields, duplicate and foreign identities, revision preservation, absent schema content, protected fields and dual log output. Windows, Azure, runtime SKU support, throughput and packaging are unverified.
