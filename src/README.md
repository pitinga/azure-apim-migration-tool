> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Source

Código-fonte do produto, organizado conforme convenções da stack aprovada. Não colocar testes, artefatos compilados, segredos ou documentação de governança aqui, salvo convenção nativa justificada. Consulte AGENTS, arquitetura e especificações antes de implementar. Distribuição: Azure-APIm-Migration-Tool.ps1 autoextraível; código em modules/*.psm1, com Inventory-APIm.psm1 como primeiro módulo funcional. Configuração centralizada, contratos REST em catálogo único e dependências explícitas. Consulte [arquitetura](../docs/architecture/overview.md). O launcher em src é um modelo. Execute o [build](../scripts/README.md) antes de usá-lo. Consulte os [testes e a análise estática](../tests/README.md). Não criar código fictício apenas para preencher a estrutura.

M1-5: [Resource-Catalog.psm1](modules/Resource-Catalog.psm1) contains the first pure data module. It exposes Get-ApimResourceCatalog and performs no network or filesystem activity. See the [catalog contract](../docs/specifications/resource-catalog-v1.md) for current coverage and limits.

M1-6 added [Configuration.psm1](modules/Configuration.psm1). See the [configuration contract](../docs/specifications/configuration-v1.md) for Get-ApimConfiguration, limits and consumer boundaries.

M1-7 added [Arm-Client.psm1](modules/Arm-Client.psm1) and [Azure-Authentication.psm1](modules/Azure-Authentication.psm1). See the [transport contract](../docs/specifications/inventory-transport-v1.md) before using either internal module.

M1-8 added [Logging.psm1](modules/Logging.psm1) and [Anonymization.psm1](modules/Anonymization.psm1). See the [event contract](../docs/specifications/diagnostics-v1.md) for required fields and private directory preconditions.

M1-9 added [Inventory-APIm.psm1](modules/Inventory-APIm.psm1) and shared [Resource-Identity.psm1](modules/Resource-Identity.psm1). See the [projection contract](../docs/specifications/inventory-projections-v1.md) for scope and private data handling.

M1-10 integrates [Relationships.psm1](modules/Relationships.psm1) with the paired inventory. Keep its transient lookup hints in memory. See the [relationship contract](../docs/specifications/inventory-relationships-v1.md).

M1-11 integrates [Capabilities.psm1](modules/Capabilities.psm1) with the paired inventory. See the [assessment contract](../docs/specifications/capabilities-v1.md) before interpreting private results.

M1-12 adds [Inventory-Output.psm1](modules/Inventory-Output.psm1), [Inventory-Fields.psm1](modules/Inventory-Fields.psm1) and [Private-Storage.psm1](modules/Private-Storage.psm1). See the [private file contract](../docs/specifications/inventory-output-v1.md) before running the paired inventory or offline verifier.

M2 adds [Plan-Migration-APIm.psm1](modules/Plan-Migration-APIm.psm1) for [offline selection review](../docs/plans/feature-selection-v1.md). It cannot execute a migration.

M2-4 adds [Selection-Scope.psm1](modules/Selection-Scope.psm1) to review child, association, policy and access observations for both sides without mutating selections or Azure. See the [scope review](../docs/plans/feature-selection-v1.md#m2-4--scope-review).

M2-5 adds [Selection-Compatibility.psm1](modules/Selection-Compatibility.psm1) for [offline compatibility review](../docs/plans/feature-selection-v1.md#m2-5--compatibility-review). It consumes the same verified pair, review graph and scope evidence. Configuration and the catalog own shared codes and documented rules; Resource-Identity owns the shared physical resource index. A projection match never authorizes reuse.

M2-6 adds [Plan-Approval.psm1](modules/Plan-Approval.psm1) for [private review plan publication and review-only approval](../docs/plans/feature-selection-v1.md#m2-6--private-plan-and-review-only-approval). Private-Storage provides bounded byte reads and SHA-256 for shared use. No automatic approval, Azure calls or executor are added.
