# PKG-3 — SC-012: notas, médias e boletins (migration 056)

Implementer's report for independent audit (not an audit PASS; implementer ≠ final auditor).

- Base: `feat/sc009-matriculas` @ `66234774035c6c847fa45357b72a7948dc9e81ec` (PR #21, stacked on PR #20 and PR #19; migrations 053, 054, 055). Branch: `feat/sc012-notas-boletim`.
- Specification `PKG-3_ESPECIFICACAO.md`: **not accessible** to the implementer (absent from every remote branch, issues, PRs and uploads). Its content was not presumed; the scope below follows the owner's written request and approved pedagogical decisions only, and must be checked against the specification during audit.
- Not touched: historical migrations 001–055, PRs #19/#20/#21, Payments, deploy, remote databases.

## Approved pedagogical decisions → implementation

| Decision | Implementation |
| --- | --- |
| Grades 0–10 | `notas.nota numeric(4,2) NOT NULL CHECK 0..10`; RPC rejects values with more than 2 decimals. |
| Simple arithmetic mean per subject and period | `round(avg(nota), 2)` over the grades of the period (one row per assessment instrument). |
| Two-decimal rounding | Every mean and frequency is `round(…, 2)` in the database. Final mean = `round(avg(period means), 2)`. |
| Pass mark 6.0 / attendance 75 % | `anos_letivos.nota_minima_aprovacao` (default 6.00), `frequencia_minima` (default 75.00), `exige_frequencia` (default true; off for offerings where attendance does not apply). |
| Rules per year/offering, frozen after start | `configurar_regras_avaliacao` (management only); trigger `trg_sc012_regras_ano_guard` refuses any change once the year leaves `planejamento` (also for direct UPDATE). |
| Recovery out of the MVP; no official result when pending | Statuses are `em_curso`, `pendente`, `aprovado_na_disciplina`, `abaixo_da_media`, `frequencia_insuficiente`; overall `em_curso`, `pendente`, `aprovado`, `pendente_de_analise`. There is **no** "reprovado" value anywhere: below-mean or low attendance yields "pendente de análise". |
| Missing grade ≠ zero | A period without grades has `media = null` (shown "—"); final mean only when every period is closed **and** has a mean; otherwise `pendente`. Lessons without a presence row are not counted. |

## Model

| Item | Decision |
| --- | --- |
| `notas` | One row per (enrollment, subject, period, instrument, case-insensitive). Student, class and school year are **derived from the enrollment by trigger** (client values are overwritten). Origin `manual` or `avaliacao_online` (with the attempt id). No DELETE grant. Only column `nota` is updatable at table level. |
| Authorization (launch) | RLS + trigger: `teacher_has_assignment(turma, disciplina)` (canonical SC-004 assignment, active). Year `em_andamento`, period not closed, enrollment `ativa`, subject of the enrollment's course, period of the enrollment's year. Revoking the assignment removes launch, update and read immediately. Management does not launch grades. |
| SC-011 integration | `importar_nota_avaliacao(tentativa, periodo, instrumento)` — explicit, per attempt, by the assigned teacher; only graded attempts (`percentual` and `aprovada` set) of the same enrollment, class and subject; value = `round(percentual/10, 2)`, verified by trigger; imported grade immutable (except audited correction). Nothing is imported automatically. |
| Attendance (SC-010) | From `registros_aula`/`presencas` of the class+subject with `data_aula` inside the period: `ausente` = absence; `presente`/`justificada` count as attended. |
| Period closing | Append-only `fechamentos_periodo` (053 forbids updating periods after the year starts). `fechar_periodo_letivo` — management, year in progress, in order (previous periods first), irreversible (no DELETE grant). Closing applies to the whole year (all classes). |
| Correction after closing | `corrigir_nota_fechada(nota, valor, justificativa ≥ 15 chars)` — SECURITY DEFINER, management of the same school, closed period only; writes `notas_correcoes` (previous/new value, author, time, reason) in the same transaction; the grade trigger only accepts a closed-period change when that audit row exists. `notas_correcoes` is not writable by application roles. |
| Report card | `boletim_matricula(matricula)` — SECURITY DEFINER with uniform refusal `boletim nao disponivel` unless management of the school, the student himself, or an **eligible** linked guardian (`responsavel_vinculado`, SC-008). Teachers use the gradebook, not the report card. `periodos_da_turma` gives periods + closed flag to management and assigned teachers. |
| UI | Teacher: new "Notas" tab per assignment (period, instrument, per-student input, blank = not launched, import of online assessment, period list with preview mean). Management: "Notas e boletins" tab (rules, closing, report card per student, justified correction + audit trail). Student: "Boletim" tab. Guardian: "Boletim escolar" per linked student. |

## Tests

| Suite | Result (local, PG16 + Supabase-compatible roles) |
| --- | --- |
| `tests/school/sql/sc012_notas_boletim_qa.sql` (new) | 99/99, criteria R, 1–10; cleanup PASS |
| Mutants on the SQL suite (14) | 14/14 killed: grade trigger off; revoked teacher still reads; closed period writable; missing grade → 0; automatic "reprovado"; justified = absence; attendance outside period; correction without management; guardian without link; rules not frozen; free imported value; report card for any student; final mean with open period; out-of-order closing |
| `tests/school/sc012-notas.test.mjs` | 8/8 (helpers, never-zero display, message contract vs migration, no "reprovado", API sends no derived/tenant fields, explicit import only, UI confirmation/justification) |
| Regression | session authority, SC-003 cross-tenant, SC-004 UI (76), SC-005 (151), SC-008 (175), SC-009 (61) + race R1–R4, SC-011 (40), R5.8 harness (301 PASS + 1 expected INVALID; 22 KILLED + M20 INVALID), PostgREST embeds, static verifiers, encoding, build, lint |

## Known limitations (for audit / pilot)

1. Closing the school year (`encerrado`) is not yet tied to all periods being closed (053 behaviour unchanged).
2. Period closing is per year (all classes at once), not per class.
3. Recovery, council decisions and official pass/fail are out of the MVP; the report card says "pendente de análise".
4. Grades of a cancelled/transferred enrollment stay readable but cannot be changed except by audited correction after closing.
5. A period that is closed without any grade for a subject leaves that subject "pendente" permanently (needs a management decision outside the system in the pilot).
