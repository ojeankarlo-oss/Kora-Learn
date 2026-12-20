// Static checks for migration 052 and its QA wiring. No SQL or database is executed;
// runtime evidence comes only from the CI step "Prove least-privilege table ACL".
import assert from 'node:assert/strict';
import fs from 'node:fs';

const read = (p) => fs.readFileSync(p, 'utf8').replaceAll('\r\n', '\n');
const name = '052_kora_platform_least_privilege_table_acl.sql';
const sql = read(`supabase/migrations/${name}`);
const code = sql.replace(/--[^\n]*/g, '');

const inventory = read('tests/school/sc004-r58-migrations.txt').trim().split('\n');
// 052 keeps its position; 053 (SC-005, PR-PILOT-01), 054 (SC-008, PKG-1) and
// 055 (SC-009, PKG-2) and 056 (SC-012, PKG-3) are the reviewed migrations appended after it.
assert.equal(inventory.at(-5), name);
assert.equal(inventory.at(-4), '053_kora_school_sc005_academic_year_classes.sql');
assert.equal(inventory.at(-3), '054_kora_school_sc008_guardians.sql');
assert.equal(inventory.at(-2), '055_kora_school_sc009_enrollment.sql');
assert.equal(inventory.at(-1), '056_kora_school_sc012_grades_report_card.sql');
assert.equal(inventory.length, 55);

// Scope: revoke only TRUNCATE/TRIGGER/REFERENCES from PUBLIC/anon/authenticated.
assert(code.includes("'REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLE %s FROM PUBLIC, anon, authenticated'"));
assert(code.includes("'ALTER DEFAULT PRIVILEGES FOR ROLE %s %s REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLES FROM PUBLIC, anon, authenticated'"));
assert(code.includes("c.relkind IN ('r', 'p', 'v', 'm', 'f')"));
assert(code.includes("n.nspname = 'public'"));
assert(code.includes("d.defaclnamespace = 0 OR d.defaclnamespace = 'public'::regnamespace"));
assert(!/\bGRANT\b/i.test(code), '052 must not grant anything');
assert(!/service_role/i.test(code), '052 must not touch service_role');
assert(!/\b(INSERT\s+INTO|UPDATE\s+\w+\s+SET|DELETE\s+FROM|DROP\s|CREATE\s+(TABLE|ROLE|POLICY|FUNCTION)|ALTER\s+(TABLE|ROLE|POLICY|FUNCTION|SCHEMA))/i.test(code),
  '052 must not change data, roles, policies, functions or tables');
assert(!/\bTRUNCATE\s+(TABLE\s+)?public\./i.test(code));

// Fail-closed postconditions: effective privilege incl. PUBLIC/inheritance and SET ROLE reach.
assert(code.includes("has_table_privilege(actor.oid, c.oid, p.priv)"));
assert(code.includes("pg_catalog.pg_has_role('anon', actor.oid, 'MEMBER')"));
assert(code.includes("pg_catalog.pg_has_role('authenticated', actor.oid, 'MEMBER')"));
assert(code.includes("'KORA 052 P1 FAIL: least-privilege table ACL still open: %'"));
assert(code.includes("'KORA 052 P2 FAIL: migration actor % default ACL still open: %'"));
assert(code.includes('d.defaclrole = current_user::regrole'));
assert(code.includes('EXCEPTION WHEN insufficient_privilege THEN'));
assert.equal((code.match(/RAISE EXCEPTION/g) || []).length, 3);

// QA contract: exact denial evidence, preservation and self-tests.
const qa = read('tests/security/sql/acl052_qa.sql');
assert(qa.includes("elsif err_state = '42501' and err_message = format('permission denied for table %s', p_rel) then"));
assert(qa.includes("observed := 'PREREQ_FAILED';"));
for (const id of ['REP-R54-61-PAYMENTS-OPEN-BEFORE-052', 'REP-R54-62-PLATFORM-OPEN-BEFORE-052',
  'ACL-NAMED-AND-PUBLIC-GRANTS', 'MEM-REACHABLE-ROLES', 'PRE-OTHER-GRANTEES-INCL-SERVICE-ROLE',
  'PRE-APP-ROLES-ONLY-TTR-REMOVED', 'PRE-FUNCTION-EXECUTE-ACL', 'PRE-ROLE-MEMBERSHIPS',
  'PRE-DEFAULT-ACL-ONLY-TTR-REMOVED', 'DEF-ACTOR-DEFAULTS-CLEAN', 'FIXTURE-TEARDOWN',
  'ST-UNRELATED-ERROR-IS-INCONCLUSIVE', 'ST-FAILED-PREREQ-IS-NOT-DENY', 'ST-INHERITED-MEMBER-GRANT-DETECTED',
  'BEH-AUDIT:authenticated:payments:TRUNCATE-CASCADE', 'BEH-AUDIT:anon:community_posts:TRUNCATE-CASCADE',
  'BEH-AUDIT:authenticated:titulos+pix:TRUNCATE']) assert(qa.includes(`'${id}'`), id);
assert(qa.includes("if (select count(*) from acl_selftests) <> 7 then"));
assert(qa.includes("raise exception 'ACL052 gate: % FAIL result(s), % failed self-test(s)', v_fail, v_st;"));
const failClosed = read('tests/security/sql/acl052_failclosed_selftest.sql');
assert(failClosed.includes(`\\i supabase/migrations/${name}`));
assert(failClosed.includes('grant qa_acl052_p1_holder to authenticated;'));

console.log(JSON.stringify({ check: 'STATIC ACL052', result: 'PASS', migration: name,
  canonicalMigrations: inventory.length, runtime: 'NOT RUN (see CI ACL052_GATE)' }, null, 2));
