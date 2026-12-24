> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-12 — Private inventory files v1

**P0 — ZERO AZURE DELETIONS. GET ONLY.** Both inventory files are confidential. Never upload them to GitHub, CI or an AI service. No live execution, migration or write authorization follows from successful verification.

## Output boundary

[Invoke-ApimInventory](../../src/modules/Inventory-APIm.psm1) now produces source.json and target.json in the same private directory as the two [diagnostic files](diagnostics-v1.md). It returns the run status and populates Data only after the pipeline succeeds. Use a fresh, existing, absolute private directory for each attempt. Keep the directory and all ancestors under trusted control on a local filesystem outside repositories and automatic sync. The operator manages permissions, retention and private backups.

[Private-Storage.psm1](../../src/modules/Private-Storage.psm1) centralizes directory and access checks for both logs and inventory. It rejects traversal, linked ancestors, ordinary Git markers and broad permissions. On Unix use 0700 directories. New files use at most 0600. Windows checks current-user ownership and limits allowed entries to the user, SYSTEM and Administrators. Windows ACL behavior is pending verification. Checks cannot detect every mapped network drive, sync folder, nonstandard repository or concurrent filesystem change.

## File contract

Each compact UTF-8 JSON object has no BOM or trailing line break. Field names are case sensitive. Nested records use the exact field spelling of the versioned PowerShell projections. [Inventory-Output.psm1](../../src/modules/Inventory-Output.psm1) implements schema checks before staging and in the offline verifier.

| Field | Meaning |
| --- | --- |
| schemaVersion | Integer from configuration, currently 2 (M4-6.4) |
| runId, capturedAtUtc | Shared random run GUID and UTC snapshot finalization time |
| role, serviceIdentity | Source or Target and the corresponding canonical service ARM ID |
| status | Pair-wide COMPLETE or PARTIAL. PARTIAL is expected with deferred scopes |
| collections | Map of all catalog types to Type, Scope, State, Code, PageCount, ItemCount and Completeness |
| resources | Map of successful types only. A verified empty collection has an empty array |
| relationships, relationshipState | Side-specific [graph and dependency gaps](inventory-relationships-v1.md) |
| capabilities, issues | Side-specific [capability assessment](capabilities-v1.md) and gaps |
| comparison | Target file only. Includes additive limit estimates and comparison issues |
| pairSha256 | Shared 64-character lowercase SHA-256 digest as the final property |

[Inventory-Fields.psm1](../../src/modules/Inventory-Fields.psm1) shares leaf validation with the [projection](inventory-projections-v1.md). Each resource has Type, LocalId, ArmId, ParentId, Scope, Metadata, References and FieldAvailability. Only catalog-approved scalar leaves may enter metadata and references. Memory-only fields can have availability indicators but no values. The writer checks shape, service scope, collection counts, graph fields and recomputed capability evidence before writing. Private identifiers and legitimate metadata remain sensitive, including any secrets an operator has embedded in allowed names.

### Inventory schema 2 (M4-6.4)

The three optional User selection labels (email, first name, last name) are catalog-approved private metadata on both roles. Empty or absent labels are MISSING. Neither role's inventory may be shared with an AI or published. The two log schemas are unchanged. Schema 1 is rejected by the current verifier, even with a matching checksum; preserve old files and recapture both roles in a fresh private directory using schema 2. Generate a new selection, plan and approval. Before/after comparison requires both pairs to use the current schema.

## Publication and integrity

1. Before discovery, reject an occupied final or pending inventory name. Check again before staging. Validate both serialized bodies in memory.
2. Compute the lowercase SHA-256 hex of each exact UTF-8 body without pairSha256. Concatenate the two hex strings in Source then Target order. Hash the UTF-8 concatenation with SHA-256 and append the resulting lowercase hex to both objects as pairSha256.
3. Create both same-directory .pending files exclusively. Flush and close both. Check staged bytes and permissions before each no-overwrite move. Verify both published files against the expected bytes before reporting success.
4. Publication is atomic per file on a filesystem supporting atomic same-directory moves. The two moves are separate. Interruption can leave a singleton or pending files. The tool never deletes or replaces these files. Preserve them privately and retry in a fresh directory.

Output failures throw OUTPUT_FAILED. If logging is already available the inventory writer reports a generic error event. Preflight failures may occur before log creation. A log failure can leave a valid inventory pair even though the command failed. Always check the command outcome as well as the files.

## Offline verification

From a trusted source checkout with PowerShell 7.6 and an existing private directory supplied as $privateDirectory, run the following command. It performs no Azure calls.

```powershell
Import-Module ./src/modules/Inventory-Output.psm1 -Force; Test-ApimInventoryPair -Directory $privateDirectory
```

False rejects missing, pending, corrupted, mixed, incorrectly scoped or schema-inconsistent files. True verifies pair integrity under the current schema, catalog and evidence rules. It does not mean the inventory is complete. Inspect status and gaps separately. The checksum is unkeyed and cannot authenticate the producer. Do not accept files from untrusted sources. The verifier and writer buffer both bodies in memory. Large-instance memory use and live platform behavior remain unverified.
