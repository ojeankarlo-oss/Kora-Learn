# STAGING-SC004-01 — homologação funcional do SC-004 (ambiente descartável)

Base: `main` `a0bd36442dc43d1fcef5ea5fb2a47f1a482a8d00` (PRs #10 e #14; CI pós-merge `50405240842` success).
Pacote preparado localmente; **nada foi publicado, provisionado ou executado em ambiente remoto**.

## Ambiente

Reaproveita o harness `KORA-STAGING-READINESS-01` (branch `staging/homologation-provisioning-02-baseline`, nov/2026):

- Supabase **local** (CLI `2.122.1`) dentro do runner do GitHub Actions: Postgres + GoTrue + PostgREST + Storage reais, destruídos ao final.
- Sem secrets do repositório, sem Pages/deploy, `guard.mjs` só permite localhost e nega a ref de produção; `scan-bundle.mjs` falha se o build embutir `*.supabase.co`.
- Usuários e dados 100% sintéticos (`@kora-staging.invalid`, slugs `kora-stg-*`); senha gerada por execução.
- Disparo: `push` em `staging/homologation-**` (não há `workflow_dispatch`). Repositório **público**: logs e artefatos são públicos; o harness mascara e redige chaves locais.

Mudanças desta preparação:

| Arquivo | Mudança |
|---|---|
| `.github/workflows/kora-staging-homologation.yml` (= `workflow/…`) | baseline `052`; 2 passos SC-004 (API e UI); veredito SC-004 próprio; gate completo inalterado e acrescido dos passos SC-004 |
| `fixtures/sc004_seed.sql` | disciplina Português A, Turma A3 sem alunos, 3 atribuições canônicas (profA2→A2, profA2→A3, profB1→B1); profA1 começa **sem** atribuição |
| `fixtures/fixture-manifest.json` | bloco `sc004` |
| `scripts/provision.sh` | aplica `sc004_seed.sql` após o seed acadêmico (checksum próprio) |
| `scripts/verify.sh` | modo `sc004`: `tests/sc004/*` + QA SQL da Issue #13 |
| `tests/sc004/11-sc004-journeys.test.mjs` | jornadas J1–J10 pela API real (mesmas chamadas de `src/lib/api.js`) |
| `e2e/sc004/sc004-journeys.spec.mjs` | jornadas de interface UI-01…UI-10 (Playwright, Chromium) |
| `scripts/static-selfcheck.mjs` | validação de `select` passa a entender `*` e embeds e a validar as colunas embutidas |

## Roteiro funcional

| # | Jornada | API (prova de autorização) | UI (prova de interface) |
|---|---|---|---|
| 1 | Gestor cria atribuição professor–turma–disciplina | J1, J1b (inválidas, SQLSTATE + mensagem) | UI-01 |
| 2 | Professor vê a atribuição correta | J2 | UI-02 |
| 3 | Professor abre a Chamada e vê só os alunos autorizados | J3 (roster; `matriculas` direto = 0) | UI-03 (resposta 200 da RPC `teacher_assignment_roster`) |
| 4 | Professor registra presença com confirmação da persistência | J4 (`upsert … select` = 2) | UI-04 (POST `presencas` ok + "Chamada salva ✓ (2 alunos)") |
| 5 | Professor publica material na disciplina correta | J5 (outra disciplina → 42501) | UI-05 |
| 6 | Gestor revoga; acesso interrompido | J6 (lista, roster, presença, nova aula) | UI-06 ("Nenhuma turma atribuída…") |
| 7 | Agenda do professor oculta | J7 (`avisos_turma` → 42501: motivo) | UI-02 (sem aba "Agenda") |
| 8 | Escola A × Escola B | J8 | UI-08 (professor B e gestor B sem nomes da Escola A) |
| 9 | Gestor usa a Chamada (limitação documentada) | J9 | UI-09 |
| 10 | Rede, autorização, ausência de alunos | J1b/J10 (anon 42501), J10 (turma vazia) | UI-10a (rede abortada → "Falha de conexão"), UI-10b (sem alunos, nenhuma aula criada) |

Também roda `tests/school/sql/sc004_ui_assignment_flow_qa.sql` (76 checagens) no Postgres do stack Supabase.

### Verificação manual complementar (humano, no mesmo stack, antes do piloto)

Playwright prova o fluxo, não a experiência. Um humano deve repetir 1–10 olhando a tela: textos, foco, estados de carregamento, mensagens, celular (largura 390 px), recarregar no meio da chamada, sessão expirada.

## Gates

- **TECHNICAL_INTEGRATION**: KORA Payments CI na `main` (já verde).
- **FUNCTIONAL_STAGING (SC-004)**: linha `KORA STAGING SC-004 FUNCTIONAL [sc004-052]: PASS` = build + API SC-004 + UI SC-004 + redação. Só vale após auditoria independente dos logs.
- **Gate completo do harness**: inclui as suítes legadas 01–10. Na última execução (baseline 040, run `45259284909`) elas falharam em avaliação/sigilo (03, 05, 07) e o E2E-01 do aluno; esses achados são do escopo SC-011 e **continuam bloqueando o gate completo**, sem serem escondidos.
- **COMMERCIAL_READINESS**: exige FUNCTIONAL_STAGING aprovado e auditado, verificação manual, decisão sobre vínculos legados por escola, ambiente de piloto com autenticação real, backup/restauração, e os itens de avaliação (SC-011) resolvidos ou fora do escopo do piloto por decisão explícita.

## Execução (somente após aprovação)

```
git push origin staging/homologation-sc004-01      # dispara o workflow efêmero
```

Custo previsto: zero (repositório público, runner GitHub hospedado; ~25–40 min por execução). Nenhum recurso pago, nenhuma credencial nova, nenhuma migration remota.
