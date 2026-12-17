> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# M1-8 — Local diagnostic events v1

**P0 — ZERO AZURE DELETIONS. NO AUTOMATIC TRANSFER.** Both files are private operational evidence. Never publish either file to GitHub. Review the final JSONL and obtain organizational authorization before any manual sharing with an approved AI service. Rare failures and event order can still reveal operational detail.

## Producer contract

Import [Logging.psm1](../../src/modules/Logging.psm1) and pipe a single run of dictionaries to `Write-ApimDiagnosticLog -Directory $privateDirectory`. Pass the same optional bounded Overrides as the reader. Use the [configuration](configuration-v1.md) event, error and status constants. Producers supply one start, zero or more intermediate events and one finish. Only send a finish after the producer has accounted for every required result. A final diagnostic file indicates a closed event stream. Read its final status before interpreting inventory success.

| Event value | Required keys in addition to Event | Optional key |
| --- | --- | --- |
| INVENTORY_STARTED | None | None |
| RETRY_SCHEDULED | Role, ResourceType, Identity, Retry | None |
| COLLECTION_FINISHED | Role, ResourceType, Identity, Status | Code |
| INVENTORY_FINISHED | Status | Code |

- Names and categories use exact ordinal spelling. Role is Source or Target. ResourceType must come from the catalog. Identity is a nonblank canonical resource or collection key supplied by the producer, at most 4096 UTF-16 code units. Use the same key for references and retries. Never supply credentials, bodies, exception objects or messages.
- Retry is an Int32 from 1 through the effective retry limit. Status and any supplied Code must belong to the configuration vocabulary. Omit Code for COMPLETE. Producers must construct events explicitly and must never pass raw transport objects.
- [Anonymization.psm1](../../src/modules/Anonymization.psm1) validates and projects the event. Each run has its own in-memory map keyed by role, type and exact identity. Random 128-bit aliases are checked for collisions. Repeated collisions stop the run. No mapping is serialized.

## Outputs and failure semantics

- The private text log uses fixed labels, UTC time, phase, event and applicable role, resource category, alias, retry, status and error code. It omits raw identities too.
- AI JSONL is UTF-8 without BOM. Each compact object contains schemaVersion, phase and event. Retry and collection events add resourceType and alias (32 lowercase hexadecimal characters). Retry adds retry. Collection and finish events add status and optionally code. There is no timestamp, role, free text, precise item count or identity. No raw dictionaries are serialized.
- Both writers flush each accepted event. The AI file stays under the configured name plus .pending until the last event and successful stream closure. The logger checks both byte streams against incremental digests before a no-overwrite move and rechecks the final AI file. A mismatch blocks successful completion. These checks do not prevent later edits. On invalid input or I/O failure the logger throws OUTPUT_FAILED. Stop the producer. Never share pending files, failed runs or private text. The logger neither deletes nor replaces pre-existing files. Use a fresh directory for the next attempt.

## Preconditions and evidence

Use an existing, absolute, local, private directory on a trusted filesystem outside every repository and sync folder. Keep its ancestry under trusted control for the entire run. Checks reject traversal, reparse points, symbolic links and ordinary Git markers in the directory or ancestors. They cannot detect every nonstandard repository or filesystem race. Unix requires owner-only permissions (use 0700) and creates files with 0600 at most. Windows requires current-user ownership and limits allow entries to the current user, SYSTEM and local Administrators. ACL handling still requires Windows verification.

Synthetic Linux tests cover both renderers, exact keys, extra PowerShell properties, hostile inputs, alias separation and collisions, unsafe directories, incomplete streams and output failures. [M1-9](inventory-projections-v1.md) integrates inventory start, collection and finish events. No Azure calls, live evidence or external AI service are needed for these tests.
