> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Independent APIOps reference research — initial checkpoint
Reviewed 2026-12-15. Documentary research only: public documentation, release notes and issue topics. No source code or test code copied or examined; no tool execution or issue reproduction. The observations are not an exhaustive audit.

## Documented approach and differences
- [Extractor documentation](https://azure.github.io/apiops/apiops/3-apimTools/apiops-2-1-tools-extractor.html) and [publisher documentation](https://azure.github.io/apiops/apiops/3-apimTools/apiops-2-2-tools-publisher.html) describe artifact extraction and deployment in a GitOps workflow, including selective extraction and target configuration overrides.
- [v7.0.0](https://github.com/Azure/apiops/releases/tag/v7.0.0) describes nested selection, workspace-scoped resource handling for existing workspaces and dependency checks. Older documentation is not an authoritative coverage matrix for newer versions.
- [v7.0.1](https://github.com/Azure/apiops/releases/tag/v7.0.1), [v7.0.2](https://github.com/Azure/apiops/releases/tag/v7.0.2), [v7.0.3](https://github.com/Azure/apiops/releases/tag/v7.0.3) describe fixes concerning policy/backend references, workspace tag links and selective composite resources. [v7.0.4](https://github.com/Azure/apiops/releases/tag/v7.0.4) is the latest release shown in the release listing consulted; this is a pinned reference, not a dependency.
- This project instead targets a one-time or repeatable selective transfer between distinct instances with locally private inventory and plan, explicit approval, conflict blocking and no automatic deletions. No GitOps storage of operational artifacts. No assumption that APIOps supports or fails a particular migration scenario without verification.

## Independent regression hypotheses
The following are public issue topics and proposed original test cases, not reproduced defects or statements that the current APIOps release is defective. Do not import examples, logs, IDs, configurations or other evidence from issues.

| Public issue | Topic | Independent test hypothesis |
|---|---|---|
| [#878](https://github.com/Azure/apiops/issues/878) | Logger references in policy XML | A synthetic policy references a missing logger; record the edge and block the dependent selection. |
| [#877](https://github.com/Azure/apiops/issues/877) | Subscription owner reference portability | A synthetic source owner full ARM ID maps to the equivalent target user only after explicit mapping; missing owner blocks. |
| [#866](https://github.com/Azure/apiops/issues/866) | Revision description | Distinct synthetic revisions retain metadata and current-revision flags. |
| [#861](https://github.com/Azure/apiops/issues/861) | Workspace schema path | Scope-specific references must not resolve against service-level paths accidentally. |
| [#854](https://github.com/Azure/apiops/issues/854) | Selection of API operations | Selected operations and actual planned exposure must agree; discrepancies block. |
| [#880](https://github.com/Azure/apiops/issues/880) | Version set relationship | Missing or incompatible version set blocks its API; no blind publish. |

## Official contracts and follow-up
Use [ARM REST](https://learn.microsoft.com/en-us/rest/api/apimanagement/) as source of implementation requirements. [Subscription listSecrets](https://learn.microsoft.com/en-us/rest/api/apimanagement/subscription/list-secrets) and [named-value listValue](https://learn.microsoft.com/en-us/rest/api/apimanagement/named-value/list-value) are distinct POST actions excluded from M1. Review per-resource contracts, effective policy inheritance and authorization semantics before M2/M3. Review relevant PR discussions and newer releases as additional research where necessary; current review is limited to documentation, releases and selected issues. No license decision or compatibility validation made.
