# SCHOOL-CORE roadmap

**AUDIT FIRST — REUSE FIRST — IMPLEMENT ONLY THE GAP.**

KORA Learn already contains substantial academic infrastructure derived from or shared with the KORA ENEM/ETEC academic model. Do not assume SCHOOL-CORE-004 through SCHOOL-CORE-013 require full new modules. For each slice: audit existing capability; identify reusable tables, services, endpoints, UI, and tests; distinguish generic academic behavior from ENEM/ETEC-specific behavior; classify gaps; implement only verified gaps; independently test; then close the slice.

Use these statuses: **CLOSED**, **AUDIT**, **GAP IDENTIFIED**, **IMPLEMENTATION**, **QA**, **BLOCKED**, **NOT STARTED**.

## Slice status

| Slice | Scope | Status |
| --- | --- | --- |
| SC-001 | Initial school-core audit | CLOSED |
| SC-002 | Session, identity, and authority | CLOSED |
| SC-003 | Cross-tenant academic integrity | CLOSED |
| SC-004 | School configuration and teacher assignment | QA — technical integration done; automated homologation functional; manual pilot validation pending |
| SC-005 | Academic period, school year, and history | IMPLEMENTATION — PR-PILOT-01 (migration 053), Draft PR awaiting independent audit |
| SC-006 | Classes, subjects, and academic offerings | IMPLEMENTATION (partial) — official class creation `criar_turma` in PR-PILOT-01; subjects/offerings not started |
| SC-007 | Students | IMPLEMENTATION (partial) — student registration by management `cadastrar_estudante` in PKG-2 (migration 055), Draft PR |
| SC-008 | Guardians and family relationships | GAP IDENTIFIED — product gap, to prioritise |
| SC-009 | Enrollment and academic relationships | IMPLEMENTATION — PKG-2 (migration 055): official enrollment, duplicates, capacity under lock; Draft PR awaiting independent audit |
| SC-010 | Attendance | NOT STARTED |
| SC-011 | Assessments, authorization, and secrecy | IMPLEMENTATION — historical failures under remediation (PILOT-READINESS-01) |
| SC-012 | Grades and academic results | IMPLEMENTATION — PKG-3 (migration 056): grades per enrollment/subject/period, means, report card, period closing, justified corrections; Draft PR awaiting independent audit |
| SC-013 | Portals, documents, and final school workflows | NOT STARTED |
| SC-014 | Automated end-to-end school homologation | NOT STARTED |
| SC-015 | Student/payer relationship and financial completion | NOT STARTED |

Canonical completion after SC-003: `9959819af0524fc1116e6664c8466fe38d9bf362`.

## Pilot readiness status (PILOT-READINESS-01, 2026-12-19)

No slice below is CLOSED: each keeps its real acceptance criteria.

- **SC-004** — technical integration done (PR #10, #14, #17 on `main` `46735c7`); automated functional homologation on the ephemeral stack proven (staging run 50410842904: API J1–J10, QA SQL 76/76, UI-01..UI-10). Manual validation in a controlled pilot is still pending. The teacher Agenda stays disabled (section below). The legacy `professores_turmas` link grants nothing.
- **SC-011** — historical failures were reproduced. Root causes: (1) legacy suite SEC-07 used a teacher with only the legacy link, so every teacher step was correctly denied; (2) product defect: a teacher could not create a question, because the client omitted `criado_por` and read the new row back in the same statement (`INSERT … RETURNING`), which the SELECT policy `teacher_question_scope` (046/048) cannot see. Fixed client-side in `src/lib/questoes.js` without any RLS/migration change; regression: `tests/school/sql/sc011_teacher_question_qa.sql` (40 checks) and `tests/school/sc011-questoes.test.mjs`. Remains open until the ephemeral homologation and the independent audit confirm it.
- **SC-005, SC-008, SC-012** — product gaps to prioritise; not started in this sprint.

## PR-PILOT-01 — SC-005 school year/periods + official class creation (2026-12-19)

Scope authorised: SC-005 and class creation only (no SC-008, SC-012, teacher Agenda or deploy). Migration **053** (`053_kora_school_sc005_academic_year_classes.sql`) adds `anos_letivos` and `periodos_letivos` (regime per year: bimestral, trimestral, semestral or personalizado), a nullable tenant-aware `turmas.ano_letivo_id` (legacy classes stay NULL, no backfill) and the SECURITY INVOKER RPCs `criar_ano_letivo`, `criar_periodo_letivo`, `alterar_situacao_ano_letivo` and `criar_turma`. Class creation grants no teacher access: assignments stay exclusively with `create_teacher_assignment` (SC-004). After the Manus audit, P2 remediation added per-offering calendars (`anos_letivos.oferta`, e.g. regular + EJA simultaneously; no overlap inside one offering) and planning-only corrections (`corrigir_ano_letivo`, `corrigir_periodo_letivo`). Evidence and limitations: `docs/audits/PR-PILOT-01.md`. Not CLOSED until independent audit, ephemeral homologation and manual pilot validation.

## Pending: teacher Agenda (avisos_turma) — Issue #13 decision

Since migration 042 dropped `avisos_professor` without a canonical replacement, no teacher can read or write `avisos_turma` (42501). Product decision (PR #14): the Agenda tab is **hidden for teachers** (`AGENDA_PROFESSOR_HABILITADA = false` in `src/ProfessorApp.jsx`). `AvisosTurma` and the `api.js` functions stay in place for reuse. No RLS was changed to work around it, and no migration 053 was created in that sprint (053 was later used by PR-PILOT-01 for SC-005; the Agenda needs the next free number). Student reading (`avisos_student_select`) is unaffected. Re-enabling requires a new numbered migration with a canonical teacher policy (tenant + active assignment for the class), negative School A × School B tests and independent audit, followed by flipping the flag.

## SC-014 homologation target

Use at least two independent tenants, School A and School B. Prove the complete flow: school configuration → academic period → teacher → class/subject assignment → student → guardian → enrollment → attendance → assessment → grade/result → student/family visibility → management visibility. Negative homologation must prove School A cannot read, mutate, or create relationships with School B data. Core homologation is separate from optional future product differentiation.

## Future, non-blocking: Inteligência Pedagógica de Turma

Before any KORA Learn implementation, perform a **KORA ENEM → KORA Learn Intelligence Reuse Audit** of the existing classroom and student intelligence model. Inspect class learning snapshots, individual/student snapshots, engagement and performance indicators, attention signals, teacher and coordinator/management views, authorization, tenant isolation, explainability, tests, reusable services, and UI.

AI and data assist teachers and management; they do not replace pedagogical judgment. A future KORA Learn version may combine attendance, academic performance, assessments, grades, engagement, and pedagogical evidence. This feature is not on the critical path for initial SCHOOL-CORE homologation.

## Future, non-blocking differentiators

- KORA Studio de Atividades and teacher-created gamified activities
- Diário de Evidências Pedagógicas and external activity records
- Guardian digital authorizations and configurable retention/disposal policy
- Teacher AI assistance and pedagogical dashboards

## Product priority

Every new teacher-facing feature should materially save teacher time, reduce bureaucracy, improve pedagogical intervention, or strengthen the school-family connection. If it achieves none of these, it is not a priority.
