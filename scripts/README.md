> **RULE 0 — PUBLIC REPOSITORY / NON-NEGOTIABLE CONFIDENTIALITY.** Only generic, public-safe content and independently generated synthetic examples may be published. Never commit, upload, quote, link to, or expose any real private environment information: names, identifiers, topology, configuration, source code, inventories, migration plans, logs, screenshots, test results or other evidence, secrets or credentials. This includes issues, PRs, comments, branches, commit messages, history, Actions logs/artifacts, releases and all files. Redacted or anonymized real evidence is not a substitute for synthetic data. Keep operational data outside the repository and public CI. If uncertain, stop before publication. This rule overrides every other project instruction and applies to every human, agent and tool.

# Scripts

Scripts auxiliares de build, manutenção, desenvolvimento e automação. Use nomes descritivos, parâmetros explícitos, validação, tratamento de erros e comportamento seguro; documente pré-requisitos e efeitos. Não guardar segredos, binários ou scripts externos não revisados. Operações destrutivas, produção e publicação exigem autorização. Prefira idempotência e dry-run quando pertinente. Consulte antes de executar e atualize documentação e testes ao alterar scripts.

## M1-14 — Build local

Use PowerShell 7.6 e Git em um checkout confiável. Revise o índice antes de gerar o pacote. O build lê os blobs do índice de Git para o launcher e 16 módulos permitidos, incluindo alterações já adicionadas ao índice. Alterações fora do índice ficam de fora. Não inclua dados operacionais. Aponte $OutputDirectory para uma pasta local existente e confiável, fora do Git e sem arquivo de mesmo nome.

```powershell
pwsh -NoProfile -NonInteractive -File ./scripts/Build-Distribution.ps1 -OutputDirectory $OutputDirectory
if ($LASTEXITCODE -ne 0) { throw 'Build failed.' }
pwsh -NoProfile -NonInteractive -File (Join-Path $OutputDirectory 'Azure-APIm-Migration-Tool.ps1') -Mode VerifyPackage
if ($LASTEXITCODE -ne 0) { throw 'Verification failed.' }
```

O arquivo gerado é independente do checkout. A saída do build inclui SHA-256. Em caso de interrupção, descarte a saída incompleta e use outra pasta vazia. A verificação local não comprova a origem de um script alterado. A assinatura e a publicação de release continuam pendentes. Veja [testes](../tests/README.md) e [arquitetura](../docs/architecture/overview.md).
