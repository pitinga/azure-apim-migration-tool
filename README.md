> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Azure APIM Migration Tool

Dependency-aware, selective migration tool for Azure API Management instances across service tiers, designed to preserve resource IDs, relationships, policies and subscription keys where supported.

## P0 — ZERO DELETIONS / NO EXCEPTIONS
**THE TOOL MUST NEVER DELETE OR CAUSE THE LOSS OF ANY RESOURCE, DATA, CONFIGURATION OR RELATIONSHIP IN THE SOURCE OR DESTINATION APIM — EVEN RESOURCES CREATED DURING THE MIGRATION OR BY APIM ITSELF.** No cleanup, destructive rollback, overwrite, removal, replacement or force option. Uncertain or unsafe operations are blocked. This is a release-blocking safety invariant; see [Rule 1](AGENTS.md) and [security gate](SECURITY.md#p0--zero-deletion-invariant-and-engine-qualification).

## Goals
- Support selection of any source and destination SKU, prioritizing Classic-to-v2 migrations.
- Inventory both instances, resolve transitive dependencies, detect incompatible resources and produce an explicitly approved migration plan.
- Preserve source integrity and all pre-existing target state; strictly additive approved creates or verified reuse only. Prevent unintended expansion of API access.
- Transfer eligible credentials securely without exposing them in logs or artifacts.

M1-1 through M1-14 have offline evidence. The [read-only resource catalog](docs/specifications/resource-catalog-v1.md) and [shared configuration](docs/specifications/configuration-v1.md) are implemented. [Service inventory](docs/specifications/inventory-projections-v1.md) and [relationship discovery](docs/specifications/inventory-relationships-v1.md) have synthetic coverage. [Capability assessment](docs/specifications/capabilities-v1.md) compares published tier features and limits with read observations. The paired inventory writes [private versioned files](docs/specifications/inventory-output-v1.md) with offline integrity checks. Full discovery, migration and runtime compatibility remain unverified. Implementation direction: PowerShell 7 and Azure ARM REST APIs, distributed as one self-extracting Azure-APIm-Migration-Tool.ps1 with modular .psm1 source. Separate human-readable private logs (migration-private.log) and minimized structured AI diagnostic logs (migration-ai.jsonl) are [implemented as local modules](docs/specifications/diagnostics-v1.md). The service inventory emits collection outcomes to both logs. No automatic transfer and no publication of real logs, even anonymized. See [architecture](docs/architecture/overview.md). License is pending. This project is independent of Azure APIOps; the legacy Toolkit is a historical reference. [M1-5.11](docs/plans/architecture-apiops-cli-v1.md) rejected APIOps CLI 1.0.5 for execution and inventory. The M3 additive slice passed its scoped non-production POC; M4 extends the guarded contracts but final release qualification remains pending.

## Prerequisites
The executing identity must already have complete APIM configuration read access on the source and complete APIM configuration read/write access on the destination for all resources in scope, including the documented secret-reading actions needed during authorized migration and verification. Ordinary read permissions alone may not cover these actions. Provisioning, assigning, repairing or elevating Azure permissions (RBAC, roles, identities or external access policies) is strictly outside scope. The operator is responsible for establishing access beforehand; the tool handles authorization failures explicitly, does not retry permanent permission denials, and blocks affected operations without modifying permissions. Available write privileges never authorize source changes, target overwrites/deletions or unapproved writes.

## Standalone preview

Build from a trusted checkout using the [build instructions](scripts/README.md). The script under src is the template. Run the generated file in a fresh PowerShell 7.6 process. This unsigned preview has no release approval. Verify provenance independently before execution.

```powershell
pwsh -NoProfile -NonInteractive -File ./Azure-APIm-Migration-Tool.ps1 -Mode VerifyPackage
```

Verification checks the archive, extracts and imports modules, and cleans up its temporary files. It needs no Azure CLI, credentials or network. For a separately authorized inventory, supply two distinct APIM service ARM IDs, an authenticated Azure CLI and an existing private output directory outside Git. Use a trusted local temp directory. Native Windows offline CI has passed at prior checkpoints; final M4/M5 matrix and bundled live acceptance remain pending.

```powershell
pwsh -NoProfile -NonInteractive -File ./Azure-APIm-Migration-Tool.ps1 -Mode Inventory -SourceResourceId $SourceResourceId -TargetResourceId $TargetResourceId -OutputDirectory $OutputDirectory
```

Inventory reads run serially by default. Append `-MaxDetailConcurrency 2` to the inventory command to overlap independent detail GETs from the same collection. Accepted range: 1–8. Start with 4 during authorized non-production validation, then compare 8 against the serial baseline. Other modes reject this option. Discovery and pagination remain serial. Up to the configured number of requests can be in flight when a failure occurs. The single coordinator drains the batch, preserves input order and discards incomplete results; workers never write inventory JSON. A terminal HTTP 429 stops subsequent inventory requests across both services.

Exit 0 indicates successful package verification or complete inventory. Exit 2 indicates incomplete inventory. Other execution errors also return nonzero. Expect PARTIAL with the current 46 of 76 eligible types. Never promote a partial result to an executable migration plan. Keep the entire output private.

## M2 offline selection preview

The [selection guide](docs/plans/feature-selection-v1.md) describes the private selection.json input and the AnalyzeSelection mode. It reviews explicit roots, outgoing dependencies, observed descendants, policy scopes, links and access context across a verified inventory pair without Azure access. It also assesses documented SKU features, additive selected-resource estimates against published limits, projection differences, potential alternate-ID collisions and blocked dependents. Effective capacity, policy and access equivalence, and safe writes remain unverified. Results remain BLOCKED with exit 2. AnalyzeSelection emits a machine-readable aggregate JSON summary and generates no files. CreatePlan creates a private, non-replacing plan.json; VerifyApproval checks an explicit local review-only decision bound to the exact plan bytes and revalidated inputs. Even successful verification returns BLOCKED and exit 2; no executable plan or migration authorization is generated.

### Guided TUI selection (M4-6.7)

`-Mode Select` opens an interactive 7-step guided wizard (`1. APIs -> 2. Products -> 3. Subscriptions -> 4. Groups -> 5. Users -> 6. NamedValues -> 7. Review`) over the private inventory pair:
- Selecting an **API** includes its owned operations, policies, schemas, revisions and tag links automatically, while surfacing target reuse (`= Reused on target`) and blocking target conflicts/collisions.
- **Products** and **Subscriptions** are pre-selected automatically when all their linked APIs/scopes are selected, and blocked when they reference unselected resources or `/apis`.
- Mandatory downstream dependencies (**Groups** linked to selected Products, **Users** owning selected Subscriptions, and **Named Values** / **Tags** referenced by selected policies) are automatically locked `[F]` with a `Why:` explanation; unlinked standalone items remain blocked `[!]`.
- Legacy selections that contain API or Product children are folded to their parent root in memory; save explicitly to persist. If `SELECT_RESELECTION_REQUIRED` occurs, keep the old private files and capture a fresh inventory pair in a new private directory, select the intended API roots and create a fresh plan and approval. Optional access resources (`User`, `Group`, `GroupMember`, `Product`, `ProductPolicy`, `ProductGroupLink`, `ProductApiLink`, `TagProductLink`, `Subscription`) are separated from default API selection (`Export-ApimDefaultSelection -IncludeOptionalAccess` or explicit TUI selection), and historical `ApiRelease` records are reported as inventory evidence without automatic replay or activation.

### User selection (M4-6.4)

User rows show email, first name and last name when available, plus the original resource ID. Use the text filter to find a name, email or ID. Missing labels are shown explicitly. The additional name and email label values are stored as private inventory metadata, never in diagnostic logs. The selection file still records resource IDs, not separate labels; IDs can themselves contain identifying text. Inventory schema 2 requires a fresh capture in a new private directory; preserve old files and regenerate the selection, plan and approval. Never upload the inventory to GitHub or an AI service, or share TUI screenshots/transcripts with user labels.

## M5 offline before/after comparison

Compare two separately captured, verified private inventory pairs (the same ordered source and target service identities, baseline first). No Azure CLI or credentials are needed.

```powershell
pwsh -NoProfile -NonInteractive -File ./Azure-APIm-Migration-Tool.ps1 -Mode CompareInventory -BaselineInventoryDirectory $BeforeDirectory -InventoryDirectory $AfterDirectory
```

The aggregate JSON reports retained, missing, changed and added inventory-visible resources and relationships for each role, with coverage gaps separately. Exit 0 means `OBSERVED_MATCH` within compared evidence; exit 2 means drift, incomplete evidence or invalid inputs. No identifiers, secrets or file paths are returned. Target additions require independent approval reconciliation. This is not proof of P0, a repair operation or permission to write. See the [M5 plan and private operator checklist](docs/plans/feature-m5-v1.md).

## Navigation
- [AGENTS.md](AGENTS.md): mandatory governance.
- [HANDOFF.md](HANDOFF.md): requirements, current checkpoint and next steps.
- [ROADMAP.md](ROADMAP.md): milestones.
- [docs/](docs/README.md): architecture, decisions, plans, guides and specifications.
- [src/](src/README.md), [tests/](tests/README.md), [scripts/](scripts/README.md): implementation, validation and automation.
- [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), [CHANGELOG.md](CHANGELOG.md): contribution, security and releases.

Do not submit real environment configurations, inventories, logs or evidence even if masked. Reproduce problems with independently generated synthetic fixtures. No public CI access to real cloud instances.

M2 and M3 are complete at their recorded scope. M4 remains in progress with eight candidate write contracts disabled. M5 offline preparation does not expand write permissions or qualify a release. See the roadmap and handoff for current gates.
