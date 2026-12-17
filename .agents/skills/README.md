> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Local Agent Skills

Somente competências específicas e reutilizáveis deste projeto. Cada skill fica em nome-da-skill/SKILL.md com front matter name e description; references/, scripts/ e assets/ opcionais e revisados. Consulte conforme pertinência. Não duplicar skills instaladas, executar referências externas automaticamente, incluir segredos ou ampliar permissões. Registre proveniência, revisão, licença e limites; valide compatibilidade antes de atualizar.

## Development plugin registry

The following plugin names are the approved development tool selection; use relevant skills automatically, not all on every task. These are development aids, not product/runtime dependencies. Do not publish private plugin source, configuration, IDs, prompts, provenance from private repositories, or invocation logs. Use trusted installed skills when available; record unavailable capability generically, and use official documentation as fallback. No automatic installation or external data transfer.

| Plugin | Intended use |
|---|---|
| powershell-skills | PowerShell modules, CLI, cross-platform, error handling, security, Pester and review |
| bash-skills | Bash build/CI utilities when actually required |
| github-skills | Git workflow, PRs, CI efficiency/hardening and release gates |
| github-upload-binary | Authorized upload of verified public-safe generated binaries/assets only; not operational artifacts |
| microsoft-azure-skills | APIM, ARM REST contracts, authentication, RBAC and compatibility |
| container-engineering-skills | Isolated development/test containers if justified; not a runtime requirement |
| engineering-governance-skills | ADRs, planning, AGENTS and documentation consistency |
| security-quality-skills | Threat review, secret scanning, supply-chain and test gaps |
| superpowers | Design, planning, TDD, review, debugging and verification |
| trailofbits | Security review, differential review, regression and adversarial synthetic tests |

Verify availability and applicable skill instructions at each iteration. Registration does not imply every skill has been invoked or every check run. Rule 0 overrides any plugin guidance.
