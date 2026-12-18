> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Specifications

Armazene requisitos funcionais e não funcionais, contratos de API, formatos e critérios de aceite versionados. Nomeie por componente (api-contract.md, requirements.md). Identifique requisitos de forma estável; diferencie proposta, aprovado e implementado. Não misture planos de execução ou logs de testes. Consulte antes de implementar, testar ou mudar contratos; atualize com aprovação e referências verificadas.

- [Resource catalog v1](resource-catalog-v1.md) — M1-5 contract, module interface, REST scope, feature evidence and verification limits.

- [Configuration v1](configuration-v1.md) — read-only shared inventory settings and supported limits.

- [Inventory transport v1](inventory-transport-v1.md) — M1-7 GET-only reads and credential boundaries.

- [Local diagnostic events v1](diagnostics-v1.md) — M1-8 producer contract, pseudonymization and local output safety.

- [Service inventory projections v1](inventory-projections-v1.md) — M1-9 collection outcomes and private in-memory data.

- [Child discovery and relationship resolution v1](inventory-relationships-v1.md) — M1-10 scope, revision checks and policy boundaries.

- [Capability evidence and gaps v1](capabilities-v1.md) — M1-11 tier support, read observations and published limit scenarios.

- [Private inventory files v1](inventory-output-v1.md) — M1-12 schema, integrity checks and partial output handling.

- [Execution P0 gate & write contracts v1](execution-p0-gate-v1.md) — M3-1 create-only ARM REST contracts (`2024-05-01`), allowlisted secret-read actions, P0 transport guard and execution approval contract.
