# PR-PILOT-01 — SC-005 (ano e períodos letivos) + criação oficial de turmas

Implementation evidence for independent audit. This document is the implementer's
report; it is **not** an audit PASS (AGENTS.md: implementer ≠ final auditor).

- Base: `main` @ `5fa10d2094e4e71a46065dd2a772998297f92a3e` (PR #18, CI `KORA Payments CI` success on push).
- Branch: `feat/pr-pilot-01-sc005-turmas`.
- Authorised scope: SC-005 + class creation. Out of scope and untouched: SC-008, SC-012,
  teacher Agenda (`AGENDA_PROFESSOR_HABILITADA` stays `false`), deploy/GitHub Pages, Payments.
- Source audit `SCHOOL-CORE-PILOT-02_AUDIT.md`: **not found** in this repository (any branch)
  nor through code search available to the implementer. The gap definition used is the one
  recorded in `docs/SCHOOL_CORE_ROADMAP.md` (SC-005 "GAP IDENTIFIED — product gap").

## Preflight findings

| Item | Finding |
| --- | --- |
| HEAD / CI | `5fa10d2` = expected baseline; last `main` CI run success. |
| Classes | `public.turmas` (001) with composite tenant keys and FKs from 040; RLS `turmas_select` (same tenant) and `turmas_write` (same tenant + `is_staff()`); SC-004 parent-integrity and evidence-delete triggers. No official creation function and no UI existed. |
| Courses / subjects / units | `cursos`, `disciplinas`, `unidades` with `(id, tenant_id)` keys (040). |
| Enrollments | `matriculas` → `turmas(id, curso_id, tenant_id)` composite FK (040). |
| Teacher assignment | Canonical `atribuicoes_academicas_professor` + `create_teacher_assignment` / `revoke_teacher_assignment` / `my_teacher_assignments` (042–051). Requires an active class **with unit**. |
| Migration numbering | Last = 052. 053 is free: not present on any branch; the roadmap only states the Agenda "needs a new numbered migration" and that no 053 was created then. 053 is used here; the Agenda needs the next free number. |

## Migration 053 (`053_kora_school_sc005_academic_year_classes.sql`)

Single transaction, fail-closed preflight and postconditions.

- `anos_letivos`: per school; `nome` unique per school (case/space-insensitive); `data_fim > data_inicio`, ≤ 731 days; `regime` ∈ bimestral/trimestral/semestral/personalizado (chosen per year, no universal modality); `situacao` planejamento → em_andamento → encerrado (forward only, encerrado is final); `criado_por` from the session.
- `periodos_letivos`: `ordem` 1..12, unique per year; FK `(ano_letivo_id, tenant_id)`; inside year dates; no overlap; order coherent with dates; max count per regime (4/3/2/12); none added to a closed year.
- `turmas.ano_letivo_id`: nullable; FK `(ano_letivo_id, tenant_id)` → `anos_letivos(id, tenant_id)`; legacy rows stay NULL (postcondition P5). Duplicate rule for year-linked classes: unique `(tenant, year, course, unit, normalised name)`. A year-linked class requires a unit, has dates inside the year, cannot be detached nor moved to another year, and cannot be created in a closed year.
- RPCs (all **SECURITY INVOKER**, `search_path=''`, EXECUTE revoked from PUBLIC/anon, granted to authenticated): `criar_ano_letivo`, `criar_periodo_letivo`, `alterar_situacao_ano_letivo`, `criar_turma`. Tenant always from `current_tenant_id()`; never a client parameter.
- Integrity triggers `sc005_guard_*` are SECURITY DEFINER (`search_path=''`, EXECUTE revoked from PUBLIC/anon/authenticated/service_role, model of 051) so overlap/order/closed-year rules do not depend on what RLS lets a writer see. They first reject an application session writing another school (`escrita fora da escola da sessao`), so another school's ids cannot be probed through their messages.
- ACL: `REVOKE ALL` from PUBLIC/anon/authenticated (neutralises Supabase default privileges), then `SELECT, INSERT` + `UPDATE(situacao)` (years only). No DELETE anywhere; year FKs are `ON DELETE NO ACTION` (history). RLS on both tables: management of the same school only (teachers, students and other schools see nothing).
- No view, no new SECURITY DEFINER RPC, no change to existing policies or grants, no change to SC-003/SC-004/SC-011/ACL052/Payments objects.

## Class creation flow (`criar_turma`)

gestor → `criar_turma(ano, curso, unidade, nome[, vagas, início, término])` → checks: management session (42501) → name/capacity (22023) → year of this school and not closed (23514) → active course of this school (23514) → active unit of this school (23514) → dates inside the year, defaulting to the year (23514) → duplicate (23505) → `INSERT` under the existing `turmas_write` RLS → guard trigger and composite FK re-check structurally. **No assignment is created**; teacher access continues exclusively through `create_teacher_assignment` (SC-004), which works on the new classes (proved by C7).

## Frontend

- New gestor tab **"Ano letivo e turmas"** (`src/GestaoAnoLetivoTurmas.jsx`) in the existing tab bar: list/create years, add ordered periods, start/close a year, list/create classes of the selected year. Teacher assignment stays in Configurações (`VinculosProfessorTurma`), where new classes appear automatically.
- `src/lib/api.js`: `listarAnosLetivos`, `listarPeriodosLetivos`, `criarAnoLetivo`, `criarPeriodoLetivo`, `alterarSituacaoAnoLetivo`, `listarTurmasDoAnoLetivo`, `criarTurma` (embeds disambiguated with the `_sc003` FK names).
- `src/lib/anoLetivo.js`: pure helpers and exact error-message mapping (contract-tested against the migration text).

## Tests

| Suite | Where | Result (implementer, local disposable PostgreSQL 16 + Supabase-compatible roles) |
| --- | --- | --- |
| `tests/school/sql/sc005_pr_pilot_01_qa.sql` (new, 101 checks, criteria 1–9) | CI step "Run SC-005 …" | PASS 101/101; cleanup PASS |
| Mutation sanity of the new suite (8 mutants: each guard trigger disabled, anon SELECT, RLS off, DELETE grant, permissive policy, duplicate index dropped) | local only | 8/8 killed |
| `tests/school/sc005-ano-letivo.test.mjs` (new) | CI step "Run SC-005 …" | 8/8 |
| Regression: session authority, SC-003 cross-tenant, SC-004 UI flow (76), SC-011 (40), PostgREST embeds | CI | PASS |
| SC-004 R5.8 harness SQL (`sc004_ab_qa`, `sc004_trigger_acl_qa`, `sc004_cd_mutation_qa`) on 001–053 | CI (isolated container) | local: 301 PASS + 1 expected INVALID; mutations 22 KILLED + M20 INVALID |
| Static verifiers (R58, auth-ACL, QA-M1-M3, ACL052) | CI | PASS |
| Payments / encoding Node suites, build, lint, UTF-8 | CI | PASS |

Remote evidence (disposable infrastructure only; no real Supabase, no real data):
- **KORA Payments CI** on PR #19 (`supabase/postgres:15.14.1.167`), run `50538694299`: all steps success, including
  `MIGRATION REPLAY: PASS (52 migrations)`, `SC005_PR_PILOT_01: PASS (101 checks, criteria 1–9)`, SC-004 R5.8
  harness, SC-004 UI flow (76), SC-011 (40), PostgREST embeds, static verifiers, Payments suites, build, lint.
- **Ephemeral staging homologation** (existing harness, branch `staging/homologation-pr-pilot-01` = this branch +
  test-only harness additions), run `50538901885`: real GoTrue/PostgREST/Postgres stack, migrations 001–053.
  - API: `tests/sc005/14-sc005-academic-year-classes.test.mjs` J1–J7 PASS; SQL QA 101/101 PASS on the stack.
  - UI (criterion 10, Playwright): UI-S1 create year + period, UI-S2 create/list class + duplicate message,
    UI-S3 new class offered for SC-004 assignment with no assignment created, UI-S4/S5 School A × School B — 5/5 PASS.
  - Regression on the same stack: SEC-01..10, SC-004 API J1–J10 and UI, recovery/restart, reprovision checksum,
    versioned SQL suites — `KORA STAGING HOMOLOGATION [pr-pilot-01]: ALL GATES PASS`.

## Reviewed deltas to frozen QA files

The R5.8 freeze verifiers pin the migration inventory and CI workflow. Changed, exactly:
- `tests/school/sc004-r58-migrations.txt`: `+053_…`.
- `tests/school/run-sc004-r58.sh`: inventory count 51 → 52 (message updated).
- `verify-sc004-auth-acl.mjs`, `verify-acl052.mjs`, `verify-sc004-qa-m1-m3.mjs`: same exact-delta style; 001–052 remain byte-frozen; one new workflow step pinned verbatim.
- `.github/workflows/kora-payments-ci.yml`: one new step (SC-005 SQL QA + Node tests). Nothing else changed.

## Known limitations

- Years of the same school cannot overlap (one calendar per school). Parallel calendars (e.g. EJA by semester alongside the regular year) would need a future, separately approved model.
- Period and year dates/regime cannot be edited after creation by the application (no UPDATE grant): mistakes are fixed before use only by a controlled data operation. Deliberate, to preserve history; an edit RPC can be added later.
- Periods and years are visible to management only; teacher/student visibility will be decided with SC-012.
- Legacy classes are not linked to a year (no backfill); linking them requires an explicit, proven migration plan.
- `criar_turma` does not create subjects/offerings (SC-006) nor enrollments (SC-009).
- `SCHOOL-CORE-PILOT-02_AUDIT.md` was not available to the implementer.
