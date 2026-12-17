> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-10 — Child discovery and relationship resolution v1

**P0 — ZERO DELETIONS. GET ONLY ON BOTH SERVICES.** No publisher, permission changes, dependency fetches outside the selected service or live authorization.

## Discovery

[Invoke-ApimInventory](../../src/modules/Inventory-APIm.psm1) extends the [M1-9 contract](inventory-projections-v1.md) with 24 descendant types. Each side covers 46 of 76 catalog types including the 22 service-level types. GatewayApi and 29 workspace descendants remain blocked by assessment or missing contracts. Their outcome is NOT_IMPLEMENTED and the aggregate stays PARTIAL. Invoke-ApimInventoryCollection remains a single top-level reader. Only the paired orchestration derives child bindings from collected parents.

- Group members, product APIs and groups, API/product/operation tags, explicit product and tag links.
- API revisions, releases, operations, schemas, diagnostics, tag descriptions, GraphQL resolvers and resolver policies.
- Product, API and operation policies, credential connections and access policies.

Discovery proceeds by parent scope. A complete empty parent set requires no child calls. An unavailable parent blocks dependent collection results. Failure within one parent scope withholds the combined child array and its transient lookup hints. PageCount sums accepted discovery pages across attempted parents. Full ARM identity and parent ID distinguish equally named children. Related-resource views preserve the target identity under the association parent.

The reader validates [revision summaries](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-revision/list-by-service?view=rest-apimanagement-2024-05-01) against the selected API, requires one current revision per base API and checks each exact revision with a detail GET. It visits the base API and additional historical revisions separately. It preserves revision numbers, current flags and available online flags. Inconsistent or unavailable revisions block dependent API children. Empty terminal nextLink strings are accepted as in the revision and [policy list](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-policy/list-by-api?view=rest-apimanagement-2024-05-01) examples. All nonempty continuation addresses still pass the transport checks.

## Private relationship graph

Each side receives Relationships and RelationshipState. [Relationships.psm1](../../src/modules/Relationships.psm1) indexes each side independently. Edges carry From, To, Kind, Required, Resolution, Provenance and LinkIds. Equivalent view and explicit link observations merge by endpoints, kind and resolution. Link IDs and provenance survive. Product and tag links use consistent direction across the two views. Subscription owner and scope are separate. AllApis represents a service-wide API scope. Required is a conservative marker for resolved dependencies, with UNKNOWN for unresolved ones. No edge authorizes a migration.

RelationshipState reports the implemented scope only. Failed reads and MISSING, AMBIGUOUS or DYNAMIC edges make it PARTIAL. A collection can have complete metadata while some dependencies remain unresolved. Unresolved lookups from private content omit the target text. Multiple unresolved hints of one kind from one source may collapse into a single gap. The log finish event reports UNRESOLVED_REFERENCE when unresolved edges exist. Neither sink receives the graph.

## Policy boundary

The XML reader prohibits DTDs, disables external resolution and checks the input length before parsing. The conservative limits are 2,097,152 UTF-16 code units and reader depth 64. Malformed, oversized or unexpected XML invalidates the collection. No policy expression is executed. Literal identifiers are checked for backend selection, fragment inclusion, certificate ID or thumbprint, logger, schema and provider references. Named value placeholders are matched against display names, including those in nested backend properties. Candidates and raw policy bodies are transient. No unresolved expression, backend header or XML body is copied to the graph.

This is static discovery. It cannot prove runtime policy behavior or full dependency closure. Nonstandard references, namespaces, unusual revision identities and schema shapes may produce conservative gaps. Other expression syntaxes may escape detection. Live behavior, SKU capabilities, workspace-specific discovery and full migration safety remain unverified.

## Synthetic evidence

Tests cover distinct source and target graphs, all eligible types, nested route bindings, revision checks, per-parent failures, owner and scope resolution, duplicate link provenance, credential header placeholders, dynamic and ambiguous references, DTD and external entity rejection, malformed XML, size and depth limits, empty terminal continuation and sensitive canaries. No live Azure access is required.
