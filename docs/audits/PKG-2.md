# PKG-2 — SC-009: cadastro de estudantes e matrícula oficial (migration 055)

Implementer's report for independent audit (not an audit PASS; implementer ≠ final auditor).

- Base: `feat/sc008-responsaveis` @ `8dbee87eb10ac6d457dc922d3ee5871f15c2dfc4` (PR #20, stacked on PR #19). Branch: `feat/sc009-matriculas`.
- Specification `PKG-2_CLAUDE_TASK.md`: **not accessible** to the implementer (absent from every remote branch, issues and PRs #19/#20). Its content was not presumed; the scope below follows the owner's written request only and must be checked against the specification during audit.
- Not touched: historical migrations 001–054, PR #19, PR #20, Payments, SC-012, deploy.

## Model and decisions

| Item | Decision |
| --- | --- |
| Student | `usuarios` row with `perfil = 'aluno'` (existing model). `cadastrar_estudante` (SECURITY INVOKER) mirrors `criar_responsavel` (054): name/e-mail/CPF/phone/unit validation, session school, existing 039 invite (sha256 stored, 24 h, single use). Duplicate e-mail → existing unique `(tenant_id, email)`; duplicate student CPF in the school → check under advisory lock (legacy data may hold duplicates, so no retroactive unique index). |
| Enrollment | `matricular_estudante(aluno, turma)` (SECURITY INVOKER) — school, course, unit and school year come from the class; `situacao = 'ativa'`, `origem = 'manual'`, `data_matricula = current_date`. Requires an SC-005 (year-linked), active class of an open year and an active course; student active, perfil `aluno`, same school. Authorization is checked before any lookup (uniform refusal). |
| School year | New nullable `matriculas.ano_letivo_id`, composite FK `(ano_letivo_id, tenant_id)`, **always derived from the class by trigger** (a forged value is overwritten). Legacy rows keep NULL (postcondition: no backfill). |
| Duplicates | Same student + same class: existing unique `(usuario_id, curso_id, turma_id)` of 001. Same student, same course, same year, two classes: new partial unique index (active only). Both are structural and concurrency-safe. |
| Capacity | Trigger `sc009_guard_matricula` (SECURITY DEFINER, `search_path=''`, EXECUTE revoked from application roles) takes `SELECT … FOR UPDATE` on the class row, then counts active enrollments; refuses when `count >= max_alunos` (NULL = unlimited). Applies to every writer: RPC, legacy direct inserts, re-activation, class change. Cancelling frees a seat. REPEATABLE READ on a capped class is refused (stale snapshot); SERIALIZABLE is engine-protected. |
| Tenant | Trigger first rejects an application session writing another school; existing SC-004 trigger (042) and composite FKs of 040 keep their checks. No policy or table grant changed (postcondition counts matriculas policies). |
| UI | "Matrícula oficial" panel at the top of the existing **Alunos** tab: open year → class (with occupancy) → existing or new student → enroll; invite link shown once; enrolled students of the class. |

## Tests

| Suite | Result (local, PG16 + Supabase-compatible roles) |
| --- | --- |
| `tests/school/sql/sc009_matriculas_qa.sql` (new) | 61/61, criteria 1–8; cleanup PASS |
| `tests/school/sc009-concorrencia.sh` (new; real separate psql sessions) | R1 session 2 observed waiting on the lock (`Lock:transactionid`) and refused; R2 10/10 simultaneous rounds with exactly one winner; R3 same student, two classes at once → one enrollment; R4 REPEATABLE READ refused |
| Counterproof: lock removed (`FOR UPDATE` dropped) | R1/R2 **fail**: 2 active enrollments in a 1-seat class (overbooking) — the race test detects the defect |
| Mutants on the SQL suite (8) | 8/8 killed (trigger off, active-unique index dropped, anon EXECUTE, staff check removed, off-by-one capacity, client year accepted, session-school check removed, closed-year check removed) |
| `tests/school/sc009-matriculas.test.mjs` | 5/5 (helpers, message contract against migration text, API sends only student + class, migration contracts) |
| Regression | session authority, SC-003 cross-tenant, SC-004 UI (76), SC-005 (151), SC-008 (175), SC-011 (40), R5.8 harness (301 PASS + 1 expected INVALID; 22 KILLED + M20 INVALID), PostgREST embeds, static verifiers, Payments, encoding, build, lint |

## Reviewed deltas to frozen files

`sc004-r58-migrations.txt` (+055); `run-sc004-r58.sh` (53 → 54); `verify-sc004-auth-acl.mjs`, `verify-acl052.mjs`, `verify-sc004-qa-m1-m3.mjs` (same exact-delta style; one new workflow step pinned verbatim); `.github/workflows/kora-payments-ci.yml` (+1 step).

## Known limitations

- A student who was enrolled in a class and later cancelled cannot get a second row in the same class (unique of 001); the existing status update (re-activation) is the path, and it respects capacity.
- Reducing `max_alunos` below the current occupancy is not blocked (existing enrollments are kept; new ones are refused).
- Capacity now also applies to legacy (non-year) classes that have `max_alunos`; legacy inserts without class are unchanged.
- Students need an e-mail (existing `usuarios.email NOT NULL`); minors without e-mail need a guardian's or school-issued address.
- No transfer/withdrawal workflow (SC-009 follow-up).
